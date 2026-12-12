const { Action, ActionPanel, Form, Icon, List, Toast, confirmAlert, showToast, useNavigation } = require("@raycast/api");
const { createElement: h, useEffect, useState } = require("react");
const { whittle } = require("./shared.js");

// Runs a whittle command and says how it went. True if it worked.
async function tell(title, args) {
  const toast = await showToast({ style: Toast.Style.Animated, title });
  try {
    toast.title = (await whittle(args, { json: false })) || "Done";
    toast.style = Toast.Style.Success;
    return true;
  } catch (error) {
    toast.title = "Couldn't do that";
    toast.message = error.message;
    toast.style = Toast.Style.Failure;
    return false;
  }
}

// What can be done about a missed request. `group` is the ones like it.
function missedActions({ miss, group, models, done }) {
  const teach = async (name) => (await tell("Teaching…", ["retro", "teach", name, String(miss.id)])) && done();
  const drop = async () =>
    (await confirmAlert({ title: "Forget this request?" })) && (await tell("Forgetting…", ["retro", "forget", String(miss.id)])) && done();

  return [
    h(Action.Push, { key: "new", title: "Start a New Model", icon: Icon.PlusCircle, target: h(NewModel, { group, done }) }),
    h(
      ActionPanel.Submenu,
      { key: "teach", title: "Teach a Model to Take This", icon: Icon.Book },
      models.map((m) => h(Action, { key: m.name, title: m.draft ? `${m.name} (being built)` : m.name, onAction: () => teach(m.name) })),
    ),
    h(Action, { key: "drop", title: "Forget This Request", icon: Icon.Trash, style: Action.Style.Destructive, onAction: drop }),
  ];
}

function NewModel({ group, done }) {
  const { pop } = useNavigation();

  async function submit({ name, about, requests }) {
    if (await tell("Starting…", ["retro", "new", name.trim(), `--about=${about}`, ...requests])) {
      pop();
      done();
    }
  }

  return h(
    Form,
    { actions: h(ActionPanel, null, h(Action.SubmitForm, { title: "Start Building", onSubmit: submit })) },
    h(Form.Description, { text: "Sets up a new model from these requests. It trains nothing, and can't answer until it's built." }),
    h(Form.TextField, { id: "name", title: "Name", placeholder: "git-helper" }),
    h(Form.TextField, { id: "about", title: "What It's For", placeholder: "Write one git command" }),
    h(
      Form.TagPicker,
      { id: "requests", title: "Requests", defaultValue: group.map((miss) => String(miss.id)) },
      group.map((miss) => h(Form.TagPicker.Item, { key: miss.id, value: String(miss.id), title: miss.request })),
    ),
  );
}

// The groups of missed requests, and every model.
const load = () => Promise.all([whittle(["retro", "--json"]).then((retro) => retro.missed), whittle(["list", "--json"]).then((all) => all.filter((m) => !["tool", "cli"].includes(m.kind)))]);

function Missed() {
  const [state, setState] = useState({ groups: [], models: [], loading: true });

  const refresh = () =>
    load().then(
      ([groups, models]) => setState({ groups, models, loading: false }),
      (error) => setState({ groups: [], models: [], loading: false, error: error.message }),
    );
  useEffect(() => void refresh(), []);

  return h(
    List,
    { isLoading: state.loading },
    h(List.EmptyView, { title: state.error ? "Couldn't load these" : "Nothing missed yet", description: state.error ?? "" }),
    state.groups.map((group) =>
      h(
        List.Section,
        { key: group[0].id, title: group.length > 1 ? "Look alike" : "" },
        group.map((miss) =>
          h(List.Item, {
            key: miss.id,
            title: miss.request,
            accessories: miss.count > 1 ? [{ text: `${miss.count} times` }] : [],
            actions: h(ActionPanel, null, missedActions({ miss, group, models: state.models, done: refresh })),
          }),
        ),
      ),
    ),
  );
}

exports.default = Missed;
exports.load = load;
exports.missedActions = missedActions;
