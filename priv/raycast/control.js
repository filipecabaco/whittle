const { Action, ActionPanel, Color, Detail, Icon, List } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { whittle } = require("./shared.js");

const fenced = (text) => {
  const fence = "`".repeat(Math.max(3, ...(text.match(/`+/g) ?? []).map((run) => run.length + 1)));
  return `${fence}\n${text}\n${fence}`;
};

// The same request again, with what's been settled so far.
function settled({ model, command, target, repo, count, request }, more) {
  const args = ["run", "--json", "--model", model, "--command", more.command ?? command];
  if (more.target ?? target) args.push(`--target=${more.target ?? target}`);
  if (more.repo ?? repo) args.push(`--repo=${more.repo ?? repo}`);
  if (count !== null) args.push("--count", String(count));
  if (more.yes) args.push("--yes");
  return [...args, "--", request];
}

// What a request led to, starting from its first result, or by running something.
function Result({ request, first, start }) {
  const [args, setArgs] = useState(first ? null : (start ?? ["run", "--json", "--", request]));
  const [result, setResult] = useState(first);

  useEffect(() => {
    if (!args) return;
    const stop = new AbortController();
    setResult(undefined);
    whittle(args, { signal: stop.signal }).then(setResult, (error) => !stop.signal.aborted && setResult({ status: "error", why: error.message }));
    return () => stop.abort();
  }, [args]);

  if (!result) return h(Detail, { isLoading: true, markdown: "Working…" });

  if (result.status === "choose")
    return h(
      List,
      { navigationTitle: "Which one?" },
      result.names.map((name) =>
        h(List.Item, {
          key: name,
          title: name,
          actions: h(ActionPanel, null, h(Action, { title: "Choose", onAction: () => setArgs(settled(result, { [result.choosing]: name })) })),
        }),
      ),
    );

  if (result.status === "ask")
    return h(Detail, {
      markdown: `# Run this?\n\n${fenced(result.shown)}`,
      actions: h(ActionPanel, null, h(Action, { title: "Run It", icon: Icon.Play, onAction: () => setArgs(settled(result, { yes: true })) })),
    });

  if (result.status === "error") return h(Detail, { markdown: `# Nothing ran\n\n${fenced(result.why)}` });

  // No command was for it, so a model that answers did.
  if (!result.status)
    return h(Detail, {
      markdown: fenced(String(result.answer ?? "")),
      metadata: h(Detail.Metadata, null, h(Detail.Metadata.Label, { title: "Answered by", text: result.model })),
      actions: h(ActionPanel, null, h(Action.CopyToClipboard, { title: "Copy Answer", content: String(result.answer ?? "") })),
    });

  const again = () => setArgs(settled(result, {}));
  if (result.view) return h(Rows, { result, again });

  return h(Detail, {
    markdown: fenced(result.output),
    metadata: h(
      Detail.Metadata,
      null,
      h(Detail.Metadata.Label, { title: "Model", text: result.model }),
      h(Detail.Metadata.Label, { title: "Ran", text: result.shown }),
    ),
    actions: h(ActionPanel, null, ...common(result, again)),
  });
}

const common = (result, again) => [
  h(Action.CopyToClipboard, { key: "copy", title: "Copy Result", content: result.output }),
  h(Action, { key: "again", title: "Run Again", icon: Icon.ArrowClockwise, onAction: again }),
];

const GOOD = /^(up|running|success|passed|pass|completed|ready|active|open|on|connected|latest|bound)\b/i;
const BAD = /^(fail|error|exited|crash|cancel|dead|unhealthy|evicted|off\b)/i;
const WAIT = /^(pending|queued|in.progress|waiting|draft|paused|restarting|created|containercreating)/i;

function look(tag) {
  if (!tag) return {};
  if (BAD.test(tag)) return { color: Color.Red, icon: Icon.XMarkCircle };
  if (WAIT.test(tag)) return { color: Color.Yellow, icon: Icon.Clock };
  if (GOOD.test(tag)) return { color: Color.Green, icon: Icon.CheckCircle };
  const percent = /^(\d+(?:\.\d+)?)%/.exec(tag);
  if (percent) {
    const rings = [Icon.Circle, Icon.CircleProgress25, Icon.CircleProgress50, Icon.CircleProgress75, Icon.CircleProgress100];
    return { icon: rings[Math.min(4, Math.round(Number(percent[1]) / 25))] };
  }
  return {};
}

// Whittle says what goes where. This only draws it.
function Rows({ result, again }) {
  const [details, setDetails] = useState(false);
  const { rows, actions } = result.view;

  const item = (row, i) => {
    const { color, icon } = look(row.tag);
    const date = row.date && new Date(row.date);
    const accessories = [];
    if (row.tag) accessories.push({ tag: color ? { value: row.tag, color } : row.tag });
    if (date && !isNaN(date)) accessories.push({ date, tooltip: date.toLocaleString() });

    const more = row.target ? actions : [];
    const run = (action) =>
      h(Action.Push, {
        key: action.command,
        title: action.change ? `${action.title}…` : action.title,
        icon: action.change ? Icon.Play : Icon.Eye,
        target: h(Result, { start: settled(result, { command: action.command, target: row.target, repo: row.repo ?? undefined }) }),
      });

    return h(List.Item, {
      key: String(i),
      title: row.title,
      subtitle: details ? undefined : (row.subtitle ?? undefined),
      icon: icon ? { source: icon, tintColor: color } : undefined,
      accessories: details ? undefined : accessories,
      keywords: row.fields.map(([, value]) => value),
      detail: h(List.Item.Detail, {
        metadata: h(
          List.Item.Detail.Metadata,
          null,
          ...row.fields.map(([title, text]) => h(List.Item.Detail.Metadata.Label, { key: title, title, text })),
          h(List.Item.Detail.Metadata.Separator, { key: "line" }),
          h(List.Item.Detail.Metadata.Label, { key: "model", title: "Model", text: result.model }),
          h(List.Item.Detail.Metadata.Label, { key: "ran", title: "Ran", text: result.shown }),
        ),
      }),
      actions: h(
        ActionPanel,
        null,
        // Return looks at something, and never changes anything.
        /^https:\/\/(github\.com|linear\.app)\//.test(row.url) ? h(Action.OpenInBrowser, { key: "open", url: row.url }) : null,
        ...more.filter((a) => !a.change).map(run),
        h(Action, { key: "details", title: details ? "Hide Details" : "Show Details", icon: Icon.Sidebar, onAction: () => setDetails(!details) }),
        ...more.filter((a) => a.change).map(run),
        h(Action.CopyToClipboard, { key: "title", title: "Copy Title", content: row.title }),
        ...common(result, again),
      ),
    });
  };

  const groups = [...new Set(rows.map((row) => row.group))];

  return h(
    List,
    { isShowingDetail: details, searchBarPlaceholder: `Filter ${rows.length} row${rows.length === 1 ? "" : "s"}`, navigationTitle: result.request },
    rows[0].group
      ? groups.map((group) => {
          const own = rows.filter((row) => row.group === group);
          return h(List.Section, { key: group, title: group, subtitle: String(own.length) }, own.map(item));
        })
      : rows.map(item),
  );
}

exports.Result = Result;
exports.default = ({ arguments: { request } }) => h(Result, { request });
