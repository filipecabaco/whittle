defmodule Whittle.CollectionTest do
  @moduledoc "whittle models check and pin: what whittle-models' CI runs on its models, here on a copy of them."
  use ExUnit.Case, async: true
  alias Whittle.{CLI, Collection, Index}

  @fixtures Path.expand("../fixtures/models", __DIR__)

  # A repository like whittle-models: every fixture in models/NAME/, committed.
  setup do
    dir = Path.join(System.tmp_dir!(), "collection test #{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "models"))
    on_exit(fn -> File.rm_rf!(dir) end)
    for name <- File.ls!(@fixtures), do: File.cp_r!(Path.join(@fixtures, name), Path.join([dir, "models", name]))
    git(dir, ["init", "-q", "-b", "main"])
    commit(dir, "The models")
    {:ok, dir: dir}
  end

  defp git(dir, args) do
    {out, 0} =
      System.cmd("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com" | args], stderr_to_stdout: true)

    String.trim(out)
  end

  defp commit(dir, message) do
    git(dir, ["add", "-A"])
    git(dir, ["commit", "-q", "-m", message])
    git(dir, ["rev-parse", "HEAD"])
  end

  defp edit(dir, rel, fun), do: File.write!(Path.join(dir, rel), fun.(File.read!(Path.join(dir, rel))))

  test "every model passes, and its tests are run where no model is needed", %{dir: dir} do
    assert {:ok, report} = Collection.check(dir)
    assert report =~ "Every model passes Whittle's checks."
    assert report =~ ~r/ok +timezone +cli, \d+ of 27 tests right by rules alone \(the rest are the tiny model's\)/
    assert report =~ ~r/ok +repo-stats +chain, 3 tests, skipped: they need a model to run/
    assert {:ok, ^report} = CLI.command(["models", "check", dir])
  end

  test "what anyone's model would be refused for is refused, and a bit more", %{dir: dir} do
    edit(dir, "models/jq/model.json", &(&1 |> JSON.decode!() |> Map.put("name", "jq-two") |> JSON.encode!()))
    edit(dir, "models/emoji/model.json", &(&1 |> JSON.decode!() |> Map.put("format", 3) |> JSON.encode!()))
    File.write!(Path.join(dir, "models/plain/README.md"), "Use the key ghp_" <> String.duplicate("a1B2", 9))
    edit(dir, "models/docker/model.json", &(&1 |> JSON.decode!() |> Map.put("access", "program") |> JSON.encode!()))

    assert {:error, report} = Collection.check(dir)
    assert report =~ "jq: its model.json is called jq-two"
    assert report =~ "emoji: emoji is written for a newer Whittle (format 3"
    assert report =~ "plain: README.md has what looks like a key"
    assert report =~ ~r/FAIL  docker /
  end

  test "a model setup offers can't go", %{dir: dir} do
    File.rm_rf!(Path.join(dir, "models/timezone"))
    assert {:error, report} = Collection.check(dir)
    assert report =~ "whittle setup offers timezone, which isn't here"
  end

  test "tests the rules can't be scored on fail it", %{dir: dir} do
    edit(dir, "models/timezone/tests.json", fn _ -> ~s([["time in tokyo", "not json"]]) end)
    assert {:error, report} = Collection.check(dir)
    assert report =~ "timezone: its tests.json couldn't be run"
  end

  test "each device gets its own list: one for an iPhone only in iphone.json, one for both in both", %{dir: dir} do
    phone = Whittle.TestEnv.phone_model()
    File.mkdir_p!(Path.join(dir, "models/iphone"))
    File.write!(Path.join(dir, "models/iphone/model.json"), JSON.encode!(phone))
    edit(dir, "models/emoji/model.json", &(&1 |> JSON.decode!() |> Map.put("devices", ["mac", "iphone"]) |> JSON.encode!()))
    commit(dir, "A model for an iPhone, and emoji on both")

    assert {:ok, lists, said} = Collection.pin_all(dir, repo: "someone/whittle-models")
    assert said =~ "28 models pinned, 2 of them for an iPhone, 0 listed from elsewhere"
    assert {:ok, mac} = Index.parse(lists["mac"])
    assert {:ok, iphone} = Index.parse(lists["iphone"])

    assert Enum.map(iphone, & &1["name"]) == ["emoji", "iphone"]
    assert Enum.find(iphone, &(&1["name"] == "iphone"))["format"] == 2
    refute Enum.any?(mac, &(&1["name"] == "iphone"))
    assert Enum.any?(mac, &(&1["name"] == "emoji")) and length(mac) == 27

    # A Mac's list is as it was, so every Whittle already out there reads it.
    assert {:ok, text, _} = Collection.pin(dir, repo: "someone/whittle-models")
    assert text == lists["mac"]

    out = Path.join(dir, "_site/index.json")
    assert {:ok, wrote} = CLI.command(["models", "pin", dir, "--repo", "someone/whittle-models", "--out", out])
    assert wrote =~ "iphone.json for an iPhone"
    assert File.read!(Path.join(dir, "_site/iphone.json")) == lists["iphone"]
  end

  test "the index pins each to the commit that last changed it, and every file in it", %{dir: dir} do
    first = git(dir, ["rev-parse", "HEAD"])
    edit(dir, "models/curl/model.json", &String.replace(&1, "web addresses", "Web addresses"))
    second = commit(dir, "curl, capitalised")

    assert {:ok, text, said} = Collection.pin(dir, repo: "someone/whittle-models")
    assert said =~ "27 models pinned, 0 listed from elsewhere"
    assert {:ok, list} = Index.parse(text)
    assert JSON.decode!(text)["format"] == Index.version()
    assert length(list) == 27

    by = Map.new(list, &{&1["name"], &1})
    assert by["curl"]["commit"] == second
    assert by["timezone"]["commit"] == first
    assert by["elixir"]["repo"] == "someone/whittle-models" and by["elixir"]["author"] == "someone"
    assert by["elixir"]["path"] == "models/elixir/model.json"
    assert Map.has_key?(by["elixir"]["files"], "lab/run.exs")
    assert by["timezone"]["files"] == %{"tests.json" => Index.sha256(File.read!(Path.join(dir, "models/timezone/tests.json")))}
    assert by["curl"]["sha256"] == Index.sha256(File.read!(Path.join(dir, "models/curl/model.json")))

    out = Path.join(dir, "_site/index.json")
    assert {:ok, written} = CLI.command(["models", "pin", dir, "--repo", "someone/whittle-models", "--out", out])
    assert written =~ "Wrote #{out}"
    assert File.read!(out) == text
  end

  test "eval suites in evals/ are checked as whittle eval add checks one, and pinned in the Mac's list", %{dir: dir} do
    weather = File.read!(Path.expand("../fixtures/evals/weather.json", __DIR__))
    File.mkdir_p!(Path.join(dir, "evals"))
    File.write!(Path.join(dir, "evals/weather.json"), weather)
    first = commit(dir, "A suite")

    assert {:ok, report} = Collection.check(dir)
    assert report =~ ~r/Eval suites\nok +weather +4 cases: Reading the weather, and dates./

    assert {:ok, lists, said} = Collection.pin_all(dir, repo: "someone/whittle-models")
    assert said =~ " 1 eval suite."
    assert [e] = JSON.decode!(lists["mac"])["evals"]

    assert e == %{
             "name" => "weather",
             "about" => "Reading the weather, and dates.",
             "cases" => 4,
             "repo" => "someone/whittle-models",
             "path" => "evals/weather.json",
             "commit" => first,
             "sha256" => Index.sha256(weather),
             "author" => "someone"
           }

    assert Index.eval_entries(lists["mac"]) == [e]
    refute Map.has_key?(JSON.decode!(lists["iphone"]), "evals")
    # Models are read from it as they always were.
    assert {:ok, _} = Index.parse(lists["mac"])

    # Not committed, it isn't pinned.
    File.write!(Path.join(dir, "evals/weather.json"), String.replace(weather, "Oslo?", "Oslo now?"))
    assert {:error, "evals/ has changes that aren't committed" <> _} = Collection.pin(dir)

    # One that fails a check, or is called as Whittle's own, fails it all.
    leaky =
      weather
      |> JSON.decode!()
      |> Map.update!("cases", fn cases ->
        cases ++
          [
            %{
              "id" => "cap",
              "about" => "x",
              "messages" => [%{"role" => "user", "content" => "Is the capital Lisbon or Porto?"}],
              "expect" => %{"answer" => [%{"contains" => "Lisbon"}]}
            }
          ]
      end)

    File.write!(Path.join(dir, "evals/weather.json"), JSON.encode!(leaky))
    File.write!(Path.join(dir, "evals/tools.json"), weather)
    File.write!(Path.join(dir, "evals/notes.txt"), "hi")
    assert {:error, report} = Collection.check(dir)
    assert report =~ "evals/weather: cap: Case cap: the user's own words have"
    assert report =~ "evals/tools: tools is one of Whittle's own suites"
    assert report =~ "evals/notes: isn't a suite, as NAME.json"
  end

  test "nothing is pinned that isn't committed, nor from a clone without its history", %{dir: dir} do
    edit(dir, "models/curl/model.json", &String.replace(&1, "web addresses", "Web addresses"))
    assert {:error, "models/curl has changes that aren't committed" <> _} = Collection.pin(dir)
    git(dir, ["checkout", "-q", "--", "."])
    File.write!(Path.join(dir, "models/curl/README.md"), "About curl.")
    assert {:error, "models/curl has changes that aren't committed" <> _} = Collection.pin(dir)
    File.rm!(Path.join(dir, "models/curl/README.md"))

    shallow = dir <> " shallow"
    on_exit(fn -> File.rm_rf!(shallow) end)
    edit(dir, "models/jq/model.json", &(&1 <> "\n"))
    commit(dir, "jq")
    {_, 0} = System.cmd("git", ["clone", "-q", "--depth", "1", "file://" <> dir, shallow], stderr_to_stdout: true)
    assert {:error, "This clone has only some of its history" <> _} = Collection.pin(shallow)
  end

  test "models kept elsewhere are listed as they are, checked online if asked, and can't take a name", %{dir: dir} do
    {:ok, files} = Whittle.Folder.read(Path.join(@fixtures, "linear"))
    text = String.replace(files["model.json"], ~s("name": "linear"), ~s("name": "their-linear"))
    theirs = Index.entry(text, "someone/whittle-models", String.duplicate("a", 40), "models/their-linear/model.json", "someone")
    File.write!(Path.join(dir, "listed.json"), Index.format(%{"format" => 1, "models" => [theirs]}))
    commit(dir, "List theirs")

    assert {:ok, text_out, said} = Collection.pin(dir)
    assert said =~ "27 models pinned, 1 listed from elsewhere."
    assert {:ok, list} = Index.parse(text_out)
    assert Enum.find(list, &(&1["name"] == "their-linear")) == theirs

    assert {:ok, _, said} = Collection.pin(dir, online: true, get: fn ^theirs -> {:ok, %{"model.json" => text}} end)
    assert said =~ "and checked"

    assert {:error, "their-linear, from someone/whittle-models: " <> _} =
             Collection.pin(dir, online: true, get: fn _ -> {:ok, %{"model.json" => files["model.json"]}} end)

    taken = Map.merge(theirs, %{"name" => "linear"})
    File.write!(Path.join(dir, "listed.json"), Index.format(%{"format" => 1, "models" => [taken]}))
    assert {:error, report} = Collection.check(dir)
    assert report =~ "listed.json lists linear, which models/ has too."
  end

  test "it says how it's used", %{dir: dir} do
    assert {:error, "Try: whittle models check DIR" <> _} = CLI.command(["models"])
    assert {:error, "Try: whittle models pin DIR" <> _} = CLI.command(["models", "pin", dir, "--nope"])
    assert {:error, why} = Collection.check(Path.join(dir, "models/jq"))
    assert why =~ "has no models/ folder"
  end
end
