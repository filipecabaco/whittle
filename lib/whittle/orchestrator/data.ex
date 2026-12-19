defmodule Whittle.Orchestrator.Data do
  @moduledoc """
  What the orchestrator's adapter is taught from: whole conversations, each a
  row as `Whittle.Orchestrator.Tools.row/2` makes it. Each is made by running
  `Whittle.Orchestrator.run/2` itself with the medium model's turns written
  here, so a row is exactly what the model is asked with, and ends as the
  orchestrator's own rules say it must: at its calls, when every part was
  answered and only facts are asked, as Whittle then puts the answers
  together itself (`Whittle.Orchestrator.compose/2`) and the medium model
  isn't asked again; its answer when every fact was checked; else
  `hand_to_large` with what was found.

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
    * chained: a request whose sum needs what another specialist finds
      first, such as how long the battery lasts at 10% an hour: that
      specialist is asked, then maths with the sum in the numbers it gave
      (`chained/0`), so the orchestrator learns never to work a sum out itself

  Each specialist is asked in its own words where Whittle knows them: an
  everyday way to ask it is taught as the same ask in its words, and so is
  any request it fails on when those words are known, once the specialist
  answers them (`asks/2`).
    * none: the decider's requests for none, and a model's examples that say
      none, handed straight to the large model
    * worded: other ways to say a single, written by the large model. One is
      kept only when Whittle's own decision picks the same specialist, and
      then it's run as the rest are. What the writer says is never a label.
    * large: with two or more large models, requests only a large model
      does, each a long tool-heavy coding or agent task or a quick rewrite or
      short answer (`large_tasks/0`), handed on with `model`, the one that's
      right for it by the eval numbers (`Whittle.Large.Choice.pick/2`). Only
      those whose right one is known. Every other row hands on without
      `model`, as the default is right when nothing says otherwise. When
      the large model can be told how much to think first, the same
      requests are taught with `effort` too, even with one large model: the
      cheapest effort the evals say didn't lose accuracy for that model and
      kind (`Whittle.Large.EffortPick`), or, without evals at two efforts,
      the fixed guess (`efforts/0`), high for the long tool-heavy ones and
      none for the quick ones. Every other row leaves `effort` out, for the
      default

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
  alias Whittle.Large.{Choice, Effort, EffortPick}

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

  # Everyday ways to ask a specialist, by model, that its own examples don't say,
  # each with the same ask in the specialist's own words, as its examples put it.
  # Used only for the specialists offered: each is asked of its specialist both
  # ways, and the orchestrator is taught to ask in the specialist's words when
  # the specialist answers them (see `asks/2`), with what it really said.
  @casual %{
    "mac" => [
      {"is my laptop going to die soon", "how much battery is left"},
      {"how long till my battery dies", "how much charge is left"},
      {"am i about to run out of battery", "battery level"},
      {"is my mac running hot", "is my processor busy"},
      {"how much disk space have i got left", "how much disk space do I have"},
      {"is my laptop plugged in", "how much battery is left"}
    ],
    "timezone" => [
      {"is it late in tokyo", "what time is it in tokyo"},
      {"what's the time over in new york", "what time is it in new york"},
      {"is anyone awake in sydney right now", "what time is it in sydney"},
      {"is it morning in lima yet", "what time is it in lima"}
    ],
    "bluetooth" => [
      {"are my airpods dying", "how charged are my airpods"},
      {"is my mouse running low", "does my mouse need charging"},
      {"how much juice do my headphones have", "how charged are my headphones"}
    ],
    "docker" => [
      {"is postgres still up in docker", "what containers are up"},
      {"any containers stopped", "show me stopped containers as well"},
      {"what containers have i got going", "what containers are up"}
    ],
    "k8s" => [
      {"anything broken in the cluster", "what's crashing in the cluster"},
      {"are my pods ok", "list the pods"}
    ],
    "schedule" => [
      {"nudge me in an hour to stretch", "remind me to stretch in an hour"},
      {"ping me tomorrow morning about the invoice", "remind me tomorrow at 9am about the invoice"}
    ],
    "maths" => [
      {"split 84.50 three ways", "84.50 / 3"},
      {"whats a 15 percent tip on 42", "15% of 42"},
      {"how much is 60 with 20% knocked off", "60 - 20%"},
      {"is 98.6 f a fever in celsius", "98.6 fahrenheit in celsius"},
      {"how far is 10k in miles", "10 km to miles"}
    ]
  }

  # Requests whose sum needs what a specialist finds first: what to ask it, and the number to
  # divide the percentage it gives by, for maths. Each is `{request, model, ask, n}`.
  @chained for {request, model, ask} <- [
                 {"how long will my battery last if it drops {n}% an hour", "mac", "how much battery is left"},
                 {"my battery goes down {n}% every hour, how many hours have i got", "mac", "how much battery is left"},
                 {"at {n}% an hour, when does my laptop run out of charge", "mac", "how much battery is left"},
                 {"my airpods lose {n}% an hour, how long will they last", "bluetooth", "how charged are my airpods"},
                 {"my mouse drops {n}% a day, how many days until it's flat", "bluetooth", "how charged is my mouse"}
               ],
               n <- ["5", "8", "10", "12", "15", "20"],
               do: {String.replace(request, "{n}", n), model, ask, n}

  # Requests only a large model does, by what they need, for teaching which one to choose.
  # None is in `priv/orchestrator/large.json`, which is scored on.
  @large_tasks [
    {"tools", "clone the repo, find where the login session expires too early, fix it and add a test that shows it"},
    {"tools",
     "write a migration that splits the users table's name column in two, update every query that uses it, and run the tests"},
    {"tools", "go through the open pull requests, check out each one, run its tests and comment on the ones that fail"},
    {"tools", "convert the test suite from mocha to vitest, file by file, and fix the tests that break"},
    {"tools", "add rate limiting to every public endpoint, with tests, and update the API docs"},
    {"tools", "find why the nightly backup job fails, read its logs, patch the script and run it once to check"},
    {"tools", "scaffold a REST API for todos with a database, tests and a Dockerfile, then run it and call each route"},
    {"tools", "audit the codebase for SQL built from strings, rewrite each to use parameters, and test each one"},
    {"tools", "replace the hand-rolled logger with the standard one across the project and keep every test passing"},
    {"tools", "write a crawler for our docs site that checks every link, run it, and fix the broken ones in the markdown"},
    {"tools", "split the monolith's billing code into its own service, move its tests, and wire the calls between them"},
    {"tools", "set up linting and formatting for the repo, fix everything it flags, and add it to CI"},
    {"quick", "rewrite this so it sounds less stiff: please be advised that the meeting is moved"},
    {"quick", "give me a one-line summary of what a reverse proxy does"},
    {"quick", "shorten this tweet: we are so excited to announce that our new release is finally out today"},
    {"quick", "what's a good word for something that happens every two weeks"},
    {"quick", "make this commit message clearer: fixed stuff in the parser"},
    {"quick", "explain recursion to a ten year old in two sentences"},
    {"quick", "say this more politely: send me the report now"},
    {"quick", "what does idempotent mean, briefly"},
    {"quick", "turn this into a bullet: we moved the deploy to friday because of the holiday"},
    {"quick", "suggest a title for a blog post about our move to a new database"},
    {"quick", "is it affect or effect in: the change will ___ every user"},
    {"quick", "reword this error so a person understands it: ECONNREFUSED"}
  ]

  @doc """
  Requests only a large model does, each `{needs, request}`: `"tools"`, a long
  tool-heavy coding or agent task, or `"quick"`, a quick rewrite or short
  answer. Taught with the large model that's right for each, when there are
  two or more (see `Whittle.Large.Choice.pick/2`).
  """
  def large_tasks, do: @large_tasks

  @doc """
  How much the large model's told to think first for each kind of task it's
  taught with when the evals don't say: `%{needs => level}`
  (`Whittle.Large.EffortPick.guess/0`).
  """
  def efforts, do: EffortPick.guess()

  @doc """
  The large model right for each kind of task among `offered`, as
  `%{"offered" => names, "tools" => name, "quick" => name}`, what the rows
  taught with them depend on. Empty with fewer than two.
  """
  def choices([]), do: %{}

  def choices(offered),
    do: %{
      "offered" => Enum.map(offered, & &1.name),
      "tools" => Choice.pick("tools", offered),
      "quick" => Choice.pick("quick", offered)
    }

  @doc """
  The chained requests, each `{request, model, ask, n}`: `ask` is asked of
  `model`, and the percentage it gives divided by `n` is asked of maths.
  """
  def chained, do: @chained

  @doc """
  Everyday ways to ask each specialist, by model, each as `{casual, own}`:
  the same ask in the specialist's own words. Taught as its own requests are,
  with the orchestrator asking in `own` when the specialist answers it.
  """
  def casual, do: @casual

  @doc """
  Every row, as `%{rows: [%{row, kind, valid}], counts}`. `opts`, each a fake for tests:

    * `:specialists`, as `Tools.specialists/0` gives them
    * `:answer`, as `Whittle.Coordinator.answer/2`
    * `:decide`, which takes a request and gives a `Whittle.Coordinator.Decision`
    * `:ask`, the large model, as `Whittle.Decider.Generate` asks it, or nil
    * `:none`, the requests for none, and `:held`, what's never taught
    * `:large`, the large models offered, as `Whittle.Large.Choice.offered/1`
      gives them, and `:effort`, whether `hand_to_large` takes an effort, as
      `Whittle.Large.Effort.offered?/1` says
    * `:labels`, the model and effort right for each kind of large task, as
      `Whittle.Large.EffortPick.labels/2` gives them
    * `:casual`, everyday ways to ask each specialist, as `casual/0` gives them
    * `:say`, for progress
  """
  def build(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    specialists = Keyword.get_lazy(opts, :specialists, &Tools.specialists/0)
    held = Keyword.get_lazy(opts, :held, &held_out/0)
    offered = opts[:large] || Choice.offered()
    effort = Keyword.get_lazy(opts, :effort, fn -> Effort.offered?(offered) end)
    labels = opts[:labels] || EffortPick.labels(offered)
    # What hand_to_large's effort says, as the orchestrator is shown it in use.
    effort = if effort, do: EffortPick.said(labels) || true, else: false
    plan = plan(specialists, held, opts)

    say.("Asking each specialist its #{length(plan.singles)} requests, as the orchestrator would…")
    ran = run(plan.singles ++ own(plan.singles), opts, say)

    {worded, ran} = worded(plan.singles, ran, Keyword.put(opts, :held, held), say)
    singles = asks(plan.singles ++ worded, ran)

    convos =
      Enum.map(singles, &{:single, &1.text, [&1], false}) ++
        compounds(singles, plan.none, held) ++
        mixed(singles, held) ++
        Enum.map(plan.none, &{:none, &1, [], true}) ++
        large_rows(labels, held, effort)

    rows =
      for convo <- convos,
          {kind, request, calls, large, model, level} = with_model(convo),
          {row, composed} <- [
            conversation(request, calls, large, ran, specialists,
              with: :composed,
              large: offered,
              model: model,
              effort: effort,
              level: level
            )
          ],
          row != nil,
          do: %{row: row, kind: kind, valid: valid?(request), composed: composed}

    {chains, ran} = chains(specialists, held, ran, opts, say)

    chain_rows =
      for c <- chains,
          {row, composed} <- [chain(c, ran, specialists, offered, effort)],
          row != nil,
          do: %{row: row, kind: :chained, valid: valid?(c.text), composed: composed}

    rows = rows ++ chain_rows

    clean!(rows, held)
    {:ok, %{rows: rows, counts: Map.put(counts(rows, convos), "chained", length(chain_rows))}}
  end

  @doc """
  What would be asked, before anything is: each single as `%{text, model,
  tool}`, with the everyday ways to ask each (`:casual`), each also with
  `own`, the same ask in the specialist's words, and the requests for none.
  Nothing in `held` is in either, nor is any `own`.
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

    for {model, said} <- Enum.sort(casual),
        tool = tools[model],
        tool != nil,
        {text, own} <- Enum.map(said, &pair/1),
        Generate.normal(text) not in seen,
        taught?(text, held),
        uniq: true,
        do: %{text: text, model: model, tool: tool, casual: true, own: if(own && taught?(own, held), do: own)}
  end

  defp pair({text, own}), do: {tidy(text), tidy(own)}
  defp pair(text), do: {tidy(text), nil}

  # The same asks in each specialist's own words, to be asked too.
  defp own(singles), do: for(%{own: own} = s when is_binary(own) <- singles, do: %{s | text: own})

  @doc """
  Each single with `ask`, what the orchestrator is taught to ask its
  specialist: the request as it was said, or the same ask in the
  specialist's own words (`own`) when the specialist answers that, and
  either the request was an everyday way to say it, or the specialist
  failed on it. Which it is is decided from what the specialist really
  said, in `ran`, never by a model.
  """
  def asks(singles, ran) do
    for s <- singles do
      own = s[:own]
      answered? = &match?({:ok, %Result{}}, ran[{s.model, &1}])

      ask =
        if is_binary(own) and answered?.(own) and (s[:casual] == true or not answered?.(s.text)),
          do: own,
          else: s.text

      Map.put(s, :ask, ask)
    end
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
  in `priv/orchestrator/compound.json`, `parts.json` and `large.json`, whichever models are added.
  """
  def held_out do
    routing = for {text, _} <- Score.routing(), do: text
    MapSet.new(routing ++ compound_requests(), &Generate.normal/1)
  end

  defp compound_requests do
    for file <- ["compound.json", "parts.json", "large.json"],
        row <- [Models.priv(), "orchestrator", file] |> Path.join() |> File.read!() |> JSON.decode!() |> Map.fetch!("requests"),
        do: row["request"]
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

  # The large rows say which large model takes them, and how much it thinks first; the rest leave both to the default.
  defp with_model({kind, request, calls, large}), do: {kind, request, calls, large, nil, nil}
  defp with_model(convo), do: convo

  # Those whose right large model is known, handed straight to it, or whose effort is, when it's offered.
  defp large_rows(labels, held, effort) do
    for {needs, text} <- @large_tasks,
        {model, level} = {labels[needs]["model"], if(effort, do: labels[needs]["effort"])},
        model != nil or level != nil,
        taught?(text, held),
        do: {:large, text, [], true, model, level}
  end

  ## One conversation

  @doc """
  The row for `request`, with `calls` (`%{text, model, tool}` each, and
  `ask`, what the specialist is asked, if not `text`) asked of their
  specialists, all at once, as the orchestrator does. `large` says a part is
  the large model's. Made by running the orchestrator, with what each
  specialist said in `ran`, by model and request. Nil when it doesn't end as
  its rules say it should. With `with: :composed` in `opts`, it's
  `{row, composed}`: whether Whittle put the answer together itself, so the
  row ends at the medium model's calls. `:large` in `opts` is the large
  models offered (none, unless said), and `:model` the one it's handed to,
  when that's known; else it's handed on without saying, to the default.
  `:effort` says whether `hand_to_large` takes an effort, true, or what it
  says of it (`Whittle.Large.EffortPick.said/1`), and `:level` the one it's
  handed on with, if any.
  """
  def conversation(request, calls, large, ran, specialists, opts \\ []) do
    calls = Enum.map(calls, &Map.put_new(&1, :ask, &1.text))
    results = Enum.map(calls, &ran[{&1.model, &1.ask}])
    expected = if Enum.any?(results, &is_nil/1), do: nil, else: expected(request, calls, results, large, specialists)
    model = Choice.chosen(opts[:model], opts[:large] || [])
    offered? = opts[:effort] == true or is_binary(opts[:effort])
    level = if offered? and Effort.level?(opts[:level]), do: opts[:level]
    said = if is_binary(opts[:effort]), do: opts[:effort]
    how = %{offered: opts[:large] || [], model: model, effort: offered?, said: said, level: level}
    row = if expected, do: conversed(request, calls, results, expected, ran, specialists, how)
    if opts[:with] == :composed, do: {row, expected == :composed}, else: row
  end

  defp conversed(request, calls, results, expected, ran, specialists, how) do
    first = fn _ -> said(Enum.map(calls, &{&1.tool, %{"request" => &1.ask}})) end
    last = fn messages -> final(request, results, expected, messages, how) end
    replies = if(calls == [], do: [fn _ -> hand(request, [], how) end], else: [first, last])

    outcome =
      Orchestrator.run(request,
        specialists: specialists,
        large: how.offered,
        effort: how.effort,
        effort_said: how.said,
        chat: scripted(replies),
        answer: fn text, ctx -> ran[{ctx[:model], text}] end,
        memory: fn _ -> {:error, "memory isn't taught"} end,
        budget: 3_600_000
      )

    ended = if outcome.composed, do: :composed, else: outcome.kind
    if ended == expected, do: Tools.row(ended(outcome.messages), outcome.tools)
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

  # What the orchestrator ends with, as its rules say: put together by Whittle
  # when every part was answered and only facts are asked for (see
  # `Orchestrator.compose/2`), the medium model's answer when every part was
  # checked, and otherwise handed on.
  defp expected(request, calls, results, large, specialists) do
    cond do
      large or results == [] -> :hand
      not Enum.all?(results, &match?({:ok, %Result{proposal: nil}}, &1)) -> :hand
      Orchestrator.compose(request, facts(calls, results, specialists)) -> :composed
      Enum.all?(results, &checked?/1) -> :answer
      true -> :hand
    end
  end

  defp facts(calls, results, specialists) do
    looks = for sp <- specialists, Orchestrator.looks?(sp), into: MapSet.new(), do: sp.tool

    for {c, {:ok, r}} <- Enum.zip(calls, results) do
      %{
        model: r.by || c.model,
        request: c.ask,
        text: r.text,
        verified: r.verified == true,
        kind: :specialist,
        looked: c.tool in looks
      }
    end
  end

  defp checked?({:ok, %Result{proposal: nil, verified: true}}), do: true
  defp checked?(_), do: false

  # Its last turn: the answer, from what was checked, or the task and what was found for the large model.
  defp final(request, results, expected, messages, how \\ %{}) do
    if expected == :answer do
      {:ok, %{text: Enum.map_join(results, " ", fn {:ok, r} -> String.trim(r.text) end), calls: []}}
    else
      facts = for %{"role" => "tool", "content" => c} <- messages, not String.starts_with?(c, ["Failed: ", "Not called: "]), do: c
      hand(request, facts, how)
    end
  end

  defp hand(task, facts, how) do
    args =
      [{"task", task}, {"facts", if(facts != [], do: facts)}, {"model", how[:model]}, {"effort", how[:level]}]
      |> Enum.reject(&is_nil(elem(&1, 1)))
      |> Map.new()

    said([{"hand_to_large", args}])
  end

  defp said(calls), do: {:ok, %{text: "", calls: Enum.map(calls, fn {name, args} -> %{name: name, arguments: args} end)}}

  # Ending with the model's last message: when a change stopped it, the tools it called.
  defp ended(messages) do
    messages |> Enum.reverse() |> Enum.drop_while(&(&1["role"] != "assistant")) |> Enum.reverse()
  end

  ## Chained: a specialist, then maths with what it found

  # Those whose specialists are both offered, with what each is asked: the first as it's
  # written, and maths the sum, from the percentage the first gave.
  defp chains(specialists, held, ran, opts, say) do
    tools = Map.new(specialists, &{&1.model, &1.tool})

    chains =
      for {text, model, ask, n} <- Keyword.get(opts, :chained, @chained),
          tools[model] != nil and tools["maths"] != nil,
          taught?(text, held),
          do: %{text: text, first: %{text: ask, model: model, tool: tools[model]}, n: n, maths: tools["maths"]}

    if chains == [] do
      {[], ran}
    else
      say.("Asking the specialists that chained requests need first…")
      firsts = chains |> Enum.map(& &1.first) |> Enum.uniq() |> Enum.reject(&Map.has_key?(ran, {&1.model, &1.text}))
      ran = Map.merge(ran, run(firsts, opts, say))

      chains =
        for c <- chains,
            {:ok, %Result{proposal: nil, text: said}} <- [ran[{c.first.model, c.first.text}]],
            [_, pct] <- [Regex.run(~r/(\d+(?:\.\d+)?)\s*%/, said)],
            do: Map.put(c, :second, %{text: "#{pct} / #{c.n}", model: "maths", tool: c.maths})

      seconds = chains |> Enum.map(& &1.second) |> Enum.uniq() |> Enum.reject(&Map.has_key?(ran, {&1.model, &1.text}))
      {chains, Map.merge(ran, run(seconds, opts, say))}
    end
  end

  # Its row: the first specialist called, then maths, then the answer, when both were checked.
  defp chain(%{text: request, first: first, second: second}, ran, specialists, offered, effort) do
    results = [ran[{first.model, first.text}], ran[{second.model, second.text}]]

    if not Enum.all?(results, &checked?/1) do
      {nil, false}
    else
      replies = [
        fn _ -> said([{first.tool, %{"request" => first.text}}]) end,
        fn _ -> said([{second.tool, %{"request" => second.text}}]) end,
        fn messages -> final(request, results, :answer, messages) end
      ]

      outcome =
        Orchestrator.run(request,
          specialists: specialists,
          large: offered,
          effort: effort != false,
          effort_said: if(is_binary(effort), do: effort),
          chat: scripted(replies),
          answer: fn text, ctx -> ran[{ctx[:model], text}] end,
          memory: fn _ -> {:error, "memory isn't taught"} end,
          budget: 3_600_000
        )

      # Only one that asked maths: put together from the first alone, it'd teach leaving the sum out.
      # Put together by Whittle once maths answered, it ends at the medium model's calls.
      if Enum.any?(outcome.steps, &(&1.tool == second.tool)) and outcome.kind == :answer,
        do: {Tools.row(ended(outcome.messages), outcome.tools), outcome.composed},
        else: {nil, false}
    end
  end

  ## The rest

  defp counts(rows, convos) do
    by = Enum.frequencies_by(rows, & &1.kind)

    %{
      "single" => by[:single] || 0,
      "compound" => by[:compound] || 0,
      "mixed" => by[:mixed] || 0,
      "none" => by[:none] || 0,
      "large" => by[:large] || 0,
      "answered" => Enum.count(rows, &(List.last(&1.row["messages"])["tool_calls"] == nil)),
      "composed" => Enum.count(rows, &(&1[:composed] == true)),
      "valid" => Enum.count(rows, & &1.valid),
      "dropped" => length(convos) - length(rows)
    }
  end

  defp valid?(request), do: rem(:binary.first(:crypto.hash(:sha256, String.downcase(request))), @valid) == 0
  defp hash(text), do: :crypto.hash(:sha256, text)
  defp tidy(text), do: text |> String.split() |> Enum.join(" ")
end
