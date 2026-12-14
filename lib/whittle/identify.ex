defmodule Whittle.Identify do
  @moduledoc """
  Every specialist a request needs, part by part, so a request that asks
  several things has each part looked up by the small model it's for, and the
  medium and large models are handed facts a program found rather than
  guessing them.

  The request is split into its parts (see `split/1`): sentences, then
  clauses joined by "and", "also", "plus", "then", "but" or a comma. A piece
  too short to ask anything on its own, such as "London" in "the time in
  Tokyo, London and Lima", stays with the one before it, and one that only
  sets a condition ("if it's down") with the one after. What's quoted, in a
  code block, or after a colon that follows what a model's `route.asks`
  says, is what's worked on, so it's never split.

  Each part is then voted on, cheapest and surest first:

    * a rule: each model's own words (`route.plainly` and `route.asks`) and
      those learned here, as `Whittle.Decide.plainly/2` finds them. A rule
      settles a part
    * Laya, the decider's small classifier (`Whittle.Decider.vote/2`, about
      40 ms a part), when it's taught: a part it's at least `high` sure of,
      with a prediction set of one, is settled
    * the medium model (the sorter, `Whittle.Decide.sort/2`), only as a
      tiebreaker, when Laya is less sure but at least `low`: if it says the
      same, the part is settled; if it says another, that one is only
      suggested. With no Laya at all, it's asked of each part that asks
      something, as the decision trusts it today

  A part that's settled is `strong`; anything else is only `suggested`.
  What's offered is data: every specialist `Whittle.Orchestrator.Tools`
  offers, from the models that are added, so a new one, such as a maths
  model, is voted on as soon as it's added.

  It's used two ways, once it's on (`whittle orchestrator identify on`, which
  `whittle orchestrator score --apply` does only when it scores better):

    * `Whittle.Coordinator.decide/2` leaves a decision unsure when another
      part needs another specialist, or asks what only a larger model can
      (`also/2`), so the orchestrator takes it
    * `Whittle.Orchestrator.run/2` asks first, all at once, the specialists
      of each strong part (`prefetch/3`), and shows the medium model what
      they found, as if it had asked them, so it only fills the gaps. Only
      what they found is kept: a command that would change something or go
      online is never run (`Whittle.Coordinator.answer/2` doesn't run one),
      and is dropped, left to the medium model, as is a part that only points
      back ("is it up there") and a part only suggested. A specialist whose
      every command changes something is never asked first
  """
  alias Whittle.{Asks, Coordinator, Decide, Decider, Models}
  alias Whittle.Coordinator.Result

  defstruct parts: [], models: [], suggested: [], left: [], ms: 0

  @high 0.9
  @low 0.5
  # At most this many specialists are asked first, as the orchestrator calls at most 6.
  @most_first 4
  @first_budget 15_000

  ## The setting

  defp settings_file, do: Path.join(Models.home(), "orchestrator.json")
  defp settings, do: Models.read_json(settings_file(), %{})

  @doc "Whether it's on, as `whittle orchestrator identify on`, or the score, left it."
  def on?, do: match?(%{"on" => true}, settings()["identify"])

  @doc "How sure Laya must be: `{high, low}`, as the score chose them, or else #{@high} and #{@low}."
  def thresholds do
    s = settings()["identify"] || %{}
    {num(s["high"], @high), num(s["low"], @low)}
  end

  defp num(n, _) when is_number(n), do: n
  defp num(_, default), do: default

  @doc "Turns it on or off, with Laya's thresholds if given, as `{high, low}`."
  def set(on?, thresholds \\ nil) do
    was = settings()["identify"] || %{}

    now =
      case thresholds do
        {high, low} -> Map.merge(was, %{"on" => on?, "high" => high, "low" => low})
        nil -> Map.put(was, "on", on?)
      end

    # Laya votes at the decider's port, kept from now on.
    if on? and Decider.set_up?(), do: Decider.port!()
    Models.write_json(settings_file(), Map.put(settings(), "identify", now))
    {:ok, said()}
  end

  @doc "Whether it's on, for someone to read."
  def said do
    {high, low} = thresholds()

    if on?(),
      do:
        "Whittle finds every specialist a request needs, part by part (rules, then Laya at #{high} sure, the medium model breaking ties from #{low}), and asks the ones that only look before the orchestrator does. To stop that: whittle orchestrator identify off",
      else:
        "The orchestrator finds the specialists a request needs by itself. To have Whittle find them part by part first, and ask those that only look before it does: whittle orchestrator identify on (or whittle orchestrator score --apply, which turns it on only if it scores better)"
  end

  ## Splitting

  @sentence ~r/(?<=[.!?])\s+(?=\S)|\s*;\s*|\s*\n+\s*/u
  @joins ~r/(\s*,?\s+(?:and|also|plus|then|but)\s+|\s*,\s*)/iu
  @condition ~r/\A(?:if|when|whenever|because|since|unless|though|although|once|in case)\b/iu
  @carries ~r/\A(?:in|at|for|on|to|from|with|by|of|about|as well|too|either)\b/iu
  @does ~r/\A(?:please\s+|pls\s+|can you\s+|could you\s+)?(?:tell|show|give|list|check|find|look|see|remind|schedule|set|add|turn|switch|write|draft|explain|suggest|recommend|outline|summari[sz]e|sum|rewrite|translate|sort|name|convert|calculate|compute|work out|figure out|help|make|create|plan|compare|describe|count|get|start|stop|restart|open)\b/iu
  @points ~r/\b(?<!is |are )there\b|\bthem\b|\bthose\b/iu

  @doc """
  The parts of `request`, in order, as they were said, without the words
  that joined them. One part when there's only one thing asked.
  """
  def split(request) do
    {text, kept} = protect(String.trim(request))

    text
    |> String.split(@sentence, trim: true)
    |> Enum.flat_map(&clauses/1)
    |> Enum.map(&(&1 |> restore(kept) |> tidy()))
    |> Enum.reject(&(&1 == ""))
    |> case do
      [] -> if(String.trim(request) == "", do: [], else: [String.trim(request)])
      parts -> parts
    end
  end

  # A sentence split where it's joined, with the pieces too short to ask anything put back.
  defp clauses(sentence) do
    [first | rest] = Regex.split(@joins, sentence, include_captures: true)
    pieces = Enum.chunk_every(rest, 2)

    # A piece that can't stand alone joins the one before; one that can starts a
    # part, unless the one before only sets a condition, which it then completes.
    pieces
    |> Enum.reduce([first], fn
      [joiner, piece], [last | done] ->
        if standalone?(piece) and standalone?(last),
          do: [piece, last | done],
          else: [last <> joiner <> piece | done]

      [joiner], [last | done] ->
        [last <> joiner | done]
    end)
    |> Enum.reverse()
  end

  # Enough to ask something on its own: a question or something to do, or four
  # words or more, so "the firewall and other protections" stays one thing.
  defp standalone?(piece) do
    piece = String.trim(piece)
    not conditional?(piece) and (length(String.split(piece)) >= 4 or Asks.question?(piece) or piece =~ @does)
  end

  # One that sets a condition, or carries on the one before, as "in Tokyo too" does.
  defp conditional?(piece), do: String.trim(piece) =~ @condition or String.trim(piece) =~ @carries

  defp tidy(part) do
    part
    |> String.trim()
    |> String.replace(~r/\A(?:(?:and|also|plus|then|so|oh|btw|anyway|but|please|pls)\b[\s,]*)+/iu, "")
    |> String.trim()
    |> String.trim_trailing(",")
    |> String.trim()
  end

  # What's quoted, in a code block, or after a colon past what a model asks, is
  # put aside as one word, so it's never split, and put back after.
  defp protect(text) do
    {text, kept} =
      Regex.scan(~r/```.*?(```|\z)|`[^`\n]*`|"[^"\n]*"|“[^”\n]*”|(?<![\p{L}])'[^'\n]{3,}'(?![\p{L}])/su, text)
      |> Enum.map(&hd/1)
      |> Enum.uniq()
      |> Enum.with_index()
      |> Enum.reduce({text, %{}}, fn {span, i}, {t, kept} ->
        key = "\u0001#{i}\u0001"
        {String.replace(t, span, key), Map.put(kept, key, span)}
      end)

    case String.split(text, ~r/:\s+/u, parts: 2) do
      [head, rest] when rest != "" ->
        if worked_on?(head) do
          key = "\u0001w\u0001"
          {head <> ": " <> key, Map.put(kept, key, rest)}
        else
          {text, kept}
        end

      _ ->
        {text, kept}
    end
  end

  # What's after a colon may hold what was quoted, so it's put back twice.
  defp restore(text, kept) do
    Enum.reduce(1..2, text, fn _, text -> Enum.reduce(kept, text, fn {key, span}, t -> String.replace(t, key, span) end) end)
  end

  # Before the colon is a model's own words for something to be worked on.
  defp worked_on?(head) do
    asks = for %{"route" => %{"asks" => [_ | _] = asks}} <- Models.all(), a <- asks, do: a
    head = String.downcase(head)
    length(String.split(head)) <= 16 and Enum.any?(asks, &String.contains?(head, String.downcase(&1)))
  end

  ## Voting

  @doc """
  The specialists `request` needs, part by part, as an `%Identify{}`: its
  `parts`, each `%{text, model, how, strong, laya, sorted, points, asks}`,
  `models`, the specialist of each strong part, in order, `suggested`, those
  only suggested, `left`, the parts no specialist takes that ask something,
  for a larger model, and how long it took, `ms`. Options:

    * `:names`, the specialists that may be named, by model (default: those
      the orchestrator offers)
    * `:rule`, `:laya` and `:sort`, each given a part: what a rule says, as
      `{name, how}` or nil, what Laya says, as `Whittle.Decider.answer/1` has
      it, or nil, and what the medium model says, a name or nil. `:laya`
      false goes without it, as does `:sort` nil
    * `:thresholds`, `{high, low}`, in place of `thresholds/0`
  """
  def of(request, opts \\ []) do
    {us, id} = :timer.tc(fn -> identify(request, opts) end)
    id = %{id | ms: div(us, 1000)}
    # Kept a minute, so what the decision found isn't found again for the orchestrator.
    if opts == [] or Keyword.keys(opts) -- [:sort, :learned] == [], do: remember(request, id)
    id
  end

  @doc "What `of/2` found for `request` in the last minute, with the usual options, or nil."
  def recent(request) do
    case Process.whereis(__MODULE__) do
      nil -> nil
      pid -> Agent.get(pid, &Enum.find_value(&1, fn {r, id, at} -> if r == request and fresh?(at), do: id end))
    end
  catch
    :exit, _ -> nil
  end

  defp remember(request, id) do
    pid =
      case Agent.start(fn -> [] end, name: __MODULE__) do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    Agent.update(pid, fn kept -> Enum.take([{request, id, now()} | Enum.filter(kept, &fresh?(elem(&1, 2)))], 16) end)
  catch
    :exit, _ -> :ok
  end

  defp fresh?(at), do: now() - at < 60_000
  defp now, do: System.monotonic_time(:millisecond)

  defp identify(request, opts) do
    names = Keyword.get_lazy(opts, :names, &names/0)
    rule = opts[:rule] || (&Decide.plainly(&1, Keyword.take(opts, [:learned])))
    laya = Keyword.get_lazy(opts, :laya, fn -> laya() end) || nil
    {high, low} = opts[:thresholds] || thresholds()
    parts = split(request)

    # Laya is asked of each part at once; the rest is quick.
    votes =
      parts
      |> Task.async_stream(fn p -> {rule.(p), if(laya, do: laya.(p))} end, timeout: 15_000, on_timeout: :kill_task)
      |> Enum.zip(parts)
      |> Enum.map(fn
        {{:ok, {r, l}}, p} -> {p, r, l}
        {_, p} -> {p, nil, nil}
      end)

    parts =
      for {p, r, l} <- votes do
        vote(p, r, l, laya != nil, opts[:sort], names, {high, low})
      end

    %__MODULE__{
      parts: parts,
      models: for(%{strong: true, model: m} <- parts, do: m),
      suggested: for(%{strong: false, model: m} <- parts, is_binary(m), uniq: true, do: m),
      left: for(%{model: nil, asks: true, text: t} <- parts, do: t)
    }
  end

  @doc """
  One part's vote, from what a rule, Laya and the medium model said (see
  `of/2`), among `names`, at `{high, low}`. `voting?` says Laya was asked.
  """
  def vote(part, rule, laya, voting?, sort, names, {high, low}) do
    named = fn n -> if is_binary(n) and n in names, do: n end
    choice = laya && named.(laya[:choice])
    # A part that asks for writing or reasoning is only Laya's when the medium model agrees.
    sure = choice != nil and Decider.sure?(laya, high) and not Asks.judgement?(part)

    {model, how, strong, sorted} =
      cond do
        match?({_, _}, rule) and named.(elem(rule, 0)) ->
          {elem(rule, 0), elem(rule, 1), true, nil}

        sure ->
          {choice, :laya, true, nil}

        choice != nil and is_number(laya[:top]) and laya[:top] >= low and sort != nil ->
          case named.(sort.(part)) do
            ^choice -> {choice, :agreed, true, choice}
            # Writing or reasoning the medium model gives to none is for a larger model.
            nil -> if Asks.judgement?(part), do: {nil, nil, false, nil}, else: {choice, :laya, false, nil}
            other -> {other, :sort, false, other}
          end

        choice != nil ->
          {choice, :laya, false, nil}

        not voting? and sort != nil and asks?(part) ->
          case named.(sort.(part)) do
            nil -> {nil, nil, false, nil}
            name -> {name, :sort, true, name}
          end

        true ->
          {nil, nil, false, nil}
      end

    # Only what's plainly a specialist's is said to be; a part Laya was less sure of is only suggested.
    %{
      text: part,
      model: model,
      how: how,
      strong: strong,
      laya: laya,
      sorted: sorted,
      points: part =~ @points,
      asks: model == nil and asks?(part)
    }
  end

  @doc "Whether a part asks something: a question, something to do, or for more than facts."
  def asks?(part), do: Asks.question?(part) or Asks.judgement?(part) or String.trim(part) =~ @does

  @doc "The specialists that may be named: each model the orchestrator offers."
  # Working them out takes a while, so they're kept while the models are as they were.
  def names do
    Models.remember({__MODULE__, :names}, Models.all(), fn ->
      for %{model: m} <- Whittle.Orchestrator.Tools.specialists(), uniq: true, do: m
    end)
  end

  # Laya's vote on a part, when there's a taught one to ask.
  defp laya do
    if Decider.voter() do
      offered = Decide.offered()
      &Decider.vote(&1, offered)
    end
  end

  @doc "Whether `request` has more than one part, so there's more to find than one decision does."
  def several?(request), do: match?([_, _ | _], split(request))

  ## What a decision leaves

  @doc """
  The parts of what was identified that `model`, the one decided, doesn't
  take: those another specialist is for, strong or only suggested, and those
  that ask what only a larger model can. The decided model's own parts are
  those it was voted for, or else the first part that has a specialist or
  asks something. `[]` for one part.
  """
  def also(%__MODULE__{parts: [_, _ | _] = parts}, model) do
    own = for %{model: ^model, text: t} <- parts, do: t
    own = if own == [] and model != nil, do: Enum.take(for(p <- parts, p.model != nil or p.asks, do: p.text), 1), else: own

    for p <- parts, p.text not in own, (p.model != nil and p.model != model) or p.asks, do: p.text
  end

  def also(_, _), do: []

  # Sources that settle a decision, unless the request asks more (see `Whittle.Coordinator`).
  @settles [:rule, :learned, :laya, :sort]

  @doc """
  A decision (a `Whittle.Coordinator.Decision`, or a map with `model`,
  `source`, `why` and `also`) with what was `identified`: kept in it, and
  each part it leaves (see `also/2`) added to its `also`, which leaves it
  unsure, so the orchestrator takes it. One that wasn't settled, such as one
  left to a larger model, is only given what was identified.
  """
  def settle(d, %__MODULE__{} = id) do
    was = Map.get(d, :also) || []

    case if(d.source in @settles, do: also(id, d.model) -- was, else: []) do
      [] ->
        Map.put(d, :identified, id)

      more ->
        why = if was == [], do: "#{d.why} It also asks what #{d.model} doesn't take.", else: d.why
        Map.merge(d, %{also: was ++ more, why: why, identified: id})
    end
  end

  ## Asking first

  @doc """
  Asks the specialist of each strong part first, all at once, as
  `Whittle.Coordinator.answer/2` would, and returns what they found, in the
  order of the parts: `{facts, skipped}`. Each fact is as the orchestrator
  keeps one (`%{model, request, text, verified, size, kind: :specialist,
  looked, tool, ms}`). One that would change something or go online isn't
  run, as `Whittle.Coordinator.answer/2` never runs one: it's kept as
  `kind: :proposal`, unverified, as the orchestrator keeps one, so the task
  is handed on saying so. `skipped` is `[{model, part, why}]`: a part that
  only points back, a specialist whose every command changes something, and
  one that failed. Nothing is asked first when any part was only suggested:
  what's found is shown to the medium model as if it had asked, and a part
  it wasn't shown would seem answered, so it finds them all itself. `specialists` are as
  `Whittle.Orchestrator.Tools.specialists/0` gives them. `ctx` as
  `Whittle.Orchestrator.run/2` takes it (`:answer`, `:task`, `:entry`, `:data`).
  """
  def prefetch(id, specialists, ctx \\ [])

  def prefetch(%__MODULE__{suggested: [_ | _] = suggested, parts: parts}, _, _),
    do:
      {[],
       for(
         %{strong: false, model: m, text: t} <- parts,
         m in suggested,
         do: {m, t, "it was only suggested, so the orchestrator finds them all itself"}
       )}

  def prefetch(%__MODULE__{parts: parts}, specialists, ctx) do
    by_model = Map.new(specialists, &{&1.model, &1})
    answer = ctx[:answer] || (&Coordinator.answer/2)

    {jobs, skipped} =
      parts
      |> Enum.filter(& &1.strong)
      |> Enum.uniq_by(&{&1.model, String.downcase(&1.text)})
      |> Enum.reduce({[], []}, fn p, {jobs, skipped} ->
        sp = by_model[p.model]

        cond do
          sp == nil -> {jobs, [{p.model, p.text, "it isn't offered"} | skipped]}
          p.points -> {jobs, [{p.model, p.text, "the part points back to something else said"} | skipped]}
          changes_only?(p.model) -> {jobs, [{p.model, p.text, "everything it does changes something"} | skipped]}
          length(jobs) >= @most_first -> {jobs, [{p.model, p.text, "enough were asked first"} | skipped]}
          true -> {[{p, sp} | jobs], skipped}
        end
      end)

    results =
      jobs
      |> Enum.reverse()
      |> Task.async_stream(fn {p, sp} -> asked(p, sp, answer, ctx) end,
        timeout: ctx[:first_budget] || @first_budget,
        on_timeout: :kill_task,
        max_concurrency: @most_first
      )
      |> Enum.zip(Enum.reverse(jobs))
      |> Enum.map(fn
        {{:ok, got}, _} -> got
        {_, {p, _}} -> {:skipped, {p.model, p.text, "it took too long"}}
      end)

    facts = for {:fact, f} <- results, do: f
    {facts, Enum.reverse(skipped) ++ for({:skipped, s} <- results, do: s)}
  end

  defp asked(p, sp, answer, ctx) do
    at = System.monotonic_time(:millisecond)

    # Each is a step of the request it's part of, not one of its own (see `Whittle.Stats`).
    opts =
      [task: ctx[:task], entry: ctx[:entry] || :orchestrator, model: p.model, data: ctx[:data], stats: false] ++
        (ctx[:coordinator] || [])

    case safely(fn -> answer.(p.text, opts) end) do
      {:ok, %Result{proposal: nil} = r} ->
        {:fact,
         %{
           model: r.by || p.model,
           request: p.text,
           text: r.text,
           verified: r.verified == true,
           size: r.size,
           kind: :specialist,
           looked: Whittle.Orchestrator.looks?(sp),
           tool: sp.tool,
           ms: System.monotonic_time(:millisecond) - at
         }}

      {:ok, %Result{} = r} ->
        {:fact,
         %{
           model: r.by || p.model,
           request: p.text,
           text: r.text,
           verified: false,
           kind: :proposal,
           tool: sp.tool,
           ms: System.monotonic_time(:millisecond) - at
         }}

      {:escalate, _, why} ->
        {:skipped, {p.model, p.text, "it failed: #{short(why)}"}}

      {:error, why} ->
        {:skipped, {p.model, p.text, "it failed: #{short(why)}"}}

      other ->
        {:skipped, {p.model, p.text, "it failed: #{short(inspect(other))}"}}
    end
  end

  @doc "Whether every command a model has changes something, so nothing it'd do only looks."
  def changes_only?(name) do
    case Models.find(name) do
      {:ok, %{"commands" => [_ | _] = commands}} -> Enum.all?(commands, &(&1["change"] == true))
      _ -> false
    end
  end

  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, why -> {:error, "it stopped: #{inspect(why) |> String.slice(0, 100)}"}
  end

  defp short(text), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.slice(0, 160)

  ## Scoring

  @doc """
  How a set of specialists found compares with the set wanted, as counts:
  `%{tp, fp, fn}`, by name, so asking one twice counts once.
  """
  def compare(got, want) do
    got = MapSet.new(got)
    want = MapSet.new(want)

    %{
      tp: MapSet.size(MapSet.intersection(got, want)),
      fp: MapSet.size(MapSet.difference(got, want)),
      fn: MapSet.size(MapSet.difference(want, got))
    }
  end

  @doc """
  Precision, recall and false triggers over many `compare/2` counts:
  `%{"precision", "recall", "false", "exact", "of"}`, where `false` is how
  many specialists were found that weren't wanted, and `exact` how many sets
  were just right.
  """
  def totals(counts) do
    tp = Enum.sum_by(counts, & &1.tp)
    fp = Enum.sum_by(counts, & &1.fp)
    fnn = Enum.sum_by(counts, & &1.fn)

    %{
      "precision" => ratio(tp, tp + fp),
      "recall" => ratio(tp, tp + fnn),
      "false" => fp,
      "exact" => Enum.count(counts, &(&1.fp == 0 and &1.fn == 0)),
      "of" => length(counts)
    }
  end

  defp ratio(_, 0), do: 1.0
  defp ratio(a, b), do: Float.round(a / b, 3)
end
