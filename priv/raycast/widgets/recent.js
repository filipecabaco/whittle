const { Action, ActionPanel, Alert, Icon, LaunchType, Widget, confirmAlert, launchCommand } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { forget, forgetAll, recent } = require("../shared.js");

const oneLine = (text) => text.replace(/\s+/g, " ");

exports.default = function Recent() {
  const [items, setItems] = useState(recent);
  const [status, setStatus] = useState();
  const refresh = () => setItems(recent());

  useEffect(() => {
    fetch("http://127.0.0.1:4748/status", { signal: AbortSignal.timeout(1000) }).then(
      () => setStatus("Whittle is running"),
      () => setStatus("Whittle will start when you ask"),
    );
    const timer = setInterval(refresh, 2000);
    return () => clearInterval(timer);
  }, []);

  async function clear() {
    const options = { title: "Clear recent answers?", primaryAction: { title: "Clear", style: Alert.ActionStyle.Destructive } };
    if (await confirmAlert(options)) {
      forgetAll();
      refresh();
    }
  }

  const open = h(Action, {
    key: "ask",
    title: "Ask Whittle",
    icon: Icon.SpeechBubble,
    onAction: () => launchCommand({ name: "ask", type: LaunchType.UserInitiated }),
  });
  const wipe = h(Action, { key: "clear", title: "Clear Recent Answers", icon: Icon.Trash, style: Action.Style.Destructive, onAction: clear });

  return h(
    Widget.List,
    { isLoading: items.length === 0 && !status, layout: "rows", actions: h(ActionPanel, null, open, items.length > 0 ? wipe : null) },
    h(Widget.EmptyState, { title: "No answers yet", subtitle: status ?? "" }),
    items.map(({ id, request, answer }) =>
      h(Widget.List.Item, {
        key: id,
        id,
        title: oneLine(answer),
        subtitle: oneLine(request),
        icon: Icon.Terminal,
        actions: h(
          ActionPanel,
          null,
          h(Action.CopyToClipboard, { title: "Copy Answer", content: answer }),
          h(Action, {
            title: "Remove Answer",
            icon: Icon.Trash,
            onAction: () => {
              forget(id);
              refresh();
            },
          }),
        ),
      }),
    ),
  );
};
