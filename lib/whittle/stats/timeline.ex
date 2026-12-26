defmodule Whittle.Stats.Timeline do
  @moduledoc """
  A request's steps as rows to draw against time, for `whittle stats session`,
  the Stats screen and anything that reads its JSON, and what stands out in them.

  The steps are a tree: a request, the agents it was shared between, and each
  one's calls. Agents wait for nothing but the model, and what they found all
  goes to the model that writes the answer, so rows side by side on one line of
  time say more than arrows between them would.

  Each row is `%{n, parent, depth, kind, label, model, tool, effort, start_ms,
  ms, wait_ms, tokens_in, tokens_out, tokens_cached, outcome, error, calls,
  tools, last}`: `wait_ms` is how much of `ms` came before the model's first
  words, `calls` and `tools` are how many model and tool calls an agent made,
  and `last` marks the agent the answer had to wait for.

  Requests noted before each step's start was kept have their steps one after
  another, in order, and `placed` is false.
  """

  @doc "A request with its `rows`, whether they're `placed`, and its time in no step, `rest_ms`."
  def of(%{steps: steps, ms: ms}) do
    placed = Enum.all?(steps, &is_integer(&1[:start_ms]))
    # Steps from two ways of noting, one without its start, are all put in order.
    steps = if placed, do: steps, else: in_order(steps)
    rows = steps |> joined() |> Enum.filter(&worth?/1) |> tree()
    top = for %{depth: 0} = r <- rows, do: {r.start_ms, r.start_ms + r.ms}
    %{rows: rows, placed: placed, rest_ms: max((ms || 0) - covered(top), 0)}
  end

  defp in_order(steps) do
    {steps, _} = Enum.map_reduce(steps, 0, fn s, at -> {%{s | start_ms: at, parent: nil}, at + (s.ms || 0)} end)
    steps
  end

  # The wait for a model's first words and the rest of its answer are one call.
  defp joined(steps) do
    {answers, rest} = Enum.split_with(steps, &(&1.kind == "large_answer"))

    {rows, left} =
      Enum.map_reduce(rest, answers, fn s, answers ->
        next = s.kind == "large_wait" && Enum.find(answers, &follows?(&1, s))

        if next do
          both = %{s | kind: "large", ms: s.ms + next.ms, outcome: next.outcome, error: next.error, tokens_out: next.tokens_out}
          {Map.put(both, :wait_ms, s.ms), List.delete(answers, next)}
        else
          {Map.put(s, :wait_ms, if(s.kind == "large_wait", do: s.ms)), answers}
        end
      end)

    Enum.sort_by(rows ++ Enum.map(left, &Map.put(&1, :wait_ms, nil)), & &1.n)
  end

  defp follows?(a, wait), do: a.parent == wait.parent and a.model == wait.model and abs(a.start_ms - wait.start_ms - wait.ms) <= 5

  # What took no time, such as a rule or handing it on, isn't drawn, but the large model, a tool, an agent and what went wrong are.
  defp worth?(%{kind: kind}) when kind in ["tool", "agent", "agents", "large", "large_wait", "large_answer"], do: true
  defp worth?(s), do: (s.ms || 0) > 0 or (s.error != nil and s.kind != "hand")

  defp tree(steps) do
    steps = Enum.map(steps, &%{&1 | ms: &1.ms || 0})
    kept = MapSet.new(steps, & &1.n)
    by = Enum.group_by(steps, &if(&1.parent in kept, do: &1.parent))
    under(by, nil, 0)
  end

  defp under(by, parent, depth) do
    list = Map.get(by, parent, [])
    agents = Enum.filter(list, &(&1.kind == "agent"))
    last = if match?([_, _ | _], agents), do: Enum.max_by(agents, &(&1.start_ms + &1.ms)).n
    numbers = agents |> Enum.with_index(1) |> Map.new(fn {a, i} -> {a.n, i} end)

    Enum.flat_map(list, fn s ->
      below = under(by, s.n, depth + 1)

      row =
        s
        |> Map.take([
          :n,
          :kind,
          :model,
          :tool,
          :effort,
          :start_ms,
          :ms,
          :wait_ms,
          :tokens_in,
          :tokens_out,
          :tokens_cached,
          :outcome,
          :error
        ])
        |> Map.merge(%{
          parent: parent,
          depth: depth,
          label: label(s, numbers[s.n]),
          calls: Enum.count(below, &call?/1),
          tools: Enum.count(below, &(&1.kind == "tool")),
          last: s.n == last
        })

      [row | below]
    end)
  end

  @doc "Whether a step is a model being asked, counting an answer's wait and its words once."
  def call?(%{kind: kind}) when kind in ["large", "large_wait", "think", "run"], do: true
  def call?(%{kind: kind, size: size}) when kind in ["try", "specialist"], do: size not in [nil, "none"]
  def call?(_), do: false

  defp label(%{kind: "decide"}, _), do: "decide"
  defp label(%{kind: "think"}, _), do: "medium model"
  defp label(%{kind: "load"} = s, _), do: "load #{s.model}"
  defp label(%{kind: "you"}, _), do: "waiting for you"
  defp label(%{kind: "agents"}, _), do: "agents"
  defp label(%{kind: "agent"}, nil), do: "agent"
  defp label(%{kind: "agent"}, i), do: "agent #{i}"
  defp label(%{kind: "tool"} = s, _), do: s.tool || "tool"
  defp label(%{kind: "orchestrator", outcome: "split"}, _), do: "split the work"
  defp label(%{kind: "orchestrator"}, _), do: "medium model"
  defp label(s, _), do: s.model || s.kind

  # How much of the request the steps cover, those at the same time counted once.
  defp covered(spans) do
    {sum, _} =
      spans
      |> Enum.sort()
      |> Enum.reduce({0, 0}, fn {from, to}, {sum, at} -> {sum + max(to - max(from, at), 0), max(at, to)} end)

    sum
  end

  ## Drawing

  @doc """
  A row's place on a line of time `w` columns wide, of `total` ms, as pieces of
  text with what each is: `:gap`, `:wait` for a model's first words, `:model`,
  `:tool`, `:agent` or `:you`. Each has a mark of its own, so it reads without colour.
  """
  def bar(row, total, w) do
    total = max(total || 0, 1)
    at = fn ms -> ms / total * w end
    from = row.start_ms |> at.() |> trunc() |> min(w - 1) |> max(0)
    # However short, it's seen.
    to = (row.start_ms + row.ms) |> at.() |> ceil() |> min(w) |> max(from + 1)
    wait = if row.wait_ms, do: (row.start_ms + row.wait_ms) |> at.() |> round() |> min(to) |> max(from), else: from

    [
      {String.duplicate(" ", from), :gap},
      {String.duplicate("░", wait - from), :wait},
      {String.duplicate(mark(row.kind), to - wait), what(row.kind)},
      {String.duplicate(" ", w - to), :gap}
    ]
    |> Enum.reject(fn {text, _} -> text == "" end)
  end

  defp what("tool"), do: :tool
  defp what(kind) when kind in ["agent", "agents"], do: :agent
  defp what("you"), do: :you
  defp what(_), do: :model

  defp mark("tool"), do: "▒"
  defp mark(kind) when kind in ["agent", "agents"], do: "━"
  defp mark("you"), do: "·"
  defp mark(_), do: "█"

  @key [
    {"█", "a model working", :model},
    {"░", "waiting for its first words", :wait},
    {"▒", "a tool", :tool},
    {"━", "an agent, all of it", :agent},
    {"·", "waiting for you", :you}
  ]

  @doc "What the marks mean, for under a drawing."
  def key, do: Enum.map_join(@key, "  ", fn {mark, says, _} -> "#{mark} #{says}" end)

  @doc "The same, as `{mark, what it means, kind}`, with the kinds `bar/3` gives, so each can be drawn as its bars are."
  def marks, do: @key

  @doc "What's worth saying of a row besides its time: its tokens and effort, or what an agent did."
  def about(row) do
    [
      row.calls > 0 && counted(row.calls, "model call"),
      row.tools > 0 && counted(row.tools, "tool"),
      row.tokens_in && "#{thousands(row.tokens_in)} in",
      row.tokens_cached not in [nil, 0] && "#{thousands(row.tokens_cached)} already read",
      row.tokens_out && "#{thousands(row.tokens_out)} out",
      row.effort && row.effort != "none" && "effort #{row.effort}",
      row.last && "last to finish",
      row.outcome in ["failed", "error", "wrong"] && "failed",
      row.outcome == "refused" && "you said no"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  @doc "A whole number with commas."
  def thousands(n), do: n |> Integer.to_string() |> String.replace(~r/(?<=\d)(?=(\d{3})+$)/, ",")

  defp counted(1, word), do: "1 #{word}"
  defp counted(n, word), do: "#{n} #{word}s"

  ## What stands out

  @doc """
  What stands out in a request, each `%{what, says}`: only what its own times
  and counts show, so a reader can check each against the rows. None for a
  quick one.
  """
  def hints(%{ms: ms, rows: rows, placed: placed}) when is_integer(ms) and ms > 0 do
    top = Enum.filter(rows, &(&1.depth == 0))

    [
      placed && before_large(top, ms),
      loading(rows),
      tried(rows),
      waited(rows, ms),
      placed && slowest(rows),
      repeated(rows),
      read_again(rows)
    ]
    |> Enum.filter(& &1)
  end

  def hints(_), do: []

  defp hint(what, says), do: %{what: what, says: says}

  defp before_large(top, ms) do
    with %{start_ms: at} when at >= 2_000 <- Enum.find(top, &(&1.kind in ["large", "large_wait", "agents"])),
         true <- at / ms >= 0.25 do
      hint("before_large", "#{time(at)} (#{round(at / ms * 100)}%) went before the large model was asked.")
    else
      _ -> nil
    end
  end

  defp loading(rows) do
    case Enum.filter(rows, &(&1.kind == "load" and &1.ms >= 3_000)) do
      [] ->
        nil

      list ->
        hint(
          "loading",
          "#{list |> Enum.map(& &1.model) |> Enum.uniq() |> Enum.join(", ")} had to load first: #{time(sum(list))}."
        )
    end
  end

  defp tried(rows) do
    list = Enum.filter(rows, &(&1.kind in ["try", "specialist"] and &1.outcome in ["wrong", "error"]))
    if sum(list) >= 1_000, do: hint("tried", "#{time(sum(list))} went on small models that couldn't answer it.")
  end

  defp waited(rows, ms) do
    all = rows |> Enum.filter(&(&1.kind == "you")) |> sum()
    if all >= 5_000 and all / ms >= 0.25, do: hint("waited", "#{time(all)} was waiting for you to answer.")
  end

  # The answer waits for every agent, so one that ends long after the rest is what to shorten.
  defp slowest(rows) do
    ends = for %{kind: "agent", depth: 1} = r <- rows, do: {r.start_ms + r.ms, r.label}

    with [{last, label}, {before, _} | _] <- Enum.sort(ends, :desc), late when late >= 2_000 <- last - before do
      hint("slowest", "#{String.capitalize(label)} finished #{time(late)} after the others, and the answer waited for it.")
    else
      _ -> nil
    end
  end

  defp repeated(rows) do
    {tool, list} =
      rows
      |> Enum.filter(&(&1.kind == "tool"))
      |> Enum.group_by(& &1.tool)
      |> Enum.max_by(&length(elem(&1, 1)), fn -> {nil, []} end)

    if length(list) >= 5, do: hint("repeated", "#{tool} was called #{length(list)} times, #{time(sum(list))} in all.")
  end

  # A call has all that the one before it read, and more. What of that its server didn't still have was read twice.
  # What's new to it, such as what a tool gave back, isn't counted.
  defp read_again(rows) do
    twice =
      rows
      |> Enum.filter(&(&1.kind == "large" and is_integer(&1.tokens_in) and is_integer(&1.tokens_cached)))
      |> Enum.group_by(&{&1.parent, &1.model})
      |> Enum.flat_map(fn {_, calls} ->
        Enum.zip_with(calls, tl(calls), &(min(&1.tokens_in, &2.tokens_in) - &2.tokens_cached))
      end)
      |> Enum.filter(&(&1 >= 2_000))

    if twice != [] do
      said =
        "#{thousands(Enum.sum(twice))} tokens were read a second time, in #{counted(length(twice), "call")}: the model's server no longer had them."

      hint("read_again", said)
    end
  end

  defp sum(list), do: Enum.sum_by(list, & &1.ms)

  @doc "How long, for someone to read."
  def time(nil), do: "-"
  def time(ms) when ms < 1000, do: "#{ms} ms"
  def time(ms) when ms < 60_000, do: "#{Float.round(ms / 1000, 1)} s"
  def time(ms), do: "#{Float.round(ms / 60_000, 1)} min"
end
