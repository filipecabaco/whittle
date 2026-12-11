// Reads lines of {id, code, test} or {id, code, style}, and writes lines of {id, pass, why}.
// This part only turns JSX into JavaScript. What it makes is run by child.mjs, in a sandbox.
import { transformSync } from "esbuild";
import { spawnSync } from "node:child_process";
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { dirname, join, resolve } from "node:path";
import { tmpdir } from "node:os";

const lab = import.meta.dirname;
const home = process.env.HOME;
const node = process.execPath;
const quote = (path) => JSON.stringify(path);
// Nothing of anyone's can be read, nothing written, and nobody reached.
const sandbox = (...more) => `(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (literal "/dev/null"))
(deny file-read-data (subpath ${quote(home)}) (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders"))
(allow file-read-data (subpath ${quote(lab)}) (subpath ${quote(resolve(dirname(node), ".."))}) ${more.map((p) => `(subpath ${quote(p)})`).join(" ")})
(deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.pasteboard.1"))(deny appleevent-send)`;
const only = (program) => `(deny process-exec)(allow process-exec (literal ${quote(program)}))`;

function run(code, test, markup) {
  let js;
  try {
    js = transformSync(code, { loader: "tsx", format: "cjs", jsx: "automatic" }).code;
  } catch (e) {
    const { text, location } = e.errors?.[0] ?? { text: e.message };
    return { pass: false, why: `It doesn't compile: ${text}${location ? ` on line ${location.line}: ${location.lineText.trim().slice(0, 80)}` : ""}` };
  }
  const p = spawnSync("/usr/bin/sandbox-exec", ["-p", sandbox() + only(node), node, "--max-old-space-size=400", join(lab, "child.mjs")], {
    input: JSON.stringify({ code: js, test, markup }), timeout: 20000, encoding: "utf8", cwd: lab, env: { PATH: "/usr/bin:/bin" }, maxBuffer: 20e6,
  });
  const last = (p.stdout || "").trim().split("\n").pop();
  try { return JSON.parse(last); } catch { return { pass: false, why: "It never finished, or used too much memory." }; }
}

// These are about whole pages, and make no sense of one small part.
const page = new Set(["monotonous-spacing", "flat-type-hierarchy"]);

// How it looks. Only what's a clear fault counts.
function style(code) {
  const shown = run(code, "", true);
  if (!shown.pass) return shown;
  if (!/<style| style="/.test(shown.markup)) return { pass: false, why: "It has no styling at all. Add a <style> element." };
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "whittle-style-")));
  try {
    writeFileSync(join(dir, "App.jsx"), code);
    writeFileSync(join(dir, "page.html"), `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>App</title></head><body>${shown.markup}</body></html>`);
    const tool = join(lab, `node_modules/@impeccable/cli-darwin-${process.arch}/bin/impeccable`);
    const p = spawnSync("/usr/bin/sandbox-exec", ["-p", sandbox(dir) + only(tool), tool, "detect", "--json", dir], {
      timeout: 20000, encoding: "utf8", cwd: dir, env: { PATH: `${dirname(node)}:/usr/bin:/bin`, HOME: dir },
    });
    if (p.status !== 0 && p.status !== 2) return { unready: true };
    const found = JSON.parse(p.stdout || "[]").filter((f) => f.severity !== "advisory" && !page.has(f.antipattern));
    const kinds = [...new Map(found.map((f) => [f.antipattern, f])).values()];
    return kinds.length ? { pass: false, why: "Its look has these faults: " + kinds.slice(0, 5).map((f) => `${f.name}: ${f.description.slice(0, 200)}${f.snippet ? ` (${String(f.snippet).slice(0, 60)})` : ""}`).join(" ") } : { pass: true };
  } finally { rmSync(dir, { recursive: true, force: true }); }
}

// What someone would read or use in it, leaving out how it looks.
function shown(code) {
  const it = run(code, "", true);
  if (!it.pass) return it;
  const bare = it.markup.replace(/<style[\s\S]*?<\/style>/g, "").replace(/ (class|style)="[^"]*"/g, "");
  const controls = bare.match(/<(input|button|select|option|textarea|label|a|h\d|li|td|th|form|img)\b[^>]*>|role="[^"]*"|aria-[a-z]+="[^"]*"/g) ?? [];
  return { pass: true, words: bare.replace(/<[^>]*>/g, "").replace(/\s+/g, ""), controls: controls.sort().join("\n") };
}

function same(before, code) {
  const [a, b] = [shown(before), shown(code)];
  if (!a.pass) return { unready: true };
  if (!b.pass) return b;
  if (a.words !== b.words) return { pass: false, why: "It shows different words. Keep every text as it was." };
  return a.controls === b.controls ? { pass: true } : { pass: false, why: "Its fields, buttons or labels changed. Keep each as it was." };
}

for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const { id, code, test, style: looks, usable, before } = JSON.parse(line);
  let said;
  try { said = usable ? run(code, "", "usable") : before ? same(before, code) : looks ? style(code) : run(code, test); } catch { said = { unready: true }; }
  const { pass, why, unready } = said;
  process.stdout.write(JSON.stringify({ id, pass, why, unready }) + "\n");
}
