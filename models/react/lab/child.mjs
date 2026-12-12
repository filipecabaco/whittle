// Shows one component and tries it, for run.mjs, in the same sandbox. Reads {code, test, markup}
// from stdin; says how it went.
import { createRequire } from "node:module";
import { JSDOM } from "jsdom";
import { readFileSync } from "node:fs";
const { code, test, markup } = JSON.parse(readFileSync(0, "utf8"));
const dom = new JSDOM("<!doctype html><body></body>", { url: "http://localhost/", pretendToBeVisual: true });
const w = dom.window;
globalThis.window = w;
for (const k of Object.getOwnPropertyNames(w)) if (!(k in globalThis)) try { globalThis[k] = w[k]; } catch {}
for (const k of ["document", "Event", "CustomEvent", "KeyboardEvent", "MouseEvent", "localStorage", "sessionStorage"]) Object.defineProperty(globalThis, k, { value: w[k], configurable: true, writable: true });
globalThis.IS_REACT_ACT_ENVIRONMENT = true;
const said = [];
console.error = (...a) => said.push(a.map(String).join(" "));
console.warn = console.log = () => {};
const real = createRequire(import.meta.url);
const allowed = new Set(["react", "react-dom", "react-dom/client", "react/jsx-runtime"]);
const req = (n) => { if (!allowed.has(n)) throw new Error("imports " + n); return real(n); };
const out = (pass, why) => { process.stdout.write(JSON.stringify({ ok: pass, why }) + "\n"); process.exit(0); };
process.on("uncaughtException", (e) => out(false, "crash: " + String(e.message).slice(0, 300)));
process.on("unhandledRejection", (e) => out(false, "crash: " + String(e?.message).slice(0, 300)));
setTimeout(() => out(false, "too slow"), 12000);
const load = (src) => { const m = { exports: {} }; new Function("require", "module", "exports", "React", src)(req, m, m.exports, real("react")); return m.exports; };
try {
  const rtl = real("@testing-library/react");
  const ue = real("@testing-library/user-event").default;
  const assert = real("node:assert/strict");
  const mod = load(code);
  const App = mod.default ?? mod.App ?? mod[Object.keys(mod)[0]];
  if (typeof App !== "function" && typeof App !== "object") out(false, "no component exported");
  const AsyncFunction = (async () => {}).constructor;
  const go = new AsyncFunction("App", "React", "render", "screen", "user", "fireEvent", "within", "waitFor", "act", "assert", "sleep", test);
  const sleep = (ms) => rtl.act(() => new Promise((r) => setTimeout(r, ms)));
  if (markup) { const shown = rtl.render(real("react").createElement(App)); await sleep(30);
    if (markup === "usable") {
      // Those left out are about whole pages, or need a real screen.
      const rules = { "color-contrast": { enabled: false }, region: { enabled: false }, "page-has-heading-one": { enabled: false }, "landmark-one-main": { enabled: false }, "heading-order": { enabled: false }, "html-has-lang": { enabled: false }, "document-title": { enabled: false } };
      const { violations } = await real("axe-core").run(shown.container, { rules });
      const bad = violations.filter((v) => ["serious", "critical"].includes(v.impact)).slice(0, 4);
      out(bad.length === 0, bad.length ? "Not everyone could use it. " + bad.map((v) => `${v.help}: ${v.nodes[0].html.slice(0, 100)}`).join(" ") : null);
    }
    process.stdout.write(JSON.stringify({ ok: true, markup: shown.container.innerHTML }) + "\n"); process.exit(0); }
  await go(App, real("react"), rtl.render, rtl.screen, ue.setup(), rtl.fireEvent, rtl.within, rtl.waitFor, rtl.act, assert, sleep);
  const bad = said.find((s) => /unique "key"|hook|Cannot update|Maximum update|not wrapped in act|controlled|Invalid|uncontrolled/i.test(s) && !/wrapped in act/.test(s));
  if (bad) out(false, "React warned: " + bad.slice(0, 160));
  out(true, null);
} catch (e) {
  const why = String(e.message).split("\n")[0].slice(0, 240);
  out(false, /Target container is not a DOM/.test(why) ? "It puts itself on the page. Leave out createRoot and document.getElementById, and only export the component." : why);
}
