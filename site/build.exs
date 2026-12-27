# Builds the website into docs/, from the index of shared models, which
# filipecabaco/whittle-models publishes. Run from the repository:
# mix run --no-start site/build.exs. It goes online for the index.
#
# Whittle has no models of its own. The starter set is added from the index,
# as `whittle setup` adds it, into a folder of the build's own, so nobody's own
# models end up on it.
for app <- [:req], do: {:ok, _} = Application.ensure_all_started(app)
home = Path.join(System.tmp_dir!(), "whittle_site_#{System.unique_integer([:positive])}")
File.mkdir_p!(home)
System.put_env("WHITTLE_HOME", home)

# GitHub now and then says 503 for a file that's there, so it's asked again, twice at most.
online = fn ask ->
  Enum.reduce_while([5_000, 15_000, nil], nil, fn wait, _ ->
    case ask.() do
      {:error, "GitHub said 5" <> _ = why} when wait != nil ->
        IO.puts("#{why}. Asking again in #{div(wait, 1000)} s.")
        Process.sleep(wait)
        {:cont, nil}

      said ->
        {:halt, said}
    end
  end)
end

for name <- Whittle.Setup.starter() do
  {:ok, [model]} = online.(fn -> Whittle.Share.fetch(name) end)
  {:ok, _} = Whittle.Share.add(model, lab: :agreed)
end

defmodule Site do
  def h(nil), do: ""
  def h(text), do: text |> to_string() |> Plug.HTML.html_escape()

  # Rules answer most of what it's asked, and a tiny model reads the rest: with
  # the adapter shared with it, from the first request, or else once it's
  # taught on this Mac with whittle train.
  def needs(%{needs: "none", reads: true, adapter: true}), do: "Tiny"
  def needs(%{needs: "none", reads: true}), do: "Tiny, once taught"
  def needs(%{needs: needs}), do: needs(needs)
  def needs("none"), do: "No model"
  def needs(size) when is_binary(size), do: String.capitalize(size)

  # Some models say what they're for in lower case. The page starts each with a capital.
  def sentence(nil), do: ""
  def sentence(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
end

# What Whittle said, copied from runs of this repository: the answers on 11
# December 2026, with `whittle run` (`--model NAME` for the medium ones) or the
# command it picks, and the why on 12 December 2026, from `Whittle.Decide.pick/2`, which
# `whittle run --why` prints, once each model's `route` settled them. Change them only by running
# them again.
examples = [
  %{
    request: "what time is 3pm in tokyo in lisbon",
    model: "timezone",
    needs: "none",
    why: "That's plainly what it asks. It needs no model.",
    answer: "Tokyo: 15:00, Sat 12 Dec\nLisbon: 06:00, Sat 12 Dec\nHere: 06:00, Sat 12 Dec"
  },
  %{
    request: "which docker containers are running",
    model: "docker",
    needs: "tiny",
    why: "That's plainly what it asks. It needs a tiny model.",
    answer: "It picks one command from its list, and runs it straight away, as it only looks:\ndocker ps --format 'table {{.Names}}\\t{{.Status}}\\t{{.Ports}}'"
  },
  %{
    request: "name and age as json from: Ana is 30 and lives in Porto",
    model: "to-json",
    needs: "medium",
    why: "That's plainly what it asks. It needs a medium model.",
    answer: ~s({"name": "Ana", "age": 30})
  },
  %{
    request: "triage: the export button crashes the app when the file is over 2 GB",
    model: "triage",
    needs: "medium",
    why: "That's plainly what it asks. It needs a medium model.",
    answer: "bug"
  },
  %{
    request: "in plain words: the endpoint is idempotent, so retries are safe",
    model: "plain",
    needs: "medium",
    why: "That's plainly what it asks. It needs a medium model.",
    answer: "If you try the request again, it will not cause errors."
  },
  %{
    request: "refactor the parser so it streams",
    model: nil,
    needs: "large",
    why: "It looks like work for a larger one. It needs a large model.",
    answer: "No small model takes it. It's left to the large model, which Whittle starts when it's wanted."
  }
]

{:ok, shared} = online.(&Whittle.Index.all/0)
# Those listed with an adapter shared with them, which `whittle add` downloads with them.
adapted = for e <- shared, is_map(e["adapter"]), do: e["name"]

groups =
  for g <- Whittle.Decide.all(),
      do: %{g | models: Enum.map(g.models, &Map.put(&1, :adapter, &1.name in adapted))}
count = groups |> Enum.flat_map(& &1.models) |> length()

html =
  EEx.eval_file("site/index.html.eex",
    assigns: [
      groups: groups,
      shared: shared,
      examples: examples,
      # Changes when the CSS or script does, so a browser doesn't keep an old copy.
      v: :crypto.hash(:sha256, File.read!("site/style.css") <> File.read!("site/app.js")) |> Base.encode16(case: :lower) |> binary_part(0, 8)
    ],
    engine: EEx.SmartEngine
  )

File.write!("docs/index.html", html)
File.cp!("site/style.css", "docs/style.css")
File.cp!("site/app.js", "docs/app.js")
# Fonts, the logo and the social card. Nothing on the page comes from anywhere else.
File.rm_rf!("docs/assets")
File.cp_r!("site/assets", "docs/assets")
File.cp!("site/assets/brand/favicon.ico", "docs/favicon.ico")
# GitHub Pages shouldn't run it through Jekyll.
File.write!("docs/.nojekyll", "")
File.rm_rf!(home)
IO.puts("Built docs/index.html: #{count} models, #{length(shared)} shared.")
