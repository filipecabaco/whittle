// Runs in a sandbox. Reads one line of {code, test, tables, token}; says how it went after the token.
// The database is in memory, made for this and gone after it. It's never a real one.
import { PGlite } from "@electric-sql/pglite";
import { createInterface } from "node:readline";

const { value: line } = await createInterface({ input: process.stdin })[Symbol.asyncIterator]().next();
const { code, test, tables, token } = JSON.parse(line);
const say = (said) => process.stdout.write("\n" + token + JSON.stringify(said) + "\n", () => process.exit(0));

// One statement at a time, so one that can't be used here doesn't lose the rest.
function statements(sql) {
  const list = [];
  let at = 0, start = 0;
  while (at < sql.length) {
    const rest = sql.slice(at);
    const skip = rest.match(/^(?:--[^\n]*|\/\*[\s\S]*?\*\/|'(?:[^']|'')*'|"(?:[^"]|"")*"|(\$\w*\$)[\s\S]*?\1)/);
    if (skip) { at += skip[0].length; continue; }
    if (sql[at] === ";") { list.push(sql.slice(start, at)); start = at + 1; }
    at++;
  }
  return [...list, sql.slice(start)].map((s) => s.replace(/^(?:\s|--[^\n]*\n|\/\*[\s\S]*?\*\/)+/, "").trim()).filter(Boolean);
}

const db = await PGlite.create();
let known = 0;
for (const s of statements(tables ?? "")) {
  if (!/^create\s+(?:or\s+replace\s+)?(?:unlogged\s+)?(?:table|type|view|materialized|schema|domain|sequence|function)\b|^alter\s+(?:table|type)\b/i.test(s)) continue;
  try { await db.exec(s); known++; } catch {}
}

try {
  const wanted = test ? JSON.parse(test) : {};
  if (wanted.before) await db.exec(wanted.before);
  const results = await db.exec(code);
  let rows = results.at(-1)?.rows ?? [];
  // What it changed, rather than what it said.
  if (wanted.after) rows = (await db.exec(wanted.after)).at(-1)?.rows ?? [];
  if (wanted.rows) {
    const plain = (v) => v === null || v === undefined ? "null" : v instanceof Date ? v.toISOString().replace("T00:00:00.000Z", "") : typeof v === "object" ? JSON.stringify(v) : /^-?\d+\.\d+$/.test(String(v)) ? String(Number(v)) : String(v);
    const got = rows.map((r) => Object.values(r).map(plain).join(", "));
    const want = wanted.rows.map((r) => r.map(plain).join(", "));
    if (got.join("\n") !== want.join("\n"))
      say({ pass: false, why: `It gave the wrong rows. It should give: ${want.join(" | ").slice(0, 150) || "none"}. It gave: ${got.join(" | ").slice(0, 150) || "none"}.` });
    else say({ pass: true });
  } else say({ pass: true });
} catch (e) {
  // With no tables to go by, one that isn't here may well be real.
  if (["42P01", "3F000"].includes(e.code) && !known && !test) say({ unready: true });
  else say({ pass: false, why: `Postgres says: ${String(e.message).slice(0, 250)}${e.hint ? ` (${String(e.hint).slice(0, 150)})` : ""}` });
}
