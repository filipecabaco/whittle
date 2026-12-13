defmodule Whittle.OrchestratorTeachTest do
  # It changes models and settings in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Models, Orchestrator, Preflight, TestEnv}
  alias Whittle.Coordinator.{Decision, Result}
  alias Whittle.Decider.Generate
  alias Whittle.Orchestrator.{Data, Server, Teach, Tools}

  setup do
    TestEnv.home("orchestrator teach", models: ["timezone", "mac", "schedule"])
    :ok
  end

  ## Fakes: nothing here asks a real model, nor runs a specialist.

  @specialists for name <- ["timezone", "mac", "schedule"],
                   do: %{
                     tool: name,
                     model: name,
                     spec: %{
                       name: name,
                       description: "#{name}, on this Mac",
                       inputSchema: %{type: "object", properties: %{request: %{type: "string"}}, required: ["request"]}
                     }
                   }

  # timezone's answers are checked, mac's aren't, and schedule's would change something.
  defp answer do
    test = self()

    fn request, ctx ->
      send(test, {:asked, ctx[:model], request, ctx[:entry]})

      case ctx[:model] do
        "timezone" -> {:ok, %Result{text: "It's 13:30.", by: "timezone", verified: true}}
        "mac" -> {:ok, %Result{text: "82% left.", by: "mac", verified: false}}
        "schedule" -> {:ok, %Result{text: "Would add a reminder.", by: "schedule", proposal: %{"run" => "never"}}}
      end
    end
  end

  @none ["write a poem about rain", "explain how dns works", "refactor this function"]

  defp build(more \\ []) do
    {:ok, built} = Data.build([specialists: @specialists, answer: answer(), none: @none] ++ more)
    built
  end

  defp asked do
    receive do
      {:asked, model, _, entry} -> [{model, entry} | asked()]
    after
      0 -> []
    end
  end

  defp request(row), do: Data.request(row)
  defp last(row), do: List.last(row["messages"])
  defp calls(message), do: for(c <- message["tool_calls"] || [], do: {c["function"]["name"], c["function"]["arguments"]})

  describe "what it's taught from" do
    test "each row is what the orchestrator is sent and says, exactly, and ends as its rules say" do
      %{rows: rows} = build()
      assert length(rows) > 50

      for %{row: row} <- rows do
        sent = Tools.render(request(row), specialists: @specialists)
        assert Enum.take(row["messages"], 2) == sent["messages"]
        assert row["tools"] == sent["tools"]
        assert last(row)["role"] == "assistant"

        # Arguments are objects, as Qwen's template takes them.
        for m <- row["messages"], {_, args} <- calls(m), do: assert(is_map(args))

        # Run again through the orchestrator, saying what the row says, it's the same conversation.
        said =
          for %{"role" => "assistant"} = m <- row["messages"],
              do: {:ok, %{text: m["content"], calls: Enum.map(calls(m), fn {n, a} -> %{name: n, arguments: a} end)}}

        {:ok, replies} = Agent.start_link(fn -> said end)
        chat = fn _, _, _ -> Agent.get_and_update(replies, fn [r | rest] -> {r, rest} end) end
        o = Orchestrator.run(request(row), specialists: @specialists, chat: chat, answer: answer())
        assert Enum.take(o.messages, length(row["messages"])) == row["messages"]
      end
    end

    test "it answers only when every fact was checked; otherwise the large model gets the task and what was found" do
      %{rows: rows} = build()
      by = Enum.group_by(rows, & &1.kind, & &1.row)

      for row <- by[:single] do
        [{tool, %{"request" => asked}}] = row["messages"] |> Enum.at(2) |> calls()
        assert asked == request(row)

        case tool do
          "timezone" ->
            assert last(row) == %{"role" => "assistant", "content" => "It's 13:30."}

          "mac" ->
            assert [{"hand_to_large", %{"task" => task, "facts" => [fact]}}] = calls(last(row))
            assert task == request(row)
            assert fact =~ "82% left. (mac, unchecked)"

          # A change isn't run: it stops at the call, as in use, and nothing came back.
          "schedule" ->
            assert [{"schedule", _}] = calls(last(row))
            refute Enum.any?(row["messages"], &(&1["role"] == "tool"))
        end
      end

      for row <- by[:none] do
        assert [_, _, %{"tool_calls" => [_]} = handed] = row["messages"]
        assert calls(handed) == [{"hand_to_large", %{"task" => request(row)}}]
        assert request(row) in @none
      end
    end

    test "specialists are asked only as the orchestrator asks them, and a change is never run" do
      build()
      asked = asked()
      assert {"schedule", :orchestrator} in asked and {"timezone", :orchestrator} in asked
      # Coordinator.answer gives a change back unrun; the builder runs nothing else.
      assert Enum.all?(asked, &(elem(&1, 1) == :orchestrator))
    end

    test "compound requests are made from singles, each part asked of its own specialist" do
      %{rows: rows, counts: counts} = build()
      compound = for %{kind: :compound, row: row} <- rows, do: row
      assert counts["compound"] == length(compound) and length(compound) > 100
      singles = MapSet.new(for %{kind: :single, row: row} <- rows, do: request(row))

      for row <- compound do
        parts = for {tool, %{"request" => r}} <- row["messages"] |> Enum.at(2) |> calls(), tool != "hand_to_large", do: r
        handed = Enum.any?(row["messages"], &match?([{"hand_to_large", _}], calls(&1)))
        assert parts != [] and Enum.all?(parts, &(&1 in singles))
        # A change stops it at the call, as in use: the orchestrator hands it on itself.
        changes? = Enum.any?(row["messages"] |> Enum.at(2) |> calls(), &(elem(&1, 0) == "schedule"))
        assert length(parts) >= 2 or handed or changes?

        for p <- parts,
            do:
              assert(
                String.downcase(request(row)) =~
                  String.downcase(String.slice(p, 1..-1//1) |> String.trim_trailing("?") |> String.trim_trailing("."))
              )
      end

      # Two checked times are answered from both; a part for the large model hands it on with the facts.
      both = Enum.find(compound, &match?([{"timezone", _}, {"timezone", _}], calls(Enum.at(&1["messages"], 2))))
      assert last(both)["content"] == "It's 13:30. It's 13:30."

      large =
        Enum.find(compound, fn row ->
          Enum.any?(@none, &String.contains?(request(row), &1)) and
            not match?([{"schedule", _}], calls(Enum.at(row["messages"], 2)))
        end)

      assert [{"hand_to_large", %{"task" => task}}] = calls(last(large))
      assert task == request(large)
    end

    test "mixed requests ask two or three different specialists, and every one is called before it's answered or handed on" do
      %{rows: rows, counts: counts} = build()
      mixed = for %{kind: :mixed, row: row} <- rows, do: row
      assert counts["mixed"] == length(mixed) and length(mixed) >= 120
      singles = MapSet.new(for %{kind: :single, row: row} <- rows, do: request(row))

      for row <- mixed do
        asked = row["messages"] |> Enum.at(2) |> calls()
        tools = Enum.map(asked, &elem(&1, 0))
        # Each part is a different specialist's, all called at once, first.
        assert length(tools) in 2..3 and tools == Enum.uniq(tools) and "hand_to_large" not in tools

        for {_, %{"request" => part}} <- asked do
          assert part in singles
          assert String.downcase(request(row)) =~ String.downcase(part |> String.trim_trailing("?") |> String.slice(1..-1//1))
        end

        # Then it ends as its rules say: a change stops it at the call; otherwise it hands on with every fact found.
        if "schedule" in tools do
          assert last(row) == Enum.at(row["messages"], 2)
        else
          assert [{"hand_to_large", %{"task" => task, "facts" => facts}}] = calls(last(row))
          assert task == request(row) and length(facts) == length(tools)
          assert Enum.any?(facts, &(&1 =~ "(mac, unchecked)")) and Enum.any?(facts, &(&1 =~ "(timezone, checked)"))
        end
      end

      # Some ask three, and they're joined as people join them.
      assert Enum.any?(mixed, &(length(calls(Enum.at(&1["messages"], 2))) == 3))

      for join <- [" and ", " also ", " plus ", " then ", ", "],
          do: assert(Enum.any?(mixed, &String.contains?(request(&1), join)), join)
    end

    test "everyday ways to ask a specialist are taught as its own, and mixed with the others" do
      %{rows: rows} = build()
      single = Enum.find(rows, &(&1.kind == :single and request(&1.row) == "is my laptop going to die soon"))
      assert [{"mac", %{"request" => "is my laptop going to die soon"}}] = single.row["messages"] |> Enum.at(2) |> calls()
      # Only for the specialists offered: there's no bluetooth here.
      refute Enum.any?(rows, &(request(&1.row) =~ "airpods dying"))

      assert Enum.any?(rows, fn %{kind: kind, row: row} ->
               kind == :mixed and
                 Enum.any?(
                   calls(Enum.at(row["messages"], 2)),
                   &match?({"mac", %{"request" => "is my laptop going to die soon"}}, &1)
                 )
             end)

      # And never one the gate scores on.
      held = "what's making the fan spin, and how much battery is left"
      %{rows: rows} = build(casual: %{"mac" => [held]})
      refute Enum.any?(rows, &(request(&1.row) == held))
    end

    test "the orchestrator is told to call every specialist a request needs, which is what it's taught" do
      assert Tools.system() =~ "call every specialist it needs before you answer or hand over"
    end

    test "what the orchestrator is scored on is never taught" do
      held = Data.held_out()
      [routing | _] = for {text, _} <- Whittle.Orchestrator.Score.routing(), do: text

      %{"requests" => [%{"request" => compound} | _]} =
        JSON.decode!(File.read!(Path.join(Models.priv(), "orchestrator/compound.json")))

      assert Generate.normal(routing) in held and Generate.normal(compound) in held

      # Even said to be a model's, or for none.
      Models.add_requests("timezone", [routing, compound])
      %{rows: rows} = build(none: @none ++ [routing, compound])
      refute Enum.any?(rows, &(Generate.normal(request(&1.row)) in held))
      refute Enum.any?(rows, &(&1.kind not in [:compound, :mixed] and Whittle.Decider.Data.held_out?(request(&1.row))))

      # And it's checked once more, at the end.
      sneaked = Tools.row(Tools.render(compound, specialists: @specialists)["messages"], [])
      assert_raise RuntimeError, ~r/scored on/, fn -> Data.clean!([%{row: sneaked}], held) end
    end

    test "what the large model writes is only worded by it: Whittle's own decision says which it's for" do
      ask = fn _, prompt, :write ->
        if prompt =~ "time",
          do:
            {:ok,
             "1. clock in oslo please\n2. battery left on my laptop\n3. tiem in lima maybe\n4. timezone: what's the hour in rome\n5. clock in oslo pls"},
          else: {:ok, ""}
      end

      decide = fn
        "clock in oslo" <> _ -> %Decision{model: "timezone", source: :rule}
        # Written for timezone, but it's mac's: it isn't taught as timezone's.
        "battery left on my laptop" -> %Decision{model: "mac", source: :rule}
        # Only a guess: not sure, so not kept.
        "tiem in lima maybe" -> %Decision{model: "timezone", source: :router}
        _ -> %Decision{model: nil, source: :none}
      end

      %{rows: rows} = build(ask: ask, decide: decide)
      requests = MapSet.new(rows, &request(&1.row))
      assert "clock in oslo please" in requests
      refute "battery left on my laptop" in requests
      refute "tiem in lima maybe" in requests
      refute Enum.any?(requests, &String.starts_with?(&1, "timezone:"))
      # Nor one the decider holds out, which it may be scored on later.
      assert Whittle.Decider.Data.held_out?("clock in oslo pls")
      refute "clock in oslo pls" in requests
      assert_received {:asked, "timezone", "clock in oslo please", :orchestrator}
    end
  end

  ## Teaching it

  defp made do
    fn opts ->
      opts[:say].("made")
      {:ok, %{rows: rows}} = Data.build(specialists: @specialists, answer: answer(), none: @none)
      {:ok, %{rows: rows, counts: %{"single" => 1, "compound" => 1, "none" => 1, "answered" => 1}}}
    end
  end

  # The worker, as it writes an adapter: both files, into where it's told.
  defp tune(result \\ :ok) do
    test = self()

    fn fields, on_event ->
      send(test, {:tune, fields})
      File.mkdir_p!(fields.out)
      File.write!(Path.join(fields.out, "adapter_config.json"), "{}")
      on_event.(%{"event" => "step", "step" => 10, "total" => fields.iters, "loss" => 1.0, "seconds" => 20})

      case result do
        :ok ->
          File.write!(Path.join(fields.out, "adapters.safetensors"), "weights")
          {:ok, %{"steps" => fields.iters, "seconds" => 600, "valid_loss" => 0.1}}

        why ->
          {:error, why}
      end
    end
  end

  # Today's decider is sure of nothing; the medium model, untaught, calls nothing; taught, it calls what's wanted.
  defp scoring(trained_right?) do
    test = self()
    step = fn m -> %{tool: m, model: m, outcome: :passed} end

    run = fn adapter ->
      send(test, {:scored_with, adapter})

      fn
        "Oslo and Lima" when adapter != nil and trained_right? ->
          %Orchestrator.Outcome{kind: :answer, steps: [step.("timezone"), step.("timezone")]}

        "time in Oslo" when adapter != nil ->
          %Orchestrator.Outcome{kind: :answer, steps: [step.("timezone")]}

        _ ->
          %Orchestrator.Outcome{kind: :hand, steps: []}
      end
    end

    [
      decide: fn _ -> %Decision{model: nil, source: :none} end,
      routing: [{"time in Oslo", "timezone"}, {"write a poem", nil}],
      compound: [%{request: "Oslo and Lima", calls: ["timezone", "timezone"], large: false}],
      run: run,
      stop: fn -> send(test, :stopped) end,
      ready: fn -> :ok end
    ]
  end

  defp teach(more), do: Teach.run([build: made(), tune: tune()] ++ scoring(true) ++ more)

  test "it's kept only if it does better than today's decider, and with apply, the orchestrator's turned on" do
    refute Server.adapter?()
    assert {:ok, said} = teach(apply: true, specialists: @specialists)
    assert said =~ "routing   trained       2 of 2 right"
    assert said =~ "compound  untrained     0 of 1 right"
    assert said =~ "it's kept, and the orchestrator is on"
    assert Server.adapter?()
    assert Orchestrator.on?()
    assert Server.engine()["adapter"] == Server.adapter()
    refute File.exists?(Path.join(Teach.dir(), "new"))

    # Scored untaught and taught, from the folder it was taught into, each with its server loaded afresh.
    assert_received {:scored_with, nil}
    assert_received {:scored_with, new}
    assert new == Path.join(Teach.dir(), "new")
    assert_received :stopped
    assert Teach.last()["passed"] == true
  end

  test "one that doesn't do better is put aside, not used, and can be scored again" do
    Orchestrator.set(false)
    assert {:ok, said} = Teach.run([build: made(), tune: tune()] ++ scoring(false) ++ [specialists: @specialists, apply: true])
    assert said =~ "didn't do better"
    refute Server.adapter?()
    refute Orchestrator.on?()
    kept = Path.join(Teach.dir(), "kept")
    assert File.exists?(Path.join(kept, "adapters.safetensors"))
    assert Server.engine()["adapter"] == nil

    # Scored again, it's kept if it does better now.
    assert {:ok, said} = Teach.rescore(scoring(true) ++ [say: fn _ -> :ok end])
    assert said =~ "it's kept"
    assert Server.adapter?()
    refute File.exists?(kept)
    assert_received {:scored_with, ^kept}
  end

  test "a run that's stopped, or never answers, leaves no adapter" do
    for why <- ["no answer for five minutes", "the model process stopped (exit 137)"] do
      assert {:error, said} = Teach.run(build: made(), tune: tune(why), ready: fn -> :ok end, stop: fn -> :ok end)
      assert said =~ why and said =~ "Nothing changed"
      refute Server.adapter?()
      refute File.exists?(Path.join(Teach.dir(), "new"))
      refute File.exists?(Path.join(Teach.dir(), "kept"))
    end

    # Ctrl+C ends Whittle at once: what it leaves in new/ is never loaded, and is cleared next time.
    new = Path.join(Teach.dir(), "new")
    File.mkdir_p!(new)
    File.write!(Path.join(new, "adapter_config.json"), "{}")
    refute Server.adapter?()
    assert Server.engine()["adapter"] == nil
    assert {:ok, _} = teach([])
    assert Server.adapter?()
  end

  test "what it's taught from is kept for these specialists, never with the gate's requests, and made again with write" do
    assert {:ok, _} = teach(specialists: @specialists)
    assert_received {:tune, fields}
    train = fields.train |> File.stream!() |> Enum.map(&JSON.decode!/1)
    held = Data.held_out()
    refute Enum.any?(train, &(Generate.normal(Data.request(&1)) in held))
    assert fields.iters >= 50 and fields.most_seconds == 45 * 60

    say = fn line -> send(self(), {:said, line}) end
    assert {:ok, _} = teach(specialists: @specialists, say: say)
    refute_received {:said, "made"}
    assert {:ok, _} = teach(specialists: @specialists, say: say, write: true)
    assert_received {:said, "made"}
  end

  test "one that would take too long isn't started" do
    dir = Path.join(Teach.dir(), "big")

    long =
      Tools.row(
        Tools.render("x", specialists: @specialists)["messages"] ++ [Tools.assistant(String.duplicate("a", 500_000), [])],
        []
      )

    Models.write(Path.join(dir, "train.jsonl"), JSON.encode!(long) <> "\n")
    assert {:error, said} = Teach.fields(%{"train" => Path.join(dir, "train.jsonl"), "counts" => %{"train" => 1}}, dir)
    assert said =~ "more than 45"
  end

  test "it's out of date once a model's added or removed, or taught more, and whittle check says so" do
    assert Teach.changed() == nil
    assert {:ok, _} = teach([])
    assert Teach.changed() == nil
    refute Preflight.shown(Preflight.parts()) =~ "out of date"

    Models.add_requests("timezone", ["hour in reykjavik please"])
    assert Teach.changed() =~ "whittle orchestrator teach"
    assert Preflight.shown(Preflight.parts()) =~ "out of date: the specialists changed"

    assert {:ok, _} = teach([])
    assert Teach.changed() == nil
    TestEnv.models(["bluetooth"])
    assert Teach.changed() =~ "out of date"
    assert {:ok, said} = CLI.command(["remove", "bluetooth"])
    refute said =~ "orchestrator"
  end

  test "whittle orchestrator teach takes only its options" do
    assert {:error, "Try: whittle orchestrator teach" <> _} = CLI.command(["orchestrator", "teach", "--now"])
    assert {:error, "There's no adapter taught here" <> _} = CLI.command(["orchestrator", "teach", "--score"])
  end
end
