defmodule Whittle.CollectionAdaptersTest do
  @moduledoc "whittle models check and pin, with adapters shared with the models: what whittle-models' CI runs on adapters/."
  # Working out the starter set's specialists uses a WHITTLE_HOME of its own for a moment.
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Collection, Index, Models, Share, Shared}
  alias Whittle.Reads.Adapter

  @fixtures Path.expand("../fixtures/models", __DIR__)

  setup do
    dir = Path.join(System.tmp_dir!(), "collection adapters test #{System.unique_integer([:positive])}")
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
  end

  defp weights do
    header = JSON.encode!(%{"w" => %{"dtype" => "F32", "shape" => [2], "data_offsets" => [0, 8]}})
    <<byte_size(header)::little-unsigned-64>> <> header <> :binary.copy(<<0>>, 8)
  end

  defp key(dir, name) do
    {:ok, m} = Share.check(File.read!(Path.join([dir, "models", name, "model.json"])))
    Adapter.key(m)
  end

  # A pin, and the files at its addresses.
  defp pin(name, fits, base, extra \\ %{}) do
    files = %{
      "adapter_config.json" => JSON.encode!(%{"model" => base, "fine_tune_type" => "lora"}),
      "adapters.safetensors" => weights()
    }

    tag = "adapter-#{name}-#{binary_part(Index.sha256(weights()), 0, 8)}"
    url = &"https://github.com/filipecabaco/whittle-models/releases/download/#{tag}/#{&1}"

    score =
      if name == "orchestrator",
        do: %{
          "routing" => %{"decider" => %{"right" => 506, "of" => 595}, "trained" => %{"right" => 533, "of" => 595}},
          "compound" => %{"decider" => %{"right" => 3, "of" => 21}, "trained" => %{"right" => 13, "of" => 21}}
        },
        else: %{"tests" => 27, "rules" => %{"right" => 17}, "after" => %{"right" => 22, "through" => 0}}

    pin =
      Map.merge(
        %{
          "base" => base,
          "fits" => fits,
          "trained" => "2026-12-12",
          "score" => score,
          "files" =>
            Map.new(files, fn {f, b} -> {f, %{"url" => url.(f), "sha256" => Index.sha256(b), "size" => byte_size(b)}} end)
        },
        extra
      )

    {pin, Map.new(files, fn {f, b} -> {url.(f), b} end)}
  end

  defp put(dir, name, pin) do
    File.mkdir_p!(Path.join(dir, "adapters"))
    File.write!(Path.join([dir, "adapters", "#{name}.json"]), Index.format(pin))
  end

  defp tiny, do: Models.base(%{"size" => "tiny"})
  defp medium, do: Models.base(%{"size" => "medium"})

  test "each adapter's pin is checked, and only those that fit their model as it is are in the index", %{dir: dir} do
    {tz, served} = pin("timezone", key(dir, "timezone"), tiny())
    {old, _} = pin("schedule", "0123456789abcdef", tiny())
    put(dir, "timezone", tz)
    put(dir, "schedule", old)
    commit(dir, "Adapters")

    assert {:ok, report} = Collection.check(dir)
    assert report =~ ~r/Adapters\n.*\nok +timezone +reader, trained 2026-12-12: 22 of 27 right with it, 0.0 MB/
    assert report =~ ~r/left +schedule +it was taught for another version of schedule's reader, so it's left out of the index/

    assert {:ok, text, said} = Collection.pin(dir)
    assert said =~ "1 adapters pinned."
    {:ok, list} = Index.parse(text)
    by = Map.new(list, &{&1["name"], &1})
    assert by["timezone"]["adapter"] == tz
    refute Map.has_key?(by["schedule"], "adapter")
    refute Map.has_key?(JSON.decode!(text), "orchestrator")

    # Online, each is downloaded as Whittle would, and checked.
    assert {:ok, _, said} = Collection.pin(dir, online: true, get: & &1, download: &Map.fetch(served, &1))
    assert said =~ "1 adapters downloaded and checked."
    wrong = Map.new(served, fn {u, b} -> {u, if(String.ends_with?(u, "safetensors"), do: weights() <> "x", else: b)} end)
    assert {:error, why} = Collection.pin(dir, online: true, download: &Map.fetch(wrong, &1))
    assert why =~ "adapters/timezone.json: its adapters.safetensors isn't the size that was pinned"
    assert {:error, why} = Collection.pin(dir, online: true, download: fn _ -> {:error, "it isn't there."} end)
    assert why =~ "adapters/timezone.json: it isn't there."
  end

  test "a pin that's wrong, or for no model here, fails, and one that isn't committed isn't pinned", %{dir: dir} do
    {tz, _} = pin("timezone", key(dir, "timezone"), "someone/Other-7B")
    put(dir, "timezone", tz)
    put(dir, "nobody", tz)
    File.write!(Path.join(dir, "adapters/curl.json"), "not json")

    assert {:error, report} = Collection.check(dir)
    assert report =~ ~s(adapters/timezone.json: its pin is for "someone/Other-7B", which isn't a base Whittle shares adapters for)
    assert report =~ "adapters/nobody.json: isn't named for a model in models/, as NAME.json"
    assert report =~ "adapters/curl.json: isn't a JSON object"

    File.rm_rf!(Path.join(dir, "adapters"))
    {tz, _} = pin("timezone", key(dir, "timezone"), tiny())
    put(dir, "timezone", tz)
    assert {:ok, _} = Collection.check(dir)
    assert {:error, "adapters/ has changes that aren't committed" <> _} = Collection.pin(dir)
  end

  test "the orchestrator's is pinned while it fits the starter set, with the shared readers on", %{dir: dir} do
    {tz, _} = pin("timezone", key(dir, "timezone"), tiny())
    put(dir, "timezone", tz)
    home = Models.home()
    fits = Collection.starter_fingerprint(dir, %{"timezone" => tz})
    assert Models.home() == home
    # The shared reader is part of it: timezone needs a tiny model with it on.
    refute fits == Collection.starter_fingerprint(dir, %{})

    {o, _} = pin("orchestrator", fits, medium(), %{"specialists" => ["timezone", "mac"]})
    put(dir, "orchestrator", o)
    commit(dir, "Adapters")

    assert {:ok, report} = Collection.check(dir)

    assert report =~
             ~r/ok +orchestrator +orchestrator, trained 2026-12-12 for 2 specialists: 533 of 595 routed right, 13 of 21 compound/

    assert {:ok, text, _} = Collection.pin(dir)
    assert JSON.decode!(text)["orchestrator"] == o
    assert {:ok, %{orchestrator: ^o}} = Index.everything(fn _ -> {:ok, text} end)

    # A starter model changed: it no longer fits, so it's left out until it's taught again.
    path = Path.join(dir, "models/mac/model.json")

    File.write!(
      path,
      File.read!(path) |> JSON.decode!() |> update_in(["route", "examples"], &["how warm is my mac" | &1]) |> JSON.encode!()
    )

    commit(dir, "mac")
    assert {:ok, report} = Collection.check(dir)
    assert report =~ ~r/left +orchestrator +it was taught for specialists #{fits}, and the starter set's are [0-9a-f]{16} now/
    assert {:ok, text, _} = Collection.pin(dir)
    refute Map.has_key?(JSON.decode!(text), "orchestrator")

    {bad, _} = pin("orchestrator", fits, tiny(), %{"specialists" => ["timezone"]})
    put(dir, "orchestrator", bad)
    assert {:error, report} = Collection.check(dir)
    assert report =~ "adapters/orchestrator.json: is for #{tiny()}, and the orchestrator is the medium model"
  end

  test "whittle models says how to pack an adapter", %{dir: dir} do
    assert {:error, why} = CLI.command(["models"])
    assert why =~ "whittle models adapter NAME --out DIR"
    assert {:error, "Say where to pack it" <> _} = CLI.command(["models", "adapter", "timezone"])
    assert Shared.files() == ["adapter_config.json", "adapters.safetensors"]
    _ = dir
  end
end
