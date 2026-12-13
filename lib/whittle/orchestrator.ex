defmodule Whittle.Orchestrator do
  @moduledoc """
  For what the decision isn't sure of: the medium model, given the request
  and a tool for each specialist, asks the ones that fit, then answers from
  what they said, if a program checked all of it, or hands the task to the
  large model with the facts it found, such as
  "time in Helsinki: It's 13:30 (timezone, checked)".

  It's off until the person runs `whittle orchestrator on`. Then it's asked
  only when `Whittle.Coordinator.decide/2` isn't sure: not for a rule, a
  learned rule, the decider or the sorting model, nor a model named, unless
  the request also asks what that model doesn't take (see `Whittle.Asks`).

  It never runs a change: a specialist is asked as `Whittle.Coordinator.answer/2`
  asks it, so its checks and ladder apply, and a command that would change
  something, or go online, comes back unrun, and the task goes to the large
  model, saying so. At most 4 tools are called, in about 20 seconds; an
  unknown tool, or arguments its schema doesn't allow, count as a failure,
  and any doubt hands it on. Each step is noted on the task's
  `Whittle.Coordinator.Trail`, with how long it took.

  The model, its tools and what it's told are in `Whittle.Orchestrator.Tools`,
  and its server in `Whittle.Orchestrator.Server`.
  """
  alias Whittle.{Asks, Coordinator, MCP, Models}
  alias Whittle.Coordinator.{Result, Trail}
  alias Whittle.Orchestrator.{Schema, Server, Tools}

  @sure [:rule, :learned, :laya, :sort, :named]
  @most_calls 4
  @budget 20_000

  defmodule Outcome do
    @moduledoc """
    How it went: `kind` is `:answer`, with its `text`, or `:hand`, with the
    `task` for the large model and `why`. `facts` are what specialists and
    the memory said, `steps` each step, and `messages` the whole conversation
    with the medium model, with the `tools` it was offered, as it's trained on.
    `request` is what the person asked.
    """
    defstruct kind: :hand, request: nil, text: nil, task: nil, why: nil, facts: [], steps: [], messages: [], tools: []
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
    if on?(),
      do:
        "When Whittle isn't sure which small model a request is for, the medium model asks the specialists that fit, then answers from what was checked or hands the task to the large model with the facts. To stop that: whittle orchestrator off",
      else:
        "Whittle picks one model for each request. To have the medium model ask several specialists when it isn't sure, and hand the large model what they found: whittle orchestrator on"
  end

  defp settings, do: Path.join(Models.home(), "orchestrator.json")

  @doc """
  Whether `decision` is sure: a rule, a learned rule, the decider, the sorting
  model, or a model named, that leaves nothing else the request asks (its
  `also`, as `Whittle.Asks.also/3` finds it).
  """
  def sure?(%{model: model, source: source} = d), do: is_binary(model) and source in @sure and Map.get(d, :also, []) == []

  @doc "Whether it takes a request with this `decision`: it's on, and the decision isn't sure."
  def takes?(decision), do: on?() and not sure?(decision)

  ## Running it

  @doc """
  Runs it for `request`, and returns an `Outcome`. `ctx`:

    * `:task`, the task's id for `Whittle.Coordinator`, and `:entry`
    * `:data`, what the request is about
    * `:coordinator`, more for `Whittle.Coordinator.answer/2`
    * `:on_step`, given each step as it's done, to show it
    * `:chat`, `:answer`, `:memory` and `:specialists`, in place of the medium
      model, `Whittle.Coordinator.answer/2`, the memory and those offered,
      and `:budget`, in ms, for tests
  """
  def run(request, ctx \\ []) do
    specialists = Keyword.get_lazy(ctx, :specialists, &Tools.specialists/0)
    %{"messages" => messages, "tools" => tools} = Tools.render(request, specialists: specialists, data: ctx[:data])

    s = %{
      request: request,
      ctx: ctx,
      started: now(),
      tools: tools,
      schemas: Tools.schemas(tools),
      models: Map.new(specialists, &{&1.tool, &1.model}),
      messages: messages,
      calls: 0,
      facts: [],
      steps: [],
      doubt: nil
    }

    turn(s)
  end

  defp turn(s) do
    left = (s.ctx[:budget] || @budget) - (now() - s.started)
    chat = s.ctx[:chat] || (&Server.chat/3)
    at = now()

    if left <= 0 do
      hand(s, nil, "it ran out of time")
    else
      case safely(fn -> chat.(s.messages, s.tools, left) end) do
        {:ok, %{calls: [_ | _] = calls} = said} ->
          calls = Enum.with_index(calls, fn c, i -> Map.put(c, :id, c[:id] || "call-#{length(s.steps)}-#{i}") end)
          s = %{s | messages: s.messages ++ [Tools.assistant(said[:text], Enum.map(calls, &shown/1))]}
          called(s, calls)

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

  defp called(s, []), do: turn(s)

  defp called(s, [%{name: "hand_to_large"} = c | _]) do
    case args(c, s) do
      {:ok, args} -> s |> step(%{tool: "hand_to_large", args: args, outcome: :handed, ms: 0}) |> hand(args["task"], nil)
      {:error, why} -> s |> step(%{tool: "hand_to_large", outcome: :error, said: why, ms: 0}) |> hand(nil, why)
    end
  end

  defp called(%{calls: n} = s, _) when n >= @most_calls, do: hand(s, nil, "it asked for more than #{@most_calls} tools")

  defp called(s, [c | rest]) do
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
            called(answered(s, c, "Failed: #{why}"), rest)
        end

      {:error, why} ->
        s = step(s, %{tool: c.name, outcome: :error, said: why, ms: now() - at})
        called(answered(s, c, "Not called: #{why}"), rest)
    end
  end

  defp answered(s, c, said), do: %{s | messages: s.messages ++ [Tools.result(c.id, c.name, said)]}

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
      ctx = [task: s.ctx[:task], entry: s.ctx[:entry] || :orchestrator, model: model, data: data] ++ (s.ctx[:coordinator] || [])

      case safely(fn -> answer.(request, ctx) end) do
        {:ok, %Result{proposal: nil} = r} ->
          fact = %{
            model: r.by || model,
            request: request,
            text: r.text,
            verified: r.verified == true,
            size: r.size,
            kind: :specialist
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
    failed = Enum.find(s.steps, &(&1.outcome == :error))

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

  defp hand(s, task, why) do
    s = if why, do: step(s, %{tool: nil, outcome: :handed, said: why, ms: 0}), else: s
    task = if is_binary(task) and String.trim(task) != "", do: task, else: s.request
    done(s, %Outcome{kind: :hand, task: task, why: why || "the medium model handed it on"})
  end

  defp done(s, outcome),
    do: %{outcome | request: s.request, facts: s.facts, steps: s.steps, messages: s.messages, tools: s.tools}

  # Noted on the trail, and shown as it happens.
  defp step(s, step) do
    step = Map.merge(%{n: length(s.steps) + 1, args: nil, model: nil, said: nil}, step)

    Trail.note(s.ctx[:task], %{
      request: s.request,
      model: "orchestrator",
      size: "medium",
      outcome: step.outcome,
      why: short(title(step)),
      ms: step.ms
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
  def title(%{tool: nil, said: said}), do: "handed it on: #{said}"
  def title(%{tool: "hand_to_large", outcome: :handed}), do: "handed it to the large model"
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
          "\"checked\" means a program checked it; use anything unchecked with care. " <>
          "Answer the parts no specialist answered yourself, or say plainly what you can't know."
      ],
      "\n"
    )
  end

  @doc ~S[One fact, labelled, such as `timezone (checked): It's 00:58 in Tokyo (asked: "time in tokyo")`.]
  def labelled(%{model: model, text: text, request: request} = fact),
    do: ~s[#{model} (#{Tools.checked(fact)}): #{one_line(text, 600)} (asked: "#{one_line(request, 200)}")]

  defp one_line(text, most), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.trim() |> String.slice(0, most)

  defp short(text), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.slice(0, 120)

  defp now, do: System.monotonic_time(:millisecond)
end
