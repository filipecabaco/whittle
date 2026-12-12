// The rust model's lab. Whittle runs it in a sandbox, with no network and nothing of
// yours to read. It reads one line of JSON, {code, test, request, before, token}, and says
// how it went on a line of the token and then JSON: {ok, why}, or {ok: false, needs}.
//
// Whittle gives it RUSTC, CC (the linker) and SDKROOT. It compiles the code with its
// test in the folder it's started in, the only one it can write to, and runs that.
import { spawnSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { createInterface } from "node:readline";

const { value: line } = await createInterface({ input: process.stdin })[Symbol.asyncIterator]().next();
const { code, test, token } = JSON.parse(line);
const say = (said) => process.stdout.write("\n" + token + JSON.stringify(said) + "\n", () => process.exit(0));
const short = (text) => String(text).split(/\s+/).join(" ").trim().slice(0, 300);
const env = { PATH: "/usr/bin:/bin", HOME: process.cwd(), TMPDIR: process.cwd(), SDKROOT: process.env.SDKROOT ?? "" };
const out = (p) => `${p.stdout ?? ""}${p.stderr ?? ""}`;

const tested = test
  ? `\n#[cfg(test)]\nmod whittle_tests {\n#[allow(unused_imports)]\nuse super::*;\n#[test]\nfn it_works() {\n${test}\n}\n}\n`
  : "";
writeFileSync("code.rs", code + tested);

const made = spawnSync(process.env.RUSTC, ["--edition", "2024", "--test", "-A", "warnings", "-C", "debuginfo=0", "-C", `linker=${process.env.CC}`, "-o", "it", "code.rs"], { encoding: "utf8", env, timeout: 30000, maxBuffer: 2e6 });

if (made.error?.code === "ETIMEDOUT") say({ ok: false, why: "It took too long to compile." });
else if (made.status !== 0) say(uncompiled(out(made)));
else {
  const ran = spawnSync("./it", ["--test-threads", "2"], { encoding: "utf8", env, timeout: 15000, maxBuffer: 2e6 });
  const said = out(ran);
  const panicked = said.match(/panicked at [^\n]*\n([\s\S]*?)(?:\nnote:|\n\n|$(?![\s\S]))/);
  if (ran.error?.code === "ETIMEDOUT") say({ ok: false, why: "It never finished." });
  else if (ran.status === 0 && /^test result: ok\./m.test(said)) say({ ok: true });
  else if (panicked) say({ ok: false, why: "A test failed: " + short(panicked[1]) });
  else say({ ok: false, why: "It stopped before it finished." });
}

function uncompiled(text) {
  const errors = [...text.matchAll(/^error(?:\[(E\d+)\])?: (.*?)\n([\s\S]*?)(?=\n\n|$(?![\s\S]))/gm)].filter((m) => !m[0].includes("aborting due to"));
  const own = (name) => new RegExp(`\\b(?:mod|crate::)\\s*${name}\\b`).test(code);
  const crate = errors
    .map((m) => m[0].match(/unresolved (?:import|module or unlinked crate) `(\w+)/)?.[1])
    .find((name) => name && !own(name));
  if (crate && !["std", "core", "alloc", "crate", "super", "self"].includes(crate)) return { ok: false, needs: crate };
  if (errors.length === 0) return { unsure: true };
  const lines = code.split("\n");
  return {
    ok: false,
    why: "It doesn't compile: " + errors.slice(0, 2).map(([, id, what, more]) => {
      const at = more.match(/code\.rs:(\d+)/);
      const n = at && Number(at[1]);
      const where = n && n <= lines.length ? ` On line ${n}: ${lines[n - 1].trim().slice(0, 100)}.` : "";
      const help = more.match(/= help: (.*)|help: (.*)/);
      return `${what}${id ? ` (${id})` : ""}.${where}${help ? ` ${short(help[1] ?? help[2])}` : ""}`;
    }).join(" "),
  };
}
