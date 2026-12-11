# Whittle

Makes and runs micro models: small, offline, and good at one job.

    ampoule release            # packs it into one file
    whittle help               # what it can do

`whittle run` answers a request. A small router decides which micro model should take it, and says so if none should. It isn't a language model: it compares the request with ones each model is known to handle (`requests.txt` and its practice examples). `whittle route` shows what it picks.
`whittle serve` and `whittle attach pi` let Pi use them.

`whittle practice` has a larger model write examples for a small one. Any that runs on this Mac behind an OpenAI-style address will do: start it, and say where it is with `whittle teacher http://localhost:8080/v1`.

`whittle attach raycast` adds an extension to Raycast: a command to ask, and a widget of recent answers. It answers faster while `whittle serve` is running.

`whittle missed` shows requests no model was right for, which Whittle keeps on this Mac. `whittle teach` gives them to a model you have, and `whittle new` starts building one for them.

`whittle widget "battery and disk"` fills one of four Raycast widgets. They only show things listed in `lib/whittle/readings.ex`. `whittle do "keep my Mac awake for an hour"` runs a command for you. A model picks it from the list in its `model.json`, and changes are shown first. `whittle clean` hides private things in text before you share it. Models run with no network.

Built-in models are in `priv/models`. Everything written while building one is in `~/.whittle`.

## Using it from other tools

`whittle acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com) over stdin and stdout, so any editor or app that does too can use Whittle as an agent. Give it the command `whittle acp`. In Zed's settings, for example:

    "agent_servers": {"Whittle": {"type": "custom", "command": "/full/path/to/whittle", "args": ["acp"]}}

Look-ups answer straight away. A change is sent as a permission request, and only runs if it's allowed, so check that the app asks you. `/docker`, `/linear` and so on ask one model.

## Keys

`curl`, and models that use it, can use a key you've saved for a site. It's kept in the Keychain and only sent to that site:

    security add-generic-password -U -s whittle -a api.linear.app -w

## Sharing models

A model is one file, so people can pass them around. `whittle share NAME` saves one, without your own requests. `whittle add FILE` adds one, and so does `whittle add someone/their-models`, for a GitHub repository with models in `models/NAME/model.json`. The ones in `models/` here are added the same way.

Adding a model shows every command it has. It can only use `git`, `gh`, `docker`, `kubectl`, `orb`, `supabase` and `curl` (to get an https address), with `jq` to pick out what matters, and anything Whittle doesn't know to be harmless asks first each time.

For Git, say where your repositories are: `whittle folders ~/code`.
