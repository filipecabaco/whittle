defmodule Whittle.Coordinator do
  @moduledoc """
  The one decision about which model takes a request, whichever way it came:
  `whittle run`, `whittle serve`'s `/ask`, an editor over ACP, or an agent over
  MCP. Each asks here once, and what's decided is passed along, so nothing
  further on guesses again.

  It's `Whittle.Decide.pick/2`, and then, when that leaves it to a larger model,
  a guess from what the request is like (`Whittle.Decide.words/1`). That guess
  is marked `:router`, as it's the least sure, and it's never made once the
  sorting model was asked and said none. Where there's a larger model to
  hand the request to (an editor's, or the agent asking), a guess like that
  isn't good enough, so those entries go without it.
  """
  alias Whittle.{Asks, Capabilities, Cleaner, Decide, Identify, Kit, Models, Stats}
  alias Whittle.Coordinator.{Rungs, Trail}

  defmodule Decision do
    @moduledoc """
    What was decided: `model`, or nil if it's for a larger one, what that
    `needs`, `why`, and where the answer came from, its `source`:

      * `:rule`: words that leave no doubt, as a model's model.json says
      * `:learned`: rules learned here (see `Whittle.Decider.Rules`)
        * `:sort`: a small model asked which one it's for
      * `:claim`: a short request that's much like what one model's for,
        when nothing above was asked
      * `:router`: only a guess from what the request is like
      * `:named`: whoever asked named the model, so nothing was decided
      * `:none`: no small model takes it

    `also` is what else the request asks, that `model` doesn't take, as
    `Whittle.Asks.also/3` finds it: a decision that leaves something isn't
    sure (see `Whittle.Orchestrator.sure?/1`).

    `identified` is every specialist each part of the request needs, as
    `Whittle.Identify.of/2` found it, when that's on and there's more than
    one part; nil otherwise. A part for another specialist, or for a larger
    model, is in `also` too.
    """
    defstruct model: nil,
              needs: "large",
              why: nil,
              source: :none,
              also: [],
              identified: nil,
              # How long deciding took, and when it was done, when it took long enough to note.
              ms: nil,
              decided_at: nil
  end

  defmodule Result do
    @moduledoc """
    An answer from `Whittle.Coordinator.answer/2`: its `text`, the model it's
    `by` at which `size`, where the decision came from, its `source`, whether
    a program checked it and could have told it was wrong, `verified`, and
    what was `tried` for the task. `how` says more than `verified`:
    `:checked`, `:looked`, `:suggested` or `:unchecked`, as
    `Whittle.Coordinator.Rungs.how/2` gives it.

    A `proposal` is a command that changes something, or goes online, that
    nothing has run: a `Whittle.Kit` plan for the caller to show the person,
    and run with `Whittle.Kit.go/1` only once they agree. `text` says so.
    """
    defstruct [:text, :by, :size, :source, :proposal, verified: false, how: :unchecked, tried: []]
  end

  # Where there's a larger model to hand the request to.
  @sure [:acp, :mcp, :local_agent]

  @doc """
  Which model takes `request`, as a `Decision`. `ctx` is a keyword list:

    * `:entry`: which way it came, such as `:run`, `:serve`, `:acp`, `:mcp`
      or `:local_agent`. ACP and MCP, and the local agent, don't take a
      `:router` guess
    * `:router`: false to go without the `:router` guess, or true to take it,
      whatever the entry
    * `:exclude`: names of models not to use
    * `:data`: what the request is about. JSON goes to the model that picks
      from it, if there is one
    * `:sort`, `:claim` and `:learned`, as `Whittle.Decide.pick/2`
      takes them, and `:words`, in place of `Whittle.Decide.words/1`, for tests
    * `:identify`: options for `Whittle.Identify.of/2`, to identify whether
      it's on or not, or false not to
  """
  def decide(request, ctx \\ []) do
    request = String.trim(request)
    at = System.monotonic_time(:millisecond)

    d =
      case jq(ctx) do
        nil ->
          request |> Decide.pick(ctx) |> guessed(request, ctx) |> asks(request, ctx) |> identified(request, ctx) |> decision()

        jq ->
          decision(%{model: jq, why: "It's about JSON, which #{jq} picks from.", source: :rule})
      end

    d = took(d, System.monotonic_time(:millisecond), at)

    # What's decided is noted in the request it's for, if one's open (see `Whittle.Stats`).
    if ctx[:stats] != false, do: Stats.saw(:decision, d)
    d
  end

  # A rule decides at once. The medium model takes a while, which is noted.
  defp took(d, now, at) when now - at >= 50, do: %{d | ms: now - at, decided_at: now}
  defp took(d, _, _), do: d

  # What else it asks, when what decided it would otherwise settle it.
  @settles [:rule, :learned, :sort]

  defp asks(%{model: model, source: source} = d, request, ctx) when is_binary(model) and source in @settles do
    case Asks.also(request, model, Keyword.take(ctx, [:learned, :rules])) do
      [] -> d
      also -> Map.merge(d, %{also: also, why: "#{d.why} It also asks what #{model} doesn't take."})
    end
  end

  defp asks(d, _, _), do: d

  # Every specialist each part needs, when that's on and there's more than one
  # part: a part for another specialist, or for a larger model, leaves the
  # decision unsure, so the orchestrator takes it, and is handed what was found.
  defp identified(d, request, ctx) do
    with opts when is_list(opts) <- identify(ctx),
         true <- Identify.several?(request) do
      Identify.settle(d, Identify.of(request, opts ++ Keyword.take(ctx, [:learned]) ++ [sort: ctx[:sort]]))
    else
      _ -> d
    end
  end

  # How to identify: as `ctx[:identify]` says, for tests and scoring, or else
  # when it's on, with the orchestrator that it's for. Nil when it isn't.
  defp identify(ctx) do
    case ctx[:identify] do
      false -> nil
      opts when is_list(opts) -> opts
      _ -> if Identify.on?() and Whittle.Orchestrator.on?(), do: []
    end
  end

  # What's attached is JSON, and there's a model to pick from it that may be used.
  defp jq(ctx) do
    with data when is_binary(data) <- ctx[:data],
         {:ok, x} when is_list(x) or is_map(x) <- JSON.decode(data),
         jq when is_binary(jq) <- Capabilities.name("jq"),
         false <- jq in List.wrap(ctx[:exclude]),
         do: jq,
         else: (_ -> nil)
  end

  # Left to a larger one, the one that says a few words may do, where a guess is good enough.
  # Asking for something to be written is never settled by a guess at what it's like.
  @writing ~r/\b(give|make|generat\w*|come up with|titles?|headings?|slogans?|taglines?|catchy|captions?)\b/i

  # The sorting model read it and said none, which is right far more often than what it's like.
  defp guessed(%{model: nil, sorted: true} = d, _, _), do: d

  defp guessed(%{model: nil} = d, request, ctx) do
    name = if router?(ctx) and not (request =~ @writing), do: (ctx[:words] || (&Decide.words/1)).(request)

    if name && name not in List.wrap(ctx[:exclude]),
      do: %{model: name, why: "It's like what that's for.", source: :router},
      else: d
  end

  defp guessed(d, _, _), do: d

  defp router?(ctx), do: Keyword.get_lazy(ctx, :router, fn -> ctx[:entry] not in @sure end)

  defp decision(d), do: struct(Decision, Map.merge(Decide.of(d.model), Map.take(d, [:model, :why, :source, :also, :identified])))

  @doc """
  Answers `request` with a small model, going up a rung only when the one
  below was shown to be wrong:

    1. the model decided, at its own size, after any smaller sizes its
       ladder says to try
    2. the same model at medium size, only where a program can tell when
       it's wrong, as `Whittle.Ladder.telling?/1` says
    3. nothing more here: it's handed back for a larger model to answer

  Returns `{:ok, %Result{}}`, `{:escalate, tried, why}` or `{:error, why}`. An
  answer nothing could tell was wrong is `verified: false`; it's still given,
  so the caller can say so. A command that would change something is never
  run here: it comes back as the result's `proposal`.

  `ctx` is what `decide/2` takes, and:

    * `:task`: an id for the task or turn. What's tried is kept under it,
      and a model that was wrong isn't decided on again for it
    * `:model`: a model named by whoever's asking, so nothing's decided
    * `:decision`: what `decide/2` already decided, so it isn't decided
      again, unless its model was wrong for the task
    * `:desk`: options for `Whittle.Desk.look/4`, for tests
    * `:small`, `:medium` and `:medium?`, in place of those in
      `Whittle.Coordinator.Rungs`, and `:find`, in place of
      `Whittle.Models.get/1`, for tests
  """
  def answer(request, ctx \\ []) do
    # Noted as a request, or as part of the one it's in (see `Whittle.Stats`):
    # only what's tried here, not what was tried before for the same task.
    before = if Stats.recording?(ctx), do: length(Trail.get(ctx[:task])), else: 0
    via = if ctx[:entry] == :serve, do: :v1, else: ctx[:entry] || :unknown
    noted = [stats: ctx[:stats], model: ctx[:model], outcome: &noted(&1, before)]

    Stats.request(via, request, noted, fn ->
      if ctx[:task] do
        answered(request, ctx)
      else
        # Without a task, it's one of its own, for this answer only.
        task = make_ref()
        tap(answered(request, [task: task] ++ ctx), fn _ -> Trail.done(task) end)
      end
    end)
  end

  defp noted({:ok, %Result{} = r}, before) do
    %{
      outcome: "answered",
      model: r.by,
      size: r.size && to_string(r.size),
      source: r.source,
      verified: r.verified == true,
      steps: Stats.steps(Enum.drop(r.tried, before))
    }
  end

  # Nothing tried: no small model takes it.
  defp noted({:escalate, tried, why}, before) do
    tried = Enum.drop(tried, before)
    %{outcome: if(tried == [], do: "missed", else: "handed"), why: why, steps: Stats.steps(tried)}
  end

  defp noted({:error, why}, _), do: {:error, why}
  defp noted(_, _), do: nil

  defp answered(request, ctx) do
    d = decided(request, ctx, Trail.failed(ctx[:task]))

    case d.model && (ctx[:find] || (&Models.get/1)).(d.model) do
      nil -> handed(ctx, d.why || "No small model takes it.")
      {:ok, model} -> climb(request, model, d, ctx)
      {:error, why} -> {:error, why}
    end
  end

  defp decided(request, ctx, failed) do
    case {ctx[:model], ctx[:decision]} do
      {name, _} when is_binary(name) and name != "" ->
        decision(%{model: name, why: "It was asked for by name.", source: :named})

      {_, %Decision{model: name} = d} when is_binary(name) ->
        if name in failed, do: decide(request, excluding(ctx, failed)), else: d

      _ ->
        decide(request, excluding(ctx, failed))
    end
  end

  defp excluding(ctx, failed), do: Keyword.update(ctx, :exclude, failed, &(List.wrap(&1) ++ failed))

  @doc """
  Checks what a model wrote, with code, not a model, so it's cheap enough for
  every write. It never changes the text. `kind` says what's checked:

    * `:secrets`: plainly keys or tokens in it, as `Whittle.Cleaner.keys/1`
      finds them. `:ok`, or `{:warn, why}`
    * `:json`: whether it's JSON. `:ok`, or `{:error, why}`
  """
  def check(text, :secrets) do
    case Cleaner.count_keys(text) do
      0 -> :ok
      1 -> {:warn, "It has what looks like a key or token in it."}
      n -> {:warn, "It has what look like #{n} keys or tokens in it."}
    end
  end

  def check(text, :json) do
    case JSON.decode(text) do
      {:ok, _} -> :ok
      _ -> {:error, "That isn't JSON."}
    end
  end

  @doc "What's been tried for `task`, oldest first."
  def trail(task), do: Trail.get(task)

  @doc ~S(What's been tried for `task`, for a larger model to read, such as "tiny jq failed: not json".)
  def summary(task), do: task |> Trail.get() |> Trail.summary()

  @doc """
  Ends `task`, and gives back what was tried. Each size of a text model or
  writer is already noted for `whittle retro` as it answers, by `Whittle.Ladder`.
  """
  def finish(task), do: Trail.done(task)

  defp climb(request, model, d, ctx) do
    small = fn -> (ctx[:small] || (&Rungs.small/3)).(request, model, ctx) end

    case tried(small, request, model, ctx) do
      :wrong -> if (ctx[:medium?] || (&Rungs.medium?/1)).(model), do: medium(request, model, d, ctx), else: given_up(model, ctx)
      :error -> given_up(model, ctx)
      answer -> {:ok, result(answer, model, d, ctx)}
    end
  end

  defp medium(request, model, d, ctx) do
    medium = fn -> (ctx[:medium] || (&Rungs.medium/3)).(request, model, ctx) end

    case tried(medium, request, model, ctx) do
      answer when is_map(answer) -> {:ok, result(answer, model, d, ctx)}
      _ -> given_up(model, ctx)
    end
  end

  # Noted on the trail, with how long it took. What answered, or how it went wrong.
  defp tried(rung, request, model, ctx) do
    at = System.monotonic_time(:millisecond)
    {entry, back} = entry(rung.())
    took = %{at: at, ms: System.monotonic_time(:millisecond) - at}
    Trail.note(ctx[:task], entry |> Map.merge(took) |> Map.merge(%{request: request, model: model["name"]}))
    back
  end

  defp entry({:ok, text, %{size: size, verified: true}}),
    do: {%{size: size, outcome: :passed, why: nil}, %{text: text, size: size, verified: true}}

  defp entry({:ok, text, %{size: size}}),
    do:
      {%{size: size, outcome: :unverified, why: "nothing could tell if it was wrong"}, %{text: text, size: size, verified: false}}

  defp entry({:propose, plan, %{size: size}}) do
    shown = Kit.shown(plan)

    {%{size: size, outcome: :proposed, why: "it would run: #{short(shown)}"},
     %{
       text: "Not run: it changes something or goes online, so it waits for the person to agree. It would run: #{shown}",
       size: size,
       proposal: plan
     }}
  end

  defp entry({:wrong, why, %{size: size}}), do: {%{size: size, outcome: :wrong, why: short(why)}, :wrong}
  defp entry({:error, why}), do: {%{size: nil, outcome: :error, why: short(why)}, :error}

  defp result(answer, model, d, ctx) do
    how = if answer[:proposal], do: :unchecked, else: Rungs.how(model, answer[:verified])
    struct(Result, Map.merge(answer, %{by: d.model, source: d.source, how: how, tried: Trail.get(ctx[:task])}))
  end

  defp given_up(model, ctx), do: handed(ctx, "#{model["name"]} couldn't answer it")

  defp handed(ctx, why) do
    tried = Trail.get(ctx[:task])
    {:escalate, tried, if(tried == [], do: why, else: "#{String.trim_trailing(why, ".")}. Tried: #{Trail.summary(tried)}")}
  end

  defp short(why) when is_binary(why), do: why |> String.split("\n") |> hd() |> String.slice(0, 200)
  defp short(why), do: why |> inspect() |> short()
end
