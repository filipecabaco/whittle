const { Action, ActionPanel, Clipboard, Detail, Icon } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { whittle } = require("./shared.js");

const LIMIT = 20_000;

// Hides private things in what's on the clipboard. The original isn't shown, saved or changed.
exports.default = function Clean() {
  const [result, setResult] = useState();

  useEffect(() => {
    const stop = new AbortController();
    Clipboard.readText()
      .then((text) => {
        if (!text?.trim()) throw new Error("Copy some text first.");
        if (text.length > LIMIT) throw new Error("That's too long. Copy a smaller piece.");
        return whittle(["clean", "--json"], { input: text, signal: stop.signal });
      })
      .then(setResult, (error) => !stop.signal.aborted && setResult({ error: error.message }));
    return () => stop.abort();
  }, []);

  if (!result) return h(Detail, { isLoading: true, markdown: "Looking for private things…" });
  if (result.error) return h(Detail, { markdown: `# Couldn't clean it\n\n${result.error}` });

  const hidden = Object.entries(result.hidden);
  const fence = "`".repeat(Math.max(3, ...(result.text.match(/`+/g) ?? []).map((run) => run.length + 1)));

  return h(Detail, {
    markdown: `${fence}\n${result.text}\n${fence}`,
    metadata: h(
      Detail.Metadata,
      null,
      h(Detail.Metadata.Label, { title: "Hidden", text: hidden.length ? hidden.map(([kind, n]) => `${n} ${kind.toLowerCase()}`).join(", ") : "Nothing" }),
      result.warning ? h(Detail.Metadata.Label, { title: "Careful", text: result.warning, icon: Icon.Warning }) : null,
      h(Detail.Metadata.Label, { title: "Before you share it", text: "Read it. It can miss things." }),
    ),
    actions: h(ActionPanel, null, h(Action.CopyToClipboard, { title: "Copy Cleaned Text", content: result.text })),
  });
};
