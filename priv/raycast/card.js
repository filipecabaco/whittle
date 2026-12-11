const { Action, ActionPanel, Color, Icon, LaunchType, Widget, launchCommand, showToast, Toast } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { whittle } = require("./shared.js");

const warn = (item) => (item.low ? Color.Orange : undefined);

// One of Whittle's four widgets. Whittle says what's on it; this only lays it out.
function Card({ slot }) {
  const [card, setCard] = useState();
  const [error, setError] = useState();

  const refresh = () =>
    whittle(["widget", "draw", String(slot)]).then(
      (next) => (setCard(next), setError(undefined)),
      (problem) => setError(problem.message),
    );

  useEffect(() => {
    let timer;
    let stopped = false;
    // Waits for each reading to finish, so a slow one can't pile up.
    const tick = async () => {
      await refresh();
      if (!stopped) timer = setTimeout(tick, 10_000);
    };
    tick();
    return () => {
      stopped = true;
      clearTimeout(timer);
    };
  }, []);

  async function change(args) {
    try {
      await whittle(args, { json: false });
      await refresh();
    } catch (problem) {
      await showToast({ style: Toast.Style.Failure, title: "Couldn't do that", message: problem.message });
    }
  }

  const make = h(Action, {
    title: "Make a Widget",
    icon: Icon.Wand,
    onAction: () => launchCommand({ name: "make-widget", type: LaunchType.UserInitiated, context: { slot: String(slot) } }),
  });
  const timer = card?.template === "timer";
  const actions = h(
    ActionPanel,
    null,
    timer ? h(Action, { title: "Start Again", icon: Icon.Play, onAction: () => change(["widget", card.request, "--slot", String(slot)]) }) : null,
    make,
    card && card.template !== "empty"
      ? h(Action, { title: "Empty This Widget", icon: Icon.Trash, onAction: () => change(["widget", "clear", String(slot)]) })
      : null,
  );

  const isLoading = !card && !error;
  const empty = h(
    Widget.EmptyState,
    error
      ? { title: "Couldn't read this", subtitle: error }
      : card?.template === "empty" || !card
        ? { title: `Whittle ${slot} is empty`, subtitle: "Fill it with Make a Widget" }
        : { title: "Nothing to show", subtitle: card.request },
  );
  const shared = { isLoading, actions };
  const items = error ? [] : (card?.items ?? []);

  switch (error ? "error" : card?.template) {
    case "gauges":
      return h(
        Widget.Gauges,
        { ...shared, variant: "dial" },
        empty,
        items.map((item) =>
          // A dial has room for about five characters.
          h(Widget.Gauges.Item, {
            key: item.title,
            title: item.title,
            fraction: item.fraction,
            value: item.value.length <= 5 ? item.value : undefined,
            subtitle: item.value,
            color: warn(item),
          }),
        ),
      );
    case "stats":
      return h(
        Widget.Stats,
        shared,
        empty,
        items.map((item) => h(Widget.Stats.Item, { key: item.title, title: item.title, value: item.value, fraction: item.fraction, color: warn(item) })),
      );
    case "timer":
      return h(Widget.Timer, { ...shared, title: card.request, endsAt: card.endsAt, duration: card.duration, color: Color.Orange }, empty);
    case "status":
      return h(Widget.Status, { ...shared, title: card.title, subtitle: card.subtitle ?? undefined });
    default:
      return h(
        Widget.List,
        { ...shared, layout: "rows" },
        empty,
        items.map((item, i) => {
          const color = warn(item);
          return h(Widget.List.Item, {
            key: `${i}`,
            title: item.title,
            accessories: item.value ? [{ text: color ? { value: item.value, color } : item.value }] : [],
          });
        }),
      );
  }
}

exports.Card = Card;
