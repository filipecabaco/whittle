defmodule Whittle.IdentifyTest do
  # It changes settings in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Coordinator, Identify, Orchestrator, TestEnv}
  alias Whittle.Coordinator.{Decision, Result}
  alias Whittle.Orchestrator.Score

  setup do
    TestEnv.home("identify", models: [])
    Process.flag(:trap_exit, true)
    :ok
  end

  ## Fakes: nothing here asks a real model.

  @names ~w(timezone bluetooth mac docker k8s schedule maths)

  # What each source says of a part, by a word in it.
  defp rule(part) do
    cond do
      part =~ ~r/time in|what time/i -> {"timezone", :rule}
      part =~ ~r/airpods|mouse/i -> {"bluetooth", :rule}
      true -> nil
    end
  end

  defp laya(sure) do
    fn part ->
      cond do
        part =~ ~r/container/i -> %{choice: "docker", confidence: sure, top: sure, abstain: false, set: nil}
        part =~ ~r/pods/i -> %{choice: "k8s", confidence: 0.6, top: 0.6, abstain: false, set: nil}
        part =~ ~r/disk/i -> %{choice: "docker", confidence: 0.3, top: 0.3, abstain: false, set: nil}
        part =~ ~r/percent|squared/i -> %{choice: "maths", confidence: 0.97, top: 0.97, abstain: false, set: nil}
        true -> %{choice: "none", confidence: 0.9, top: 0.9, abstain: false, set: nil}
      end
    end
  end

  defp of(request, more \\ []),
    do: Identify.of(request, Keyword.merge([names: @names, rule: &rule/1, laya: laya(0.97), sort: fn _ -> nil end], more))

  defp specialists(names \\ @names),
    do: for(n <- names, do: %{tool: n, model: n, kind: "cli", spec: %{name: n, inputSchema: %{type: "object"}}})

  ## Splitting

  test "a request is split where it's joined, and a piece that can't stand alone stays with the one before" do
    assert Identify.split("is my laptop battery low, and are my airpods connected") ==
             ["is my laptop battery low", "are my airpods connected"]

    assert Identify.split("what's the time in Tokyo, London and Sao Paulo") == ["what's the time in Tokyo, London and Sao Paulo"]

    assert Identify.split("what time is it in Helsinki and in Tokyo right now") == [
             "what time is it in Helsinki and in Tokyo right now"
           ]

    assert Identify.split("remind me at 9 to call mum and buy milk") == ["remind me at 9 to call mum and buy milk"]

    assert Identify.split("are the firewall and other protections on, and is my vpn connected") ==
             ["are the firewall and other protections on", "is my vpn connected"]

    assert Identify.split("check what's using port 8080 and explain how to free it") ==
             ["check what's using port 8080", "explain how to free it"]

    # Sentences, and a condition kept with what it's for.
    assert Identify.split("is the postgres container healthy? If it's down, write me a docker compose fix") ==
             ["is the postgres container healthy?", "If it's down, write me a docker compose fix"]

    assert Identify.split("I'm prepping for a call. Anyway what time is it there now, and is my docker postgres up?") ==
             ["I'm prepping for a call.", "what time is it there now", "is my docker postgres up?"]

    # What's quoted is never split.
    assert Identify.split("rewrite 'this and that, and more' in plain words, and tell me the time in Oslo") ==
             ["rewrite 'this and that, and more' in plain words", "tell me the time in Oslo"]

    assert Identify.split("what time is it in tokyo") == ["what time is it in tokyo"]
    assert Identify.split("  ") == []
    refute Identify.several?("what time is it in tokyo")
    assert Identify.several?("what time is it in tokyo and is the redis container up")
  end

  ## Voting

  test "a rule settles a part, Laya settles what it's sure of, and anything less is only suggested" do
    id = of("what time is it in tokyo, is the redis container up, and how full is my disk")

    assert [
             %{model: "timezone", how: :rule, strong: true},
             %{model: "docker", how: :laya, strong: true},
             %{model: "docker", how: :laya, strong: false}
           ] = id.parts

    assert id.models == ["timezone", "docker"]
    assert id.suggested == ["docker"]
    assert id.left == []
    assert is_integer(id.ms)
  end

  test "the medium model breaks a tie only when Laya is less sure, and saying another only suggests it" do
    asked = fn said ->
      test = self()

      fn part ->
        send(test, {:sorted, part})
        said
      end
    end

    assert %{parts: [_, %{model: "k8s", how: :agreed, strong: true}]} =
             of("what time is it in tokyo and are any pods crashing", sort: asked.("k8s"))

    assert_received {:sorted, "are any pods crashing"}
    refute_received {:sorted, "what time is it in tokyo"}

    assert %{parts: [_, %{model: "docker", how: :sort, strong: false}], models: ["timezone"]} =
             of("what time is it in tokyo and are any pods crashing", sort: asked.("docker"))

    # Below Laya's low threshold, it isn't asked.
    assert %{parts: [_, %{model: "k8s", strong: false}]} =
             of("what time is it in tokyo and are any pods crashing", sort: asked.("k8s"), thresholds: {0.9, 0.7})

    assert_received {:sorted, _}
    refute_received {:sorted, _}
  end

  test "a part that asks for writing or reasoning is only Laya's when the medium model agrees" do
    request = "what time is it in tokyo, and write a haiku about my containers"
    # With no one to ask, it's only suggested.
    assert %{models: ["timezone"], suggested: ["docker"]} = of(request, sort: nil)
    assert %{models: ["timezone", "docker"]} = of(request, sort: fn _ -> "docker" end)
    # Given to none, it's for a larger model.
    assert %{models: ["timezone"], suggested: [], left: ["write a haiku about my containers"]} = of(request)
  end

  test "without Laya, the medium model is asked of each part that asks something, as the decision trusts it" do
    sort = fn part -> if part =~ "pods", do: "k8s" end
    id = of("what time is it in tokyo and are any pods crashing", laya: false, sort: sort)
    assert id.models == ["timezone", "k8s"]
    assert [_, %{how: :sort, strong: true}] = id.parts
  end

  test "only specialists that are offered are named, so a new one, such as maths, is as soon as it's there" do
    assert %{models: ["maths", "timezone"]} = of("what's 15 percent of 80, and what time is it in Lima")

    assert %{models: ["timezone"], left: ["what's 15 percent of 80"]} =
             of("what's 15 percent of 80, and what time is it in Lima", names: @names -- ["maths"])
  end

  test "a part no specialist takes that asks something is left for a larger model" do
    id = of("what time is it in Lima, and write a friendly note to my colleague there")
    assert id.models == ["timezone"]
    assert id.left == ["write a friendly note to my colleague there"]
    assert [_, %{asks: true, model: nil}] = id.parts
    # Context isn't asking anything.
    assert %{left: []} = of("I was out all week. What time is it in Lima")
  end

  ## Deciding

  test "a decision a rule settled is left unsure when another part needs another specialist or the large model" do
    d = %Decision{model: "timezone", source: :rule, why: "That's plainly what it asks."}

    assert %{also: ["is the redis container up"], identified: %Identify{}} =
             Identify.settle(d, of("what time is it in tokyo, and is the redis container up"))

    assert %{also: ["explain why offsets exist"]} =
             Identify.settle(d, of("what time is it in tokyo and explain why offsets exist"))

    refute Orchestrator.sure?(Identify.settle(d, of("what time is it in tokyo and explain why offsets exist")))

    # Its own parts, however many, leave nothing.
    settled = Identify.settle(d, of("what time is it in tokyo, and what time is it in lima"))
    assert settled.also == []
    assert Orchestrator.sure?(settled)

    # One left to the larger model is only given what was found.
    none = %Decision{model: nil, source: :none}

    assert %{also: [], identified: %Identify{models: ["timezone", "docker"]}} =
             Identify.settle(none, of("what time is it in tokyo, and is the redis container up"))
  end

  test "Coordinator.decide identifies only when it's on, or it's asked to, and only a request of several parts" do
    TestEnv.models(["timezone", "docker"])
    off = [decider: fn _ -> :off end, sort: fn _ -> nil end, claim: fn _ -> nil end, words: fn _ -> nil end, learned: []]
    request = "what time is it in tokyo, and is the redis container up"
    fake = [names: @names, laya: laya(0.97), rule: &rule/1]

    assert %Decision{model: "timezone", identified: nil} = Coordinator.decide(request, off)

    assert %Decision{model: "timezone", also: also, identified: %Identify{models: ["timezone", "docker"]}} =
             Coordinator.decide(request, off ++ [identify: fake])

    assert "is the redis container up" in also

    assert %Decision{identified: nil} = Coordinator.decide("what time is it in tokyo", off ++ [identify: fake])
    assert %Decision{identified: nil} = Coordinator.decide(request, off ++ [identify: false])
  end

  ## Asking first

  test "only the specialists of strong parts are asked first, all at once, and a change is kept unrun" do
    test = self()

    answer = fn request, ctx ->
      send(test, {:asked, ctx[:model], request})

      case ctx[:model] do
        "timezone" -> {:ok, %Result{text: "It's 13:30 in Tokyo.", by: "timezone", size: "none", verified: true}}
        "docker" -> {:ok, %Result{text: "Not run: would start it", by: "docker", proposal: %{plan: true}}}
        "bluetooth" -> {:error, "no devices"}
      end
    end

    id = of("what time is it in tokyo, start the cache container, and is my mouse charged")
    {facts, skipped} = Identify.prefetch(id, specialists(), answer: answer)

    assert [
             %{model: "timezone", request: "what time is it in tokyo", verified: true, kind: :specialist, tool: "timezone"},
             %{model: "docker", verified: false, kind: :proposal}
           ] = facts

    assert [{"bluetooth", _, why}] = skipped
    assert why =~ "failed"
  end

  test "nothing is asked first when a part was only suggested, so the orchestrator finds them all itself" do
    test = self()
    answer = fn _, ctx -> send(test, {:asked, ctx[:model]}) end
    id = of("what time is it in tokyo, and how full is my disk")
    assert id.suggested == ["docker"]
    assert {[], [{"docker", "how full is my disk", why}]} = Identify.prefetch(id, specialists(), answer: answer)
    assert why =~ "only suggested"
    refute_received {:asked, _}
  end

  test "a change asked first isn't run, and the task is handed on saying so" do
    answer = fn _, ctx ->
      if ctx[:model] == "docker",
        do: {:ok, %Result{text: "Not run: would start it", by: "docker", proposal: %{plan: true}}},
        else: {:ok, %Result{text: "13:30", by: ctx[:model], verified: true}}
    end

    never = fn _, _, _ -> flunk("the medium model wasn't to be asked") end
    request = "what time is it in tokyo, and start the cache container"
    o = Orchestrator.run(request, specialists: specialists(), answer: answer, chat: never, identified: of(request))
    assert %{kind: :hand} = o
    assert o.why =~ "docker would change something"
    assert Enum.sort(Score.answered(o.steps)) == ["docker", "timezone"]
    assert Orchestrator.note(o) =~ "docker (not run: it would change something or go online)"
  end

  test "a part that only points back to something else said isn't asked first" do
    id = of("I'm meeting the team in Lima. What time is it there, and is the redis container up")
    answer = fn _, ctx -> {:ok, %Result{text: "up", by: ctx[:model], verified: true}} end
    {facts, skipped} = Identify.prefetch(id, specialists(), answer: answer)
    assert Enum.map(facts, & &1.model) == ["docker"]
    assert [{"timezone", "What time is it there", why}] = skipped
    assert why =~ "points back"
  end

  test "a specialist whose every command changes something is never asked first" do
    TestEnv.models(["timezone"])
    refute Identify.changes_only?("timezone")
    refute Identify.changes_only?("nothing-by-that-name")
  end

  ## The orchestrator

  test "what was asked first is shown to the medium model as its own calls, so it only fills the gaps" do
    test = self()
    answer = fn _, ctx -> {:ok, %Result{text: "#{ctx[:model]} says so", by: ctx[:model], size: "none", verified: true}} end

    chat = fn messages, _, _ ->
      send(test, {:chat, messages})
      {:ok, %{text: "", calls: [%{name: "hand_to_large", arguments: %{"task" => "write the note"}}]}}
    end

    request = "what time is it in Lima, and write a friendly note to my colleague there"

    o =
      Orchestrator.run(request, specialists: specialists(), answer: answer, chat: chat, identified: of(request))

    assert o.kind == :hand
    assert [%{tool: "timezone", first: true, outcome: :passed} | _] = o.steps
    assert [%{model: "timezone", verified: true}] = o.facts
    assert Score.answered(o.steps) == ["timezone"]
    assert_received {:chat, messages}

    assert [_, _, %{"role" => "assistant", "tool_calls" => [%{"function" => %{"name" => "timezone"}}]}, %{"role" => "tool"}] =
             messages

    assert Orchestrator.note(o) =~ "timezone (checked)"
    assert Orchestrator.steps(o) =~ "asked first: checked"
  end

  test "when what was asked first answers every part, Whittle composes it and the medium model isn't asked" do
    answer = fn request, ctx ->
      {:ok, %Result{text: "#{ctx[:model]}: #{request}", by: ctx[:model], size: "none", verified: true}}
    end

    never = fn _, _, _ -> flunk("the medium model wasn't to be asked") end
    request = "what time is it in tokyo, and is the redis container up"

    o = Orchestrator.run(request, specialists: specialists(), answer: answer, chat: never, identified: of(request))
    assert %{kind: :answer, composed: true} = o
    assert o.text =~ "timezone: what time is it in tokyo"
    assert Enum.sort(Score.answered(o.steps)) == ["docker", "timezone"]
  end

  test "with nothing identified, or it given as false, the orchestrator runs as before" do
    test = self()

    chat = fn messages, _, _ ->
      send(test, {:chat, length(messages)})
      {:ok, %{text: "", calls: [%{name: "hand_to_large", arguments: %{"task" => "it"}}]}}
    end

    request = "what time is it in tokyo, and is the redis container up"
    Orchestrator.run(request, specialists: specialists(), chat: chat, identified: false)
    assert_received {:chat, 2}
    # Off, it isn't identified.
    refute Identify.on?()
    Orchestrator.run(request, specialists: specialists(), chat: chat)
    assert_received {:chat, 2}
  end

  ## The setting and the score

  test "it's off until turned on, and whittle orchestrator identify says which" do
    refute Identify.on?()
    assert {:ok, said} = CLI.command(["orchestrator", "identify"])
    assert said =~ "whittle orchestrator identify on"
    assert {:ok, on} = CLI.command(["orchestrator", "identify", "on"])
    assert on =~ "To stop that"
    assert Identify.on?()
    assert Identify.thresholds() == {0.9, 0.5}
    Identify.set(true, {0.95, 0.6})
    assert Identify.thresholds() == {0.95, 0.6}
    assert {:ok, _} = CLI.command(["orchestrator", "identify", "off"])
    refute Identify.on?()
    # Only the orchestrator's setting is kept next to it.
    refute Orchestrator.on?()
  end

  test "the score compares identifying first with the orchestrator alone, and --apply turns it on only if it does better" do
    Orchestrator.set(true)

    decide = fn
      "time in Oslo" -> %Decision{model: "timezone", source: :rule}
      "what time is it in tokyo, and is the redis container up" -> %Decision{model: "timezone", source: :rule}
      _ -> %Decision{model: nil, source: :none}
    end

    step = fn model -> %{tool: model, model: model, outcome: :passed} end
    hand = %Orchestrator.Outcome{kind: :hand, steps: [%{tool: "hand_to_large", model: nil, outcome: :handed}]}
    run = fn _ -> hand end

    first = fn _, %Identify{models: models} ->
      %Orchestrator.Outcome{kind: :answer, composed: true, steps: Enum.map(models, step)}
    end

    routing = [{"time in Oslo", "timezone"}, {"write a poem", nil}]

    parts = [
      %{request: "what time is it in tokyo, and is the redis container up", calls: ["timezone", "docker"], large: false, tags: []}
    ]

    opts = [decide: decide, run: run, routing: routing, compound: [], parts: parts, identify: &of/1, first: first]

    assert {:ok, said} = Score.run(opts)
    assert said =~ "parts     identify      1 of 1 right"
    assert said =~ "precision 1.0, recall 1.0, 0 false"
    assert said =~ "What identifying alone finds"
    assert said =~ "To use it: whittle orchestrator identify on"
    refute Identify.on?()
    assert %{"identify_better" => true, "found" => %{"parts" => %{"exact" => 1}}} = Whittle.Models.read_json(Score.file(), %{})

    assert {:ok, said} = Score.run([apply: true] ++ opts)
    assert said =~ "so it's on now"
    assert Identify.on?()

    Identify.set(false)
    worse = fn _, _ -> hand end
    assert {:ok, said} = Score.run([apply: true] ++ Keyword.put(opts, :first, worse))
    assert said =~ "stays as it was"
    refute Identify.on?()
  end

  test "the parts set names only shared models, or maths, has what it's for, and is never taught" do
    %{"requests" => rows} = JSON.decode!(File.read!(Path.join(Whittle.Models.priv(), "orchestrator/parts.json")))
    ours = "../fixtures/models" |> Path.expand(__DIR__) |> File.ls!()
    assert length(rows) >= 80

    for %{"request" => r, "calls" => calls, "large" => large, "tags" => tags} <- rows do
      assert is_binary(r) and is_boolean(large) and is_list(tags), r
      assert length(calls) >= 2 or large or "one" in tags, r
      assert Enum.all?(calls, &(&1 in ours or &1 == "maths")), r
      # What goes online is never asked by the orchestrator, so it's never wanted.
      refute Enum.any?(calls, &(&1 in ~w(curl git github linear supabase))), r
      if "large-only" in tags, do: assert(calls == [] and large, r)
      if "maths" in tags, do: assert("maths" in calls, r)
    end

    for tag <- ~w(typo long maths large-only change), do: assert(Enum.count(rows, &(tag in &1["tags"])) >= 5, tag)

    # Rows for maths only count once it's added.
    TestEnv.models(["timezone", "mac"])
    refute Enum.any?(Score.parts(), &("maths" in &1.calls))
    assert Enum.any?(Score.parts(all: true), &("maths" in &1.calls))

    held = Whittle.Orchestrator.Data.held_out()
    assert Enum.all?(rows, &(Whittle.Decider.Generate.normal(&1["request"]) in held))
  end

  test "counts compare sets of specialists by name" do
    assert Identify.compare(["timezone", "timezone", "mac"], ["timezone", "docker"]) == %{tp: 1, fp: 1, fn: 1}

    assert %{"precision" => 0.5, "recall" => 0.5, "false" => 1, "exact" => 1, "of" => 2} =
             Identify.totals([%{tp: 1, fp: 1, fn: 1}, %{tp: 0, fp: 0, fn: 0}])
  end
end
