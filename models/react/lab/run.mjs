// The react model's lab. Whittle runs it in a sandbox, with no network and nothing of
// yours to read. It reads one line of JSON, {code, test, request, before, token}, and says
// how it went on a line of the token and then JSON: {ok, why}, with the code put right
// as `code` if it only left out an import.
//
// The first time, the component is shown and tried, and must be usable by everyone.
// With `before`, it's been given a look: it must still show the same words and
// controls, and the look must have no clear faults.
import { transformSync } from "esbuild";
import { spawnSync } from "node:child_process";
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { join } from "node:path";
import { tmpdir } from "node:os";

const lab = import.meta.dirname;
const appears = "render(React.createElement(App)); await sleep(30);";

const { value: line } = await createInterface({ input: process.stdin })[Symbol.asyncIterator]().next();
const { code: given, test, before, token } = JSON.parse(line);
const say = (said) => process.stdout.write("\n" + token + JSON.stringify(said) + "\n", () => process.exit(0));

// What's used from React and isn't imported.
const hooks = "useState useEffect useRef useMemo useCallback useReducer useContext useId useLayoutEffect useTransition useDeferredValue useSyncExternalStore useActionState useOptimistic createContext memo forwardRef Fragment Suspense".split(" ");
function mend(code) {
  const imported = (code.match(/import[^;'"]*from\s*['"]react['"]/g) ?? []).join(" ");
  const missing = hooks.filter((name) =>
    new RegExp(`(?<![.\\w])${name}\\s*(?:\\(|<[A-Z])|<${name}[\\s>]`).test(code) &&
    !new RegExp(`\\b${name}\\b`).test(imported) &&
    !new RegExp(`(?:const|let|function|import|as)\\s[^;=\\n]*\\b${name}\\b`).test(code));
  return missing.length ? `import { ${missing.join(", ")} } from "react";\n${code}` : code;
}

// Shows it, in a process of its own, and tries it.
function run(code, test, markup) {
  let js;
  try {
    js = transformSync(code, { loader: "tsx", format: "cjs", jsx: "automatic" }).code;
  } catch (e) {
    const { text, location } = e.errors?.[0] ?? { text: e.message };
    return { ok: false, why: `It doesn't compile: ${text}${location ? ` on line ${location.line}: ${location.lineText.trim().slice(0, 80)}` : ""}` };
  }
  const p = spawnSync(process.execPath, ["--max-old-space-size=400", join(lab, "child.mjs")], {
    input: JSON.stringify({ code: js, test, markup }), timeout: 20000, encoding: "utf8", cwd: process.cwd(), env: { PATH: "/usr/bin:/bin" }, maxBuffer: 20e6,
  });
  const last = (p.stdout || "").trim().split("\n").pop();
  try { return JSON.parse(last); } catch { return { ok: false, why: "It never finished, or used too much memory." }; }
}

// These are about whole pages, and make no sense of one small part.
const page = new Set(["monotonous-spacing", "flat-type-hierarchy"]);

// How it looks. Only what's a clear fault counts.
function style(code) {
  const shown = run(code, "", true);
  if (!shown.ok) return shown;
  if (!/<style| style="/.test(shown.markup)) return { ok: false, why: "It has no styling at all. Add a <style> element." };
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "style-")));
  try {
    writeFileSync(join(dir, "App.jsx"), code);
    writeFileSync(join(dir, "page.html"), `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>App</title></head><body>${shown.markup}</body></html>`);
    const tool = join(lab, `node_modules/@impeccable/cli-darwin-${process.arch}/bin/impeccable`);
    const p = spawnSync(tool, ["detect", "--json", dir], { timeout: 20000, encoding: "utf8", cwd: dir, env: { PATH: "/usr/bin:/bin", HOME: dir } });
    if (p.status !== 0 && p.status !== 2) return { unsure: true };
    const found = JSON.parse(p.stdout || "[]").filter((f) => f.severity !== "advisory" && !page.has(f.antipattern));
    const kinds = [...new Map(found.map((f) => [f.antipattern, f])).values()];
    return kinds.length ? { ok: false, why: "Its look has these faults: " + kinds.slice(0, 5).map((f) => `${f.name}: ${f.description.slice(0, 200)}${f.snippet ? ` (${String(f.snippet).slice(0, 60)})` : ""}`).join(" ") } : { ok: true };
  } finally { rmSync(dir, { recursive: true, force: true }); }
}

// What someone would read or use in it, leaving out how it looks.
function shown(code) {
  const it = run(code, "", true);
  if (!it.ok) return it;
  const bare = it.markup.replace(/<style[\s\S]*?<\/style>/g, "").replace(/ (class|style)="[^"]*"/g, "");
  const controls = bare.match(/<(input|button|select|option|textarea|label|a|h\d|li|td|th|form|img)\b[^>]*>|role="[^"]*"|aria-[a-z]+="[^"]*"/g) ?? [];
  return { ok: true, words: bare.replace(/<[^>]*>/g, "").replace(/\s+/g, ""), controls: controls.sort().join("\n") };
}

function same(before, code) {
  const [a, b] = [shown(before), shown(code)];
  if (!a.ok) return { unsure: true };
  if (!b.ok) return b;
  if (a.words !== b.words) return { ok: false, why: "It shows different words. Keep every text as it was." };
  return a.controls === b.controls ? { ok: true } : { ok: false, why: "Its fields, buttons or labels changed. Keep each as it was." };
}

const code = mend(given);
const fixed = code === given ? {} : { code };
let said;
try {
  if (before) {
    said = same(mend(before), code);
    if (said.ok) said = style(code);
  } else {
    said = run(code, test || appears);
    if (said.ok) said = run(code, "", "usable");
  }
} catch (e) {
  said = { unsure: true };
}
const { ok, why, unsure } = said;
say({ ok, why, unsure, ...fixed });
