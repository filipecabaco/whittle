defmodule Whittle.Orchestrator do
  @moduledoc """
  For what the decision isn't sure of: the medium model, given the request
  and a tool for each specialist, asks the ones that fit, then answers from
  what they said, if a program checked all of it, or hands the task to the
  large model with the facts it found, such as
  "time in Helsinki: It's 13:30 (timezone, checked)".

  It's off until the person runs `whittle orchestrator on`. Then it's asked
  only when `Whittle.Coordinator.decide/2` isn't sure: not for a rule, a
  learned rule or the sorting model, nor a model named, unless
  the request also asks what that model doesn't take (see `Whittle.Asks`).

  It never runs a change: a specialist is asked as `Whittle.Coordinator.answer/2`
  asks it, so its checks and ladder apply, and a command that would change
  something, or go online, comes back unrun, and the task goes to the large
  model, saying so. At most 6 tools are called, in about 20 seconds; an
  unknown tool, or arguments its schema doesn't allow, count as a failure,
  and any doubt hands it on. A specialist that failed may be asked once more,
  in other words; one that failed twice isn't asked again. Each step is noted
  on the task's `Whittle.Coordinator.Trail`, with how long it took.

  When every part of the request was answered by a specialist, none failed,
  and the request doesn't ask for more than the facts (`Whittle.Asks.judgement?/1`),
  Whittle composes the answer itself, with no model: each specialist's answer
  under the part it answers, labelled checked or not (see `compose/2`). An
  unchecked answer is composed only from a specialist that ran a command and
  says what it found (`cli` and `tool` kinds), whose doubt is only whether it
  ran the right one, which the label "asked: ..." shows; a model's own
  unchecked words aren't.

  When `Whittle.Identify` is on, the specialist each part of a request plainly
  needs is asked first, all at once, and the medium model is shown what they
  found as if it had asked them, so it only fills the gaps; when that answers
  every part, Whittle composes the answer without asking the medium model at
  all. Those steps are marked `first`.

  With two or more large models, `hand_to_large` also takes which one, by
  name, each described by what its recipe is for and its eval numbers (see
  `Whittle.Large.Choice`). Left out, or naming one that isn't offered, it's
  the default. The one chosen is the outcome's `large`. Whoever runs it only
  offers the choice where the default would have been used: never over a
  model someone named, nor partway through a conversation.

  When the large model can be told how much to think first, `hand_to_large`
  also takes `effort`, on `Whittle.Large.Effort`'s scale: the outcome's
  `effort`, sent as the model takes it. Left out, or not on the scale, it's
  the model's default. It isn't offered where someone said how much already,
  such as a `/v1` client's `reasoning_effort` or `whittle run --effort`.

  The model, its tools and what it's told are in `Whittle.Orchestrator.Tools`,
  and its server in `Whittle.Orchestrator.Server`.
  """
  alias Whittle.{Asks, Capabilities, Coordinator, Identify, MCP, Models, Stats}
  alias Whittle.Large.{Choice, Effort, EffortPick}
  alias Whittle.Coordinator.{Result, Trail}
  alias Whittle.Orchestrator.{Schema, Server, Split, Tools}

  @sure [:rule, :learned, :sort, :named]
  # Three parts, each asked once more if it failed the first time.
  @most_calls 6
  # Specialists that run a command and say what it found.
  @looks ["cli", "tool"]
  @budget 20_000

  defmodule Outcome do
    @moduledoc """
    How it went: `kind` is `:answer`, with its `text`, or `:hand`, with the
    `task` for the large model and `why`. `facts` are what specialists and
    the memory said, `steps` each step, and `messages` the whole conversation
    with the medium model, with the `tools` it was offered, as it's trained on.
    `request` is what the person asked. `composed` is true when Whittle
    composed the answer from what specialists said, with no model.
    `skipped` is each specialist identified for a part that wasn't asked
    first, as `{model, part, why}` (see `Whittle.Identify.prefetch/3`).
    `large` is the large model the medium model chose to hand it to, by name,
    or nil for the default, and `effort` how much it said that model should
    think first, or nil for its default. `jobs` is what it's split into, an
    agent each, or `[]` when one large model does it all (see
    `Whittle.Orchestrator.Split`).
    """
    defstruct kind: :hand,
              request: nil,
              text: nil,
              task: nil,
              why: nil,
              composed: false,
              facts: [],
              steps: [],
              messages: [],
              tools: [],
              skipped: [],
              large: nil,
              effort: nil,
              jobs: []
  end

  ## The setting

  @doc "Whether it's on, as the person said with `whittle orchestrator on`."
  def on?, do: Models.read_json(settings(), %{})["orchestrator"] == true

  @doc "Turns it on or off."
  def set(on?) do
    Models.write_json(settings(), Map.put(Models.read_json(settings(), %{}), "orchestrator", on?))
    {:ok, said()}
  end

  @doc "Whether it's on, for someone to read."
  def said do
    said =
      if on?(),
        do:
          "When Whittle isn't sure which small model a request is for, the medium model asks the specialists that fit, then answers from what was checked or hands the task to the large model with the facts. To stop that: whittle orchestrator off",
        else:
          "Whittle picks one model for each request. To have the medium model ask several specialists when it isn't sure, and hand the large model what they found: whittle orchestrator on"

    if e = effort_said(), do: said <> "\n" <> e, else: said
  end

  @doc """
  Where how much the large model thinks first, as the orchestrator's taught
  it, comes from, in a line: the evals, at which efforts, or the fixed guess
  (`Whittle.Large.EffortPick`). Nil when it can't be told.
  """
  def effort_said do
    large = Choice.offered()

    if Effort.offered?(large),
      do: "How much the large model thinks first, as it's taught: " <> EffortPick.source(EffortPick.labels(large)) <> "."
  end

  defp settings, do: Path.join(Models.home(), "orchestrator.json")

  @doc """
  Whether `decision` is sure: a rule, a learned rule, the sorting
  model, or a model named, that leaves nothing else the request asks (its
  `also`, as `Whittle.Asks.also/3` finds it).
  """
  def sure?(%{model: model, source: source} = d), do: is_binary(model) and source in @sure and Map.get(d, :also, []) == []

  @doc """
  Whether a specialist, as `Whittle.Orchestrator.Tools.specialists/0` gives it,
  runs a command and says what it found, so its unchecked answer may be put
  together with others (see `compose/2`): its doubt is only whether it ran
  the right command.
  """
  def looks?(specialist), do: specialist[:kind] in @looks

  @doc "Whether it takes a request with this `decision`: it's on, and the decision isn't sure."
  def takes?(decision), do: on?() and not sure?(decision)

  ## Running it

  @doc """
  Runs it for `request`, and returns an `Outcome`. `ctx`:

    * `:task`, the task's id for `Whittle.Coordinator`, and `:entry`
    * `:data`, what the request is about
    * `:coordinator`, more for `Whittle.Coordinator.answer/2`
    * `:on_step`, given each step as it's done, to show it
    * `:large`, the large models it may choose between, as
      `Whittle.Large.Choice.offered/1` gives them: those installed, when
      there are two or more, unless said. `[]` offers no choice
    * `:effort`, whether it may say how much the large model thinks first:
      unless said, when any it may hand to can be told
      (`Whittle.Large.Effort.offered?/1`), and `:effort_said`, what it's
      told of it: unless said, what the evals say
      (`Whittle.Large.EffortPick.said/1`), else nil for the usual wording
    * `:agents`, true where what's handed on may be split between agents, as
      the large model has tools there (`Whittle.Orchestrator.Split`), or a
      function in place of `Whittle.Orchestrator.Split.of/2`, for tests
    * `:chat`, `:answer`, `:memory` and `:specialists`, in place of the medium
      model, `Whittle.Coordinator.answer/2`, the memory and those offered,
      and `:budget`, in ms, for tests
  """
  def run(request, ctx \\ []) do
    # Noted as a request, or as how the one it's in was answered (see `Whittle.Stats`).
    via = if ctx[:entry] == :serve, do: :v1, else: ctx[:entry] || :unknown
    Stats.request(via, request, [stats: ctx[:stats], outcome: &noted/1], fn -> running(request, ctx) end)
  end

  defp noted(%Outcome{} = o) do
    %{
      outcome:
        cond do
          o.composed -> "composed"
          o.kind == :answer -> "answered"
          true -> "handed"
        end,
      model: "orchestrator",
      size: "medium",
      verified: o.kind == :answer and o.facts != [] and Enum.all?(o.facts, & &1.verified),
      why: o.why,
      steps: Enum.flat_map(o.steps, &(thought(&1) ++ [noted_step(&1)]))
    }
  end

  defp noted(_), do: nil

  defp thought(%{thought: ms} = st) when ms >= 50,
    do: [%{kind: "think", model: "orchestrator", size: "medium", outcome: nil, ms: ms, at: st.at - ms}]

  defp thought(_), do: []

  defp noted_step(st) do
    %{
      kind:
        case st.tool do
          nil -> "orchestrator"
          "hand_to_large" -> "hand"
          "memory_search" -> "memory"
          _ -> "specialist"
        end,
      model: st.model || if(st.tool in [nil, "hand_to_large"], do: "orchestrator", else: st.tool),
      size: st[:size] || if(st.tool in [nil, "hand_to_large"], do: "medium"),
      outcome: st.outcome,
      checked: st.outcome == :passed,
      ms: st.ms,
      at: st.at,
      error: if(st.outcome == :error, do: st.said)
    }
  end

  defp running(request, ctx) do
    specialists = Keyword.get_lazy(ctx, :specialists, &Tools.specialists/0)
    large = Keyword.get_lazy(ctx, :large, fn -> Choice.offered() end)
    effort = Keyword.get_lazy(ctx, :effort, fn -> Effort.offered?(large) end)
    said = if effort, do: Keyword.get_lazy(ctx, :effort_said, fn -> EffortPick.said(EffortPick.labels(large)) end)

    %{"messages" => messages, "tools" => tools} =
      Tools.render(request, specialists: specialists, data: ctx[:data], large: large, effort: effort, effort_said: said)

    s = %{
      request: request,
      ctx: ctx,
      started: now(),
      tools: tools,
      large: large,
      effort: effort,
      schemas: Tools.schemas(tools),
      models: Map.new(specialists, &{&1.tool, &1.model}),
      looks: for(%{tool: t} = sp <- specialists, looks?(sp), into: MapSet.new(), do: t),
      messages: messages,
      calls: 0,
      failed: %{},
      facts: [],
      steps: [],
      skipped: [],
      doubt: nil
    }

    s = first(s, specialists)

    cond do
      s.facts == [] ->
        turn(s)

      # A change isn't run, so it's handed on saying so, as when the medium model asks for one.
      p = Enum.find(s.facts, &(&1[:kind] == :proposal)) ->
        hand(s, nil, "#{p.model} would change something or go online, which isn't run here")

      # Once every part is answered, Whittle answers from what was found, and the medium model isn't asked.
      true ->
        called(s, [])
    end
  end

  # What the specialists each part plainly needs found, asked before the medium
  # model is (see `Whittle.Identify.prefetch/3`), shown to it as if it had
  # called them, so it only fills the gaps. Only when something was
  # identified: given as `:identified`, or found now when that's on.
  defp first(s, specialists) do
    case identified(s.request, s.ctx) do
      %Identify{models: [_ | _]} = id ->
        {facts, skipped} = Identify.prefetch(id, specialists, s.ctx)
        s = %{s | skipped: skipped}

        case facts do
          [] ->
            s

          facts ->
            calls =
              for {f, i} <- Enum.with_index(facts), do: %{id: "first-#{i}", name: f.tool, arguments: %{"request" => f.request}}

            s = %{s | messages: s.messages ++ [Tools.assistant("", calls)]}

            Enum.zip(facts, calls)
            |> Enum.reduce(s, fn {f, c}, s ->
              said = Tools.fact(f)

              step = %{
                tool: f.tool,
                args: c.arguments,
                model: f.model,
                size: f[:size],
                outcome:
                  cond do
                    f.kind == :proposal -> :proposed
                    f.verified -> :passed
                    true -> :unverified
                  end,
                said: said,
                ms: f.ms,
                at: f[:at] || now() - f.ms,
                first: true
              }

              s |> found(Map.drop(f, [:tool, :ms, :at])) |> step(step) |> answered(c, said)
            end)
        end

      _ ->
        s
    end
  end

  defp identified(request, ctx) do
    case ctx[:identified] do
      %Identify{} = id ->
        id

      false ->
        nil

      _ ->
        if Identify.on?() and Identify.several?(request), do: Identify.recent(request) || Identify.of(request, sort: ctx[:sort])
    end
  end

  defp turn(s) do
    # An app may give its own model and time (the iPhone's, which has no mlx_lm server).
    left = (s.ctx[:budget] || Application.get_env(:whittle, :orchestrator_budget, @budget)) - (now() - s.started)
    chat = s.ctx[:chat] || Application.get_env(:whittle, :orchestrator_chat) || (&Server.chat/3)
    at = now()

    if left <= 0 do
      hand(s, nil, "it ran out of time")
    else
      case safely(fn -> chat.(s.messages, s.tools, left) end) do
        {:ok, %{calls: [_ | _] = calls} = said} ->
          calls = Enum.with_index(calls, fn c, i -> Map.put(c, :id, c[:id] || "call-#{length(s.steps)}-#{i}") end)
          s = %{s | messages: s.messages ++ [Tools.assistant(said[:text], Enum.map(calls, &shown/1))]}
          called(Map.put(s, :thought, now() - at), calls)

        {:ok, %{text: text}} ->
          s = %{s | messages: s.messages ++ [Tools.assistant(text, [])]}
          finish(s, text, now() - at)

        {:error, why} ->
          s
          |> step(%{tool: nil, outcome: :error, said: "the medium model couldn't answer: #{why}", ms: now() - at})
          |> hand(nil, why)
      end
    end
  end

  # Arguments that weren't JSON are shown to the model as nothing.
  defp shown(%{arguments: {:bad, _}} = c), do: %{c | arguments: %{}}
  defp shown(c), do: c

  # Once every part is answered, Whittle answers from what was found, and the medium model isn't asked again.
  defp called(s, []) do
    case composed(s) do
      nil -> turn(s)
      s -> s
    end
  end

  defp called(s, [%{name: "hand_to_large"} = c | _]) do
    {c, unknown} = unchosen(c, s.large)
    c = unthought(c, s.effort)

    case args(c, s) do
      {:ok, args} ->
        large = Choice.chosen(args["model"], s.large)
        effort = args["effort"]

        s
        |> step(%{tool: "hand_to_large", args: args, outcome: :handed, ms: 0, large: large, unknown: unknown, effort: effort})
        |> hand(args["task"], nil, large, effort)

      {:error, why} ->
        s |> step(%{tool: "hand_to_large", outcome: :error, said: why, ms: 0}) |> hand(nil, why)
    end
  end

  defp called(%{calls: n} = s, _) when n >= @most_calls, do: hand(s, nil, "it asked for more than #{@most_calls} tools")

  defp called(s, [c | rest]) do
    if Map.get(s.failed, c.name, 0) >= 2, do: twice(s, c, rest), else: calling(s, c, rest)
  end

  # A large model it named that isn't offered is left out, so it's the default, and that's said.
  defp unchosen(%{arguments: %{"model" => name} = args} = c, large) do
    if Choice.chosen(name, large),
      do: {c, nil},
      else: {%{c | arguments: Map.delete(args, "model")}, name |> to_string() |> String.slice(0, 40)}
  end

  defp unchosen(c, _), do: {c, nil}

  # An effort that isn't on the scale, or wasn't offered, is left out, so it's the model's default.
  defp unthought(%{arguments: %{"effort" => level} = args} = c, offered) do
    if offered and Effort.level?(level), do: c, else: %{c | arguments: Map.delete(args, "effort")}
  end

  defp unthought(c, _), do: c

  defp twice(s, c, rest) do
    why = "#{c.name} failed twice already, so it isn't asked again"
    s = step(s, %{tool: c.name, outcome: :error, said: why, ms: 0})
    called(answered(s, c, "Not called: #{why}"), rest)
  end

  defp calling(s, c, rest) do
    at = now()
    s = %{s | calls: s.calls + 1}

    case args(c, s) do
      {:ok, args} ->
        case ran(c.name, args, s) do
          {:proposed, fact, said} ->
            s
            |> found(fact)
            |> step(%{tool: c.name, args: args, model: fact.model, outcome: :proposed, said: said, ms: now() - at})
            |> hand(nil, "#{fact.model} would change something or go online, which isn't run here")

          {:ok, fact, said} ->
            outcome = if fact.verified, do: :passed, else: :unverified
            step = %{tool: c.name, args: args, model: fact.model, size: fact[:size], outcome: outcome, said: said, ms: now() - at}
            s = s |> found(fact) |> step(step)
            called(answered(s, c, said), rest)

          {:error, model, why} ->
            s = s |> step(%{tool: c.name, args: args, model: model, outcome: :error, said: why, ms: now() - at})
            s = %{s | failed: Map.update(s.failed, c.name, 1, &(&1 + 1))}
            called(answered(s, c, "Failed: #{why}#{again(s, c.name)}"), rest)
        end

      {:error, why} ->
        s = step(s, %{tool: c.name, outcome: :error, said: why, ms: now() - at})
        called(answered(s, c, "Not called: #{why}"), rest)
    end
  end

  defp answered(s, c, said), do: %{s | messages: s.messages ++ [Tools.result(c.id, c.name, said)]}

  # What a specialist that failed once may be asked again with.
  defp again(s, tool), do: if(s.failed[tool] == 1, do: " You may ask it once more, in its own words.", else: "")

  # Checked against the tool's schema first.
  defp args(%{name: name, arguments: args}, s) do
    cond do
      not is_map_key(s.schemas, name) -> {:error, "there's no tool called #{String.slice(to_string(name), 0, 40)}"}
      match?({:bad, _}, args) -> {:error, "its arguments aren't JSON"}
      true -> with :ok <- Schema.check(args, s.schemas[name]), do: {:ok, args}
    end
  end

  defp ran("memory_search", args, s) do
    memory = s.ctx[:memory] || (&MCP.Memory.call("memory_search", &1, "whittle orchestrator"))
    args = Map.update(args, "limit", 5, &min(&1, 5))

    case safely(fn -> memory.(args) end) do
      %{isError: false, content: [%{text: text} | _]} ->
        {:ok, %{model: "memory", request: args["query"], text: text, verified: false, kind: :memory}, text}

      %{content: [%{text: why} | _]} ->
        {:error, "memory", why}

      {:error, why} ->
        {:error, "memory", why}
    end
  end

  defp ran(tool, args, s) do
    model = s.models[tool]
    request = args["request"]
    data = args["data"]

    if MCP.fits?(request, data) do
      answer = s.ctx[:answer] || (&Coordinator.answer/2)
      # Each is a step of this request, not one of its own (see `Whittle.Stats`).
      ctx =
        [task: s.ctx[:task], entry: s.ctx[:entry] || :orchestrator, model: model, data: data, stats: false] ++
          (s.ctx[:coordinator] || [])

      case safely(fn -> answer.(request, ctx) end) do
        {:ok, %Result{proposal: nil} = r} ->
          fact = %{
            model: r.by || model,
            request: request,
            text: r.text,
            verified: r.verified == true,
            size: r.size,
            kind: :specialist,
            looked: tool in s.looks,
            how: r.how
          }

          {:ok, fact, Tools.fact(fact)}

        {:ok, %Result{} = r} ->
          fact = %{model: r.by || model, request: request, text: r.text, verified: false, kind: :proposal}
          {:proposed, fact, Tools.fact(fact)}

        {:escalate, _, why} ->
          {:error, model, why}

        {:error, why} ->
          {:error, model, why}
      end
    else
      {:error, model, "that's too much for a specialist"}
    end
  end

  # What it found. Anything a program didn't check is a doubt.
  defp found(s, fact) do
    doubt = s.doubt || if(!fact.verified, do: "#{fact.model}'s answer wasn't checked")
    %{s | facts: s.facts ++ [fact], doubt: doubt}
  end

  # It answers only from what was checked, and only once something was.
  defp finish(s, text, ms) do
    failed = failed(s.steps)

    cond do
      String.trim(text || "") == "" ->
        hand(s, nil, "the medium model said nothing")

      s.facts == [] ->
        hand(s, nil, "nothing was checked, so the medium model's own answer isn't used")

      failed ->
        hand(s, nil, "a step failed: #{failed.said}")

      s.doubt ->
        hand(s, nil, s.doubt)

      true ->
        done(step(s, %{tool: nil, outcome: :answered, said: text, ms: ms}), %Outcome{kind: :answer, text: String.trim(text)})
    end
  end

  # What every part was answered by is composed, even when the medium model would hand it on.
  defp hand(s, task, why, large \\ nil, effort \\ nil) do
    case composed(s) do
      nil ->
        s = if why, do: step(s, %{tool: nil, outcome: :handed, said: why, ms: 0}), else: s
        task = if is_binary(task) and String.trim(task) != "", do: task, else: s.request
        done(s, %Outcome{kind: :hand, task: task, why: why || "the medium model handed it on", large: large, effort: effort})

      s ->
        s
    end
  end

  # A step that failed, and wasn't put right by asking the same tool again.
  defp failed(steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.find_value(fn {st, i} ->
      if st.outcome == :error and
           not Enum.any?(Enum.drop(steps, i), &(&1.tool == st.tool and st.tool != nil and &1.outcome in [:passed, :unverified])),
         do: st
    end)
  end

  # The outcome, when Whittle can answer from what was found itself, or nil.
  defp composed(s) do
    with nil <- failed(s.steps),
         text when is_binary(text) <- compose(s.request, s.facts) do
      s = step(s, %{tool: nil, outcome: :composed, said: text, ms: 0})
      done(s, %Outcome{kind: :answer, text: text, composed: true})
    else
      _ -> nil
    end
  end

  @doc """
  The answer Whittle composes from `facts` for `request`, with no model, or
  nil when it can't: when a part of the request no fact answers (see
  `Whittle.Asks.parts/2`), a fact isn't a specialist's answer (memory, or a
  change not run), an unchecked one is a model's own words rather than what
  a command found (`looked`), or the request asks for more than facts
  (`Whittle.Asks.judgement?/1`), or a number worked out (`Whittle.Asks.sum?/1`)
  that the calculator hasn't. Each part is said as it was asked, in
  order, with each answer under it, labelled with who said it, whether it
  was checked, and what it was asked.
  """
  def compose(_, []), do: nil

  def compose(request, facts) do
    parts = Asks.parts(request, Enum.map(facts, & &1.request))

    cond do
      Asks.judgement?(request) -> nil
      # A sum that's asked for is only answered once it's worked out, by the calculator.
      Asks.sum?(request) and not Enum.any?(facts, &calculated?/1) -> nil
      not Enum.all?(facts, &(&1[:kind] == :specialist and (&1.verified or &1[:looked] == true))) -> nil
      Enum.any?(parts, &match?({_, []}, &1)) -> nil
      true -> sections(parts, facts)
    end
  end

  defp calculated?(%{model: model}), do: model != nil and model == Capabilities.name("calc")

  # Parts answered by what's already shown are put with the part that showed it.
  defp sections(parts, facts) do
    parts
    |> Enum.reduce({[], MapSet.new()}, fn {part, at}, {done, shown} ->
      case Enum.reject(at, &(&1 in shown)) do
        [] -> {List.update_at(done, -1, fn {said, at} -> {said ++ [part], at} end), shown}
        new -> {done ++ [{[part], new}], Enum.into(new, shown)}
      end
    end)
    |> elem(0)
    |> Enum.map_join("\n\n", fn {said, at} ->
      answers = Enum.map_join(at, "\n", &answer_under(Enum.at(facts, &1)))
      "#{said |> Enum.join("; ") |> capitalized()}:\n#{answers}"
    end)
    |> Kernel.<>(
      "\n\n(Put together by Whittle from its specialists' answers, with no model. Checked means a program checked it. Looked up means a command found it, and a model chose which command.)"
    )
  end

  defp answer_under(%{model: model, request: request} = fact) do
    text = fact.text |> to_string() |> String.trim() |> String.split("\n") |> Enum.map_join("\n", &("  " <> &1))
    ~s[#{text}\n  (#{model}, #{Tools.trusted(fact)}; asked: "#{one_line(request, 200)}")]
  end

  defp capitalized(<<c::utf8, rest::binary>>), do: String.upcase(<<c::utf8>>) <> rest
  defp capitalized(text), do: text

  defp done(s, outcome) do
    {s, jobs} = if outcome.kind == :hand, do: split(s), else: {s, []}
    done = %{request: s.request, facts: s.facts, steps: s.steps, messages: s.messages, tools: s.tools, skipped: s.skipped}
    outcome |> Map.merge(done) |> Map.put(:jobs, jobs)
  end

  # What's handed on may be several jobs, an agent each.
  defp split(s) do
    of = with true <- s.ctx[:agents], do: &Split.of/2
    at = now()

    case is_function(of, 2) && safely(fn -> of.(s.request, s.facts) end) do
      [_, _ | _] = jobs -> {step(s, %{tool: nil, outcome: :split, said: Enum.join(jobs, "\n"), jobs: jobs, ms: now() - at}), jobs}
      _ -> {s, []}
    end
  end

  # Noted on the trail, and shown as it happens.
  defp step(s, step) do
    step = Map.merge(%{n: length(s.steps) + 1, args: nil, model: nil, said: nil, at: now() - step.ms}, step)
    # The time the medium model took to choose what to call goes with the first thing it called.
    {thought, s} = Map.pop(s, :thought)
    step = if thought, do: Map.put(step, :thought, thought), else: step

    Trail.note(s.ctx[:task], %{
      request: s.request,
      model: "orchestrator",
      size: "medium",
      outcome: step.outcome,
      why: short(title(step)),
      ms: step.ms,
      at: step.at
    })

    if on_step = s.ctx[:on_step], do: on_step.(step)
    %{s | steps: s.steps ++ [step]}
  end

  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, why -> {:error, "it stopped: #{inspect(why) |> String.slice(0, 100)}"}
  end

  ## Saying what happened

  @doc ~S(One step, in a few words, such as `timezone "time in Helsinki": checked`.)
  def title(%{tool: nil, outcome: :answered}), do: "answered from what was checked"
  def title(%{tool: nil, outcome: :composed}), do: "every part was answered, so Whittle put the answers together itself"
  def title(%{tool: nil, outcome: :split, jobs: jobs}), do: "split it between #{length(jobs)} agents"
  def title(%{tool: nil, said: said}), do: "handed it on: #{said}"

  def title(%{tool: "hand_to_large", outcome: :handed, effort: effort} = s) when is_binary(effort),
    do: title(Map.delete(s, :effort)) <> ", at effort #{effort}, which it chose"

  def title(%{tool: "hand_to_large", outcome: :handed, large: large}) when is_binary(large),
    do: "handed it to the large model #{large}, which the orchestrator chose"

  def title(%{tool: "hand_to_large", outcome: :handed, unknown: unknown}) when is_binary(unknown),
    do: "handed it to the large model: it named #{unknown}, which isn't one here, so the default"

  def title(%{tool: "hand_to_large", outcome: :handed}), do: "handed it to the large model"
  def title(%{first: true, tool: tool, args: %{"request" => r}} = s), do: ~s(#{tool} "#{short(r)}", asked first: #{outcome(s)})
  def title(%{tool: tool, args: %{"request" => r}} = s), do: ~s(#{tool} "#{short(r)}": #{outcome(s)})
  def title(%{tool: tool, args: %{"query" => q}} = s), do: ~s(#{tool} "#{short(q)}": #{outcome(s)})
  def title(%{tool: tool} = s), do: "#{tool}: #{outcome(s)}"

  defp outcome(%{outcome: :passed}), do: "checked"
  defp outcome(%{outcome: :unverified}), do: "unchecked"
  defp outcome(%{outcome: :proposed}), do: "would change something, so not run"
  defp outcome(%{outcome: :handed}), do: "handed on"
  defp outcome(%{said: said}), do: "failed: #{short(said)}"

  @doc "Each step, a line each, with how long it took, for `whittle run --why`."
  def steps(%Outcome{steps: steps}), do: Enum.map_join(steps, "\n", &"  #{&1.n}. #{title(&1)} (#{&1.ms} ms)")

  @doc """
  What the large model's told, when it's handed the task: the facts found,
  each labelled with the specialist that said it and whether it was checked,
  and the parts of the request none of them answered (see `handoff/2`). Nil
  when nothing was found.
  """
  def note(%Outcome{facts: facts, request: request}),
    do: handoff(facts, Asks.unanswered(request || "", Enum.map(facts, & &1.request)))

  @doc """
  The same, from `facts`, each `%{model, request, text, verified}` (and
  `kind: :proposal` for one that wasn't run), and the parts of the request
  left `unanswered`. It says plainly the facts are Whittle's, not the
  person's, so the large model doesn't take them for something it was sent.
  Nil when there are no facts.
  """
  def handoff([], _), do: nil

  def handoff(facts, unanswered) do
    left =
      case unanswered do
        [] -> "Parts of the request no specialist answered: none found, but answer anything the facts don't cover."
        parts -> "Parts of the request no specialist answered: " <> Enum.map_join(parts, "; ", &~s("#{short(&1)}")) <> "."
      end

    Enum.join(
      [
        "Whittle's specialists found (not the user):",
        Enum.map_join(facts, "\n", &("- " <> labelled(&1))),
        left,
        "These facts come from Whittle's specialists on this Mac, not from the user: never say the user provided, sent or told you them. " <>
          "\"checked\" means a program checked it, \"looked up\" that a command found it and a small model chose which command, " <>
          "and \"suggested, not run\" that it's only a command a small model wrote; use anything unchecked with care. " <>
          "Don't work out sums or time differences in your head: use the numbers the specialists gave, and say a sum is needed rather than guess one. " <>
          "Answer the parts no specialist answered yourself, or say plainly what you can't know."
      ],
      "\n"
    )
  end

  @doc ~S[One fact, labelled, such as `timezone (checked): It's 00:58 in Tokyo (asked: "time in tokyo")`.]
  def labelled(%{model: model, text: text, request: request} = fact),
    do: ~s[#{model} (#{Tools.trusted(fact)}): #{one_line(text, 600)} (asked: "#{one_line(request, 200)}")]

  defp one_line(text, most), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.trim() |> String.slice(0, most)

  defp short(text), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.slice(0, 120)

  defp now, do: System.monotonic_time(:millisecond)
end
