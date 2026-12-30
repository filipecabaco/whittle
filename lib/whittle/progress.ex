defmodule Whittle.Progress do
  @moduledoc """
  How far long work has got: a download by its bytes, teaching by its steps,
  an install by the lines it prints.

  The work calls `report/1` with what it knows, as a map of any of `:done`
  and `:total`, numbers, `:unit`, `:bytes` for a download, and `:line`, the
  latest thing it said. Whoever started it says where that goes, with
  `with/2`: `whittle tui` draws a bar in a dialog, and a terminal a bar on
  stderr (`terminal/0`). With nobody listening, it goes nowhere, so work
  reports whatever runs it.

  `read/2` puts each report together with what was known before, and reads a
  line for how far it says it's got: `epoch 2/6 step 40` as a training run
  prints, `step 40 of 120` as the orchestrator's, and `42%`.
  """

  defmodule Lines do
    @moduledoc false
    # What a command printed, each line reported as it comes, split at a newline or a carriage
    # return, as progress bars redraw with one.
    defstruct got: [], rest: ""

    defimpl Collectable do
      def into(acc) do
        fun = fn
          %{rest: rest} = acc, {:cont, chunk} ->
            parts = String.split(rest <> chunk, ~r/[\r\n]/)
            {done, [rest]} = Enum.split(parts, -1)
            Enum.each(done, &Whittle.Progress.line/1)
            %{acc | got: [acc.got, Enum.map(done, &[&1, "\n"])], rest: rest}

          %{rest: rest} = acc, :done ->
            Whittle.Progress.line(rest)
            acc

          _, :halt ->
            :ok
        end

        {acc, fun}
      end
    end
  end

  @key {__MODULE__, :report}

  @doc "Runs `fun` with each report going to `report`, a function of one map, or nowhere for nil."
  def with(report, fun) do
    was = Process.get(@key)
    if report, do: Process.put(@key, report), else: Process.delete(@key)

    try do
      fun.()
    after
      if was, do: Process.put(@key, was), else: Process.delete(@key)
    end
  end

  @doc "Where reports go from this process, to hand to another, or nil."
  def reporter, do: Process.get(@key)

  @doc "Says how far it's got, to whoever's listening."
  def report(update) when is_map(update) do
    case Process.get(@key) do
      nil -> :ok
      report -> tap(:ok, fn _ -> report.(update) end)
    end
  end

  @doc "Says the latest line of what it's doing, if it has anything in it."
  def line(text) when is_binary(text) do
    case plain(text) do
      "" -> :ok
      text -> report(%{line: text})
    end
  end

  @doc """
  Says it's on hold, and what for: a large model waiting for room. It's a
  report like any other, marked `held`, so somewhere that shows nothing else
  can still show it (`held_only/1`).
  """
  def held(text) when is_binary(text), do: report(%{line: text, held: true})

  @doc "A function for `with/2` that passes on only what's `held/1`, as its text."
  def held_only(say) do
    fn
      %{held: true, line: text} -> say.(text)
      _ -> :ok
    end
  end

  @doc "A line as plain text to show: no colours or cursor moves, nothing that isn't UTF-8, and trimmed."
  def plain(text) do
    text
    |> String.replace_invalid()
    |> String.replace(~r/\e\[[0-9;?]*[A-Za-z]|\e\][^\a]*\a|[\x00-\x08\x0b-\x1f\x7f]/u, "")
    |> String.trim()
  end

  @doc """
  A collectable for `System.cmd/3`'s `:into`, that reports each line as it
  comes and keeps all of it: `text/1` gives what was printed.
  """
  def lines, do: %__MODULE__.Lines{}

  @doc "What a command printed, from `lines/0`."
  def text(%__MODULE__.Lines{got: got, rest: rest}), do: IO.iodata_to_binary([got, rest])

  ## Putting it together

  @doc """
  What's known now, from what was known, `progress`, and a report. A line on
  its own is read for how far it says it's got; one that says nothing about
  that leaves the bar as it was.
  """
  def read(progress, %{line: line} = update) when map_size(update) == 1 do
    progress |> Map.put(:line, line) |> Map.merge(said(progress, line))
  end

  def read(progress, update), do: Map.merge(progress, update)

  # epoch 2/6 step 40: the steps in an epoch are known once the first is done,
  # from the last step it said.
  defp said(progress, line) do
    cond do
      m = Regex.run(~r/\bepoch (\d+)\/(\d+)(?:\D+step (\d+))?/i, line) ->
        [epoch, epochs] = m |> Enum.slice(1, 2) |> Enum.map(&String.to_integer/1)
        step = if s = Enum.at(m, 3), do: String.to_integer(s)
        per = steps_per(progress, epoch, step)

        # A line with no step, such as its mean loss, is the end of an epoch.
        {done, total} =
          cond do
            per -> {(epoch - 1) * per + min(step || per, per), epochs * per}
            step -> {epoch - 1, epochs}
            true -> {epoch, epochs}
          end

        %{
          done: done,
          total: total,
          unit: nil,
          said: "epoch #{epoch} of #{epochs}",
          epoch: epoch,
          step: max(step || 0, if(progress[:epoch] == epoch, do: progress[:step] || 0, else: 0)),
          per: per
        }

      m = Regex.run(~r/\bstep (\d+) of (\d+)/i, line) ->
        [done, total] = m |> tl() |> Enum.map(&String.to_integer/1)
        %{done: done, total: total, unit: nil, said: "step #{done} of #{total}"}

      m = Regex.run(~r/(?<![\d.])(\d{1,3}(?:\.\d+)?)\s?%/, line) ->
        {pct, _} = Float.parse(Enum.at(m, 1))
        if pct <= 100, do: %{done: pct, total: 100, unit: nil, said: nil}, else: %{}

      true ->
        %{}
    end
  end

  defp steps_per(progress, epoch, _step) do
    cond do
      progress[:per] -> progress[:per]
      # A later epoch: the last one's steps were all of them.
      progress[:epoch] && epoch > progress[:epoch] && (progress[:step] || 0) > 0 -> progress[:step]
      true -> nil
    end
  end

  @doc "How much is done, from 0 to 1, or nil if it isn't known."
  def share(%{done: done, total: total}) when is_number(done) and is_number(total) and total > 0,
    do: min(max(done / total, 0), 1)

  def share(_), do: nil

  @doc "What's done, said plainly: `12.3 of 40.1 MB`, `epoch 2 of 6`, or nil."
  def said(%{unit: :bytes, done: done, total: total}) when is_number(done) and is_number(total),
    do: "#{mb(done)} of #{mb(total)} MB"

  def said(%{said: said}) when is_binary(said), do: said
  def said(_), do: nil

  defp mb(bytes), do: :erlang.float_to_binary(bytes / 1_000_000, decimals: 1)

  @doc "A bar `w` wide with `share` of it filled, to an eighth of a column, as the Stats screen's bars."
  def bar(share, w) do
    eighths = round(min(max(share, 0), 1) * w * 8)
    part = Enum.at(["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"], rem(eighths, 8))
    filled = String.duplicate("█", div(eighths, 8)) <> part
    {filled, String.duplicate("░", w - String.length(filled))}
  end

  @doc "A share as a percentage, such as `42%`."
  def pct(share), do: "#{trunc(share * 100)}%"

  ## On a terminal

  @doc """
  Draws reports as a bar on stderr, over and over on one line, if stderr is a
  terminal, or else nil, so nothing's drawn into a file or a pipe. Wrapped in
  `on_terminal/1`, the line is cleared at the end.
  """
  def terminal(tty? \\ :prim_tty.isatty(:stderr) == true) do
    if tty? do
      fn update ->
        known = read(Process.get({__MODULE__, :drawn}, %{}), update)
        Process.put({__MODULE__, :drawn}, known)
        now = System.monotonic_time(:millisecond)

        # A tenth of a second apart at most, but the end always.
        if now - Process.get({__MODULE__, :at}, 0) >= 100 or share(known) == 1 do
          Process.put({__MODULE__, :at}, now)
          IO.write(:stderr, "\r\e[2K" <> drawn(known, columns()))
        end
      end
    end
  end

  @doc "Runs `fun` with reports drawn on the terminal, if there is one, and clears the line after."
  def on_terminal(fun) do
    case terminal() do
      nil ->
        fun.()

      report ->
        try do
          __MODULE__.with(report, fun)
        after
          if Process.delete({__MODULE__, :drawn}), do: IO.write(:stderr, "\r\e[2K")
          Process.delete({__MODULE__, :at})
        end
    end
  end

  @doc "A report as a line `w` wide: a bar and how much is done, if that's known, and the latest line."
  def drawn(progress, w) do
    line = progress[:line] || ""

    case share(progress) do
      nil ->
        cut("  … " <> line, w)

      share ->
        {filled, empty} = bar(share, 24)
        said = said(progress)
        cut("  #{filled}#{empty} #{pct(share)}#{if said, do: "  " <> said, else: ""}  #{line}", w)
    end
  end

  defp cut(text, w), do: if(String.length(text) > w, do: String.slice(text, 0, max(w - 1, 0)) <> "…", else: text)

  defp columns do
    case :io.columns(:standard_error) do
      {:ok, n} -> n - 1
      _ -> 79
    end
  end
end
