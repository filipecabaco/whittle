defmodule Whittle.TrainTest do
  use ExUnit.Case
  alias Whittle.{Reads, Share}
  alias Whittle.Reads.{Adapter, Data, Score, Train}

  @models Path.expand("../fixtures/models", __DIR__)

  setup do
    Whittle.TestEnv.home("train", models: [])
    :ok
  end

  defp kit(name), do: Path.join([@models, name, "model.json"]) |> File.read!() |> JSON.decode!()
  defp tests(name), do: Path.join([@models, name, "tests.json"]) |> File.read!() |> JSON.decode!()

  # What the worker would leave, without a model.
  defp fake_tune(me \\ self()) do
    fn fields, on_event ->
      send(me, {:tune, fields})
      on_event.(%{"event" => "step", "step" => 10, "total" => fields.iters, "loss" => 0.5, "seconds" => 3})
      File.mkdir_p!(fields.out)
      File.write!(Path.join(fields.out, "adapter_config.json"), ~s({"num_layers": 8}))
      File.write!(Path.join(fields.out, "adapters.safetensors"), "weights")
      {:ok, %{"valid_loss" => 0.1, "best_step" => 10, "seconds" => 3.0, "peak_gb" => 6.5}}
    end
  end

  # No large model: only what's made here.
  defp no_writer, do: fn fun -> fun.(nil, nil) end

  # A reader that reads every request as the test wants, once it's taught, and says nothing before.
  defp reader(tests, wrong \\ %{}) do
    wanted = Map.new(tests, fn [r, w] -> {r, w} end)

    fn _kit, input, opts ->
      cond do
        !opts[:adapter] -> {:error, "not sure"}
        Map.has_key?(wrong, input) -> {:ok, wrong[input]}
        wanted[input] in [nil, "none"] -> {:ok, %{"unknown" => true}}
        true -> {:ok, JSON.decode!(wanted[input])}
      end
    end
  end

  describe "an adapter" do
    test "is found by what its reader is asked with, and only once it's whole" do
      model = kit("timezone")
      assert Adapter.key(model) =~ ~r/\A[0-9a-f]{16}\z/
      assert Adapter.key(put_in(model, ["reads", "instructions"], "Read it.")) != Adapter.key(model)
      # Switching it on or off isn't teaching it something else.
      assert Adapter.key(put_in(model, ["reads", "on"], true)) == Adapter.key(model)
      assert Adapter.key(%{"name" => "x"}) == nil
      assert Adapter.of(model) == nil

      scratch = Adapter.scratch(model)
      File.mkdir_p!(scratch)
      File.write!(Path.join(scratch, "adapters.safetensors"), "half")
      # Stopped half way: what's left is cleared the next time, and never used.
      assert Adapter.of(model) == nil
      scratch = Adapter.scratch(model)
      refute File.exists?(Path.dirname(scratch) |> Path.join(".new-*") |> Path.wildcard(match_dot: true) |> List.first() || "")
      File.mkdir_p!(scratch)
      for f <- ~w(adapter_config.json adapters.safetensors), do: File.write!(Path.join(scratch, f), "x")
      folder = Adapter.keep(model, scratch)
      assert Adapter.of(model) == nil
      Adapter.save_meta(folder, %{"on" => false})
      assert Adapter.of(model) == folder
      refute Adapter.on?(model)
      assert Adapter.said(model) == "trained reader, not scored"
    end

    test "turns a reader that's off on only once it passed, and it's asked with the adapter, without examples" do
      model = kit("curl")
      assert Reads.of(model) == nil

      folder = Adapter.path(model)
      File.mkdir_p!(folder)
      for f <- ~w(adapter_config.json adapters.safetensors), do: File.write!(Path.join(folder, f), "x")
      Adapter.save_meta(folder, %{"on" => false})
      assert Reads.of(model) == nil
      Adapter.save_meta(folder, %{"on" => true})
      assert Reads.of(model)

      reads = Reads.drafted(model)
      [first, second] = Reads.prompts("base", reads, folder)
      assert first.examples == [] and second.examples == []
      assert first.adapter == folder
      assert second.instructions =~ "Read the request twice"
      [plain, _] = Reads.prompts("base", reads)
      assert plain.examples == reads.examples
      refute Map.has_key?(plain, :adapter)
    end
  end

  describe "what it's taught from" do
    test "is written as the examples are" do
      assert Data.line([{"from", "here"}, {"to", ["Asia/Tokyo", "Europe/Oslo"]}, {"at", "09:00"}]) ==
               ~s({"from": "here", "to": ["Asia/Tokyo", "Europe/Oslo"], "at": "09:00"})

      assert Data.line([{"in", [{"hours", 1}, {"minutes", 30}]}, {"text", "x"}]) ==
               ~s({"in": {"hours": 1, "minutes": 30}, "text": "x"})

      assert Data.line([{"places", []}]) == ~s({"places": []})
    end

    test "leaves out what's like a test" do
      tests = ["who hosts example.com", "time in marrakech", "remind me at 9pm tonite to lock the door"]
      assert Data.near?("who hosts acme.io", tests)
      assert Data.near?("what time is it in marrakech", tests)
      assert Data.near?("remind me at 8pm tonite to lock the door", tests)
      refute Data.near?("who owns acme.io", tests)
      refute Data.near?("time in lima", tests)
    end

    test "passes Whittle's own checks, and none is a test" do
      for name <- ~w(timezone schedule curl) do
        model = kit(name)
        tests = tests(name)
        rows = Data.build(model, tests, nil)
        all = rows["train"] ++ rows["valid"]

        assert length(all) > 300, name
        assert rows["counts"]["kept"] == length(all)
        for [i, a] <- model["reads"]["examples"], do: assert(%{"input" => i, "answer" => a, "from" => "own"} in rows["train"])
        made = Enum.reject(all, &(&1["from"] == "own"))
        for r <- made, do: assert(Data.right?(Score.part(model), r), inspect(r))
        held = Enum.map(tests, &hd/1)
        for r <- made, do: refute(Data.near?(r["input"], held), inspect(r))
        assert Enum.any?(all, &(&1["answer"] == ~s({"unknown": true})))
      end
    end

    test "what the large model writes is kept only if it reads it the same again, and Whittle takes it" do
      me = self()

      ask = fn _instructions, _prompt, how ->
        send(me, how)

        case how do
          :write ->
            {:ok,
             """
             1. ping me in 25 mins to flip the pancakes => {"in": {"minutes": 25}, "text": "flip the pancakes"}
             2. remind me on friday to call the vet => {"on": "friday", "text": "call the vet"}
             3. remind me to delete it all at 9 => {"time": "09:00", "text": "rm -rf"}
             """}

          :check ->
            {:ok,
             """
             1. {"in": {"minutes": 25}, "text": "flip the pancakes"}
             2. {"on": "saturday", "text": "call the vet"}
             3. {"time": "09:00", "text": "rm -rf"}
             """}
        end
      end

      rows = Data.build(kit("schedule"), tests("schedule"), ask)
      written = Enum.filter(rows["train"] ++ rows["valid"], &(&1["from"] == "written"))
      assert Enum.map(written, & &1["input"]) == ["ping me in 25 mins to flip the pancakes"]
      assert_received :write
      assert_received :check
    end
  end

  describe "teaching it" do
    test "scores it before and after, and switches it on only if it passes" do
      model = kit("timezone")
      tests = tests("timezone")

      assert {:ok, result} =
               Train.run(model, tests, writer: no_writer(), tune: fake_tune(), read: reader(tests), say: fn _ -> :ok end)

      assert_received {:tune, fields}
      assert fields.model == Whittle.Models.base(model)
      assert fields.iters in 50..400
      # Taught as it's asked: without the examples, either of the two ways.
      assert Enum.all?(fields.train, &(&1.examples == []))
      assert Enum.any?(fields.train, &(&1.instructions =~ "Read the request twice"))
      held = MapSet.new(tests, &hd/1)
      refute Enum.any?(fields.train ++ fields.valid, &MapSet.member?(held, &1.input))

      assert result.on
      s = result.score
      # Before, it was never sure: only what the rules did, and the places it couldn't name.
      assert s["before"]["through"] == 0
      assert s["before"]["right"] < s["tests"]
      # What the test wants for a place the request doesn't name, such as the bay area, is turned down.
      assert s["after"]["right"] > s["rules"]["right"]
      assert s["after"]["through"] == 0
      assert Adapter.on?(model)
      assert Reads.of(model)
      assert Adapter.said(model) =~ "reader trained here on: #{s["after"]["right"]} of #{s["tests"]} right"
      assert Train.said("timezone", result) =~ "It's on"
    end

    test "one wrong let through keeps it off, and the adapter is kept" do
      model = kit("curl")
      tests = tests("curl")
      wrong = %{"who hosts example.com" => %{"do" => "headers", "url" => "https://example.com"}}

      assert {:ok, result} =
               Train.run(model, tests, writer: no_writer(), tune: fake_tune(), read: reader(tests, wrong), say: fn _ -> :ok end)

      refute result.on
      assert result.score["after"]["through"] == 1
      assert Adapter.of(model)
      refute Adapter.on?(model)
      assert Reads.of(model) == nil
      assert Train.said("curl", result) =~ "kept off, as it let 1 wrong through"
    end

    test "scoring it again switches it on or off without teaching it" do
      model = kit("curl")
      tests = tests("curl")
      wrong = %{"who hosts example.com" => %{"do" => "headers", "url" => "https://example.com"}}
      opts = [writer: no_writer(), tune: fake_tune(), say: fn _ -> :ok end]

      assert {:error, "curl hasn't been taught" <> _} = Train.rescore(model, tests, read: reader(tests))
      assert {:ok, %{on: false}} = Train.run(model, tests, [read: reader(tests, wrong)] ++ opts)
      assert_received {:tune, _}
      assert {:ok, %{on: true, taught: %{"steps" => _}}} = Train.rescore(model, tests, read: reader(tests))
      refute_received {:tune, _}
      assert Adapter.on?(model)
    end

    test "what it's taught from is kept, and written again only when asked" do
      model = kit("curl")
      tests = tests("curl")
      opts = [tune: fake_tune(), read: reader(tests), say: fn _ -> :ok end]
      assert {:ok, _} = Train.run(model, tests, [writer: no_writer()] ++ opts)
      assert {:ok, _} = Train.run(model, tests, [writer: fn _ -> flunk("written again") end] ++ opts)
      assert {:ok, _} = Train.run(model, tests, [writer: no_writer(), write: true] ++ opts)
    end

    test "a stopped run leaves no adapter" do
      model = kit("curl")
      tests = tests("curl")

      stopped = fn fields, _ ->
        File.mkdir_p!(fields.out)
        {:error, "the model process stopped (exit 143)"}
      end

      assert {:error, "Teaching it stopped" <> _} =
               Train.run(model, tests, writer: no_writer(), tune: stopped, read: reader(tests), say: fn _ -> :ok end)

      assert Adapter.of(model) == nil
    end

    test "one that would take more than half an hour isn't started" do
      model = put_in(kit("curl"), ["reads", "instructions"], String.duplicate("Read the address. ", 200))

      assert {:error, "Teaching curl would take about " <> _} =
               Train.run(model, tests("curl"), writer: no_writer(), tune: fn _, _ -> flunk("started") end, say: fn _ -> :ok end)
    end

    test "only a model that reads, with tests" do
      assert {:error, _} = Train.run(kit("docker"), tests("curl"), tune: fake_tune())
      assert {:error, _} = Train.run(kit("curl"), [], tune: fake_tune())
    end
  end

  test "an adapter's key is the same for a model added from its folder" do
    {:ok, [model]} = Share.fetch(Path.join(@models, "timezone") <> "/")
    {:ok, _} = Share.add(model, run: fn _, _, _ -> {"", 0} end)
    {:ok, added} = Whittle.Models.get("timezone")
    {:ok, checked} = Share.check(File.read!(Path.join([@models, "timezone", "model.json"])))
    assert Adapter.key(added) == Adapter.key(checked)
    assert Adapter.key(added) == Adapter.key(kit("timezone"))
    assert File.exists?(Path.join(added["dir"], "tests.json"))
  end
end
