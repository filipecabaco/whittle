// Loaded into Pi by `whittle acp`. The editor or app gives each session MCP
// servers and folders: this hands them to Pi. `whittle acp` writes a copy of
// this file for each session with them filled in, readable only by this user,
// and removes it once Pi has started, as servers can carry keys. (A file, not
// the environment, as a sandbox wrapper such as pi-local clears that.)

type Pair = { name: string; value: string };
type Server = { name: string; url?: string; headers?: Pair[]; command?: string; args?: string[]; env?: Pair[] };

const pairs = (list?: Pair[]) => Object.fromEntries((list ?? []).map((p) => [p.name, p.value]));

const given: { mcpServers?: Server[]; directories?: string[] } | null = null; // GIVEN
export default function (pi: any) {
  if (!given) return;

  for (const s of given.mcpServers ?? []) {
    const name = String(s.name).replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 60) || "server";
    // What the app gives is small and asked for, so the model sees it straight away.
    const config = s.url
      ? { url: s.url, headers: pairs(s.headers), exposure: "direct" }
      : { command: s.command, args: s.args ?? [], env: pairs(s.env), exposure: "direct" };
    try {
      pi.registerMcpServer(name, config);
    } catch (e) {
      console.error(`whittle: couldn't add MCP server ${name}: ${e}`);
    }
  }

  const folders = (given.directories ?? []).filter((d) => typeof d === "string" && d.startsWith("/"));
  if (folders.length) {
    const said = `\n\nBesides the current folder, this work covers these folders. Use their full paths:\n${folders.map((d) => `- ${d}`).join("\n")}`;
    pi.on("before_agent_start", (ev: { systemPrompt: string }) => ({ systemPrompt: ev.systemPrompt + said }));
  }
}
