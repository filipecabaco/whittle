const { Action, ActionPanel, Detail, Form, Icon, useNavigation } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { Result } = require("./control.js");
const { load, missedActions } = require("./missed.js");
const { ask, remember, whittle } = require("./shared.js");

function Ask() {
  const { push } = useNavigation();
  const [models, setModels] = useState([]);

  useEffect(() => {
    // Without the list, Whittle can still pick for itself.
    whittle(["list", "--json"]).then((all) => setModels(all.filter((m) => !m.draft && m.kind !== "tool")), () => {});
  }, []);

  function submit({ request, model, files }) {
    if (request.trim()) push(h(Answer, { request: request.trim(), model, file: files[0] }));
  }

  return h(
    Form,
    { actions: h(ActionPanel, null, h(Action.SubmitForm, { title: "Ask", onSubmit: submit })) },
    h(Form.TextArea, { id: "request", title: "Request", placeholder: "Print the name of every user in users.json" }),
    h(Form.FilePicker, { id: "files", title: "About This File", allowMultipleSelection: false, info: "Whittle looks at the start of it." }),
    h(
      Form.Dropdown,
      { id: "model", title: "Model", defaultValue: "" },
      h(Form.Dropdown.Item, { value: "", title: "Whittle Picks" }),
      models.map((m) => h(Form.Dropdown.Item, { key: m.name, value: m.name, title: m.name })),
    ),
  );
}

function Answer({ request, model, file }) {
  const [result, setResult] = useState();

  useEffect(() => {
    const stop = new AbortController();
    ask({ request, model, file, signal: stop.signal }).then(
      (reply) => {
        if (stop.signal.aborted) return;
        setResult(reply);
        // What a command showed soon goes out of date, so it isn't kept.
        if (!reply.status) remember({ ...reply, request });
      },
      (error) => {
        if (!stop.signal.aborted) setResult({ error: error.message });
      },
    );
    return () => stop.abort();
  }, [request, model, file]);

  const again = h(Action.Push, { title: "Ask Something Else", icon: Icon.Pencil, target: h(Ask) });

  if (!result) return h(Detail, { isLoading: true, markdown: "Thinking…" });
  if (result.error) return h(NoAnswer, { request, why: result.error, again });

  if (result.status) return h(Result, { first: result });

  // A fence longer than any the answer could contain, so it's shown exactly.
  const fence = "`".repeat(Math.max(3, ...(result.answer.match(/`+/g) ?? []).map((run) => run.length + 1)));

  return h(Detail, {
    markdown: `${fence}\n${result.answer}\n${fence}`,
    metadata: h(
      Detail.Metadata,
      null,
      h(Detail.Metadata.Label, { title: "You asked", text: request }),
      h(Detail.Metadata.Label, { title: "Answered by", text: result.model }),
      h(Detail.Metadata.Label, { title: "Before you run it", text: "Read it. Small models get things wrong." }),
    ),
    actions: h(ActionPanel, null, h(Action.CopyToClipboard, { title: "Copy Answer", content: result.answer }), again),
  });
}

// If no model was right for it, Whittle has noted it, and something can be done about that.
function NoAnswer({ request, why, again }) {
  const [found, setFound] = useState();
  const [done, setDone] = useState(false);

  useEffect(() => {
    const same = request.split(/\s+/).join(" ").toLowerCase();
    load().then(([groups, models]) => {
      const group = groups.find((g) => g.some((miss) => miss.request.toLowerCase() === same));
      if (group) setFound({ group, models, miss: group.find((miss) => miss.request.toLowerCase() === same) });
    }, () => {});
  }, [request]);

  return h(Detail, {
    markdown: `# No answer\n\n${why}`,
    actions: h(ActionPanel, null, found && !done ? missedActions({ ...found, done: () => setDone(true) }) : null, again),
  });
}

exports.default = function Command({ arguments: given }) {
  const request = given?.request?.trim();
  return request ? h(Answer, { request }) : h(Ask);
};
