#!/usr/bin/env node
// Stands in for Pi in RPC mode, for Whittle's tests. It notes how it was
// started, and answers a few commands as Pi would.
import { appendFileSync, readFileSync } from "node:fs";

const log = process.env.FAKE_PI_LOG;
const note = (x) => log && appendFileSync(log, JSON.stringify(x) + "\n");
let given = null;
// The session's copy of the extension has what it was given filled in.
try {
  const ext = readFileSync(process.argv[process.argv.indexOf("--extension") + 1], "utf8");
  given = JSON.parse(ext.match(/^const given[^=]*= (.*);$/m)[1]);
} catch {}
note({ started: process.argv.slice(2), cwd: process.cwd(), given });

const out = (x) => process.stdout.write(JSON.stringify(x) + "\n");
// Whittle closing it isn't an error.
process.stdout.on("error", () => process.exit(0));
const model = { id: "small-one", name: "Small One", provider: "local" };
let buf = "";
process.stdin.on("data", (d) => {
  buf += d;
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, i);
    buf = buf.slice(i + 1);
    const c = JSON.parse(line);
    note({ command: c });
    const ok = (data) => out({ id: c.id, type: "response", command: c.type, success: true, data });
    switch (c.type) {
      case "get_state": ok({ model, sessionFile: "/tmp/fake-session.jsonl", sessionId: "p1" }); break;
      case "get_available_models": ok({ models: [model, { id: "big", name: "Big", provider: "cloud" }] }); break;
      case "set_model": ok(c.modelId === "big" ? { id: "big" } : undefined); break;
      case "get_messages":
        ok({ messages: [
          { role: "user", content: "earlier question" },
          { role: "assistant", content: [{ type: "thinking", thinking: "hmm" }, { type: "text", text: "earlier answer" }] },
        ] });
        break;
      case "abort": out({ type: "agent_settled", aborted: true }); ok(); break;
      case "prompt":
        ok({ disposition: "started" });
        if (c.message.includes("wait")) {
          out({ type: "extension_ui_request", id: "ui1", method: "confirm", title: "Go on?", message: "really" });
          break;
        }
        out({ type: "agent_start" });
        out({ type: "message_update", assistantMessageEvent: { type: "thinking_delta", contentIndex: 0, delta: "thinking" } });
        out({ type: "tool_execution_start", toolCallId: "t1", toolName: "bash", args: { command: "ls -la\nmore" } });
        out({ type: "tool_execution_end", toolCallId: "t1", toolName: "bash", result: { content: [{ type: "text", text: "a.txt" }] }, isError: false });
        out({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 1, delta: "x".repeat(c.message.includes("long") ? 2000000 : 5) } });
        out({ type: "agent_settled", aborted: false });
        break;
      case "extension_ui_response": out({ type: "agent_settled", aborted: false }); break;
      default: ok();
    }
  }
});
