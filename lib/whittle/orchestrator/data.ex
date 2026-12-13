defmodule Whittle.Orchestrator.Data do
  @moduledoc """
  What the orchestrator's adapter is taught from: whole conversations, each a
  row as `Whittle.Orchestrator.Tools.row/2` makes it. Each is made by running
  `Whittle.Orchestrator.run/2` itself with the medium model's turns written
  here, so a row is exactly what the model is asked with, and ends as the
  orchestrator's own rules say it must: an answer only when every fact was
  checked, else `hand_to_large` with what was found.

  The rows:

    * single: each specialist's own requests (its examples, route examples,
      requests and tests.json), asked of it as they are, with what it really
      said
    * compound: two or three singles in one request, each part asked of its
      specialist, or a single and an everyday request only the large model
      can do
    * mixed: two, and sometimes three, singles of different specialists in
      one request, joined as people join them ("and", "also", ", ", "plus",
      "then"), some in casual words (`casual/0`), so every specialist a
      request needs is called before it's answered or handed on
    * none: the decider's requests for none, and a model's examples that say
      none, handed straight to the large model
    * worded: other ways to say a single, written by the large model. One is
      kept only when Whittle's own decision picks the same specialist, and
      then it's run as the rest are. What the writer says is never a label.

  A specialist is asked only as the orchestrator asks it, through
  `Whittle.Coordinator.answer/2`, which never runs a change: that comes back
  as a proposal, unrun, and the conversation stops there, as in use. What the
  orchestrator is scored on (`held_out/0`) is never taught, and `build/1`
  raises if any of it got in.
  """
  alias Whittle.{Coordinator, Decide, Models, Orchestrator, Runner}
  alias Whittle.Coordinator.Result
  alias Whittle.Decider
  alias Whittle.Decider.Generate
  alias Whittle.Orchestrator.{Score, Tools}

  # Each specialist's own requests, at most, so one with many doesn't crowd out the rest.
  @per 24
  @compound 150
  @three 20
  @with_large 60
  @mixed 150
  # Of the mixed, about one in this many asks three.
  @mixed_three 5
  @none 120
  @worded 8
  # A tenth is kept aside to pick the best step by, never the gate's.
  @valid 10

  @joins [", and ", " and ", ". Also, ", "? and "]
  # How people join two asks of different specialists.
  @mixed_joins [" and ", ", and ", " also ", ", also ", ", ", " plus ", ", plus ", " then ", ", then ", "? also, ", "? and "]

  # Everyday ways to ask a specialist, by model, that its own examples don't say.
  # Used only for the specialists offered, and only as the others are: each is
  # asked of its specialist, and what it really said is what's taught.
  @casual %{
    "mac" => [
      "is my laptop going to die soon",
      "how long till my battery dies",
      "am i about to run out of battery",
      "is my mac running hot",
      "how much disk space have i got left",
      "is my laptop plugged in"
    ],
    "timezone" => [
      "is it late in tokyo",
      "what's the time over in new york",
      "is anyone awake in sydney right now",
      "is it morning in lima yet"
    ],
    "bluetooth" => ["are my airpods dying", "is my mouse running low", "how much juice do my headphones have"],
    "docker" => ["is postgres still up in docker", "any containers stopped", "what containers have i got going"],
    "k8s" => ["anything broken in the cluster", "are my pods ok"],
    "schedule" => ["nudge me in an hour to stretch", "ping me tomorrow morning about the invoice"]
  }

  @doc "Everyday ways to ask each specialist, by model, taught as its own requests are."
  def casual, do: @casual

  @doc """
  Every row, as `%{rows: [%{row, kind, valid}], counts}`. `opts`, each a fake for tests:

    * `:specialists`, as `Tools.specialists/0` gives them
    * `:answer`, as `Whittle.Coordinator.answer/2`
    * `:decide`, which takes a request and gives a `Whittle.Coordinator.Decision`
    * `:ask`, the large model, as `Whittle.Decider.Generate` asks it, or nil
    * `:none`, the requests for none, and `:held`, what's never taught
    * `:casual`, everyday ways to ask each specialist, as `casual/0` gives them
    * `:say`, for progress
  """
  def build(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    specialists = Keyword.get_lazy(opts, :specialists, &Tools.specialists/0)
    held = Keyword.get_lazy(opts, :held, &held_out/0)
    plan = plan(specialists, held, opts)

    say.("Asking each specialist its #{length(plan.singles)} requests, as the orchestrator would…")
    ran = run(plan.singles, opts, say)

    {worded, ran} = worded(plan.singles, ran, Keyword.put(opts, :held, held), say)
    singles = plan.singles ++ worded

    convos =
      Enum.map(singles, &{:single, &1.text, [&1], false}) ++
        compounds(singles, plan.none, held) ++
        mixed(singles, held) ++
        Enum.map(plan.none, &{:none, &1, [], true})

    rows =
      for {kind, request, calls, large} <- convos,
          row = conversation(request, calls, large, ran, specialists),
          row != nil,
          do: %{row: row, kind: kind, valid: valid?(request)}

    clean!(rows, held)
    {:ok, %{rows: rows, counts: counts(rows, convos)}}
  end

  @doc """
  What would be asked, before anything is: each single as `%{text, model,
  tool}`, with the everyday ways to ask each (`:casual`), and the requests
  for none. Nothing in `held` is in either.
  """
  def plan(specialists, held, opts \\ []) do
    tools = Map.new(specialists, &{&1.model, &1.tool})

    claimed =
      for %{model: model} <- specialists, {:ok, m} <- [Models.find(model)], text <- requests(m), do: {tidy(text), model}

    # A request said for two specialists is left out, as the decider leaves it.
    singles =
      claimed
      |> Enum.filter(fn {text, _} -> taught?(text, held) end)
      |> Enum.group_by(fn {text, _} -> Generate.normal(text) end)
      |> Enum.flat_map(fn {_, same} ->
        case same |> Enum.map(&elem(&1, 1)) |> Enum.uniq() do
          [model] -> [{same |> hd() |> elem(0), model}]
          _ -> []
        end
      end)
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Enum.flat_map(fn {model, texts} ->
        texts |> Enum.sort_by(&hash/1) |> Enum.take(@per) |> Enum.map(&%{text: &1, model: model, tool: tools[model]})
      end)
      |> Enum.sort_by(&{&1.model, &1.text})

    singles = singles ++ casual(singles, tools, held, Keyword.get(opts, :casual, @casual))
    asked = MapSet.new(singles, &Generate.normal(&1.text))

    none =
      Keyword.get_lazy(opts, :none, fn -> nones(specialists) end)
      |> Enum.map(&tidy/1)
      |> Enum.filter(&taught?(&1, held))
      |> Enum.reject(&(Generate.normal(&1) in asked))
      |> Enum.uniq_by(&Generate.normal/1)
      |> Enum.sort_by(&hash/1)
      |> Enum.take(@none)

    %{singles: singles, none: none}
  end

  # Each specialist's everyday ways, but those already asked, or never taught.
  defp casual(singles, tools, held, casual) do
    seen = MapSet.new(singles, &Generate.normal(&1.text))

    for {model, texts} <- Enum.sort(casual),
        tool = tools[model],
        tool != nil,
        text <- Enum.map(texts, &tidy/1),
        Generate.normal(text) not in seen,
        taught?(text, held),
        uniq: true,
        do: %{text: text, model: model, tool: tool}
  end

  @doc "A model's own requests: its examples (but those for none), route examples, requests and tests.json."
  def requests(model) do
    examples = for [asked, did] when is_binary(asked) and did != "none" <- model["examples"] || [], do: asked
    route = get_in(model, ["route", "examples"]) || []
    examples ++ route ++ Models.requests(model["name"]) ++ tests(model)
  end

  # Its tests, read as Whittle.Reads.Train reads them: [request, answer], none for what isn't its.
  defp tests(%{"dir" => dir}),
    do:
      for([asked, said] when is_binary(asked) and said != "none" <- Models.read_json(Path.join(dir, "tests.json"), []), do: asked)

  defp tests(_), do: []

  @doc """
  The requests for none: the decider's (see `Whittle.Decider.Data.items/1`),
  but those it's scored on, and each specialist's examples that say none.
  """
  def nones(specialists) do
    decider = for %{label: "none", eval: false, text: text} <- Decider.Data.items(Decide.offered()), do: text

    own =
      for %{model: model} <- specialists,
          {:ok, m} <- [Models.find(model)],
          [asked, "none"] when is_binary(asked) <- m["examples"] || [],
          do: asked

    own ++ decider
  end

  @doc """
  What's never taught, as `Whittle.Decider.Generate.normal/1` compares it:
  every request the routing set is scored on (`Score.routing/0`) and every one
  in `priv/orchestrator/compound.json`, whichever models are added.
  """
  def held_out do
    routing = for {text, _} <- Score.routing(), do: text
    MapSet.new(routing ++ compound_requests(), &Generate.normal/1)
  end

  defp compound_requests do
    [Models.priv(), "orchestrator", "compound.json"]
    |> Path.join()
    |> File.read!()
    |> JSON.decode!()
    |> Map.fetch!("requests")
    |> Enum.map(& &1["request"])
  end

  # Not one the gate scores on, nor one the decider holds out, which may be scored on later.
  defp taught?(text, held), do: text != "" and Generate.normal(text) not in held and not Decider.Data.held_out?(text)

  @doc "Raises if a row's request is one that's never taught."
  def clean!(rows, held) do
    case Enum.find(rows, &(Generate.normal(request(&1.row)) in held)) do
      nil -> :ok
      %{row: row} -> raise "a request the orchestrator is scored on was about to be taught: #{request(row)}"
    end
  end

  @doc "A row's request: what the person said."
  def request(%{"messages" => messages}),
    do: Enum.find_value(messages, fn m -> if m["role"] == "user", do: m["content"] end)

  ## Asking the specialists

  # Each single asked once, by model and request, as the orchestrator asks it.
  defp run(singles, opts, say) do
    answer = opts[:answer] || (&Coordinator.answer/2)

    singles
    |> Enum.with_index(1)
    |> Map.new(fn {s, i} ->
      if rem(i, 25) == 0, do: say.("  #{i} of #{length(singles)}")
      ctx = [task: make_ref(), entry: :orchestrator, model: s.model, data: nil]
      {{s.model, s.text}, safely(fn -> answer.(s.text, ctx) end)}
    end)
  end

  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, _ -> {:error, "it stopped"}
  end

  ## Other wordings

  # Written by the large model for each specialist, labelled by Whittle's own decision, then asked as the rest.
  defp worded(singles, ran, opts, say) do
    case opts[:ask] do
      nil ->
        {[], ran}

      ask ->
        decide = opts[:decide] || fn r -> Coordinator.decide(r, entry: :run, sort: &Runner.sort/1) end
        say.("The large model writes other ways to say some, and Whittle decides each…")
        seen = MapSet.new(singles, &Generate.normal(&1.text))

        {worded, _} =
          singles
          |> Enum.group_by(&{&1.model, &1.tool})
          |> Enum.flat_map(fn {{model, tool}, of} ->
            for v <- written(Enum.take(of, 4), ask), do: %{text: v, model: model, tool: tool}
          end)
          |> Enum.reduce({[], seen}, fn w, {kept, seen} ->
            if keep?(w, kept, seen, opts[:held], decide),
              do: {kept ++ [w], MapSet.put(seen, Generate.normal(w.text))},
              else: {kept, seen}
          end)

        say.("  #{length(worded)} kept, as Whittle decided them")
        {worded, Map.merge(ran, run(worded, opts, say))}
    end
  end

  # Only the wording is the writer's: it's kept when Whittle's own decision, sure of it, is the same specialist.
  defp keep?(w, kept, seen, held, decide) do
    with false <- Generate.normal(w.text) in seen,
         true <- taught?(w.text, held),
         true <- Enum.count(kept, &(&1.model == w.model)) < @worded,
         %{model: model} = d when model == w.model <- safely(fn -> decide.(w.text) end) do
      Orchestrator.sure?(d)
    else
      _ -> false
    end
  end

  defp written(singles, ask) do
    listed = singles |> Enum.with_index(1) |> Enum.map_join("\n", fn {s, i} -> "#{i}. #{s.text}" end)

    prompt =
      "#{listed}\n\nFor each, write 3 other ways someone would type it, short and casual, some with a typo. " <>
        "Answer with a numbered list, one request to a line, and nothing else."

    case safely(fn -> ask.("You write test data: requests people type, one to a line, numbered.", prompt, :write) end) do
      {:ok, text} -> text |> Generate.numbered() |> Map.values() |> Enum.map(&tidy/1)
      _ -> []
    end
  end

  ## Compound requests

  # Made from singles, joined, each part asked of its own specialist; and singles with work for the large model.
  defp compounds(singles, none, held) do
    state = :rand.seed_s(:exsss, {11, 13, 17})
    singles = Enum.sort_by(singles, &{&1.model, &1.text})

    {two, state} = picks(singles, 2, @compound, state)
    {three, state} = picks(singles, 3, @three, state)
    {large, _} = with_large(singles, none, @with_large, state)

    (two ++ three)
    |> Enum.map(fn {parts, join} -> {:compound, joined(Enum.map(parts, & &1.text), join), parts, false} end)
    |> Kernel.++(Enum.map(large, fn {part, task, join} -> {:compound, joined([part.text, task], join), [part], true} end))
    |> Enum.reject(fn {_, text, _, _} -> Generate.normal(text) in held end)
    |> Enum.uniq_by(fn {_, text, _, _} -> Generate.normal(text) end)
  end

  # Two, or now and then three, different specialists in one request, as people join them.
  # Only short asks are joined: one that carries what it works on, such as
  # "Text: ...", reads as one request, not part of another.
  defp mixed(singles, held) do
    by = singles |> Enum.filter(&joinable?/1) |> Enum.sort_by(&{&1.model, &1.text}) |> Enum.group_by(& &1.model)
    models = by |> Map.keys() |> Enum.sort()

    if length(models) < 2 do
      []
    else
      {made, _} =
        Enum.map_reduce(1..@mixed, :rand.seed_s(:exsss, {19, 23, 29}), fn _, state ->
          {roll, state} = :rand.uniform_s(@mixed_three, state)
          n = if roll == 1 and length(models) >= 3, do: 3, else: 2
          {chosen, state} = some(models, n, state)
          {parts, state} = Enum.map_reduce(chosen, state, &one(by[&1], &2))
          {joins, state} = Enum.map_reduce(1..(n - 1), state, fn _, state -> one(@mixed_joins, state) end)
          {{:mixed, mixed_joined(Enum.map(parts, & &1.text), joins), parts, false}, state}
        end)

      made
      |> Enum.reject(fn {_, text, _, _} -> Generate.normal(text) in held end)
      |> Enum.uniq_by(fn {_, text, _, _} -> Generate.normal(text) end)
    end
  end

  defp joinable?(%{text: text}), do: length(String.split(text)) <= 12 and not String.contains?(text, [":", "\n", "\"", "“"])

  defp mixed_joined([first | rest], joins) do
    trim = &(&1 |> String.trim_trailing("?") |> String.trim_trailing("."))

    Enum.zip(rest, joins)
    |> Enum.reduce(trim.(first), fn {text, join}, acc -> acc <> join <> lower(trim.(text)) end)
  end

  defp picks(singles, _, _, state) when length(singles) < 2, do: {[], state}

  defp picks(singles, n, count, state) do
    Enum.map_reduce(1..count, state, fn _, state ->
      {parts, state} = some(singles, n, state)
      {join, state} = one(@joins, state)
      {{parts, join}, state}
    end)
  end

  defp with_large(singles, none, _, state) when singles == [] or none == [], do: {[], state}

  defp with_large(singles, none, count, state) do
    Enum.map_reduce(1..count, state, fn _, state ->
      {part, state} = one(singles, state)
      {task, state} = one(none, state)
      {join, state} = one(@joins, state)
      {{part, task, join}, state}
    end)
  end

  # `n` different requests, each of any specialist, so some ask one specialist twice.
  defp some(singles, n, state) do
    Enum.reduce(1..n, {[], state}, fn _, {got, state} ->
      {s, state} = one(singles -- got, state)
      {got ++ [s], state}
    end)
  end

  defp one(list, state) do
    {i, state} = :rand.uniform_s(length(list), state)
    {Enum.at(list, i - 1), state}
  end

  defp joined(texts, join) do
    texts
    |> Enum.map(&String.trim_trailing(&1, "?"))
    |> Enum.map(&String.trim_trailing(&1, "."))
    |> Enum.reduce(fn text, acc -> acc <> join <> lower(text) end)
  end

  defp lower(<<c::utf8, rest::binary>>), do: String.downcase(<<c::utf8>>) <> rest
  defp lower(text), do: text

  ## One conversation

  @doc """
  The row for `request`, with `calls` (`%{text, model, tool}` each) asked of
  their specialists, all at once, as the orchestrator does. `large` says a part
  is the large model's. Made by running the orchestrator, with what each
  specialist said in `ran`, by model and request. Nil when it doesn't end as
  its rules say it should.
  """
  def conversation(request, calls, large, ran, specialists) do
    results = Enum.map(calls, &ran[{&1.model, &1.text}])

    if Enum.any?(results, &is_nil/1) do
      nil
    else
      first = fn _ -> said(Enum.map(calls, &{&1.tool, %{"request" => &1.text}})) end
      last = fn messages -> final(request, results, large, messages) end
      replies = if(calls == [], do: [fn _ -> hand(request, []) end], else: [first, last])

      outcome =
        Orchestrator.run(request,
          specialists: specialists,
          chat: scripted(replies),
          answer: fn text, ctx -> ran[{ctx[:model], text}] end,
          memory: fn _ -> {:error, "memory isn't taught"} end,
          budget: 3_600_000
        )

      if outcome.kind == expected(results, large), do: Tools.row(ended(outcome.messages), outcome.tools)
    end
  end

  # The medium model's turns, each given what it's been sent so far.
  defp scripted(replies) do
    {:ok, left} = Agent.start_link(fn -> replies end)

    fn messages, _tools, _wait ->
      case Agent.get_and_update(left, fn
             [r | rest] -> {r, rest}
             [] -> {nil, []}
           end) do
        nil -> {:error, "nothing more to say"}
        reply -> reply.(messages)
      end
    end
  end

  # What the orchestrator ends with: an answer only when every part was checked.
  defp expected(results, large) do
    if not large and results != [] and Enum.all?(results, &checked?/1), do: :answer, else: :hand
  end

  defp checked?({:ok, %Result{proposal: nil, verified: true}}), do: true
  defp checked?(_), do: false

  # Its last turn: the answer, from what was checked, or the task and what was found for the large model.
  defp final(request, results, large, messages) do
    if expected(results, large) == :answer do
      {:ok, %{text: Enum.map_join(results, " ", fn {:ok, r} -> String.trim(r.text) end), calls: []}}
    else
      facts = for %{"role" => "tool", "content" => c} <- messages, not String.starts_with?(c, ["Failed: ", "Not called: "]), do: c
      hand(request, facts)
    end
  end

  defp hand(task, []), do: said([{"hand_to_large", %{"task" => task}}])
  defp hand(task, facts), do: said([{"hand_to_large", %{"task" => task, "facts" => facts}}])

  defp said(calls), do: {:ok, %{text: "", calls: Enum.map(calls, fn {name, args} -> %{name: name, arguments: args} end)}}

  # Ending with the model's last message: when a change stopped it, the tools it called.
  defp ended(messages) do
    messages |> Enum.reverse() |> Enum.drop_while(&(&1["role"] != "assistant")) |> Enum.reverse()
  end

  ## The rest

  defp counts(rows, convos) do
    by = Enum.frequencies_by(rows, & &1.kind)

    %{
      "single" => by[:single] || 0,
      "compound" => by[:compound] || 0,
      "mixed" => by[:mixed] || 0,
      "none" => by[:none] || 0,
      "answered" => Enum.count(rows, &(List.last(&1.row["messages"])["tool_calls"] == nil)),
      "valid" => Enum.count(rows, & &1.valid),
      "dropped" => length(convos) - length(rows)
    }
  end

  defp valid?(request), do: rem(:binary.first(:crypto.hash(:sha256, String.downcase(request))), @valid) == 0
  defp hash(text), do: :crypto.hash(:sha256, text)
  defp tidy(text), do: text |> String.split() |> Enum.join(" ")
end
