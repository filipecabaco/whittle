// Lets Pi use Whittle's micro models. Installed by `whittle attach pi`.
// Needs `whittle serve` running; without it, Pi starts as usual without the tool.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const URL = "http://127.0.0.1:4748";

export default async function (pi: ExtensionAPI) {
  let models: { name: string; about: string }[];
  try {
    const reply = await fetch(`${URL}/models`, { signal: AbortSignal.timeout(1000) });
    models = (await reply.json()).models;
  } catch {
    return;
  }
  if (!models?.length) return;

  pi.registerTool({
    name: "micro_model",
    label: "Micro model",
    description:
      "Ask a small local model that is good at one job. It answers with text and runs nothing, so check its answer. Available:\n" +
      models.map((m) => `- ${m.name}: ${m.about}`).join("\n"),
    promptSnippet: "Ask a small specialist model: " + models.map((m) => m.name).join(", "),
    parameters: Type.Object({
      request: Type.String({ description: "What is wanted, in one sentence" }),
      model: Type.Optional(Type.String({ description: "Which model. Leave out to let Whittle choose" })),
      data: Type.Optional(
        Type.String({ description: 'A short sample of what it is about, such as: issues.json contains: [{"id": 1}, ...]' }),
      ),
    }),
    async execute(_id, params, signal) {
      const timeout = AbortSignal.timeout(60_000);
      const reply = await fetch(`${URL}/ask`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(params),
        signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
      });
      const body = await reply.json();
      if (!reply.ok) throw new Error(body.error);
      return { content: [{ type: "text", text: body.answer }], details: body };
    },
  });
}
