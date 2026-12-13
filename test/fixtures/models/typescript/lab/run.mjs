// The typescript model's lab. Whittle runs it in a sandbox, with no network and nothing
// of yours to read. It reads one line of JSON, {code, test, request, before, token}, and says
// how it went on a line of the token and then JSON: {ok, why}, or {ok: false, needs}.
import ts from "typescript";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { createInterface } from "node:readline";
import { join } from "node:path";

const { value: line } = await createInterface({ input: process.stdin })[Symbol.asyncIterator]().next();
const { code, test, token } = JSON.parse(line);
const write = process.stdout.write.bind(process.stdout);
const say = (said) => { write("\n" + token + JSON.stringify(said) + "\n", () => process.exit(0)); throw new Done(); };
class Done extends Error {}
const short = (text) => String(text).replace(/\s+/g, " ").slice(0, 300);
for (const k of ["log", "warn", "error", "info", "debug"]) console[k] = () => {};

const name = join(import.meta.dirname, "code.ts");
const options = { strict: true, target: ts.ScriptTarget.ES2023, lib: ["lib.es2023.d.ts", "lib.dom.d.ts", "lib.dom.iterable.d.ts"], module: ts.ModuleKind.ESNext, moduleResolution: ts.ModuleResolutionKind.Bundler, moduleDetection: ts.ModuleDetectionKind.Force, types: ["node"], typeRoots: [join(import.meta.dirname, "node_modules/@types")], noEmit: true, skipLibCheck: true };
const host = ts.createCompilerHost(options);
const { getSourceFile, fileExists, readFile } = host;
host.getSourceFile = (f, ...more) => (f === name ? ts.createSourceFile(f, code, ts.ScriptTarget.ES2023, true) : getSourceFile.call(host, f, ...more));
host.fileExists = (f) => f === name || fileExists.call(host, f);
host.readFile = (f) => (f === name ? code : readFile.call(host, f));

try {
  const program = ts.createProgram([name], options, host);
  const source = program.getSourceFile(name);
  const found = [...program.getSyntacticDiagnostics(source), ...program.getSemanticDiagnostics(source)];
  const said = (d) => ts.flattenDiagnosticMessageText(d.messageText, " ");
  const missing = found.find((d) => [2307, 2591, 7016, 2792].includes(d.code));
  const needs = missing && said(missing).match(/module ['"]([^'"]+)['"]/)?.[1];
  if (needs && !needs.startsWith(".")) say({ needs });
  if (found.length) say({ ok: false, why: "It doesn't compile: " + found.slice(0, 2).map((d) => {
    const at = d.start === undefined ? -1 : source.getLineAndCharacterOfPosition(d.start).line;
    return `${short(said(d))} (TS${d.code})` + (at < 0 ? "" : `. On line ${at + 1}: ${code.split("\n")[at].trim().slice(0, 100)}`);
  }).join(" ") });

  // What it has is tried from inside it, so it needn't have been exported.
  const { outputText } = ts.transpileModule(code, { fileName: name, compilerOptions: { target: ts.ScriptTarget.ES2023, module: ts.ModuleKind.CommonJS, esModuleInterop: true } });
  const tried = test ? ts.transpileModule(`const tried = async () => {\n${test}\n};`, { compilerOptions: { target: ts.ScriptTarget.ES2023 } }).outputText : "const tried = async () => {};";
  const module = { exports: {} };
  const real = createRequire(import.meta.url);
  // What's exported by its name alone is only a property of exports, so is put back within reach.
  const names = [...outputText.matchAll(/^exports\.(\w+) = (?!void 0)/gm)].map((m) => m[1]).filter((n) => n !== "default");
  const lost = [...new Set(names)].filter((n) => !new RegExp(`^(?:async )?(?:const|let|var|function\\*?|class)\\s+${n}\\b`, "m").test(outputText));
  const make = new Function("require", "module", "exports", "assert", "sleep", `${outputText}\n{ ${lost.map((n) => `const ${n} = exports.${n};`).join(" ")}\n${tried}\nreturn tried; }`);
  process.on("unhandledRejection", (e) => { try { say({ ok: false, why: "It stopped with: " + short(e?.message ?? e) }); } catch {} });
  process.on("uncaughtException", (e) => { if (!(e instanceof Done)) try { say({ ok: false, why: "It stopped with: " + short(e?.message ?? e) }); } catch {} });
  const run = make((n) => real(n), module, module.exports, assert, (ms) => new Promise((r) => setTimeout(r, ms)));
  // If what it waits for never comes, Node would stop without a word.
  const awake = setInterval(() => {}, 1000);
  await run();
  clearInterval(awake);
  say({ ok: true });
} catch (e) {
  if (!(e instanceof Done)) try {
    say({ ok: false, why: (e?.code === "ERR_ASSERTION" ? "A test failed: " : `It stopped with: ${e?.name ?? "Error"} `) + short(e?.message ?? e) });
  } catch {}
}
