defmodule Whittle.TUI.Markdown do
  @moduledoc """
  An answer's Markdown as lines of `{text, tone}` pieces, for `Whittle.TUI.ChatDraw`.
  MDEx reads it, and what's drawn is Whittle's own.

  Nothing in it is left out. A link shows where it goes, HTML shows as it's
  written, and so does what Markdown itself wouldn't show, such as `[1]: https://…`
  or a table with a row longer than its heads.
  A line break in a paragraph stays one, since small models answer in lines.

  Only for what's read. What someone's asked to agree to is shown as it came, in `ChatDraw`.
  """
  alias Whittle.Output
  alias Whittle.TUI.Draw

  @options [extension: [table: true, strikethrough: true, tasklist: true, autolink: true]]
  # Narrower than this, what's nested isn't set in further.
  @narrow 12
  # The least a table's column takes: with less room, each row is a list instead.
  @column 6
  @between " │ "

  @doc "The lines of `text`, each at most `w` columns wide."
  def lines(text, w) do
    text = text |> Output.drawable() |> String.trim()

    case MDEx.parse_document(text, @options) do
      {:ok, %{nodes: nodes}} -> document(nodes, text |> String.split("\n") |> List.to_tuple(), w)
      {:error, _} -> text |> String.split("\n") |> Enum.flat_map(&Draw.wrap(&1, w)) |> Enum.map(&[{&1, :plain}])
    end
  end

  # Between two blocks, the lines of the source that are in neither, which Markdown takes for its own.
  defp document(nodes, source, w) do
    {lines, next} =
      Enum.flat_map_reduce(nodes, 1, fn node, next ->
        {first, last} = span(node)
        {between(source, next, first - 1, w) ++ whole(node, source, w), max(last + 1, next)}
      end)

    lines ++ between(source, next, tuple_size(source), w)
  end

  # As it's written, if Markdown leaves some of it out.
  defp whole(node, source, w) do
    if left_out?(node, source) do
      {first, last} = span(node)
      Enum.flat_map(first..last, &verbatim(elem(source, &1 - 1), w))
    else
      block(node, w)
    end
  end

  # A row's cells past the last head go, and it ends well after the last one kept.
  defp left_out?(%MDEx.Table{nodes: rows}, _) do
    Enum.any?(rows, fn %{nodes: cells, sourcepos: %{end: {_, ends}}} ->
      match?(%{sourcepos: %{end: {_, last}}} when ends > last + 1, List.last(cells))
    end)
  end

  defp left_out?(%struct{nodes: nodes} = node, source)
       when struct in [MDEx.BlockQuote, MDEx.List, MDEx.ListItem, MDEx.TaskItem] do
    {first, last} = span(node)
    drawn = for n <- nodes, {from, to} = span(n), line <- from..to//1, into: MapSet.new(), do: line

    Enum.any?(first..last//1, &(&1 not in drawn and elem(source, &1 - 1) =~ ~r/\]:/)) or
      Enum.any?(nodes, &left_out?(&1, source))
  end

  defp left_out?(_, _), do: false

  defp between(_, from, to, _) when to < from, do: []

  defp between(source, from, to, w) do
    from..to
    |> Enum.map(&(source |> elem(&1 - 1) |> String.trim_trailing()))
    |> Enum.dedup()
    |> Enum.flat_map(fn
      "" -> [[]]
      line -> words([{line, :muted}], w)
    end)
  end

  # What's in a quote or a list, with an empty line where there was one.
  defp blocks(nodes, w) do
    {lines, _} =
      Enum.flat_map_reduce(nodes, nil, fn node, before ->
        {first, last} = span(node)
        {if(before && first > before + 1, do: [[]], else: []) ++ block(node, w), last}
      end)

    lines
  end

  defp span(%{sourcepos: %{start: {first, _}, end: {last, _}}}), do: {first, last}

  defp block(%MDEx.Heading{nodes: nodes}, w), do: inline(nodes, [:bold], w)
  defp block(%MDEx.Paragraph{nodes: nodes}, w), do: inline(nodes, [], w)
  defp block(%MDEx.ThematicBreak{}, w), do: [[{String.duplicate("─", w), :border}]]
  defp block(%MDEx.BlockQuote{nodes: nodes}, w), do: set_in({"│ ", :border}, {"│ ", :border}, w, &blocks(nodes, &1))
  defp block(%MDEx.List{nodes: nodes}, w), do: blocks(nodes, w)

  defp block(%MDEx.ListItem{list_type: :ordered} = item, w),
    do: item(item, {"#{item.start}#{if item.delimiter == :paren, do: ")", else: "."} ", :plain}, w)

  defp block(%MDEx.ListItem{} = item, w), do: item(item, {"#{item.bullet_char} ", :plain}, w)
  defp block(%MDEx.TaskItem{} = item, w), do: item(item, if(item.checked, do: {"✓ ", :success}, else: {"○ ", :muted}), w)

  # Its language, or whatever else is said of it, then the code as it's written.
  defp block(%MDEx.CodeBlock{info: info, literal: code}, w) do
    about = if clean(info) == "", do: [], else: words([{clean(info), :muted}], w - 2)
    Enum.map(about ++ verbatim(code, w - 2), &[{"  ", :plain} | &1])
  end

  defp block(%MDEx.HtmlBlock{literal: html}, w), do: verbatim(html, w)
  defp block(%MDEx.Table{nodes: rows, alignments: sides}, w), do: table(for(r <- rows, do: r.nodes), sides, w)
  defp block(%{nodes: [_ | _] = nodes}, w), do: blocks(nodes, w)
  defp block(%{literal: text}, w) when is_binary(text), do: verbatim(text, w)
  defp block(_, _), do: []

  defp item(%{nodes: []}, mark, _), do: [[mark]]

  defp item(%{nodes: nodes}, {text, _} = mark, w),
    do: set_in(mark, {String.duplicate(" ", Draw.width(text)), :plain}, w, &blocks(nodes, &1))

  # `mark` before the first line and `pad` before the rest, while there's room for them.
  defp set_in({text, _} = mark, pad, w, lines) do
    case w - Draw.width(text) do
      room when room < @narrow -> lines.(w)
      room -> room |> lines.() |> Enum.with_index(fn line, i -> [if(i == 0, do: mark, else: pad) | line] end)
    end
  end

  @doc "Text exactly as it is, its spaces too: a line that's too long is cut where the room ends."
  def verbatim(text, w), do: text |> clean() |> String.trim_trailing("\n") |> String.split("\n") |> Enum.flat_map(&hard(&1, w))

  defp hard(line, w), do: line |> pieces_of(max(w, 2)) |> Enum.map(&[{&1, :plain}])

  defp pieces_of(text, w) do
    case Draw.width(text) <= w || Draw.cut(text, w, "") do
      true -> [text]
      # Not even its first character fits, so it's left whole.
      "" -> [text]
      start -> [start | pieces_of(String.replace_prefix(text, start, ""), w)]
    end
  end

  # An entity, such as `&#27;`, can be a character a terminal acts on, so it's cleaned once it's read.
  defp clean(nil), do: ""
  defp clean(text), do: if(plain?(text), do: text, else: Output.drawable(text))

  # Nearly all of it is, and this is far quicker than cleaning it.
  defp plain?(<<c, rest::binary>>) when c in 32..126 or c == ?\n, do: plain?(rest)
  defp plain?(rest), do: rest == ""

  ## What's in a line

  defp inline(nodes, marks, w), do: nodes |> pieces(marks) |> broken() |> Enum.flat_map(&words(&1, w))

  defp pieces(nodes, marks), do: Enum.flat_map(nodes, &piece(&1, marks))

  defp piece(%MDEx.Text{literal: text}, marks), do: [{clean(text), tone(marks)}]
  defp piece(%MDEx.Strong{nodes: nodes}, marks), do: pieces(nodes, [:bold | marks])
  defp piece(%MDEx.Emph{nodes: nodes}, marks), do: pieces(nodes, [:italic | marks])
  # Breeze can't strike words out.
  defp piece(%MDEx.Strikethrough{nodes: nodes}, marks), do: [{"~~", :muted}] ++ pieces(nodes, marks) ++ [{"~~", :muted}]
  defp piece(%MDEx.Code{literal: code}, marks), do: [{"`", :muted}, {clean(code), tone(marks)}, {"`", :muted}]
  defp piece(%struct{}, _) when struct in [MDEx.SoftBreak, MDEx.LineBreak], do: [:break]

  defp piece(%MDEx.Link{nodes: nodes, url: url} = node, marks) do
    words = pieces(nodes, marks)
    said = for {text, _} <- words, into: "", do: text
    # `https://` and `mailto:` are only added to what's written.
    if clean(url) in [said, "http://" <> said, "https://" <> said, "mailto:" <> said],
      do: words ++ to(nil, node.title),
      else: words ++ to(url, node.title)
  end

  defp piece(%MDEx.Image{nodes: nodes} = node, marks), do: [{"▣ ", :muted}] ++ pieces(nodes, marks) ++ to(node.url, node.title)
  defp piece(%{nodes: [_ | _] = nodes}, marks), do: pieces(nodes, marks)
  defp piece(%{literal: text}, marks) when is_binary(text), do: [{clean(text), tone(marks)}]
  defp piece(_, _), do: []

  # Where it goes, and its title, if it has one.
  defp to(url, title) do
    case Enum.reject([clean(url), clean(title)], &(&1 == "")) do
      [] -> []
      said -> [{" (#{Enum.join(said, ", ")})", :muted}]
    end
  end

  defp tone(marks) do
    case {:bold in marks, :italic in marks} do
      {true, true} -> :bold_italic
      {true, _} -> :bold
      {_, true} -> :italic
      _ -> :plain
    end
  end

  defp broken(pieces) do
    pieces
    |> Enum.chunk_while(
      [],
      &if(&1 == :break, do: {:cont, Enum.reverse(&2), []}, else: {:cont, [&1 | &2]}),
      &{:cont, Enum.reverse(&1), []}
    )
  end

  # Lines of pieces at most `w` wide, broken between words, which can be in several tones.
  defp words(pieces, w) do
    pieces
    |> Enum.flat_map(fn {text, tone} -> for t <- runs(text), do: {t, tone} end)
    |> Enum.chunk_by(fn {text, _} -> String.starts_with?(text, " ") end)
    |> Enum.reduce({[], [], 0}, fn [{first, _} | _] = word, {lines, line, used} ->
      wide = Enum.sum_by(word, fn {text, _} -> Draw.width(text) end)

      cond do
        used + wide <= w -> {lines, Enum.reverse(word, line), used + wide}
        String.starts_with?(first, " ") -> {[line | lines], [], 0}
        wide <= w -> {[line | lines], Enum.reverse(word), wide}
        true -> long(word, lines, line, used, w)
      end
    end)
    |> then(fn {lines, line, _} -> [line | lines] end)
    |> Enum.reverse()
    |> Enum.map(&Enum.reverse(without_space(&1)))
    |> Enum.reject(&(&1 == []))
    |> then(&if(&1 == [], do: [[]], else: &1))
  end

  # The words in a text and the spaces between them, each on its own.
  defp runs(""), do: []

  defp runs(text) do
    n = run(text, match?(" " <> _, text), 0)
    [binary_part(text, 0, n) | text |> binary_part(n, byte_size(text) - n) |> runs()]
  end

  defp run(<<c, rest::binary>>, spaces?, n) when c == ?\s == spaces?, do: run(rest, spaces?, n + 1)
  defp run(_, _, n), do: n

  # The spaces a line was broken at.
  defp without_space([{text, _} | rest] = line), do: if(String.trim(text, " ") == "", do: without_space(rest), else: line)
  defp without_space([]), do: []

  # A word longer than a line starts one of its own, and is cut where each ends.
  defp long(word, lines, line, _, w) do
    lines = if line == [], do: lines, else: [line | lines]

    for({text, tone} <- word, g <- String.graphemes(text), do: {g, tone})
    |> Enum.reduce({lines, [], 0}, fn {g, tone}, {lines, line, used} ->
      wide = Draw.width(g)

      cond do
        used + wide > w and line != [] -> {[line | lines], [{g, tone}], wide}
        match?([{_, ^tone} | _], line) -> {lines, [{elem(hd(line), 0) <> g, tone} | tl(line)], used + wide}
        true -> {lines, [{g, tone} | line], used + wide}
      end
    end)
  end

  ## Tables

  defp table([], _, _), do: []

  defp table([heads | rows] = all, sides, w) do
    n = length(heads)
    room = w - (n - 1) * Draw.width(@between)

    whole =
      for {cells, i} <- Enum.with_index(all),
          do: for(c <- cells, do: c.nodes |> pieces(if(i == 0, do: [:bold], else: [])) |> broken())

    widths =
      whole
      |> Enum.zip_with(fn column -> column |> Enum.concat() |> Enum.map(&wide/1) |> Enum.max(fn -> 1 end) |> max(1) end)
      |> Enum.map(&min(&1, max(room, 1)))

    if room < Enum.sum_by(widths, &min(&1, @column)) do
      listed(heads, rows, w)
    else
      widths = fit(widths, Enum.sum(widths) - room)
      [head | rest] = Enum.map(whole, &row(&1, widths, sides))
      head ++ [[{Enum.map_join(widths, "─┼─", &String.duplicate("─", &1)), :border}]] ++ Enum.concat(rest)
    end
  end

  # The widest gives up its room first.
  defp fit(widths, over) when over <= 0, do: widths

  defp fit(widths, over) do
    widest = Enum.max(widths)
    next = widths |> Enum.reject(&(&1 == widest)) |> Enum.max(fn -> 0 end)
    many = Enum.count(widths, &(&1 == widest))
    each = min(max(widest - next, 1), max(div(over, many), 1))
    # What's left over, when it doesn't divide, comes off the first of them.
    {widths, over} =
      Enum.map_reduce(widths, over, fn x, over ->
        if(x == widest and over > 0, do: {x - min(each, over), over - min(each, over)}, else: {x, over})
      end)

    fit(widths, over)
  end

  defp row(cells, widths, sides) do
    cells = for {lines, w} <- Enum.zip(cells, widths), do: Enum.flat_map(lines, &words(&1, w))
    high = cells |> Enum.map(&length/1) |> Enum.max()

    for i <- 0..(high - 1) do
      [cells, widths, sides]
      |> Enum.zip_with(fn [lines, w, side] -> lines |> Enum.at(i, []) |> aligned(w, side) end)
      |> Enum.intersperse([{@between, :border}])
      |> Enum.concat()
    end
  end

  defp aligned(line, w, side) do
    left = max(w - wide(line), 0)
    before = %{right: left, center: div(left, 2)}[side] || 0
    [{String.duplicate(" ", before), :plain}] ++ line ++ [{String.duplicate(" ", left - before), :plain}]
  end

  defp wide(line), do: Enum.sum_by(line, fn {text, _} -> Draw.width(text) end)

  # Too many columns to sit side by side: each row's cells under one another, by the column's name.
  defp listed(heads, rows, w) do
    names = for h <- heads, do: h.nodes |> pieces([:bold]) |> Enum.reject(&(&1 == :break))

    rows
    |> Enum.map(fn cells ->
      Enum.zip(names, cells)
      |> Enum.flat_map(fn {name, c} ->
        (name ++ [{": ", :bold}] ++ pieces(c.nodes, [])) |> broken() |> Enum.flat_map(&words(&1, w))
      end)
    end)
    |> case do
      [] -> Enum.flat_map(names, &words(&1, w))
      rows -> rows |> Enum.intersperse([[]]) |> Enum.concat()
    end
  end
end
