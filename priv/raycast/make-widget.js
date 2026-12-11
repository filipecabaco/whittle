const { Action, ActionPanel, Detail, Form, Toast, popToRoot, showToast } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { whittle } = require("./shared.js");

const SLOTS = ["1", "2", "3", "4"];

// Opened from a widget, it starts with that widget and what it shows now.
exports.default = function MakeWidget({ arguments: given = {}, launchContext: from = {} }) {
  const asked = given.request?.trim() ?? "";
  const [now, setNow] = useState();
  const [slot, setSlot] = useState(from.slot || given.slot || "");
  const [request, setRequest] = useState(asked);
  const [typed, setTyped] = useState(asked !== "");
  const [problem, setProblem] = useState();
  const [busy, setBusy] = useState(false);
  const [several, setSeveral] = useState();
  const [one, setOne] = useState();

  async function make(text, into, picked = []) {
    setBusy(true);
    const toast = await showToast({ style: Toast.Style.Animated, title: "Making it…" });
    try {
      const done = await whittle(["widget", "--json", "--slot", into, ...picked, "--", text]);
      if (done.status === "choose") {
        Object.assign(toast, { style: Toast.Style.Success, title: "Which one?", message: "Choose below." });
        setSeveral({ ...done, text });
        setOne(done.names[0]);
        return setBusy(false);
      }
      // Widgets only show while the search is empty. A HUD would close the window.
      await popToRoot({ clearSearchBar: true });
      await showToast({ style: Toast.Style.Success, title: done.message, message: "Not there? Use Manage Widgets." });
    } catch (error) {
      Object.assign(toast, { style: Toast.Style.Failure, title: "Couldn't make that", message: error.message });
      setBusy(false);
    }
  }

  useEffect(() => {
    whittle(["widget", "slots"])
      .catch(() => ({}))
      .then((slots) => {
        const empty = SLOTS.find((n) => !slots[n]);
        const into = slot || empty || "1";
        setNow(slots);
        setSlot(into);
        if (!asked && slot) setRequest(slots[into] ?? "");
        // With all four in use, which to replace isn't ours to guess.
        if (asked && (slot || empty)) make(asked, into);
      });
  }, []);

  if (!now) return h(Detail, { isLoading: true, markdown: "" });

  function choose(next) {
    setSlot(next);
    if (!typed) setRequest(now[next] ?? "");
  }

  function type(text) {
    // The form also reports what we put there ourselves.
    if (text !== request) setTyped(true);
    setRequest(text);
    setProblem(undefined);
  }

  function submit() {
    const text = request.trim();
    if (text && several?.text === text) {
      // What was settled before, with the one that was chosen.
      const { model, command, repo, target, choosing } = several;
      const picked = { model, command, repo, target, [choosing]: one };
      make(text, slot, Object.entries(picked).flatMap(([name, value]) => (value ? [`--${name}=${value}`] : [])));
    } else if (text) make(text, slot);
    else setProblem("What should it show?");
  }

  return h(
    Form,
    { isLoading: busy, actions: busy ? null : h(ActionPanel, null, h(Action.SubmitForm, { title: "Make Widget", onSubmit: submit })) },
    h(Form.TextField, { id: "request", title: "Show", placeholder: "battery and disk", value: request, error: problem, onChange: type }),
    h(
      Form.Dropdown,
      { id: "slot", title: "Widget", value: slot, onChange: choose },
      SLOTS.map((n) => h(Form.Dropdown.Item, { key: n, value: n, title: `Whittle ${n}: ${now[n] || "empty"}` })),
    ),
    several?.text === request.trim()
      ? h(
          Form.Dropdown,
          { id: "one", title: "Which One", value: one, onChange: setOne },
          several.names.map((name) => h(Form.Dropdown.Item, { key: name, value: name, title: name })),
        )
      : null,
  );
};
