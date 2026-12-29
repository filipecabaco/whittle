defmodule Whittle.TUI.Draw do
  @moduledoc """
  What `whittle tui` puts on the screen, worked out from `Whittle.TUI.State`
  and the window's size, as plain data, so `Whittle.TUI.View` only hands it to
  Breeze and it's tested without a terminal.

  `frame/2` gives the whole screen: the screens along the top, the panels of
  the screen shown, each with a title, a size and its lines, a dialog over
  them when one is open, and the keys along the bottom. A line is a list of
  `{text, tone}` pieces, exactly as wide as the room for it. Tones are
  `:plain`, `:bold`, `:muted` for what's secondary, `:accent`, Whittle's
  blue, only for the mark on the screen shown, the row picked and how far
  something's got, `:picked` for the name picked, `:key`, `:chip` for the
  answer a question asks for, the one thing in blue in it, and `:success`,
  `:warning` and `:error` for how things are. `style/1` gives the colours of
  each (see DESIGN.md: one blue).
  """
  import Whittle.Said, only: [pad2: 1, plural: 2]

  alias Whittle.Progress
  alias Whittle.Eval.Report
  alias Whittle.Stats.Timeline
  alias Whittle.TUI.{ChatDraw, ChatState, Data, State}

  @tabs [
    chat: "Chat",
    models: "Models",
    stats: "Stats",
    retro: "Retro",
    settings: "Settings",
    evals: "Evals",
    memory: "Memory",
    jobs: "Jobs",
    projects: "Projects"
  ]

  # A window narrower than this has the panels one above the other.
  @split 96

  # Whittle's one colour, its blue (blue-dark in DESIGN.md), as it reads on a dark
  # terminal and still on a light one. As RGB where the terminal says it shows
  # it, else the nearest of 256. The answer on it is near black.
  @blue {90, 169, 255}
  @blue_256 75
  @on_blue {22, 22, 23}
  @on_blue_256 16

  @doc """
  The blue, for a terminal whose `COLORTERM` is `colorterm`: RGB with
  truecolor or 24bit, else the nearest of 256 colours.
  """
  def blue(colorterm \\ System.get_env("COLORTERM")), do: if(truecolor?(colorterm), do: @blue, else: @blue_256)

  defp on_blue(colorterm), do: if(truecolor?(colorterm), do: @on_blue, else: @on_blue_256)

  defp truecolor?(colorterm), do: colorterm in ["truecolor", "24bit"]

  @doc """
  A tone's colours, as a run of text in a line takes them. Chalk is only for
  the screen shown, the row picked, the answer a question asks for and how
  far something's got; keys and names picked are bold, in the terminal's own
  colour. Nothing has a background but the chip.
  """
  def style(tone, colorterm \\ System.get_env("COLORTERM"))
  def style(tone, _) when tone in [:bold, :picked, :key], do: %{bold: true}
  def style(:italic, _), do: %{italic: true}
  def style(:bold_italic, _), do: %{bold: true, italic: true}
  def style(tone, _) when tone in [:muted, :border], do: %{foreground_color: 8}
  def style(:accent, colorterm), do: %{foreground_color: blue(colorterm)}
  def style(tone, _) when tone in [:success, :warning, :error], do: %{foreground_color: tone(tone)}
  def style(:chip, colorterm), do: %{background_color: blue(colorterm), foreground_color: on_blue(colorterm), bold: true}
  def style(_, _), do: %{}

  # The terminal's own green, yellow and red, as they are.
  defp tone(:success), do: 2
  defp tone(:warning), do: 3
  defp tone(:error), do: 1

  ## The frame

  @doc """
  The whole screen for a window `w` wide and `h` high: `tabs`, the top line,
  `rule` under it, `rows` of panels, each row's side by side, `dialog`, or
  nil, `keys` for the bottom line, `busy`, what's being done, or nil, and
  `flash`, what just happened, or nil.
  """
  def frame(%State{} = s, %{width: w, height: h}), do: frame(s, {w, h})

  def frame(%State{} = s, size), do: s |> marked(size) |> unmarked()

  @doc """
  `frame/2`, with what can be clicked still marked, and `footer`, the keys as pieces:
  a mark is a tone, `{:hit, what, tone}` (see `hit/2`), which `Whittle.TUI.Mouse` looks for.
  """
  def marked(%State{} = s, {w, h}) do
    w = max(w, 40)
    h = max(h, 10)
    busy = busy(s)
    keys = keys(s)

    %{
      width: w,
      height: h,
      tabs: tabs(s, w),
      rule: rule(s, w),
      rows: screen(s, w, h - 3),
      dialog: dialog(s, w, h),
      keys: keys,
      footer: footer(keys),
      busy: busy && pieces_text(busy),
      busy_pieces: busy || [],
      # While a job carries on, what's said about it still shows.
      flash: if(is_binary(s.flash) and (busy == nil or s.job != nil), do: s.flash)
    }
  end

  @doc "Pieces that do `what` when they're clicked: `{:key, name}`, `{:screen, screen}`, `{:row, i}` or `{:chat, what}`."
  def hit(pieces, what), do: Enum.map(pieces, fn {text, tone} -> {text, {:hit, what, tone}} end)

  defp unmarked(frame) do
    rows = for row <- frame.rows, do: for(p <- row, do: %{p | lines: Enum.map(p.lines, &plain/1)})
    dialog = frame.dialog && %{frame.dialog | lines: Enum.map(frame.dialog.lines, &plain/1)}
    %{frame | tabs: plain(frame.tabs), footer: plain(frame.footer), rows: rows, dialog: dialog}
  end

  # As if it had never been marked: pieces side by side in one tone are one piece again.
  defp plain(pieces) do
    pieces
    |> Enum.map(fn
      {text, {:hit, _, tone}} -> {text, tone}
      piece -> piece
    end)
    |> Enum.reverse()
    |> joined()
  end

  # The keys along the bottom, each to click.
  defp footer(keys) do
    shown = Enum.map(keys, fn {key, label} -> hit([{key, :key}, {" " <> label, :plain}], {:key, key}) end)
    Enum.concat([[{"  ", :plain}] | Enum.intersperse(shown, [{"  ", :plain}])])
  end

  defp pieces_text(pieces), do: Enum.map_join(pieces, fn {text, _} -> text end)

  # Its name goes first where the window has no room for it and every screen.
  @tabs_wide @tabs |> Enum.map(fn {_, label} -> String.length(label) + 4 end) |> Enum.sum()
  defp lead(w), do: if(w >= @tabs_wide + 13, do: "  whittle   ", else: " ")

  # And the space after each, so every screen's there in a window of 80.
  defp gap(w), do: if(w > @tabs_wide, do: " ", else: "")

  # The top line: whittle, the screens, and on the right how many models there are.
  defp tabs(s, w) do
    left =
      [{lead(w), :bold}] ++
        Enum.flat_map(Enum.with_index(@tabs, 1), fn {{screen, label}, n} ->
          if(screen == s.screen,
            do: [{" #{n} ", :bold}, {label, :picked}, {gap(w), :plain}],
            else: [{" #{n} ", :muted}, {label, :muted}, {gap(w), :plain}]
          )
          |> hit({:screen, screen})
        end)

    right = status(s)
    # Where there's no room for how many are shared, only how many are added.
    right = if pieces_width(left) + pieces_width(right) + 3 > w, do: Enum.take(right, 2), else: right
    room = w - pieces_width(left) - pieces_width(right) - 2
    line(left ++ [{String.duplicate(" ", max(room, 1)), :plain}] ++ right, w)
  end

  # Under the top line, a rule, heavier and in blue under the screen shown: its mark.
  defp rule(s, w) do
    {at, wide} =
      Enum.reduce_while(Enum.with_index(@tabs, 1), String.length(lead(w)), fn {{screen, label}, n}, at ->
        wide = String.length(" #{n} #{label}")
        if screen == s.screen, do: {:halt, {at, wide}}, else: {:cont, at + wide + String.length(gap(w))}
      end)

    line(
      [
        {String.duplicate("─", at), :muted},
        {String.duplicate("━", wide), :accent},
        {String.duplicate("─", max(w - at - wide, 0)), :muted}
      ],
      w
    )
  end

  defp status(s) do
    case s.installed do
      rows when is_list(rows) ->
        {added, shared} = Data.counts(State.models(%{s | filter: :all}))
        more = if match?({:ok, _}, s.index), do: [{",  ", :muted}, {"#{shared}", :plain}, {" more shared", :muted}], else: []
        [{"#{added}", :plain}, {" added", :muted}] ++ more

      _ ->
        []
    end
  end

  # What's being done, for the bottom line, as pieces: a job hidden away has its bar there.
  defp busy(%{mode: {:busy, doing}}), do: [{doing, :muted}]

  defp busy(%{job: %{doing: doing, progress: p}, mode: mode}) when mode != :job do
    case Progress.share(p) do
      nil -> [{doing <> "…", :muted}]
      share -> [{doing <> " ", :muted}, {Progress.pct(share), :plain}, {" ", :plain} | bar_pieces(share, 12)]
    end
  end

  defp busy(%{screen: :models, installed: :loading}), do: [{"Reading your models…", :muted}]
  defp busy(%{screen: :stats, stats: :loading}), do: [{"Reading Whittle's stats…", :muted}]
  defp busy(%{screen: :retro, retro: :loading}), do: [{"Reading what was missed…", :muted}]
  defp busy(%{screen: :settings, settings: :loading}), do: [{"Reading the settings…", :muted}]
  defp busy(%{screen: :evals, evals: :loading}), do: [{"Reading the evals…", :muted}]
  defp busy(%{screen: :projects, projects: :loading}), do: [{"Reading your projects…", :muted}]
  defp busy(%{screen: :memory, memory: :loading}), do: [{"Reading the memory…", :muted}]

  defp busy(%{screen: :chat, chat: c}) do
    case ChatState.talk(c) do
      %{turn: doing} = t when is_binary(doing) -> [{ChatDraw.step(doing, t.cwd), :muted}]
      _ -> nil
    end
  end

  defp busy(%{screen: :jobs, jobs: :loading}), do: [{"Reading the jobs…", :muted}]
  defp busy(_), do: nil

  # A bar in the accent on a muted track, as the Stats screen's.
  defp bar_pieces(share, w) do
    {filled, empty} = Progress.bar(share, w)
    [{filled, :accent}, {empty, :muted}]
  end

  ## Keys

  @doc "The keys the bottom line names, for what's on the screen, as `{key, what it does}`."
  def keys(%{mode: {:busy, _}}), do: []
  def keys(%{mode: :job}), do: [{"esc", "hide it, it carries on"}]
  # Letters are written there, so p doesn't show how far a job's got.
  def keys(%{mode: :list, screen: :chat} = s), do: chat_keys(s.chat, ChatState.talk(s.chat))
  def keys(%{mode: :list, job: %{}} = s), do: [{"p", "progress"} | keys(%{s | job: nil})]
  def keys(%{mode: :help}), do: [{"any key", "back"}]
  def keys(%{mode: {:message, _}}), do: [{"any key", "back"}]
  def keys(%{mode: {:confirm, c}}), do: [{"y", c.yes}, {"n", c[:no] || "no, change nothing"}]

  def keys(%{mode: {:review, r}}),
    do: [{"y", "keep"}, {"n", "drop"}, {"enter", "save #{MapSet.size(r.on)} kept"}, {"esc", "keep none"}]

  def keys(%{mode: {:pick, _}}), do: [{"▴▾", "pick"}, {"enter", "choose"}, {"esc", "back"}]

  def keys(%{mode: {:input, %{project: _} = i}}) do
    line = if Enum.at(i.fields, i.at)[:long], do: [{"^j", "new line"}], else: []
    [{"enter", if(i.at == length(i.fields) - 1, do: "save", else: "next")}] ++ line ++ [{"esc", "change nothing"}]
  end

  def keys(%{mode: {:input, _}}), do: [{"enter", "next"}, {"esc", "back"}]

  def keys(%{mode: {:choose, c}}) do
    typed = if c.number, do: [{"0-9", "type a number"}], else: []
    [{"▴▾", "pick"}, {"enter", "choose"}] ++ typed ++ [{"esc", "back"}]
  end

  def keys(%{mode: {:cases, _}}), do: [{"▴▾", "scroll"}, {"esc", "back"}]

  def keys(%{mode: {:session, x}} = s) do
    fold =
      case Enum.at(State.session_rows(s), x.at) do
        %{folds: true, folded: true} -> [{"enter", "unfold"}]
        %{folds: true} -> [{"enter", "fold"}]
        _ -> []
      end

    [{"▴▾", "pick"}] ++ fold ++ [{"esc", "back"}]
  end

  def keys(%{mode: {:details, _}, screen: :memory}), do: [{"▴▾", "scroll"}, {"x", "forget"}, {"esc", "back"}]

  def keys(%{mode: {:details, _}, screen: :projects}), do: [{"▴▾", "scroll"}, {"esc", "back"}]

  def keys(%{mode: {:details, _}, screen: :jobs} = s),
    do: [{"▴▾", "scroll"}] ++ if(match?(%{"does" => _}, State.picked(s)), do: [{"x", "cancel it"}], else: []) ++ [{"esc", "back"}]

  def keys(%{mode: {:details, _}} = s) do
    act = if match?(%{state: :shared}, State.picked(s)), do: {"a", "add"}, else: {"d", "remove"}
    [{"▴▾", "scroll"}, act, {"esc", "back"}]
  end

  # What Enter and the other keys do on the row picked, so the keys shown are the ones that do something.
  def keys(%{screen: :models} = s) do
    acts =
      case State.picked(s) do
        %{state: :shared} -> [{"enter", "read what it does"}, {"a", "add"}]
        nil -> []
        _ -> [{"enter", "details"}, {"d", "remove"}]
      end

    acts ++ [{"f", "filter"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :stats, stats: {:ok, %{recording: false}}}),
    do: [{"o", "start noting"}, {"r", "reload"}, {"?", "keys"}, {"q", "quit"}]

  def keys(%{screen: :stats} = s) do
    open = if State.picked(s), do: [{"▴▾", "pick"}, {"enter", "where its time went"}], else: []
    open ++ [{"r", "reload"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :settings} = s) do
    acts =
      case State.picked(s) do
        %{kind: :toggle, on: on} -> [{"enter", "turn #{if on, do: "off", else: "on"}"}]
        %{kind: :choose} -> [{"enter", "change"}]
        %{kind: :fixed} -> [{"enter", "how to change it"}]
        nil -> []
      end

    teach = if match?(%{teach: true}, State.picked(s)), do: [{"T", "teach"}], else: []
    acts ++ teach ++ [{"r", "reload"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :evals} = s) do
    acts =
      case State.picked(s) do
        nil -> []
        run -> [{"enter", "cases"}, {"space", if(Data.eval_key(run) in s.pair, do: "unmark", else: "mark to compare")}]
      end

    clear = if s.pair != [], do: [{"c", "clear marks"}], else: []
    acts ++ clear ++ [{"r", "reload"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :memory} = s) do
    acts = if State.picked(s), do: [{"enter", "read it"}, {"x", "forget"}, {"f", "one effort"}], else: []
    acts ++ [{"r", "reload"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :jobs} = s) do
    acts =
      case State.picked(s) do
        nil ->
          []

        %{"gone" => true} ->
          [{"enter", "read it"}]

        job ->
          [{"enter", "read it"}, {"space", if(job["paused"], do: "resume", else: "pause")}, {"s", "do it now"}, {"x", "cancel"}]
      end

    acts ++ [{"n", "new job"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :projects} = s) do
    acts = if State.picked(s), do: [{"enter", "read it"}, {"c", "chat in it"}, {"e", "change"}, {"x", "remove"}], else: []
    acts ++ [{"n", "new project"}, {"i", "bring from Assistant"}, {"?", "keys"}, {"q", "quit"}]
  end

  def keys(%{screen: :retro} = s) do
    marks = MapSet.size(s.marked)

    acts =
      case State.picked(s) do
        {:group, %{model: nil}} ->
          [{"enter", "forget them"}, {"n", "new model"}, {"space", "mark all"}]

        {:group, g} ->
          [
            {"enter", "teach #{g.model} #{if length(g.items) == 1, do: "it", else: "these #{length(g.items)}"}"},
            {"t", "another model"},
            {"space", "mark all"}
          ]

        {:missed, %{model: nil}} ->
          [{"enter", "forget"}, {"space", "mark"}, {"t", "teach a model"}]

        {:missed, i} ->
          [{"enter", "teach #{i.model}"}, {"space", "mark"}, {"t", "another model"}]

        {:failed, %{tuned: true}} ->
          [{"enter", "better words"}, {"u", "undo words"}]

        {:failed, %{tunable: true}} ->
          [{"enter", "better words"}]

        {:failed, _} ->
          [{"enter", "what can be done"}]

        _ ->
          []
      end

    marked = if marks > 0, do: [{"t", "teach #{marks} marked"}, {"f", "forget #{marks} marked"}, {"c", "clear marks"}], else: []
    acts = if marks > 0, do: Enum.reject(acts, &(elem(&1, 0) == "t")), else: acts
    acts ++ marked ++ [{"?", "keys"}, {"q", "quit"}]
  end

  ## Screens

  defp chat_keys(%{pick: %{}}, _), do: [{"▴▾", "pick"}, {"enter", "choose"}, {"esc", "back"}]

  defp chat_keys(%{focus: :list}, _),
    do: [{"enter", "open"}, {"n", "new"}, {"f", "other folders"}, {"m", "model"}, {"e", "effort"}, {"?", "keys"}, {"q", "quit"}]

  defp chat_keys(_, %{asks: [_ | _]}), do: [{"▴▾", "pick"}, {"enter", "answer"}, {"PgDn", "read on"}, {"esc", "no"}]

  defp chat_keys(c, t) do
    case ChatState.commands(c) do
      [_ | _] -> [{"▴▾", "pick"}, {"enter", "choose"}, {"tab", "write it out"}, {"esc", "close the list"}]
      _ -> chat_keys_writing(t)
    end
  end

  defp chat_keys_writing(%{queue: [_ | _], before: "", after: "", turn: turn}),
    do: [{"enter", "send them now"}, {"▴", "edit the last"}, {"esc", if(turn, do: "stop", else: "your chats")}]

  defp chat_keys_writing(%{turn: turn, before: "", after: ""}) when is_binary(turn),
    do: [{"esc", "stop"}, {"▴▾", "scroll"}, {"^g", "what steps gave"}]

  defp chat_keys_writing(%{turn: turn}) when is_binary(turn),
    do: [{"enter", "send once it's answered"}, {"^j", "new line"}, {"esc", "stop"}, {"^g", "what steps gave"}]

  # Nothing's been said yet, so there's nothing to scroll: how to look round, and how to leave.
  defp chat_keys_writing(%{said: []}),
    do: [{"enter", "send"}, {"/", "commands"}, {"tab", "next screen"}, {"esc", "your chats"}, {"^c", "quit"}]

  defp chat_keys_writing(_),
    do: [
      {"enter", "send"},
      {"^j", "new line"},
      {"▴▾", "scroll"},
      {"^g", "what steps gave"},
      {"esc", "your chats"},
      {"tab", "next screen"}
    ]

  @doc "A panel: its title, what's on the right of the title, its size with the border, and its lines."
  def panel(title, w, h, lines, opts \\ []) do
    inner = w - 4
    rows = max(h - 2, 0)

    %{
      title: title,
      aside: opts[:aside],
      width: w,
      height: h,
      lines: lines |> Enum.take(rows) |> Enum.map(&line(&1, inner)) |> fill(rows, inner)
    }
  end

  @doc """
  The rows of panels as the lines of the screen, each a line of pieces, the
  borders drawn as text: one box a line is far quicker for Breeze to draw than
  a panel each, with its layers, so moving through a list keeps up with a key
  held down.
  """
  def screen_lines(rows) do
    Enum.flat_map(rows, fn panels ->
      drawn = Enum.map(panels, &bordered/1)
      tallest = drawn |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

      panels
      |> Enum.zip(drawn)
      |> Enum.map(fn {p, lines} ->
        lines ++ List.duplicate([{String.duplicate(" ", p.width), :plain}], tallest - length(lines))
      end)
      |> Enum.zip_with(&Enum.concat/1)
    end)
  end

  defp bordered(p) do
    aside = if p.aside, do: [{" ", :plain}, {cut(p.aside, 24), :bold}, {" ─┐", :border}], else: [{"┐", :border}]
    title = [{"┌─ ", :border}, {cut(p.title, max(p.width - pieces_width(aside) - 6, 1)), :bold}, {" ", :plain}]
    fill = p.width - pieces_width(title) - pieces_width(aside)
    top = title ++ [{String.duplicate("─", max(fill, 0)), :border}] ++ aside
    body = Enum.map(p.lines, &([{"│ ", :border} | &1] ++ [{" │", :border}]))
    [top | body] ++ [[{"└" <> String.duplicate("─", max(p.width - 2, 0)) <> "┘", :border}]]
  end

  defp screen(%{screen: :models} = s, w, h), do: models(s, w, h)
  defp screen(%{mode: {:session, x}} = s, w, h), do: session(s, x, w, h)
  defp screen(%{screen: :stats} = s, w, h), do: stats(s, w, h)
  defp screen(%{screen: :retro} = s, w, h), do: retro(s, w, h)
  defp screen(%{screen: :settings} = s, w, h), do: settings(s, w, h)
  defp screen(%{screen: :evals} = s, w, h), do: evals(s, w, h)
  defp screen(%{screen: :memory} = s, w, h), do: memory(s, w, h)
  defp screen(%{screen: :jobs} = s, w, h), do: jobs(s, w, h)
  defp screen(%{screen: :projects} = s, w, h), do: projects(s, w, h)
  defp screen(%{screen: :chat} = s, w, h), do: ChatDraw.panels(s.chat, w, h)

  ## Models

  @filters %{all: nil, added: "added here", shared: "not added"}

  defp models(%{installed: :loading}, w, h), do: [[panel("Models", w, h, [[{"Reading your models…", :muted}]])]]

  defp models(s, w, h) do
    rows = State.models(s)
    picked = Enum.at(rows, s.at.models)
    aside = @filters[s.filter] && "only #{@filters[s.filter]}"

    if w >= @split do
      left = w - max(div(w * 2, 5), 36)
      list = panel("Models", left, h, model_list(s, rows, left - 4, h - 2), aside: aside)
      [[list, panel(if(picked, do: picked.name, else: "Model"), w - left, h, model_card(picked, w - left - 4))]]
    else
      card = if h >= 18 and picked, do: min(10, div(h, 3)), else: 0
      list = panel("Models", w, h - card, model_list(s, rows, w - 4, h - card - 2), aside: aside)
      if card > 0, do: [[list], [panel(picked.name, w, card, model_card(picked, w - 4))]], else: [[list]]
    end
  end

  # The list of models, under a heading for those here and those shared, around the one picked.
  defp model_list(s, rows, w, h) do
    note =
      case s.index do
        :loading -> [[], [{"Reading the shared index for models you could add…", :muted}]]
        {:error, why} -> [[], [{"Couldn't read the shared index, so only models here are shown. ", :warning}, {why, :muted}]]
        _ -> []
      end

    if rows == [] do
      [[{"No models here. To add the starter set: ", :muted}, {"whittle setup", :plain}]] ++ note
    else
      cols = model_cols(w)

      body =
        rows
        |> Enum.with_index()
        |> Enum.chunk_by(fn {row, _} -> row.state == :shared end)
        |> Enum.flat_map(fn [{first, _} | _] = group ->
          heading = if first.state == :shared, do: "Shared, not added", else: "On this Mac"

          [
            {:head, [{"  " <> heading, :bold}, {"  #{length(group)}", :muted}]}
            | Enum.map(group, fn {row, i} -> {:row, i, row} end)
          ]
        end)

      at = Enum.find_index(body, &match?({:row, i, _} when i == s.at.models, &1)) || 0

      lines =
        Enum.map(body, fn
          {:head, pieces} -> pieces
          {:row, i, row} -> row |> model_line(cols, i == s.at.models) |> hit({:row, i})
        end)

      window(lines, at, h - length(note)) ++ note
    end
  end

  defp model_cols(w) do
    cond do
      w >= 2 + 16 + 9 + 10 + 14 + 12 -> [name: 16, kind: 9, needs: 10, state: 14, about: w - 51]
      w >= 2 + 16 + 9 + 14 -> [name: 16, kind: 9, state: 14]
      true -> [name: 16, state: 14]
    end
  end

  @doc "A model's row on the Models list, its columns `cols`, as `[name: 16, ...]`."
  def model_line(row, cols, picked? \\ false) do
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}

    cells =
      for {key, n} <- cols do
        {text, tone} = cell(key, row)
        tone = if key == :name and picked?, do: :picked, else: tone
        {text |> cut(n - 1) |> pad(n), tone}
      end

    [mark | cells]
  end

  defp cell(:name, row), do: {row.name, :plain}
  defp cell(:kind, row), do: {row.kind, :muted}
  defp cell(:needs, row), do: {Data.needs(row.needs), :muted}
  defp cell(:about, row), do: {one_line(row.about), :muted}
  defp cell(:state, row), do: state(row)

  @doc "What state a model is in, with a mark, and the tone for it."
  def state(%{state: :added}), do: {"● added", :success}
  def state(%{state: :building}), do: {"◐ building", :warning}
  def state(%{state: :shared, newer: true}), do: {"◇ needs newer", :warning}
  def state(%{state: :shared}), do: {"○ not added", :muted}

  # The model picked, in full.
  defp model_card(nil, _), do: [[{"Nothing picked.", :muted}]]

  defp model_card(row, w) do
    about = if row.about == "", do: [], else: Enum.map(wrap(one_line(row.about), w), &[{&1, :plain}])
    {state, tone} = state(row)

    facts =
      [
        {"State", [{state, tone}]},
        row.kind != "" && {"Kind", [{row.kind, :plain}]},
        row.needs && {"Needs", [{needs_said(row.needs), :plain}]},
        row.score && {"Score", [{row.score, score_tone(row.score)}]},
        row.adapter && {"Adapter", adapter(row.adapter)}
      ]
      |> Enum.filter(& &1)
      |> Enum.map(fn {label, value} -> [{pad(label, 10), :muted} | value] end)

    next =
      case row.state do
        :shared -> [{"enter", :key}, {" read what it does   ", :muted}, {"a", :key}, {" add", :muted}]
        _ -> [{"enter", :key}, {" more   ", :muted}, {"d", :key}, {" remove", :muted}]
      end

    about ++ [[]] ++ facts ++ [[], next]
  end

  defp needs_said("none"), do: "no model"
  defp needs_said(size), do: "a #{size} model"

  @doc "The tone for a score: every test passed, or not."
  def score_tone(score) do
    case Regex.run(~r/^(\d+) of (\d+)/, score) do
      [_, same, same] -> :success
      [_, _, _] -> :warning
      _ -> :plain
    end
  end

  defp adapter("none"), do: [{"none yet", :warning}, {", needs teaching", :muted}]
  defp adapter("taught here"), do: [{"taught here", :success}]
  defp adapter(other), do: [{other, :plain}]

  ## Stats

  defp stats(%{stats: :loading}, w, h), do: [[panel("Stats", w, h, [[{"Reading Whittle's stats…", :muted}]])]]
  defp stats(%{stats: {:error, why}}, w, h), do: [[panel("Stats", w, h, Enum.map(wrap(why, w - 4), &[{&1, :warning}]))]]

  defp stats(%{stats: {:ok, st}, updated: at} = s, w, h) do
    lately = &lately(s, st, w, &1)
    title = "The last #{plural(st.days, "day")}"

    noted =
      [{if(st.recording, do: "noting", else: "not noting: whittle stats on"), if(st.recording, do: :muted, else: :warning)}] ++
        [{", kept #{st.kept_days} days", :muted}] ++
        if(at, do: [{", read at #{Data.clock(at, seconds: true)}", :muted}], else: [])

    if st.total == 0 do
      [[panel(title, w, h, [noted, [], [{"Nothing yet. Each request Whittle answers, or hands on, is noted here.", :muted}]])]]
    else
      top = summary(st, noted, w - 4)
      rest = h - length(top) - 2
      models_h = min(rest, max(length(st.models) + 3, 7))
      summary = panel(title, w, if(rest < 5, do: h, else: length(top) + 2), top)

      cond do
        # Too low a window for more than the totals.
        rest < 5 ->
          [[summary]]

        w >= @split ->
          # What's left under the models, if too little for what came lately, goes to them.
          models_h = if lately.(rest - models_h) == [], do: rest, else: models_h
          hours_w = max(div(w * 2, 5), 34)
          by_model = panel("By model", w - hours_w, models_h, by_model(st.models, w - hours_w - 4))
          hours = panel("Busiest hours", hours_w, models_h, hours(st.hours, hours_w - 4))
          [[summary], [by_model, hours]] ++ lately.(rest - models_h)

        true ->
          hours_h = if rest - models_h >= 6, do: 6, else: 0
          after_hours = rest - models_h - hours_h
          models_h = if hours_h == 0 or lately.(after_hours) == [], do: rest - hours_h, else: models_h
          by_model = panel("By model", w, models_h, by_model(st.models, w - 4))
          hours = if hours_h > 0, do: [[panel("Busiest hours", w, hours_h, hours(st.hours, w - 4))]], else: []
          [[summary], [by_model]] ++ hours ++ lately.(rest - models_h - hours_h)
      end
    end
  end

  # The latest sessions, to open one, or where there are none, the latest requests.
  defp lately(_, _, _, h) when h < 4, do: []

  defp lately(s, st, w, h) do
    case State.sessions(s) do
      [] when st.recent == [] ->
        []

      [] ->
        [[panel("Lately", w, h, recent(st.recent, w - 4))]]

      list ->
        rows = for {x, i} <- Enum.with_index(list), do: x |> session_line(w - 4, i == Map.get(s.at, :stats, 0)) |> hit({:row, i})
        [[panel("Sessions", w, h, window(rows, Map.get(s.at, :stats, 0), h - 2))]]
    end
  end

  defp session_line(x, w, picked?) do
    did =
      [
        if(x.times > 1, do: "asked #{x.times} times", else: plural(x.asked, "request")),
        x.calls > 0 && plural(x.calls, "model call")
      ] ++
        [x.tools > 0 && plural(x.tools, "tool"), x.agents > 0 && plural(x.agents, "agent")]

    did = did |> Enum.filter(& &1) |> Enum.join(", ")
    did_w = if w >= 90, do: 44, else: 14
    title = if x.title == "", do: x.client || x.via, else: x.title

    [
      if(picked?, do: {"▍ ", :accent}, else: {"  ", :plain}),
      {Data.clock(x.last_at) <> "  ", :muted},
      {pad(cut(x.client || x.via, 11), 12), if(picked?, do: :picked, else: :plain)},
      {String.pad_leading(Data.time(x.ms), 8) <> "  ", :muted},
      {pad(cut(did, did_w - 1), did_w), if(x.failed > 0, do: :warning, else: :plain)},
      {cut(title, max(w - 34 - did_w, 8)), :plain}
    ]
  end

  ## A session

  defp session(_, %{found: :loading}, w, h), do: [[panel("Session", w, h, [[{"Reading it…", :muted}]])]]
  defp session(_, %{found: {:error, why}}, w, h), do: [[panel("Session", w, h, [[{why, :warning}]])]]

  defp session(s, %{found: {:ok, x}, at: at}, w, h) do
    inner = w - 4
    rows = State.session_rows(s)
    picked = Enum.at(rows, at)
    about = Enum.flat_map(said_of(picked), &wrap(&1, inner)) |> Enum.take(3)
    about_h = if h >= 14, do: 5, else: 0

    tokens =
      if x.tokens_in || x.tokens_out,
        do: "   #{Timeline.thousands(x.tokens_in || 0)} tokens in, #{Timeline.thousands(x.tokens_out || 0)} out",
        else: ""

    top = [
      [
        {"#{plural(x.asked, "request")}, #{Data.time(x.ms)}", :bold},
        {"   #{plural(x.calls, "model call")}, #{plural(x.tools, "tool call")}#{tokens}", :muted}
      ],
      key(inner),
      []
    ]

    lines = for {row, i} <- Enum.with_index(rows), do: row |> session_row(inner, i == at) |> hit({:row, i})
    title = "Session ##{x.request}, #{Enum.join(Enum.reject([x.via, x.client], &is_nil/1), " ")}, #{Data.clock(x.last_at)}"
    list_h = h - about_h
    main = panel(title, w, list_h, top ++ window(lines, at, list_h - 2 - length(top)))
    more = if about_h > 0, do: [[panel("Picked", w, about_h, Enum.map(about, &[{&1, :plain}]))]], else: []
    [[main] | more]
  end

  defp session_row(row, w, picked?) do
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}
    tone = if picked?, do: :picked, else: :plain

    fold =
      cond do
        row.folded -> "▸ "
        row.folds -> "▾ "
        true -> "  "
      end

    case row do
      %{what: :request, request: r} ->
        text = if r.text == "", do: "not kept, as it was passed on", else: one_line(r.text)
        # Folded, what stands out in it isn't shown, so there's a mark for it.
        mind = if row.folded and r.hints != [], do: [{"→ ", :accent}], else: []

        [
          mark,
          {fold, :muted},
          {pad(r.outcome, 10), outcome_tone(r.outcome)},
          {String.pad_leading(Data.time(r.ms), 8) <> "  ", :muted}
        ] ++
          mind ++ [{cut(text, max(w - 26, 8)), if(picked?, do: :picked, else: :bold)}]

      %{what: :hint, says: says} ->
        [mark, {"  → ", :accent}, {cut(says, w - 6), :plain}]

      %{what: :step, request: r, step: st} ->
        label_w = if w >= 90, do: 24, else: 18
        said_w = if w >= 90, do: 30, else: 0
        bar_w = max(w - 4 - label_w - 10 - said_w, 8)
        label = String.duplicate("  ", st.depth) <> st.label
        wrong = st.outcome in ["failed", "error", "wrong"]

        bar =
          for {text, what} <- Timeline.bar(st, r.ms, bar_w),
              do: {text, if(wrong and what != :gap, do: :error, else: bar_tone(what))}

        [mark, {fold, :muted}, {pad(cut(label, label_w - 1), label_w), if(wrong, do: :error, else: tone)}] ++
          bar ++
          [{String.pad_leading(Data.time(st.ms), 9) <> " ", :muted}] ++
          if(said_w > 0, do: [{cut(" " <> Timeline.about(st), said_w), :muted}], else: [])
    end
  end

  # What the marks mean, each in its bars' own colour. One that doesn't fit is left out whole.
  defp key(w) do
    {spans, _} =
      Enum.reduce_while(Timeline.marks(), {[], 0}, fn {mark, says, kind}, {spans, used} ->
        used = used + String.length(mark <> says) + 3

        if used - 2 <= w,
          do: {:cont, {spans ++ [{mark, bar_tone(kind)}, {" #{says}  ", :muted}], used}},
          else: {:halt, {spans, used}}
      end)

    spans
  end

  defp bar_tone(:model), do: :accent
  defp bar_tone(:wait), do: :muted
  defp bar_tone(:you), do: :warning
  defp bar_tone(_), do: :plain

  # The row picked, in full: what doesn't fit beside its bar.
  defp said_of(nil), do: []
  defp said_of(%{what: :hint, says: says}), do: [says]

  defp said_of(%{what: :request, request: r}) do
    rest = if r.rows != [] and r.rest_ms >= 1_000, do: "#{Data.time(r.rest_ms)} was in none of these steps. ", else: ""
    order = if r.placed or r.rows == [], do: "", else: "When each step started wasn't kept, so they're drawn one after another. "
    [one_line(r.text), String.trim(rest <> order <> (r.why || ""))] |> Enum.reject(&(&1 == ""))
  end

  defp said_of(%{what: :step, step: st}) do
    wait = if st.wait_ms, do: ", #{Data.time(st.wait_ms)} of it to the first words", else: ""
    model = if st.model && st.model != st.label, do: "#{st.model}. ", else: ""
    about = Timeline.about(st)

    [
      "#{st.label}: started #{Data.time(st.start_ms)} in, took #{Data.time(st.ms)}#{wait}.",
      String.trim(model <> about),
      st.error && one_line(st.error)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
  end

  defp summary(st, noted, w) do
    o = st.outcomes

    outcomes =
      [
        {"answered", "answered", :success},
        {"composed", "composed", :success},
        {"handed", "handed on", :muted},
        {"missed", "missed", :warning},
        {"failed", "failed", :error}
      ]
      |> Enum.flat_map(fn {key, label, tone} ->
        [{"● ", tone}, {"#{label} ", :muted}, {"#{o[key] || 0}", :plain}, {"   ", :plain}]
      end)

    share =
      case st.sizes.small_share do
        nil ->
          []

        r ->
          n = max(min(w - 34, 40), 10)
          small = round(r * n)

          [
            [
              {"small models ", :muted},
              {pad(Data.pct(r), 6), :plain},
              {String.duplicate("█", small), :accent},
              {String.duplicate("░", n - small), :muted},
              {"  #{Data.pct(1 - r)}", :plain},
              {" large", :muted}
            ]
          ]
      end

    [
      [{plural(st.total, "request"), :bold}, {"   ", :plain} | noted],
      outcomes,
      [{"median ", :muted}, {pad(Data.time(st.median_ms), 10), :plain}, {"p90 ", :muted}, {Data.time(st.p90_ms), :plain}]
    ] ++ share ++ where_time_goes(Map.get(st, :stages, []), w)
  end

  # The stages that took the most, as many as fit in one line.
  defp where_time_goes([], _), do: []

  defp where_time_goes(stages, w) do
    all = max(Enum.sum_by(stages, & &1.ms), 1)

    {said, _} =
      Enum.reduce_while(stages, {[], 11}, fn s, {said, used} ->
        text = "#{s.stage} #{Data.pct(s.ms / all)}"
        used = used + String.length(text) + 3
        if used <= w, do: {:cont, {[text | said], used}}, else: {:halt, {said, used}}
      end)

    [[{"time goes  ", :muted}, {said |> Enum.reverse() |> Enum.join("   "), :plain}]]
  end

  @doc "A row for each model: a bar as long as its share of the busiest's requests, then its numbers, aligned."
  def by_model(models, w) do
    nums = [{"ASKED", 6}, {"OK", 6}, {"P50", 9}, {"P90", 9}]
    nums = if w < 56, do: Enum.take(nums, 2), else: nums
    name_w = 14
    bar_w = max(w - name_w - Enum.sum_by(nums, &elem(&1, 1)) - 1, 4)
    most = models |> Enum.map(& &1.requests) |> Enum.max(fn -> 1 end) |> max(1)

    head = [{pad("MODEL", name_w + bar_w + 1) <> Enum.map_join(nums, "", fn {l, n} -> String.pad_leading(l, n) end), :muted}]

    rows =
      for m <- models do
        values = [
          {"#{m.requests}", :plain},
          {Data.pct(m.success_rate), ok_tone(m.success_rate)},
          {Data.time(m.median_ms), :plain},
          {Data.time(m.p90_ms), :muted}
        ]

        [{pad(cut(m.model || "none", name_w - 1), name_w), :plain}, {bar(m.requests / most, bar_w), :plain}, {" ", :plain}] ++
          for {{text, tone}, {_, n}} <- Enum.zip(values, nums), do: {String.pad_leading(text, n), tone}
      end

    [head | rows]
  end

  defp ok_tone(nil), do: :muted
  defp ok_tone(r) when r >= 0.9, do: :success
  defp ok_tone(r) when r >= 0.6, do: :warning
  defp ok_tone(_), do: :error

  @doc "A bar `w` wide with `share` of it filled, to an eighth of a column."
  def bar(share, w) do
    {filled, _} = Progress.bar(share, w)
    pad(filled, w)
  end

  @doc "A bar for each hour of the day, 0 to 23, as high as it was busy, under it the hours, and the busiest three."
  def hours([], _), do: [[{"Nothing noted yet.", :muted}]]

  def hours(list, w) do
    most = list |> Enum.map(& &1.requests) |> Enum.max() |> max(1)
    by = Map.new(list, &{&1.hour, &1.requests})
    cell = if w >= 48, do: 2, else: 1
    {upper, lower} = for hour <- 0..23, reduce: {"", ""}, do: ({u, l} -> spark(by[hour], most, cell, u, l))

    axis =
      [0, 6, 12, 18]
      |> Enum.map_join(fn hour -> String.pad_trailing("#{hour}", 6 * cell) end)
      |> String.slice(0, 23 * cell)
      |> Kernel.<>("23")

    top = list |> Enum.take(3) |> Enum.map_intersperse({"   ", :plain}, &{"#{pad2(&1.hour)}:00", :plain})

    [[{upper, :plain}], [{lower, :plain}], [{axis, :muted}], [{"busiest  ", :muted} | top]]
  end

  # An hour's bar, two lines high, in sixteenths of the busiest.
  @blocks [" ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
  defp spark(n, most, cell, upper, lower) do
    level = if n in [nil, 0], do: 0, else: max(div(n * 16 + most - 1, most), 1)
    top = Enum.at(@blocks, max(level - 8, 0))
    bottom = Enum.at(@blocks, min(level, 8))
    {upper <> String.duplicate(top, cell), lower <> String.duplicate(bottom, cell)}
  end

  defp recent(list, w) do
    for r <- list do
      [
        {Data.clock(r.at) <> "  ", :muted},
        {pad(cut(r.model || "none", 13), 14), :plain},
        {pad(r.outcome || "", 10), outcome_tone(r.outcome)},
        {String.pad_leading(Data.time(r.ms), 8) <> "  ", :muted},
        {cut(one_line(r.text), max(w - 41, 8)), :plain}
      ]
    end
  end

  defp outcome_tone(o) when o in ["answered", "composed"], do: :success
  defp outcome_tone("missed"), do: :warning
  defp outcome_tone("failed"), do: :error
  defp outcome_tone(_), do: :muted

  ## Retro

  defp retro(%{retro: :loading}, w, h), do: [[panel("Retro", w, h, [[{"Reading what was missed…", :muted}]])]]

  defp retro(%{retro: {:error, why}}, w, h),
    do: [[panel("Retro", w, h, [[{"Couldn't read what was missed: ", :warning}, {why, :muted}]])]]

  defp retro(%{retro: %{groups: [], failed: []}}, w, h),
    do: [
      [
        panel("Retro", w, h, [
          [{"Nothing was missed, and nothing failed its checks lately.", :muted}],
          [],
          [{"A request no model takes shows up here, with the model that might, to teach it to with one key.", :muted}]
        ])
      ]
    ]

  defp retro(s, w, h) do
    %{groups: groups, failed: failed} = s.retro
    picked = State.picked(%{s | screen: :retro})
    marked = MapSet.size(s.marked)
    order = %{s | screen: :retro} |> State.retro_items() |> Enum.with_index() |> Map.new()

    fails_h = if failed == [], do: 0, else: min(length(failed) + 2, max(div(h, 3), 3))
    missed_h = h - fails_h

    missed =
      if groups == [] do
        [[{"Nothing was missed lately.", :muted}]]
      else
        lines =
          groups
          |> Enum.flat_map(fn g -> [[], {:item, {:group, g}} | Enum.map(g.items, &{:item, {:missed, &1}})] end)
          |> tl()

        # What to do, always at the top, as the list under it moves.
        hint = [
          [{"enter", :key}, {" on a group teaches it to the model shown   ", :muted}, {"space", :key}] ++
            [{" marks your own   ", :muted}, {"f", :key}, {" forgets", :muted}],
          []
        ]

        at = Enum.find_index(lines, &(&1 == {:item, picked})) || 0
        hint ++ (lines |> Enum.map(&retro_line(&1, picked, s.marked, w - 4, order)) |> window(at, missed_h - 4))
      end

    fails =
      failed
      |> Enum.map(&retro_line({:item, {:failed, &1}}, picked, s.marked, w - 4, order))
      |> window(Enum.find_index(failed, &({:failed, &1} == picked)) || 0, fails_h - 2)

    [[panel("Missed requests", w, missed_h, missed, aside: if(marked > 0, do: "#{marked} marked"))]] ++
      if(fails_h > 0, do: [[panel("Failed their checks, the last 7 days", w, fails_h, fails)]], else: [])
  end

  defp retro_line({:item, item}, picked, marked, w, order),
    do: item |> retro_row(marked, item == picked, w) |> hit({:row, order[item]})

  defp retro_line(pieces, _, _, _, _), do: pieces

  @doc """
  A row of the Retro screen, `w` wide: a group of requests no model took, under
  the model that might take them, one of those requests, or a model that failed
  its checks.
  """
  def retro_row(item, marked, picked? \\ false, w \\ 100)

  def retro_row({:group, g}, _marked, picked?, _w) do
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}
    tone = if picked?, do: :picked, else: :bold
    count = plural(length(g.items), "request")

    if g.model,
      do: [mark, {g.model, tone}, {"   #{count} · #{Data.why(g[:source])}", :muted}],
      else: [mark, {"The large model", tone}, {"   #{count} · no small model does these", :muted}]
  end

  def retro_row({:missed, i}, marked, picked?, w) do
    on = MapSet.member?(marked, i.id)
    times = if i.count > 1, do: [{"  #{i.count} times", :muted}], else: []
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}
    box = if on, do: {"  ◉ ", :bold}, else: {"  ○ ", :muted}
    text = cut(one_line(i.request), max(w - 12 - pieces_width(times), 8))
    tone = if picked?, do: :picked, else: if(on, do: :bold, else: :plain)
    [mark, box, {String.pad_leading("#{i.id}", 3) <> "  ", :muted}, {text, tone} | times]
  end

  def retro_row({:failed, f}, _, picked?, w) do
    example = if f.examples != [], do: f.examples |> hd() |> one_line() |> cut(max(w - 40, 10))
    such = if example, do: [{"such as ", :muted}, {~s("#{example}"), :plain}], else: []
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}
    tuned = if f[:tuned], do: [{"  words changed", :muted}], else: []

    [mark, {pad(f.model, 16), if(picked?, do: :picked, else: :plain)}, {pad(plural(f.failed, "time"), 12), :error}] ++
      such ++ tuned
  end

  ## Settings

  defp settings(%{settings: :loading}, w, h), do: [[panel("Settings", w, h, [[{"Reading the settings…", :muted}]])]]

  defp settings(%{settings: {:error, why}}, w, h),
    do: [[panel("Settings", w, h, Enum.map(wrap(why, w - 4), &[{&1, :warning}]))]]

  defp settings(s, w, h) do
    rows = State.settings(s)
    picked = Enum.at(rows, s.at.settings)
    title = if picked, do: picked.name, else: "Setting"

    if w >= @split do
      left = w - max(div(w * 2, 5), 36)
      list = panel("Settings", left, h, setting_list(rows, s.at.settings, left - 4, h - 2))
      [[list, panel(title, w - left, h, setting_card(picked, w - left - 4))]]
    else
      card = if h >= 20 and picked, do: min(12, div(h, 2)), else: 0
      list = panel("Settings", w, h - card, setting_list(rows, s.at.settings, w - 4, h - card - 2))
      if card > 0, do: [[list], [panel(title, w, card, setting_card(picked, w - 4))]], else: [[list]]
    end
  end

  @kinds [toggle: "On or off", choose: "Chosen here", fixed: "Changed in a terminal"]

  # The settings, under a heading for how each is changed, around the one picked.
  defp setting_list([], _, _, _), do: [[{"No settings read.", :muted}]]

  defp setting_list(rows, at, w, h) do
    body =
      rows
      |> Enum.with_index()
      |> Enum.chunk_by(fn {row, _} -> row.kind end)
      |> Enum.flat_map(fn [{first, _} | _] = group ->
        [:gap, {:head, [{"  " <> @kinds[first.kind], :bold}]} | Enum.map(group, fn {row, i} -> {:row, i, row} end)]
      end)
      |> tl()

    picked = Enum.find_index(body, fn item -> match?({:row, ^at, _}, item) end) || 0

    body
    |> Enum.map(fn
      :gap -> []
      {:head, pieces} -> pieces
      {:row, i, row} -> row |> setting_line(w, i == at) |> hit({:row, i})
    end)
    |> window(picked, h)
  end

  @doc "A setting's row on the Settings list, `w` wide: its name and what it is now."
  def setting_line(row, w, picked? \\ false) do
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}
    [mark, {pad(cut(row.name, 15), 16), if(picked?, do: :picked, else: :plain)}, setting_value(row, max(w - 18, 8))]
  end

  defp setting_value(%{kind: :toggle, on: true}, _), do: {"● on", :success}
  defp setting_value(%{kind: :toggle}, _), do: {"○ off", :muted}
  defp setting_value(%{kind: :fixed} = row, w), do: {cut(one_line(row.value), w), :muted}
  defp setting_value(row, w), do: {cut(one_line(row.value), w), :plain}

  # The setting picked, in full: what it does, what it is now, and how it's changed.
  defp setting_card(nil, _), do: [[{"Nothing picked.", :muted}]]

  defp setting_card(row, w) do
    tone =
      case row do
        %{kind: :toggle, on: true} -> :success
        %{kind: :toggle} -> :muted
        _ -> :plain
      end

    next =
      case row do
        %{kind: :toggle, on: on} -> [{"enter", :key}, {" turn it #{if on, do: "off", else: "on"}", :muted}]
        %{kind: :choose} -> [{"enter", :key}, {" choose another", :muted}]
        %{kind: :fixed} -> [{"It's changed in a terminal, with the command above.", :muted}]
      end

    teach = if row[:teach], do: [[{"T", :key}, {" teaches it again", :muted}]], else: []

    Enum.map(wrap(row.about, w), &[{&1, :plain}]) ++
      [[]] ++
      labelled("Now", one_line(row.value), tone, w) ++
      labelled("Command", row.command, :plain, w) ++
      [[], next | teach]
  end

  # A fact on a card: its label, and its text wrapped beside it.
  defp labelled(label, text, tone, w) do
    text
    |> wrap(max(w - 10, 8))
    |> Enum.with_index()
    |> Enum.map(fn {line, i} -> [{pad(if(i == 0, do: label, else: ""), 10), :muted}, {line, tone}] end)
  end

  ## Memory

  defp memory(%{memory: :loading}, w, h), do: [[panel("Memory", w, h, [[{"Reading the memory…", :muted}]])]]

  defp memory(%{memory: {:error, why}}, w, h),
    do: [[panel("Memory", w, h, Enum.map(wrap(why, w - 4), &[{&1, :warning}]))]]

  defp memory(%{memory: []}, w, h) do
    said =
      "Nothing is kept yet. Agents that use whittle mcp or whittle acp save decisions, progress and facts here, and you can read them."

    [[panel("Memory", w, h, Enum.map(wrap(said, w - 4), &[{&1, :plain}]))]]
  end

  # Where the memories are, by effort and kind; the list; and the one picked, in full.
  defp memory(s, w, h) do
    all = s.memory
    shown = State.memories(s)
    picked = State.picked(s)
    efforts = Data.efforts(all)
    # The busiest efforts, as many as a quarter of the window holds.
    top = if h >= 18, do: Enum.take(efforts, max(div(h, 4) - 2, 1)), else: []
    top_h = if top == [], do: 0, else: length(top) + 3
    list_h = min(length(shown) + 2, max(div(h - top_h, 2), 4))
    list_h = if h - top_h - list_h < 4, do: h - top_h, else: list_h

    kinds =
      all
      |> Enum.frequencies_by(& &1.kind)
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.flat_map(fn {kind, n} -> [{"#{kind} ", :muted}, {"#{n}   ", :plain}] end)

    name_w = top |> Enum.map(&width(elem(&1, 0))) |> Enum.max(fn -> 0 end) |> min(div(w, 3))
    most = with [{_, n} | _] <- top, do: n
    bar = max(min(w - name_w - 14, 40), 8)

    bars =
      for {name, n} <- top do
        mark = if name == s.effort, do: {"▍ ", :accent}, else: {"  ", :plain}
        filled = max(round(n / most * bar), 1)

        [
          mark,
          {pad(cut(name, name_w), name_w + 2), if(name == s.effort, do: :picked, else: :plain)},
          {String.duplicate("█", filled), :accent},
          {" #{n}", :muted}
        ]
      end

    rows =
      shown
      |> Enum.with_index()
      |> Enum.map(fn {m, i} ->
        here? = i == s.at.memory

        [
          if(here?, do: {"▍ ", :accent}, else: {"  ", :plain}),
          {String.slice(m.updated, 0, 10) <> "  ", :muted},
          {pad(m.kind, 10), :muted},
          {pad(cut(Enum.join(m.efforts, ","), 14), 16), :muted},
          {if(m.link, do: "↳ ", else: ""), :accent},
          {Data.first_line(m.text), if(here?, do: :picked, else: :plain)}
        ]
        |> hit({:row, i})
      end)

    over =
      if top_h == 0,
        do: [],
        else: [
          [
            panel(if(length(all) == 1, do: "1 memory", else: "#{length(all)} memories"), w, top_h, [kinds | bars],
              aside: s.effort
            )
          ]
        ]

    list = panel(if(s.effort, do: "Newest in #{s.effort}", else: "Newest"), w, list_h, window(rows, s.at.memory, list_h - 2))
    rest = h - top_h - list_h

    if rest < 4 or picked == nil do
      over ++ [[list]]
    else
      lines = picked |> Data.memory_lines(all) |> Enum.flat_map(&wrap(&1, w - 4)) |> Enum.map(&[{&1, :plain}])
      over ++ [[list], [panel("Memory #{picked.id}", w, rest, lines)]]
    end
  end

  ## Jobs

  defp jobs(%{jobs: :loading}, w, h), do: [[panel("Jobs", w, h, [[{"Reading the jobs…", :muted}]])]]
  defp jobs(%{jobs: {:error, why}}, w, h), do: [[panel("Jobs", w, h, Enum.map(wrap(why, w - 4), &[{&1, :warning}]))]]

  defp jobs(%{jobs: []}, w, h) do
    said =
      "Nothing is scheduled. A job reminds you, looks something up, or has the large model read a folder or look online, and tells you in a notification. It can't change anything."

    lines = Enum.map(wrap(said, w - 4), &[{&1, :plain}]) ++ [[], [{"n", :key}, {"  sets one", :muted}]]
    [[panel("Jobs", w, h, lines)]]
  end

  # Each job, when it's next and how it last went; and the one picked, with all it said.
  defp jobs(s, w, h) do
    at = Map.get(s.at, :jobs, 0)
    picked = State.picked(s)
    list_h = min(length(s.jobs) + 2, max(div(h, 2), 4))
    list_h = if h - list_h < 4, do: h, else: list_h
    # How it went, when it's next, the mark and the spaces between.
    what_w = max(w - 4 - 2 - 18 - 28, 12)

    rows =
      for {job, i} <- Enum.with_index(s.jobs) do
        here? = i == at
        {how, tone} = went(job)

        [
          if(here?, do: {"▍ ", :accent}, else: {"  ", :plain}),
          {pad(cut(Data.first_line(job["what"]), what_w - 2), what_w), if(here?, do: :picked, else: :plain)},
          {pad(cut(upcoming(job), 16), 18), :muted},
          {how, tone}
        ]
        |> hit({:row, i})
      end

    going = Enum.count(s.jobs, &(&1["gone"] != true and &1["paused"] != true))
    list = panel("Jobs", w, list_h, window(rows, at, list_h - 2), aside: "#{going} going")

    if h - list_h < 4 or picked == nil do
      [[list]]
    else
      lines = picked |> Data.job_lines() |> Enum.flat_map(&wrap(&1, w - 4)) |> Enum.map(&[{&1, :plain}])
      room = h - list_h - 2
      # What doesn't fit is a key away, and it says so.
      lines =
        if length(lines) > room,
          do: Enum.take(lines, room - 1) ++ [[{"… #{length(lines) - room + 1} more lines: ", :muted}, {"enter", :key}]],
          else: lines

      [[list], [panel("Job #{picked["id"]}", w, h - list_h, lines)]]
    end
  end

  defp upcoming(%{"gone" => true}), do: "over"
  defp upcoming(%{"paused" => true}), do: "paused"
  defp upcoming(%{"next" => next}), do: next |> NaiveDateTime.from_iso8601!() |> Calendar.strftime("%a %-d %b %H:%M")

  defp went(%{"latest" => nil}), do: {"not run yet", :muted}
  defp went(%{"latest" => %{"state" => "failed"} = run}), do: {Data.how(run), :error}
  defp went(%{"latest" => %{"refused" => [_ | _]} = run}), do: {Data.how(run), :warning}
  defp went(%{"latest" => %{"state" => "done"} = run}), do: {Data.how(run), :success}
  defp went(%{"latest" => run}), do: {Data.how(run), :plain}

  ## Projects

  defp projects(%{projects: :loading}, w, h), do: [[panel("Projects", w, h, [[{"Reading your projects…", :muted}]])]]

  defp projects(%{projects: {:error, why}}, w, h),
    do: [[panel("Projects", w, h, Enum.map(wrap(why, w - 4), &[{&1, :warning}]))]]

  defp projects(%{projects: []}, w, h) do
    said =
      "You have no projects yet. A project has a brief, folders and what's remembered of it, and every chat in it starts from them."

    lines =
      Enum.map(wrap(said, w - 4), &[{&1, :plain}]) ++
        [[], hit([{"n", :key}, {"  makes one", :muted}], {:key, "n"})] ++
        [hit([{"i", :key}, {"  brings over Whittle Assistant's", :muted}], {:key, "i"})]

    [[panel("Projects", w, h, lines)]]
  end

  # Each project, with how many chats and memories it has; and the one picked, in full.
  defp projects(s, w, h) do
    at = Map.get(s.at, :projects, 0)
    picked = State.picked(s)
    list_h = min(length(s.projects) + 2, max(div(h, 3), 4))
    list_h = if h - list_h < 5, do: h, else: list_h
    name_w = max(min(div(w, 3), 40), 14)

    rows =
      for {p, i} <- Enum.with_index(s.projects) do
        here? = i == at
        folder = with([first | _] <- p["folders"], do: Data.home(first), else: (_ -> "no folder"))

        hit(
          [
            if(here?, do: {"▍ ", :accent}, else: {"  ", :plain}),
            {pad(cut(p["name"], name_w - 2), name_w), if(here?, do: :picked, else: :plain)},
            {pad(plural(p["chats"], "chat"), 11), :muted},
            {pad("#{p["remembered"]} remembered", 17), :muted},
            {folder, :muted}
          ],
          {:row, i}
        )
      end

    list = panel("Projects", w, list_h, window(rows, at, list_h - 2))

    if h == list_h or picked == nil do
      [[list]]
    else
      lines = picked |> Data.project_lines() |> Enum.flat_map(&wrap(&1, w - 4)) |> Enum.map(&[{&1, :plain}])
      room = h - list_h - 2

      lines =
        if length(lines) > room,
          do:
            Enum.take(lines, room - 1) ++
              [hit([{"… #{length(lines) - room + 1} more lines: ", :muted}, {"enter", :key}], {:key, "enter"})],
          else: lines

      [[list], [panel(picked["name"], w, h - list_h, lines)]]
    end
  end

  ## Evals

  defp evals(%{evals: :loading}, w, h), do: [[panel("Evals", w, h, [[{"Reading the evals…", :muted}]])]]

  defp evals(%{evals: {:error, why}}, w, h),
    do: [[panel("Evals", w, h, Enum.map(wrap(why, w - 4), &[{&1, :warning}]))]]

  defp evals(%{evals: []}, w, h) do
    lines =
      [
        [{"No large model has been evaluated on this Mac yet.", :plain}],
        [],
        [{"To make one, in a terminal: ", :muted}, {"whittle eval NAME", :bold}]
      ] ++
        Enum.map(
          wrap(
            "whittle large lists the large models. An eval loads the model and takes minutes, so it isn't started here.",
            w - 4
          ),
          &[{&1, :muted}]
        )

    [[panel("Evals", w, h, lines)]]
  end

  defp evals(s, w, h) do
    runs = State.evals(s)
    list_h = min(length(runs) + 2, max(div(h, 3), 4))
    list_h = if h - list_h < 6, do: h, else: list_h
    aside = if s.pair == [], do: nil, else: "#{length(s.pair)} marked"
    # The names lined up, as wide as the longest, up to a third of the row.
    layout = %{
      name: min(Enum.max(Enum.map(runs, &(width(Data.eval_name(&1)) + 2))), max(div(w - 4, 3), 16)),
      now: Enum.any?(runs, & &1[:now])
    }

    lines =
      runs
      |> Enum.with_index()
      |> Enum.map(fn {run, i} ->
        run |> eval_line(w - 4, i == s.at.evals, Data.eval_key(run) in s.pair, layout) |> hit({:row, i})
      end)

    list = panel("Evaluated on this Mac", w, list_h, window(lines, s.at.evals, list_h - 2), aside: aside)

    if list_h == h do
      [[list]]
    else
      pair = State.pair(s)
      [[list], [panel(Data.pair_title(pair), w, h - list_h, compared(pair, w - 4))]]
    end
  end

  @doc """
  A row on the Evals list, a model at an effort, `w` wide: whether it's marked,
  its name and effort, `now` if that's the effort it answers at now, when its
  latest run started, and the runs its numbers come from if more than one, each
  suite's pass rate, how fast it writes, and the Mac. `layout` has the width
  of the names, `name`, and `now`, whether any row has that mark.
  """
  def eval_line(run, w, picked? \\ false, marked? \\ false, layout \\ %{name: 16, now: false}) do
    mark = if picked?, do: {"▍ ", :accent}, else: {"  ", :plain}
    box = if marked?, do: {"◉ ", :bold}, else: {"○ ", :muted}
    figures = Report.figures(run)

    rates =
      for %{suite: suite} = f <- figures, suite != "speed" do
        [{f.label <> " ", :muted}, {Data.pct(f.value), ok_tone(f.value)}, {"  ", :plain}]
      end

    writes =
      case Enum.find(figures, &(&1.suite == "speed" and String.starts_with?(&1.key, "write") and &1.value)) do
        nil -> []
        f -> [[{"writes ", :muted}, {f.said, :plain}, {"  ", :plain}]]
      end

    head =
      [
        mark,
        box,
        {pad(cut(Data.eval_name(run), layout.name - 1), layout.name), if(picked?, do: :picked, else: :plain)},
        layout.now && if(run[:now], do: {"now  ", :success}, else: {"     ", :plain}),
        run.opts["skill"] && {"with #{cut(run.opts["skill"], 20)}  ", :muted},
        {Report.started(run.started) <> "  ", :muted},
        match?([_, _ | _], run[:runs]) && {Data.eval_runs(run) <> "  ", :muted}
      ]
      |> Enum.filter(& &1)

    # Only what fits whole, in order: a number cut off says nothing.
    {rest, _} =
      Enum.reduce(rates ++ writes ++ [[{Report.device(run.device), :muted}]], {[], w - pieces_width(head)}, fn part,
                                                                                                               {kept, room} ->
        n = pieces_width(part)
        if n <= room, do: {kept ++ part, room - n}, else: {kept, 0}
      end)

    line(head ++ rest, w)
  end

  # Two runs side by side, each number with the better of the two marked, as whittle eval compare sets them.
  defp compared([], _), do: []

  defp compared(pair, w) do
    # A suite that changed between them is cut to the cases both were asked, where that's known.
    pair = with([a, b] <- pair, do: Tuple.to_list(Report.matched(a, b)))
    label_w = min(14, max(div(w, 4), 10))
    col = div(w - label_w, length(pair))
    by = Enum.map(pair, &Map.new(Report.figures(&1), fn f -> {f.key, f} end))
    # Those passed first, then speed, each in the order the runs have them.
    keys = pair |> Enum.map(&Report.figures/1) |> Enum.reduce(&merged(&2, &1)) |> Enum.sort_by(&(&1.suite == "speed"))
    # Each column has room for the mark, then its text.
    cell = fn text, tone -> {pad(cut(text, col - 3), col - 2), tone} end
    over = fn said -> [{pad("", label_w), :plain} | Enum.flat_map(pair, &[{"  ", :plain}, said.(&1)])] end

    now =
      if Enum.any?(pair, & &1[:now]),
        do: [over.(&if(&1[:now], do: cell.("as it runs now", :success), else: cell.("", :plain)))],
        else: []

    head =
      [
        over.(&cell.("#{Data.eval_name(&1)}, #{Data.eval_runs(&1)}", :bold)),
        over.(&cell.(Report.started(&1.started), :muted)),
        over.(&cell.(Report.device(&1.device), :muted))
      ] ++ now

    rows =
      keys
      |> Enum.chunk_by(&(&1.suite == "speed"))
      |> Enum.flat_map(fn [first | _] = group ->
        heading = if first.suite == "speed", do: "speed", else: "cases passed"

        [[], [{heading, :bold}]] ++
          for f <- group do
            mine = Enum.map(by, & &1[f.key])
            best = better(mine, f.better)

            cells =
              for {{fig, run}, i} <- mine |> Enum.zip(pair) |> Enum.with_index() do
                cond do
                  fig == nil ->
                    [{"  ", :plain}, cell.(if(Enum.any?(run.suites, &(&1.name == f.suite)), do: "-", else: "not run"), :muted)]

                  best == i ->
                    [{"● ", :success}, cell.(fig.said, :bold)]

                  true ->
                    [{"  ", :plain}, cell.(fig.said, :plain)]
                end
              end

            [{pad("  " <> cut(f.label, label_w - 3), label_w), :plain} | List.flatten(cells)]
          end
      end)

    note =
      case pair do
        [_] ->
          ["To set another beside it, evaluate it in a terminal: whittle eval NAME."]

        [a, b] ->
          Enum.reject(
            [
              Report.likeness_note(a, b),
              Report.efforts_note(a.opts, b.opts),
              "● marks the better of the two. Each number is the median of the attempts that passed."
            ],
            &is_nil/1
          )
      end

    head ++ rows ++ [[] | note |> Enum.flat_map(&wrap(&1, w)) |> Enum.map(&[{&1, :muted}])]
  end

  # The figures of `a`, with those only `b` has after the one they follow in `b`.
  defp merged(a, b) do
    b
    |> Enum.with_index()
    |> Enum.reduce(a, fn {f, i}, acc ->
      cond do
        Enum.any?(acc, &(&1.key == f.key)) -> acc
        i == 0 -> [f | acc]
        true -> List.insert_at(acc, Enum.find_index(acc, &(&1.key == Enum.at(b, i - 1).key)) + 1, f)
      end
    end)
  end

  # Which of two figures is better, by its index, or nil when there's nothing to choose between them.
  defp better([%{value: a}, %{value: b}], way) when is_number(a) and is_number(b) and a != b,
    do: if((a > b and way == :higher) or (a < b and way == :lower), do: 0, else: 1)

  defp better(_, _), do: nil

  ## Dialogs, over the screen

  defp dialog(%{mode: :help} = s, w, h), do: box("Keys", help(s.screen), w, h, 76)
  defp dialog(%{mode: {:message, m}}, w, h), do: box(m.title, text(m.lines, min(w - 10, 76)), w, h, 76)

  defp dialog(%{mode: {:confirm, c}}, w, h) do
    buttons =
      hit([{" y ", :chip}, {"  " <> c.yes, :plain}], {:key, "y"}) ++
        [{"      ", :plain}] ++
        hit([{"n", :key}, {"  " <> (c[:no] || "no, change nothing"), :muted}], {:key, "n"})

    text = text(c.lines, min(w - 10, 76))
    # The answers always show: what's read above them scrolls, as a model with a lab has a lot to read.
    room = min(max(h - 8, 1), length(text))
    scroll = (c[:scroll] || 0) |> min(max(length(text) - room, 0))
    title = if length(text) > room, do: "#{c.title}   #{scroll + 1}-#{scroll + room} of #{length(text)}", else: c.title
    more = if length(text) > room, do: [{"   ▴▾ read the rest", :muted}], else: []
    box(title, Enum.slice(text, scroll, room) ++ [[], buttons ++ more], w, h, 76)
  end

  # The large model's suggestions: how they scored, each to keep or drop, and the one picked in full.
  defp dialog(%{mode: {:review, r}}, w, h) do
    inner = min(w - 10, 80)
    s = r.scores

    scores = [
      [{"Failed requests it never saw: ", :muted}, {"#{s.before} of #{s.unseen} right before, #{s.after} after", :plain}],
      [{"Requests it got right: ", :muted}, {"#{s.kept_before} of #{s.passed} before, #{s.kept_after} after", :plain}],
      [{"Scored with all of them together. Keep or drop each.", :muted}]
    ]

    rows =
      for {item, i} <- Enum.with_index(r.items) do
        mark = if i == r.at, do: {"▍ ", :accent}, else: {"  ", :plain}
        box = if MapSet.member?(r.on, i), do: {"◉ keep  ", :bold}, else: {"○ drop  ", :muted}
        tone = if i == r.at, do: :picked, else: :plain

        case item do
          %{kind: :instructions, text: t} ->
            hit([mark, box, {"Instructions  ", :muted}, {one_line(t), tone}], {:row, i})

          %{kind: :example, request: a, reply: b} ->
            hit([mark, box, {"Example  ", :muted}, {one_line(a), tone}, {"  →  ", :muted}, {one_line(b), :plain}], {:row, i})
        end
      end

    full =
      case Enum.at(r.items, r.at) do
        %{kind: :instructions, text: t} -> ["Add to its instructions:", "  " <> one_line(t)]
        %{kind: :example, request: a, reply: b} -> ["An example request:", "  " <> one_line(a), "Its reply:", "  " <> one_line(b)]
        _ -> []
      end

    buttons = [
      {"y", :key},
      {" keep   ", :muted},
      {"n", :key},
      {" drop   ", :muted},
      {" enter ", :chip},
      {" save the #{MapSet.size(r.on)} kept   ", :plain},
      {"esc", :key},
      {" keep none", :muted}
    ]

    room = max(h - 6 - length(scores) - length(rows) - 6, 2)
    full = full |> Enum.flat_map(&wrap(&1, inner)) |> Enum.take(room) |> Enum.map(&[{&1, :plain}])
    lines = scores ++ [[]] ++ rows ++ [[{String.duplicate("─", inner), :border}]] ++ full ++ [[], buttons]
    box("The large model's words for #{r.model}", lines, w, h, 80, 64)
  end

  # A job: a bar, if it says how far it's got, else what it says it's doing, and the latest line it printed.
  defp dialog(%{mode: :job, job: %{doing: doing, progress: p}}, w, h) do
    inner = min(w - 10, 76)
    said = Progress.said(p)

    gauge =
      case Progress.share(p) do
        nil ->
          [[{"⋯ ", :accent}, {"Working. It doesn't say how far it's got, so here's what it last said.", :muted}]]

        share ->
          bar = max(min(inner - 8, 48), 10)
          [bar_pieces(share, bar) ++ [{"  " <> Progress.pct(share), :bold}]] ++ if(said, do: [[{said, :plain}]], else: [])
      end

    # Two lines of it, always, so the dialog doesn't jump as it changes.
    latest = (p[:line] || "Starting…") |> wrap(inner) |> Enum.take(2) |> Enum.map(&[{&1, :muted}])
    latest = latest ++ List.duplicate([], 2 - length(latest))

    lines =
      gauge ++
        [[] | latest] ++
        [[], [{"esc", :key}, {"  hide it; it carries on, and says here when it's done", :muted}]]

    box(doing, lines, w, h, 76, 60)
  end

  # How each case of a run went: every attempt, passed or not, and what went wrong.
  defp dialog(%{mode: {:cases, c}} = s, w, h) do
    inner = min(w - 10, 92)

    run = Enum.find(State.evals(s), &(Data.eval_key(&1) == c.key))
    text = if run, do: cases(run, inner), else: [[{"It isn't there any more.", :muted}]]
    {model, effort} = c.key

    room = min(max(h - 10, 1), length(text))
    scroll = c.scroll |> min(max(length(text) - room, 0))
    title = "#{Data.eval_name(%{model: model, opts: %{"effort" => effort}})}: each case"
    title = if length(text) > room, do: "#{title}   #{scroll + 1}-#{scroll + room} of #{length(text)}", else: title
    box(title, text |> Enum.drop(scroll) |> Enum.take(room), w, h, 92, 64)
  end

  defp dialog(%{mode: {:details, d}}, w, h) do
    text = text(d.lines, min(w - 10, 92))
    room = min(max(h - 10, 1), length(text))
    scroll = d.scroll |> min(max(length(text) - room, 0))
    title = if length(text) > room, do: "#{d.title}   #{scroll + 1}-#{scroll + room} of #{length(text)}", else: d.title
    box(title, text |> Enum.drop(scroll) |> Enum.take(room), w, h, 92, 92)
  end

  defp dialog(%{mode: {:pick, p}}, w, h) do
    rows =
      for {name, i} <- Enum.with_index(p.options) do
        hit(if(i == p.at, do: [{"▍ ", :accent}, {name, :picked}], else: [{"  ", :plain}, {name, :plain}]), {:row, i})
      end

    box(p.title, window(rows, p.at, max(h - 10, 1)), w, h, 60)
  end

  defp dialog(%{mode: {:choose, c}}, w, h) do
    rows =
      for {{label, value}, i} <- Enum.with_index(c.options) do
        now = if State.current?(c.current, value), do: [{"   now", :muted}], else: []
        picked? = i == c.at and c.typed == ""
        hit(if(picked?, do: [{"▍ ", :accent}, {label, :picked}], else: [{"  ", :plain}, {label, :plain}]) ++ now, {:row, i})
      end

    typed =
      if c.number do
        on = c.typed != ""
        [[], [{if(on, do: "▸ ", else: "  "), :accent}, {"Or type the #{c.number}: ", :muted}, {c.typed, :bold}, {"▏", :bold}]]
      else
        []
      end

    box(c.title, window(rows, c.at, max(h - 12, 1)) ++ typed, w, h, 64)
  end

  defp dialog(%{mode: {:input, i}}, w, h) do
    fields =
      for {f, n} <- Enum.with_index(i.fields) do
        on = n == i.at
        [[{String.capitalize(f.label), :muted}] | field(f, on, min(w - 10, i[:wide] || 64), h)] ++ [[]]
      end

    error = if i[:error], do: i.error |> wrap(min(w - 10, 64)) |> Enum.map(&[{&1, :error}]), else: []
    wide = i[:wide] || 64
    box(i.title, Enum.concat(fields) ++ error, w, h, wide, if(i[:wide], do: wide, else: 36))
  end

  defp dialog(_, _, _), do: nil

  # What's typed in a field: one of a line, or a longer one, its lines around the cursor.
  defp field(%{long: most} = f, on, w, h) do
    cursor = if on, do: "▏", else: ""
    lines = (f.value <> cursor <> f.after) |> String.split("\n") |> Enum.flat_map(&wrap(&1, w - 2))
    at = Enum.find_index(lines, &(on and String.contains?(&1, cursor))) || 0
    room = min(most, max(h - 20, 2))
    shown = lines |> Enum.with_index() |> window(at, room)
    tone = if on, do: :bold, else: :plain
    rows = for {l, i} <- shown, do: [{if(on and i == at, do: "▸ ", else: "  "), :accent}, {l, tone}]
    # What doesn't fit is there, and it says so.
    rows ++ if(length(lines) > room, do: [[{"  #{length(lines)} lines, ▴▾ goes through them", :muted}]], else: [])
  end

  defp field(f, on, _, _) do
    cursor = if on, do: [{"▏", :bold}], else: []
    [[{if(on, do: "▸ ", else: "  "), :accent}, {f.value, if(on, do: :bold, else: :plain)} | cursor]]
  end

  # A dialog as wide as its lines need, at least `least` and at most `most`, and as high, within
  # the window, with a column of space each side and a line above and below.
  defp box(title, lines, w, h, most, least \\ 36) do
    widest = lines |> Enum.map(&pieces_width/1) |> Enum.max(fn -> 0 end)
    inner = widest |> max(width(title) + 4) |> max(least) |> min(most) |> min(w - 10)
    rows = min(length(lines), h - 6)

    %{
      title: title,
      width: inner + 6,
      height: rows + 4,
      lines: lines |> Enum.take(rows) |> Enum.map(&line(&1, inner)) |> fill(rows, inner)
    }
  end

  defp text(lines, w), do: lines |> Enum.flat_map(&wrap(&1, w)) |> Enum.map(&[{&1, :plain}])

  # The keys everywhere, then this screen's, so it fits a small window.
  defp help(screen) do
    section = fn title, rows -> [[{title, :bold}] | Enum.map(rows, fn {k, what} -> [{pad(k, 12), :key}, {what, :plain}] end)] end

    here =
      case screen do
        :memory ->
          section.("Memory", [
            {"enter", "read it whole, with what it's linked to"},
            {"f", "one effort at a time, the busiest first"},
            {"x", "forget it, for every agent on this Mac"},
            {"", "to search: whittle memory search WORDS"}
          ])

        :jobs ->
          section.("Jobs", [
            {"enter", "all it last said, and how it went before"},
            {"n", "set a new one, once you've read what it does"},
            {"space", "pause it, or set it going again"},
            {"s", "do it now as well"},
            {"x", "cancel it"},
            {"", "to change one: whittle jobs change ID --when WHEN"}
          ])

        :projects ->
          section.("Projects", [
            {"enter", "read its brief, its folders and what's remembered"},
            {"c", "start a chat in it"},
            {"n  e", "make one, or change the one picked"},
            {"x", "remove it; its chats and folders stay"},
            {"i", "bring over Whittle Assistant's"}
          ])

        :chat ->
          section.("Chat, while you write", [
            {"enter", "send it; ctrl+j starts a new line"},
            {"esc", "stop an answer, or go to your chats"},
            {"enter", "while it answers: send this once it's done"},
            {"enter", "with nothing written: stop it, and send what's waiting"},
            {"^enter", "the same, with what's written, in terminals that have it"},
            {"▴", "with nothing written: edit the last one waiting"},
            {"▴▾ PgUp PgDn", "scroll what was said"},
            {"ctrl+g", "all that each step showed and printed"},
            {"ctrl+p", "open the latest picture a step gave"},
            {"/", "list the commands and your skills"}
          ]) ++
            [[]] ++
            section.("Chat, in your chats", [
              {"enter  n", "open the one picked, or start a new one"},
              {"f", "every folder's chats, or only this one's"},
              {"m  e", "the large model here, and how much it thinks first"}
            ])

        :models ->
          section.("Models", [
            {"enter", "what it's for, examples, its checks and score"},
            {"a", "add a shared model, once you've read what it does"},
            {"d", "remove one you added"},
            {"f", "every model, only those added, or those you could add"}
          ])

        :stats ->
          section.("Stats", [
            {"enter", "open a session: each request, its steps against time"},
            {"enter", "in one, fold or unfold a request, or an agent's own calls"},
            {"o", "start noting requests, when it isn't"}
          ])

        :settings ->
          section.("Settings", [
            {"enter  space", "turn a setting that's on or off the other way"},
            {"enter", "on a value: choose another; on a number, or type it"},
            {"", "on one changed in a terminal: the command that does"},
            {"T", "teach the orchestrator"}
          ])

        :evals ->
          section.("Evals", [
            {"enter", "each case, attempt by attempt, and what went wrong"},
            {"space", "mark a row, a model at an effort; the two marked are side by side"},
            {"c  esc", "clear the marks: the newest two are side by side"},
            {"now", "the row at the effort the model answers at now"},
            {"", "evals run in a terminal: whittle eval NAME [--effort LEVEL]"}
          ])

        :retro ->
          section.("Retro", [
            {"enter", "on a group: teach it to the model shown, or forget it"},
            {"", "on a model that failed: the large model suggests words"},
            {"space", "mark a request, or a whole group"},
            {"t", "pick another model to take them"},
            {"n", "start a new model from them"},
            {"f", "forget them"},
            {"c  esc", "clear the marks"},
            {"u", "put a model's words back as they came"}
          ])
      end

    section.("Everywhere", [
      {"1 to 9", Enum.map_join(@tabs, ", ", &elem(&1, 1))},
      {"▴▾  j k", "move; PgUp PgDn, g G: a page, the top, the end"},
      {"click", "pick; again on what's picked is enter. /mouse in a chat stops it"},
      {"r", "read again"},
      {"T", "teach the orchestrator again"},
      {"S", "unload every model now; each loads again when needed"},
      {"q  ctrl+c", "quit"}
    ]) ++
      [[]] ++
      here ++
      [[]] ++
      section.("While something long runs", [
        {"esc", "hide it; it carries on, with its bar at the bottom"},
        {"p", "show it again"}
      ]) ++
      [
        [],
        [{"Anything that changes something asks first, with y: only a y does it.", :muted}],
        [{"Teaching the orchestrator trains on this Mac, so only when it's fit for it.", :muted}]
      ]
  end

  @doc """
  A run's cases, `w` wide, as lines: what ran it and where, then each suite and
  its cases, a mark for each attempt, and under a case what each failed
  attempt went wrong on, or for speed, what was measured.
  """
  def cases(run, w) do
    about =
      [
        Report.effort_tag(run.opts) || "effort not kept",
        if(run[:now], do: "as it runs now"),
        match?([_, _ | _], run[:runs]) && Data.eval_runs(run),
        Report.started(run.started),
        Report.device(run.device),
        run.engine["said"],
        "each case #{run.opts["repeat"]} times",
        run.opts["skill"] && "without the skill #{run.opts["skill"]}, then with it"
      ]
      |> Enum.reject(&(&1 in [nil, false]))
      |> Enum.join(" · ")

    # Which run each suite is from, when they're from more than one.
    from = if match?([_, _ | _], run[:runs]), do: run.from, else: %{}

    suites =
      Enum.flat_map(run.suites, fn suite ->
        said =
          if suite.name == "speed",
            do: "measured, not passed or failed",
            else:
              "#{suite.passed} of #{suite.attempts} passed (#{Data.pct(if suite.attempts > 0, do: suite.passed / suite.attempts)})"

        said = if id = from[suite.of], do: "#{said}, run #{id}", else: said
        [[], [{suite.name, :bold}, {"  " <> said, :muted}]] ++ Enum.flat_map(suite.cases, &case_lines(suite.name, &1, w))
      end)

    Enum.map(wrap(about, w), &[{&1, :muted}]) ++ suites
  end

  defp case_lines(suite, c, w) do
    marks = c.tried |> Enum.map(&if(&1.pass, do: {"✓", :success}, else: {"✗", :error})) |> Enum.intersperse({" ", :plain})
    head = [{"  " <> pad(cut(c.name, 21), 22), :plain} | marks] ++ [{"  #{c.passed}/#{c.attempts}", :muted}]

    under =
      if suite == "speed" and c.passed > 0 do
        [{"", Report.measured(c.name, c.metrics), :muted}]
      else
        for t <- c.tried, not t.pass, do: {"#{t.attempt}: ", t.detail || "failed, with nothing said", :plain}
      end

    [head | Enum.flat_map(under, fn {lead, text, tone} -> indented(lead, one_line(text), tone, w) end)]
  end

  # Text under a case, wrapped, after `lead`, with what follows lined up under its first line.
  defp indented(lead, text, tone, w) do
    room = max(w - 6 - width(lead), 8)

    text
    |> wrap(room)
    |> Enum.with_index()
    |> Enum.map(fn {l, i} -> [{"    " <> pad(if(i == 0, do: lead, else: ""), width(lead)), :muted}, {l, tone}] end)
  end

  ## Pieces

  @doc "The rows around the one picked, as many as fit."
  def window(rows, _, h) when length(rows) <= h or h <= 0, do: Enum.take(rows, max(h, 0))

  def window(rows, at, h) do
    top = (at - div(h, 2)) |> min(length(rows) - h) |> max(0)
    Enum.slice(rows, top, h)
  end

  defp fill(lines, h, w), do: lines ++ List.duplicate([{String.duplicate(" ", w), :plain}], max(h - length(lines), 0))

  @doc "A line's pieces, cut or filled to exactly `w` columns, without empty ones."
  def line(pieces, w) do
    {kept, used} =
      Enum.reduce(pieces, {[], 0}, fn {text, tone}, {kept, used} ->
        text = cut(text, w - used, "")
        if text == "", do: {kept, used}, else: {[{text, tone} | kept], used + width(text)}
      end)

    # What a row does when it's clicked, it does to its end.
    blank = with([{_, {:hit, what, _}} | _] <- kept, do: {:hit, what, :plain}, else: (_ -> :plain))
    joined(if(used < w, do: [{String.duplicate(" ", w - used), blank} | kept], else: kept))
  end

  # Pieces, the last first, put in order.
  defp joined(pieces) do
    Enum.reduce(pieces, [], fn
      # Pieces side by side in one tone are one piece, so there's less to lay out.
      {text, tone}, [{next, tone} | rest] -> [{text <> next, tone} | rest]
      piece, acc -> [piece | acc]
    end)
  end

  @doc "How many columns text takes on the screen."
  def width(text), do: ascii(text, 0) || BackBreeze.Utils.string_length(text)

  # Most text is plain ASCII, a column a character, and working out the rest is far slower.
  defp ascii(<<c, rest::binary>>, n) when c in 32..126, do: ascii(rest, n + 1)
  defp ascii(<<>>, n), do: n
  defp ascii(_, _), do: nil

  defp pieces_width(pieces), do: Enum.sum_by(pieces, fn {text, _} -> width(text) end)

  @doc "Text filled to `n` columns."
  def pad(text, n), do: text <> String.duplicate(" ", max(n - width(text), 0))

  @doc "Text cut to `n` columns, ending in `more` (…) if it was longer."
  def cut(text, n, more \\ "…")
  def cut(_, n, _) when n <= 0, do: ""

  def cut(text, n, more) do
    if width(text) <= n do
      text
    else
      room = n - width(more)

      text
      |> String.graphemes()
      |> Enum.reduce_while({"", 0}, fn g, {acc, used} ->
        if used + width(g) > room, do: {:halt, {acc, used}}, else: {:cont, {acc <> g, used + width(g)}}
      end)
      |> elem(0)
      |> Kernel.<>(more)
    end
  end

  defp one_line(nil), do: ""
  defp one_line(text), do: text |> String.split() |> Enum.join(" ")

  @doc "Text in lines at most `w` wide, broken between words where it can be."
  def wrap("", _), do: [""]

  def wrap(text, w) when w < 4, do: [cut(text, max(w, 1))]

  def wrap(text, w) do
    indent = text |> String.length() |> Kernel.-(String.length(String.trim_leading(text))) |> min(div(w, 2))
    pad = String.duplicate(" ", indent)

    text
    |> String.trim_leading()
    |> String.split(" ")
    |> Enum.reduce([], fn word, acc ->
      case acc do
        [] ->
          [pad <> word]

        [last | rest] ->
          if width(last) + 1 + width(word) <= w,
            do: [last <> " " <> word | rest],
            else: [pad <> word, last | rest]
      end
    end)
    |> Enum.reverse()
    |> Enum.flat_map(&hard(&1, w))
  end

  # A word longer than a line is cut into pieces.
  defp hard(line, w) do
    if width(line) <= w, do: [line], else: [String.slice(line, 0, w) | hard(String.slice(line, w..-1//1), w)]
  end
end
