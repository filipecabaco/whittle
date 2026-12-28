defmodule Whittle.TUI.ChatDraw do
  @moduledoc """
  Draws the Chat screen of `whittle tui` from `Whittle.TUI.ChatState`, as the
  panels and pieces `Whittle.TUI.Draw` works in: the chats down the side, and
  the one that's shown, with what's being written under it. In a narrow window
  the list takes the screen while it's being looked through.

  What was said is laid out from the end, only as far as shows, so a long chat
  draws as fast as a short one.
  """
  alias Whittle.TUI.{ChatState, Draw}

  @split 96
  @side 32
  # What's written, at most, and the choices of a question.
  @writing 6
  # And of what a `/` lists.
  @listed 10
  # And of what's waiting to be sent.
  @waiting 4

  @doc "The panels, for a screen `w` wide and `h` high."
  def panels(c, w, h) do
    cond do
      w >= @split -> [[side(c, @side, h), chat(c, w - @side, h)]]
      c.focus == :list -> [[side(c, w, h)]]
      true -> [[chat(c, w, h)]]
    end
  end

  ## The chats

  defp side(c, w, h) do
    inner = w - 4
    rows = ChatState.rows(c)

    lines =
      for {row, i} <- Enum.with_index(rows) do
        here? = c.focus == :list and i == c.at
        mark = if here?, do: {"▍ ", :accent}, else: {"  ", :plain}
        tone = if here? or row.id == c.shown, do: :picked, else: :plain
        title = if row.id == :new, do: "New chat", else: one_line(row.title || "Untitled")
        {right, right_tone} = aside(c, row)
        room = inner - 2 - Draw.width(right) - 1
        title = Draw.cut(title, room)
        [mark, {title, tone}, {String.duplicate(" ", max(room - Draw.width(title), 0) + 1), :plain}, {right, right_tone}]
      end

    note =
      case {c.loaded, ChatState.elsewhere(c)} do
        {false, _} -> [[], [{"Reading your chats…", :muted}]]
        {_, 0} -> []
        {_, n} -> [[], [{"f", :key}, {"  #{n} more in other folders", :muted}]]
      end

    list = Draw.window(lines, c.at, h - 2 - length(note))
    Draw.panel(if(c.all, do: "Every chat", else: "Chats here"), w, h, list ++ note)
  end

  # What a chat is doing, or else when it was last added to.
  defp aside(c, row) do
    case c.open[row.id] do
      %{asks: [_ | _]} -> {"asks you", :warning}
      %{turn: turn} when is_binary(turn) -> {"going", :accent}
      _ -> {ago(row.at), :muted}
    end
  end

  @doc "How long ago an ISO 8601 time was, in a few characters."
  def ago(at, now \\ DateTime.utc_now())

  def ago(at, now) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _} ->
        case DateTime.diff(now, at) do
          s when s < 60 -> "now"
          s when s < 3600 -> "#{div(s, 60)}m"
          s when s < 86_400 -> "#{div(s, 3600)}h"
          s -> "#{div(s, 86_400)}d"
        end

      _ ->
        ""
    end
  end

  def ago(_, _), do: ""

  ## The one that's shown

  defp chat(c, w, h) do
    t = ChatState.talk(c)
    inner = w - 4
    under = under(c, t, inner, h)
    room = max(h - 2 - length(under), 1)
    said = if t.said == [] and nobody?(c), do: nobody(inner), else: said(t, inner, room, t.scroll)
    title = if t.title, do: one_line(t.title), else: "New chat"
    Draw.panel(title, w, h, said ++ List.duplicate([], max(room - length(said), 0)) ++ under, aside: folder(t.cwd))
  end

  defp folder(nil), do: nil
  defp folder(cwd), do: if(cwd == System.user_home(), do: "~", else: Path.basename(cwd))

  @doc "How many lines up the chat that's shown can be scrolled, in a window of `size`."
  def furthest(c, {w, h}) do
    # As `Whittle.TUI.Draw.frame/2` has it: the tabs, their rule and the keys take three lines.
    {w, h} = {max(w, 40), max(h, 10) - 3}
    inner = if(w >= @split, do: w - @side, else: w) - 4
    t = ChatState.talk(c)
    room = max(h - 2 - length(under(c, t, inner, h)), 1)
    lines = t |> entries() |> Enum.sum_by(&length(entry(&1, t, inner)))
    max(lines - room, 0)
  end

  defp entries(t), do: t.still || t.said

  @doc "How many lines what's asked about has, in a window `w` wide."
  def asked_about(ask, w), do: length(content(ask.call["content"], if(w >= @split, do: w - @side, else: w) - 6))

  # With no model of any size here, nothing could answer.
  defp nobody?(c), do: c.loaded and c.large == [] and not c.small

  defp nobody(w) do
    [
      {"No models here yet, so nothing can answer. In your shell, this adds the starter set:", :muted},
      {"", :muted},
      {"whittle setup", :plain}
    ]
    |> Enum.flat_map(fn {text, tone} -> text |> Draw.wrap(w) |> Enum.map(&[{&1, tone}]) end)
  end

  # The `room` lines that are `up` from the end. The latest is first, so only what shows is laid out.
  defp said(%{said: []} = t, w, _, _) do
    if t.turn do
      []
    else
      [
        "Ask for anything. A small model answers if one does that, and the large model takes the rest: it can read this folder, run commands and look online, and it asks before anything that could lose something.",
        "",
        "Type / for commands and your skills."
      ]
      |> Enum.flat_map(&Draw.wrap(&1, w))
      |> Enum.map(&[{&1, :muted}])
    end
  end

  defp said(t, w, room, up) do
    lines =
      Enum.reduce_while(entries(t), [], fn e, acc ->
        acc = entry(e, t, w) ++ acc
        if length(acc) >= room + up, do: {:halt, acc}, else: {:cont, acc}
      end)

    up = min(up, max(length(lines) - room, 0))
    lines |> Enum.drop(-up) |> Enum.take(-room)
  end

  # Each ends in an empty line, but for steps, which follow one another.
  defp entry({:you, text}, _, w), do: lead(text, w, {"▸ ", :accent}, :bold) ++ [[]]
  defp entry({:whittle, text}, _, w), do: prose(text, w) ++ [[]]
  defp entry({:note, text}, _, w), do: lead(text, w, {"  ", :plain}, :warning) ++ [[]]

  defp entry({:answered, title, answer}, _, w),
    do: lead("You said: #{answer}#{if title, do: ", to: #{one_line(title)}"}", w, {"  ", :plain}, :muted)

  defp entry({:plan, entries}, _, w) do
    steps =
      for %{"content" => what, "status" => status} <- entries do
        {mark, tone} =
          case status do
            "completed" -> {"✓ ", :success}
            "in_progress" -> {"▸ ", :accent}
            _ -> {"○ ", :muted}
          end

        lead(what, w - 2, {mark, tone}, if(status == "completed", do: :muted, else: :plain)) |> Enum.map(&[{"  ", :plain} | &1])
      end

    [[{"Its plan", :muted}] | Enum.concat(steps)] ++ [[]]
  end

  defp entry({:step, step}, t, w) do
    {mark, tone} =
      case step.status do
        "completed" -> {"✓ ", :success}
        "failed" -> {"✗ ", :error}
        "stopped" -> {"■ ", :muted}
        _ -> {"· ", :accent}
      end

    detail = if t.steps, do: detail(step, w - 4), else: []
    pictures = for p <- step.pictures, do: [{"  ▣ ", :accent}, {p.about, :plain}, {"  ctrl+p opens the latest", :muted}]
    lead(step(step.title, t.cwd), w, {mark, tone}, :muted) ++ pictures ++ Enum.map(detail, &[{"    ", :plain} | &1])
  end

  @doc "What a step does, on one line, with paths in the chat's folder as they are from there."
  def step(title, cwd), do: title |> one_line() |> here(cwd)

  defp here(text, "/" <> _ = cwd),
    do: text |> String.replace(cwd <> "/", "") |> String.replace(~r/#{Regex.escape(cwd)}(?=\s|\z)/u, "this folder")

  defp here(text, _), do: text

  # All a step showed and printed.
  defp detail(step, w) do
    printed =
      Enum.flat_map(step.ran, fn
        {_, nil} ->
          [[{"still running", :muted}]]

        {_, r} ->
          [[{ended(r.exit), :muted}]] ++ if(r.cut, do: [[{"[the start was cut]", :muted}]], else: []) ++ plain(r.out, w, :plain)
      end)

    case content(step.shown, w) ++ printed do
      [] -> [[{"It showed nothing.", :muted}]]
      lines -> lines
    end
  end

  defp ended(%{"exitCode" => 0}), do: "It ran:"
  defp ended(%{"exitCode" => code}), do: "It failed (#{code}):"
  defp ended(_), do: "It was stopped:"

  # What a step, or a question, shows: words, or a file before and after.
  defp content(shown, w) do
    Enum.flat_map(List.wrap(shown), fn
      %{"type" => "diff", "path" => path} = d -> [[{path, :bold}] | diff(d["oldText"] || "", d["newText"] || "", w)]
      %{"content" => %{"text" => text}} -> prose(text, w)
      _ -> []
    end)
  end

  # Only what changes, with how much between is the same.
  defp diff(old, new, w) do
    old = if old == "", do: [], else: String.split(old, "\n")

    old
    |> List.myers_difference(String.split(new, "\n"))
    |> Enum.flat_map(fn
      {:eq, lines} when length(lines) > 4 -> [[{"  … #{length(lines)} lines the same", :muted}]]
      {:eq, lines} -> Enum.flat_map(lines, &lead(&1, w, {"  ", :plain}, :muted))
      {:del, lines} -> Enum.flat_map(lines, &lead(&1, w, {"- ", :error}, :plain))
      {:ins, lines} -> Enum.flat_map(lines, &lead(&1, w, {"+ ", :success}, :plain))
    end)
  end

  ## Under it: a question, or what's being written, and who answers

  defp under(c, t, w, h) do
    rule = [{String.duplicate("─", w), :border}]
    # Something new was said below what's shown.
    more = if t.still && t.still != t.said, do: [[{"▾ more was said below", :accent}]], else: []
    more ++ [rule] ++ asked(c, t, w, h) ++ [who(c, t, w)]
  end

  defp asked(%{pick: %{} = p}, _, _, h) do
    title = if p.what == "model", do: "Which large model answers in this chat?", else: "How much should it think first?"

    rows =
      for {name, i} <- Enum.with_index(p.options),
          do: if(i == p.at, do: [{"▍ ", :accent}, {name, :picked}], else: [{"  ", :plain}, {name, :plain}])

    [[{title, :bold}] | Draw.window(rows, p.at, max(div(h, 3), 3))]
  end

  # What it wants to do shows whole, so it's scrolled through like the rest, and the answers stay put.
  defp asked(_, %{asks: [ask | rest]} = t, w, h) do
    title = lead(one_line(ask.call["title"] || "May it do this?"), w, {"? ", :warning}, :bold)
    about = content(ask.call["content"], w - 2) |> Enum.map(&[{"  ", :plain} | &1])

    options =
      for {o, i} <- Enum.with_index(ask.options),
          do: if(i == t.ask_at, do: [{"▍ ", :accent}, {o["name"], :picked}], else: [{"  ", :plain}, {o["name"], :plain}])

    more = if rest != [], do: [[{"  and #{length(rest)} more to answer after this", :muted}]], else: []
    # Room is left for some of the chat above it. What's cut is said, with the key that shows it.
    room = max(h - length(title) - length(options) - 8, 2)
    top = min(t.ask_top, max(length(about) - room + 1, 0))

    about =
      if length(about) > room,
        do:
          Enum.slice(about, top, room - 1) ++
            [[{"  lines #{top + 1}-#{top + room - 1} of #{length(about)}, ", :muted}, {"PgUp PgDn", :key}]],
        else: about

    title ++ about ++ options ++ more
  end

  defp asked(c, t, w, h) do
    hints = listed(c, ChatState.commands(c), t, h)

    cursor = if c.focus == :write, do: "▏", else: ""
    lines = (t.before <> cursor <> t.after) |> String.split("\n") |> Enum.flat_map(&Draw.wrap(&1, w - 2))
    at = if cursor == "", do: length(lines) - 1, else: Enum.find_index(lines, &String.contains?(&1, cursor)) || 0

    written =
      lines
      |> Enum.with_index()
      |> Enum.map(fn {l, i} -> [{if(i == 0, do: "▸ ", else: "  "), :accent}, {l, :plain}] end)
      |> Draw.window(at, @writing)

    written = if t.before <> t.after == "", do: [[{"▸ ", :accent}, {cursor, :plain}, {"Ask Whittle", :muted}]], else: written
    waiting(t, w) ++ hints ++ written
  end

  # What's waiting to be sent, a line for each. The up arrow gives the last one back whole.
  defp waiting(%{queue: []}, _), do: []

  defp waiting(%{queue: queue} = t, w) do
    head = if t.turn, do: "Goes once this is answered. Enter sends it now", else: "Not sent yet. Enter sends it"
    {shown, more} = Enum.split(queue, @waiting)
    rows = for text <- shown, do: [{"  ◦ ", :accent}, {text |> one_line() |> Draw.cut(w - 4), :plain}]
    more = if more != [], do: [[{"    and #{length(more)} more", :muted}]], else: []
    [[{"  " <> head, :muted}] | rows] ++ more
  end

  # What can come after a `/`: each with what it does, lined up, and what it is when it isn't Whittle's own.
  defp listed(_, nil, _, _), do: []

  defp listed(c, [], _, _) do
    said = if ChatState.finding?(c), do: "Looking for your skills…", else: "No command or skill is called that."
    [[{"  " <> said, :muted}]]
  end

  defp listed(c, list, t, h) do
    at = min(t.menu, length(list) - 1)
    room = h |> div(3) |> max(3) |> min(@listed)
    shown = list |> Enum.with_index() |> Draw.window(at, room)
    names = shown |> Enum.map(fn {m, _} -> Draw.width("/" <> m.name) end) |> Enum.max() |> min(34)

    rows =
      for {m, i} <- shown do
        name = Draw.pad(Draw.cut("/" <> m.name, names), names)
        kind = if m.kind == :skill, do: "skill  ", else: ""

        [
          if(i == at, do: {"▍ ", :accent}, else: {"  ", :plain}),
          {name, if(i == at, do: :picked, else: :plain)},
          {"  ", :plain},
          {kind, :key},
          {one_line(m.about), :muted}
        ]
      end

    count = if length(list) > room, do: "  #{at + 1} of #{length(list)}"
    more = if ChatState.finding?(c), do: "#{count}  Looking for your skills…", else: count
    rows ++ if(more, do: [[{more, :muted}]], else: [])
  end

  defp who(%{large: []}, _, _), do: [{"Small models only. To add a large one: whittle large add NAME mlx MODEL", :muted}]

  defp who(c, _, _) do
    effort = ChatState.option(c, "effort")
    effort = if effort == "default", do: "", else: ", thinking #{effort}"

    [
      {"For what no small model does: ", :muted},
      {ChatState.option(c, "model") || "no large model picked", :plain},
      {effort, :plain}
    ]
  end

  ## Text

  # Text with a mark before its first line, and the rest lined up under it.
  defp lead(text, w, {mark, mark_tone}, tone) do
    pad = String.duplicate(" ", Draw.width(mark))

    text
    |> String.split("\n")
    |> Enum.flat_map(&Draw.wrap(&1, w - Draw.width(mark)))
    |> Enum.with_index()
    |> Enum.map(fn {l, i} -> [if(i == 0, do: {mark, mark_tone}, else: {pad, :plain}), {l, tone}] end)
  end

  defp plain(text, w, tone),
    do:
      text
      |> tidy()
      |> String.trim_trailing()
      |> String.split("\n")
      |> Enum.flat_map(&Draw.wrap(&1, w))
      |> Enum.map(&[{&1, tone}])

  # Markdown, lightly: headings and what's between ** are bold, and code is set in, as it's written.
  defp prose(text, w) do
    text
    |> tidy()
    |> String.trim()
    |> String.split("\n")
    |> Enum.map_reduce(false, fn line, code? ->
      cond do
        line =~ ~r/\A\s*```/ -> {[], not code?}
        code? -> {Enum.map(hard(line, w - 2), &[{"  ", :plain}, {&1, :plain}]), true}
        m = Regex.run(~r/\A\#{1,6}\s+(.*)\z/, line) -> {line_of(Enum.at(m, 1), w, :bold), false}
        # What an item in a list goes on with lines up under it.
        m = Regex.run(~r/\A(\s*(?:[-*•]|\d+[.)])\s+)(\S.*)\z/u, line) -> {item(m, w), false}
        true -> {line_of(line, w, :plain), false}
      end
    end)
    |> elem(0)
    |> Enum.concat()
  end

  defp item([_, mark, rest], w) do
    mark = Draw.cut(mark, div(w, 2), "")
    pad = String.duplicate(" ", Draw.width(mark))

    rest
    |> line_of(w - Draw.width(mark), :plain)
    |> Enum.with_index()
    |> Enum.map(fn {l, i} -> [{if(i == 0, do: mark, else: pad), :plain} | l] end)
  end

  # Code keeps its spaces, so it's cut where the window ends, not between words.
  defp hard(line, w) do
    if Draw.width(line) <= w do
      [line]
    else
      start = Draw.cut(line, w, "")
      [start | hard(String.replace_prefix(line, start, ""), w)]
    end
  end

  # Bold can go on from one line of the window to the next.
  defp line_of(line, w, tone) do
    {lines, _} =
      line
      |> Draw.wrap(w)
      |> Enum.map_reduce(false, fn l, bold? ->
        parts = String.split(l, "**")

        {pieces, last} =
          Enum.map_reduce(parts, bold?, fn part, bold? -> {{part, if(bold?, do: :bold, else: tone)}, not bold?} end)

        {pieces, not last}
      end)

    # A lone ** isn't the start of anything.
    if rem(length(String.split(line, "**")), 2) == 1, do: lines, else: Enum.map(Draw.wrap(line, w), &[{&1, tone}])
  end

  # A terminal's own codes in what a program printed would be drawn over the screen.
  defp tidy(text) do
    text
    |> String.replace(~r/\r\n?/, "\n")
    |> String.replace("\t", "    ")
    |> Whittle.Output.plain()
  end

  defp one_line(text), do: text |> tidy() |> String.split() |> Enum.join(" ")
end
