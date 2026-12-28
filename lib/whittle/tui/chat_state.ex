defmodule Whittle.TUI.ChatState do
  @moduledoc """
  The Chat screen of `whittle tui`: what it shows and what each key does, as
  plain data, for `Whittle.TUI.State`. Each function gives the new chat and a
  list of effects; `{:chat, what}` is for `Whittle.TUI.Chat.tell/2`.

  Chats are Whittle's own sessions (`Whittle.ACP.Sessions`), the same ones an
  editor or Whittle Assistant opens over ACP. A new one starts in the folder
  Whittle was run in, and one opened again carries on in its own. A chat left
  while it's answering carries on, and says so in the list.

  Typing goes to what's being written, so nothing is agreed to by a letter:
  when Whittle asks something, an option is picked with the arrows, none is
  to start with, and Enter gives it.

  What's sent while an answer's on its way waits (`queue`), and goes as one
  message once that's done. `"SendNow"`, or Enter with nothing written, stops
  the answer so it goes at once.

  A `/` at the start of what's written lists what can come after it
  (`commands/1`): Whittle's own commands, done here by `Whittle.TUI.Commands`,
  then skills. A folder's skills are looked for the first time a
  `/` is typed there.
  """
  alias Whittle.ACP.Picture
  alias Whittle.TUI.{ChatDraw, Commands}

  @page 10

  # `open` is each chat that's been opened, by its id, or `:new` before it has one. `shown` is the one on the screen.
  defstruct loaded: false,
            here: nil,
            kept: [],
            large: [],
            default: nil,
            efforts: [],
            small: false,
            # The skills of each folder, or `:finding`.
            skills: %{},
            open: %{},
            shown: :new,
            focus: :write,
            at: 0,
            all: false,
            pick: nil

  # `said` is the latest first. `still` is what was said when it was scrolled up, so it holds still while more is written.
  @talk %{
    cwd: nil,
    title: nil,
    said: [],
    still: nil,
    scroll: 0,
    before: "",
    after: "",
    turn: nil,
    # What's waiting to be sent, the first first, and whether the answer was stopped so it goes at once.
    queue: [],
    now: false,
    asks: [],
    ask_at: nil,
    ask_top: 0,
    options: %{},
    steps: false,
    # Which of what a `/` lists is picked, or `:shut` once Esc has put the list away.
    menu: 0
  }

  @opening "Opening it…"
  @stopping "Stopping…"

  @doc "The chat that's shown."
  def talk(%__MODULE__{} = c), do: Map.get(c.open, c.shown) || %{@talk | cwd: c.here}

  @doc "How many chats are being answered or are waiting for the person."
  def going(%__MODULE__{open: open}), do: Enum.count(open, fn {_, t} -> t.turn != nil end)

  @doc """
  The chats in the list: a new one, then those kept, the latest first, with
  those open here that aren't kept yet. Only this folder's, unless `all`.
  """
  def rows(%__MODULE__{} = c) do
    kept = MapSet.new(c.kept, & &1.id)

    fresh =
      for {id, t} <- c.open, is_binary(id), id not in kept, do: %{id: id, title: t.title, cwd: t.cwd, at: nil}

    shown = if c.all, do: c.kept, else: Enum.filter(c.kept, &(&1.cwd == c.here or &1.id == c.shown))

    [%{id: :new, title: nil, cwd: c.here, at: nil} | fresh ++ shown]
  end

  @doc "The kept chats that aren't listed, as they're of other folders."
  def elsewhere(%__MODULE__{all: true}), do: 0
  def elsewhere(c), do: Enum.count(c.kept, &(&1.cwd != c.here and &1.id != c.shown))

  @doc "What a `/` that's being typed could be, the likeliest first, or nil when none is, or Esc put them away."
  def commands(%__MODULE__{} = c) do
    with %{before: "/" <> start, after: "", menu: at} = t when at != :shut <- talk(c),
         false <- start =~ ~r/\s/ do
      skills = with(:finding <- c.skills[t.cwd] || [], do: [])
      Commands.matching(Commands.own() ++ skills, start)
    else
      _ -> nil
    end
  end

  @doc "Whether the skills of the folder of the chat that's shown are still being looked for."
  def finding?(%__MODULE__{} = c), do: c.skills[talk(c).cwd] == :finding

  ## Keys

  @doc """
  What a key does here, or `:pass` for what every screen does with it. `size`
  is the window's, for how far there is to scroll.
  """
  def key(%{pick: pick, focus: focus} = c, "SendNow", size) when pick != nil or focus == :list, do: key(c, "Enter", size)

  def key(%{pick: %{} = p} = c, k, _) do
    case k do
      k when k in ["ArrowDown", "j"] -> {%{c | pick: %{p | at: min(p.at + 1, length(p.options) - 1)}}, []}
      k when k in ["ArrowUp", "k"] -> {%{c | pick: %{p | at: max(p.at - 1, 0)}}, []}
      "Enter" -> picked(%{c | pick: nil}, p.what, Enum.at(p.options, p.at))
      k when k in ["Escape", "q"] -> {%{c | pick: nil}, []}
      _ -> {c, []}
    end
  end

  def key(%{focus: :write} = c, k, size) do
    t = talk(c)
    # In a list, or with something asked, it's no more than Enter.
    k = if k == "SendNow" and (t.asks != [] or commands(c) not in [nil, []]), do: "Enter", else: k

    # What's asked is answered first.
    case if(t.asks == [], do: commands(c)) do
      nil -> writing(c, t, k, size)
      list -> menu(c, t, list, k) || writing(c, t, k, size)
    end
  end

  def key(%{focus: :list} = c, k, size) do
    rows = rows(c)
    to = &{%{c | at: &1 |> min(length(rows) - 1) |> max(0)}, []}

    case k do
      k when k in ["ArrowDown", "j"] -> to.(c.at + 1)
      k when k in ["ArrowUp", "k"] -> to.(c.at - 1)
      k when k in ["Home", "g"] -> to.(0)
      k when k in ["End", "G"] -> to.(length(rows))
      k when k in ["PageUp", "PageDown"] -> {scroll(c, if(k == "PageUp", do: @page, else: -@page), size), []}
      "Enter" -> show(c, Enum.at(rows, c.at))
      "n" -> show(c, hd(rows))
      "f" -> {%{c | all: not c.all} |> at_shown(), []}
      "m" -> choose(c, "model")
      "e" -> choose(c, "effort")
      _ -> :pass
    end
  end

  # What a key does in the list a `/` opens, or nil for what it does without it.
  defp menu(c, t, _, "Escape"), do: {put(c, %{t | menu: :shut}), []}
  defp menu(_, _, [], _), do: nil

  defp menu(c, t, list, k) do
    last = length(list) - 1
    to = &{put(c, %{t | menu: &1}), []}
    at = min(t.menu, last)

    case k do
      "ArrowDown" -> to.(if(at == last, do: 0, else: at + 1))
      "ArrowUp" -> to.(if(at == 0, do: last, else: at - 1))
      "PageDown" -> to.(min(at + @page, last))
      "PageUp" -> to.(max(at - @page, 0))
      k when k in ["Enter", "\t"] -> take(c, t, Enum.at(list, at), k)
      _ -> nil
    end
  end

  # Enter does one of Whittle's own at once. A skill is written out, to say what's wanted of it.
  # A skill whose whole name is typed is used as it is, as some need nothing said.
  defp take(c, t, %{kind: :own, name: name}, "Enter"), do: send_it(c, %{t | before: "/#{name}"})
  defp take(c, t, %{kind: :own, name: name}, _), do: {put(c, %{t | before: "/#{name}", menu: 0}), []}
  defp take(c, %{before: "/" <> name} = t, %{kind: :skill, name: name}, "Enter"), do: send_it(c, t)
  defp take(c, t, %{name: name}, _), do: {put(c, %{t | before: "/#{name} ", menu: 0}), []}

  defp writing(c, t, k, size) do
    case {k, t} do
      {"Escape", %{turn: nil}} ->
        {to_list(c), []}

      # With something asked, no is the answer, and what was being done carries on without it.
      {"Escape", %{asks: [ask | _]}} ->
        answer(c, t, ask, nil)

      {"Escape", _} ->
        {put(c, %{t | turn: "Stopping…"}), [{:chat, {:stop, c.shown}}]}

      # What's asked about is read first, so it's what scrolls while it's there.
      {k, %{asks: [ask | _]}} when k in ["PageUp", "PageDown"] ->
        most = ChatDraw.asked_about(ask, elem(size, 0)) - 1
        top = if k == "PageDown", do: min(t.ask_top + @page, most), else: t.ask_top - @page
        {put(c, %{t | ask_top: max(top, 0)}), []}

      {k, _} when k in ["PageUp", "PageDown"] ->
        {scroll(c, if(k == "PageUp", do: @page, else: -@page), size), []}

      # Not Ctrl+O, which macOS's terminals keep for themselves.
      {"^p", _} ->
        own(c, {:picture, nil})

      {"^g", _} ->
        {put(c, %{t | steps: not t.steps}), []}

      {k, %{asks: [ask | _]}} when k in ["ArrowDown", "ArrowUp"] ->
        last = length(ask.options) - 1
        at = if k == "ArrowDown", do: min((t.ask_at || -1) + 1, last), else: max((t.ask_at || last + 1) - 1, 0)
        {put(c, %{t | ask_at: at}), []}

      {"Enter", %{asks: [ask | _], ask_at: at}} when at != nil ->
        answer(c, t, ask, Enum.at(ask.options, at)["optionId"])

      {"Enter", %{asks: [_ | _]}} ->
        {c, [{:flash, "Pick an answer with the arrows first."}]}

      {"Enter", _} ->
        send_it(c, t)

      {"SendNow", _} ->
        send_it(c, t, true)

      # The last one that's waiting, to change it.
      {"ArrowUp", %{before: "", after: "", queue: [_ | _] = queue}} ->
        {last, rest} = List.pop_at(queue, -1)
        {put(c, %{t | before: last, queue: rest}), []}

      {k, _} when k in ["ArrowUp", "ArrowDown"] ->
        {scroll(c, if(k == "ArrowUp", do: 1, else: -1), size), []}

      {k, _} when k in ["\t", "ShiftTab"] ->
        :pass

      _ ->
        c |> edit(t, k) |> looked()
    end
  end

  # A folder's skills are looked for once, when they could first be wanted.
  defp looked(c) do
    case talk(c) do
      %{before: "/" <> _, cwd: cwd} when is_binary(cwd) and not is_map_key(c.skills, cwd) ->
        {%{c | skills: Map.put(c.skills, cwd, :finding)}, [{:chat, {:skills, cwd}}]}

      _ ->
        {c, []}
    end
  end

  defp put(c, t), do: %{c | open: Map.put(c.open, c.shown, t)}

  # In the list, starting at the chat that's shown.
  defp to_list(c), do: at_shown(%{c | focus: :list})
  defp at_shown(c), do: %{c | at: Enum.find_index(rows(c), &(&1.id == c.shown)) || 0}

  defp show(c, %{id: id} = row) do
    c = %{c | shown: id, focus: :write}

    cond do
      is_map_key(c.open, id) -> {c, []}
      id == :new -> {put(c, %{@talk | cwd: c.here}), []}
      true -> {put(c, %{@talk | cwd: row.cwd, title: row.title, turn: @opening}), [{:chat, {:open, id, row.cwd}}]}
    end
  end

  defp send_it(c, t, now \\ false) do
    text = String.trim(t.before <> t.after)
    own = Commands.asked(text)
    queue = if text == "", do: t.queue, else: t.queue ++ [text]
    empty = %{t | before: "", after: "", menu: 0}

    cond do
      own != nil ->
        c |> put(empty) |> own(own)

      queue == [] ->
        {c, []}

      t.turn == nil ->
        next(c, c.shown, %{empty | queue: queue, still: nil, scroll: 0})

      # Nothing's being answered yet, so there's nothing to stop.
      (now or text == "") and t.turn != @opening ->
        {put(c, %{empty | queue: queue, now: true, turn: "Stopping…"}), [{:chat, {:stop, c.shown}}]}

      true ->
        {put(c, %{empty | queue: queue}), []}
    end
  end

  # Asks what's waiting in chat `id`: all of it as one message, but one that starts with `/` on its own, as that says who it's for.
  defp next(c, id, %{queue: []} = t), do: {%{c | open: Map.put(c.open, id, t)}, []}

  defp next(c, id, %{queue: [first | rest]} = t) do
    {with_it, rest} = if alone?(first), do: {[], rest}, else: Enum.split_while(rest, &(not alone?(&1)))
    text = Enum.join([first | with_it], "\n\n")
    # As it's kept: what was asked, not that it was asked of the large model.
    asked = text |> String.replace(~r/\A\/large(:[\w.-]+)?\s+/i, "") |> String.replace(~r/\s+/u, " ")
    title = t.title || String.slice(asked, 0, 80)
    t = %{t | said: [{:you, text} | t.said], title: title, turn: "Working out who takes it…", queue: rest}
    what = if id == :new, do: {:new, t.cwd, text, t.options}, else: {:prompt, id, t.cwd, text}
    {%{c | open: Map.put(c.open, id, t)}, [{:chat, what}]}
  end

  defp alone?(text), do: String.starts_with?(text, "/")

  # One of Whittle's own commands. What isn't the chat's is for `Whittle.TUI.State`.
  defp own(c, {:new, _}), do: show(c, %{id: :new})
  defp own(c, {:chats, _}), do: {to_list(c), []}
  defp own(c, {:steps, _}), do: {put(c, %{talk(c) | steps: not talk(c).steps}), []}

  # The latest picture a step gave.
  defp own(c, {:picture, _}) do
    case Enum.find_value(talk(c).said, &with({:step, %{pictures: [_ | _] = all}} <- &1, do: List.last(all), else: (_ -> nil))) do
      nil -> {c, [{:flash, "No step has given a picture since this chat was opened."}]}
      picture -> {c, [{:open_picture, picture}]}
    end
  end

  defp own(c, {:stop, _}) do
    if talk(c).turn,
      do: {put(c, %{talk(c) | turn: "Stopping…"}), [{:chat, {:stop, c.shown}}]},
      else: {c, [{:flash, "Nothing's being answered here."}]}
  end

  defp own(c, {{:choose, what}, nil}), do: choose(c, what)

  defp own(%{large: []} = c, {{:choose, what}, _}), do: choose(c, what)

  defp own(c, {{:choose, what}, value}) do
    if value in options(c, what) do
      {c, effects} = picked(c, what, value)
      {c, [{:flash, "This chat's #{if what == "model", do: "large model", else: "effort"} is #{value} now."} | effects]}
    else
      {c,
       [
         {:flash,
          "There's no #{if what == "model", do: "large model", else: "effort"} called #{String.slice(value, 0, 40)}. /#{what} lists them."}
       ]}
    end
  end

  defp own(c, {{:screen, what}, _}), do: {c, [{:screen, what}]}

  defp answer(c, t, ask, option) do
    name = Enum.find_value(ask.options, "No", &(&1["optionId"] == option && &1["name"]))
    t = %{t | said: [{:answered, ask.call["title"], name} | t.said], turn: "Carrying on…"}
    {c |> put(t) |> unask(c.shown, ask.id), [{:chat, {:answer, ask.id, option}}]}
  end

  defp unask(c, id, ask) do
    update_in(c.open[id], fn t ->
      asks = Enum.reject(t.asks, &(&1.id == ask))
      # The next one is looked at afresh.
      if asks == t.asks, do: t, else: %{t | asks: asks, ask_at: nil, ask_top: 0}
    end)
  end

  # Which large model answers here, and how much it thinks first.
  defp choose(%{large: []} = c, _),
    do: {c, [{:flash, "There's no large model yet. To add one: whittle large add NAME mlx MODEL"}]}

  defp choose(c, what) do
    options = options(c, what)
    {%{c | pick: %{what: what, options: options, at: Enum.find_index(options, &(&1 == option(c, what))) || 0}}, []}
  end

  defp options(c, "model"), do: c.large
  defp options(c, "effort"), do: ["default" | c.efforts]

  @doc "The `model` or `effort` of the chat that's shown."
  def option(c, "model"), do: talk(c).options["model"] || c.default
  def option(c, "effort"), do: talk(c).options["effort"] || "default"

  defp picked(c, what, value) do
    t = talk(c)
    c = put(c, put_in(t.options[what], value))
    {%{c | focus: :write}, if(is_binary(c.shown), do: [{:chat, {:option, c.shown, what, value}}], else: [])}
  end

  # As far as there's something to see, and no further.
  defp scroll(c, by, size) do
    t = talk(c)
    still = t.still || t.said
    to = (t.scroll + by) |> min(ChatDraw.furthest(put(c, %{t | still: still}), size)) |> max(0)
    put(c, %{t | scroll: to, still: if(to > 0, do: still)})
  end

  ## Writing

  defp edit(c, t, k) do
    c = edited(c, t, k)
    # The list follows what's written, from its top. One put away stays so until the line's another.
    now = talk(c)

    cond do
      now.before == t.before -> c
      t.menu == :shut and String.starts_with?(now.before, "/") -> c
      true -> put(c, %{now | menu: 0})
    end
  end

  defp edited(c, t, k) do
    case k do
      "Backspace" -> put(c, %{t | before: String.slice(t.before, 0..-2//1)})
      k when k in ["Delete", "^d"] -> put(c, %{t | after: String.slice(t.after, 1..-1//1)})
      k when k in ["ArrowLeft", "^b"] -> put(c, move(t, String.slice(t.before, -1..-1//1)))
      k when k in ["ArrowRight", "^f"] -> put(c, back(t, String.slice(t.after, 0, 1)))
      "WordLeft" -> put(c, move(t, last_word(t.before)))
      "WordRight" -> put(c, back(t, Regex.run(~r/\A\s*\S*/u, t.after) |> hd()))
      k when k in ["Home", "^a"] -> put(c, move(t, last_line(t.before)))
      k when k in ["End", "^e"] -> put(c, back(t, t.after |> String.split("\n") |> hd()))
      "^w" -> put(c, %{t | before: String.replace_suffix(t.before, last_word(t.before), "")})
      "^u" -> put(c, %{t | before: String.replace_suffix(t.before, last_line(t.before), "")})
      "^k" -> put(c, %{t | after: String.replace_prefix(t.after, t.after |> String.split("\n") |> hd(), "")})
      "NewLine" -> write(c, "\n")
      # What's pasted.
      {:text, text} -> write(c, clean(text))
      k -> if is_binary(k) and String.length(k) == 1 and String.printable?(k), do: write(c, k), else: c
    end
  end

  defp write(c, text) do
    t = talk(c)
    put(c, %{t | before: t.before <> text})
  end

  defp move(t, text), do: %{t | before: String.replace_suffix(t.before, text, ""), after: text <> t.after}
  defp back(t, text), do: %{t | before: t.before <> text, after: String.replace_prefix(t.after, text, "")}
  defp last_word(text), do: Regex.run(~r/\S*\s*\z/u, text) |> hd()
  defp last_line(text), do: text |> String.split("\n") |> List.last()

  # Only text: a terminal's own codes in what's pasted would be drawn as they are.
  defp clean(text) do
    text
    |> String.replace(~r/\r\n?/, "\n")
    |> String.replace("\t", "    ")
    |> Whittle.Output.plain()
  end

  ## What's found, and what Whittle says

  @doc "What was read for the screen (see `Whittle.TUI.Data.chats/1`)."
  def loaded(c, %{} = found) do
    was = c.focus == :list && Enum.at(rows(c), c.at)
    c = struct!(c, Map.put(found, :loaded, true))
    c = if is_map_key(c.open, c.shown), do: c, else: put(c, %{@talk | cwd: c.here})
    # The same chat stays picked, wherever it is now.
    %{c | at: (was && Enum.find_index(rows(c), &(&1.id == was.id))) || min(c.at, length(rows(c)) - 1)}
  end

  @doc "What `Whittle.TUI.Chat` says happened, with the effects of it."
  def got(c, {:opened, was, id, options}) when is_map_key(c.open, was) do
    {t, open} = Map.pop(c.open, was)
    t = %{t | options: Map.merge(options, t.options), turn: if(was == id, do: nil, else: t.turn)}
    c = %{c | open: Map.put(open, id, t), shown: if(c.shown == was, do: id, else: c.shown)}

    cond do
      was == id -> next(c, id, t)
      # It was stopped before there was a session to stop.
      t.turn == @stopping -> {c, [{:chat, {:stop, id}}]}
      true -> {c, []}
    end
  end

  def got(c, {:skills, cwd, skills}), do: {%{c | skills: Map.put(c.skills, cwd, skills)}, []}

  def got(c, {:unask, ask}) do
    {Enum.reduce(Map.keys(c.open), c, &unask(&2, &1, ask)), []}
  end

  # The process that answers stopped, which ends every answer it had.
  def got(c, {:broke, _}) do
    open =
      Map.new(c.open, fn {id, t} ->
        {id, if(t.turn, do: over(t, [{:note, "Something went wrong, so this wasn't finished."}]), else: t)}
      end)

    # One that never got a session can be asked again.
    {%{c | open: open}, []}
  end

  def got(c, event) when is_map_key(c.open, elem(event, 1)) do
    id = elem(event, 1)
    t = c.open[id]
    keep = &%{c | open: Map.put(c.open, id, &1)}

    case event do
      {:said, _, updates} ->
        {keep.(Enum.reduce(updates, t, &said/2)), []}

      {:ask, _, ask} ->
        {keep.(%{t | asks: t.asks ++ [ask], turn: "Waiting for you"}), []}

      {:ran, _, terminal, exit, out, cut} ->
        {keep.(ran(t, terminal, %{exit: exit, out: out, cut: cut})), []}

      {:picked, _, options} ->
        {keep.(%{t | options: options}), []}

      {:not_picked, _, why} ->
        {keep.(%{t | options: %{}, said: [{:note, why} | t.said]}), []}

      {:done, _, why} ->
        ended = over(t, why |> stopped() |> List.wrap())
        # After one that was stopped to be left at that, or that went wrong, what's waiting stays.
        {c, effects} = if why == "broke" or (why == "cancelled" and not t.now), do: {keep.(ended), []}, else: next(c, id, ended)
        {c, effects ++ [{:load, :chat}]}

      {:failed, _, why} ->
        {keep.(over(t, [{:note, why}])), [{:load, :chat}]}
    end
  end

  def got(c, _), do: {c, []}

  defp stopped("cancelled"), do: {:note, "Stopped."}
  defp stopped("broke"), do: {:note, "Something went wrong, so this wasn't finished."}
  defp stopped("max_turn_requests"), do: {:note, "It stopped at its limit of steps, so this may not be finished."}
  defp stopped("max_tokens"), do: {:note, "It stopped at its limit of words, so this isn't finished."}
  defp stopped(_), do: nil

  # A step that never said how it went was stopped with the answer.
  defp over(t, notes) do
    said =
      Enum.map(t.said, fn
        {:step, %{status: s} = step} when s in ["pending", "in_progress"] -> {:step, %{step | status: "stopped"}}
        other -> other
      end)

    %{t | said: notes ++ said, turn: nil, now: false, asks: [], ask_at: nil, ask_top: 0}
  end

  defp said(%{"sessionUpdate" => kind, "content" => %{"text" => text}}, t)
       when kind in ["agent_message_chunk", "user_message_chunk"] do
    who = if kind == "agent_message_chunk", do: :whittle, else: :you
    t = if t.turn && who == :whittle, do: %{t | turn: "Answering…"}, else: t

    case t.said do
      [{:whittle, sofar} | rest] when who == :whittle -> %{t | said: [{:whittle, sofar <> text} | rest]}
      said -> %{t | said: [{who, text} | said]}
    end
  end

  defp said(%{"sessionUpdate" => "agent_thought_chunk"}, t), do: %{t | turn: t.turn && "Thinking…"}

  defp said(%{"sessionUpdate" => "tool_call", "toolCallId" => id} = u, t) do
    step = %{id: id, title: u["title"] || "a step", status: u["status"], shown: u["content"] || [], ran: [], pictures: []}
    t = if t.turn, do: %{t | turn: step.title}, else: t

    # Said again while it's going, it's the same one. An id can come again later, for another.
    case Enum.find_index(t.said, &match?({:step, %{id: ^id, status: s}} when s in ["pending", "in_progress"], &1)) do
      nil -> %{t | said: [{:step, step} | t.said]}
      at -> %{t | said: List.replace_at(t.said, at, {:step, step})}
    end
  end

  defp said(%{"sessionUpdate" => "tool_call_update", "toolCallId" => id} = u, t) do
    case Enum.find_index(t.said, &match?({:step, %{id: ^id}}, &1)) do
      nil ->
        t

      at ->
        said =
          List.update_at(t.said, at, fn {:step, step} ->
            terminals =
              for %{"type" => "terminal", "terminalId" => id} <- u["content"] || [],
                  id not in Enum.map(step.ran, &elem(&1, 0)),
                  do: {id, nil}

            # Said what they are once, here, as each has to be read for that.
            pictures =
              for %{"content" => %{"type" => "image"} = c} <- u["content"] || [],
                  {:ok, p} <- [Picture.read(c)],
                  do: Map.put(p, :about, Picture.about(p))

            shown =
              Enum.reject(u["content"] || [], &(&1["type"] == "terminal" or match?(%{"content" => %{"type" => "image"}}, &1)))

            shown = if shown == [], do: step.shown, else: shown

            {:step,
             %{
               step
               | status: u["status"] || step.status,
                 shown: shown,
                 ran: step.ran ++ terminals,
                 pictures: step.pictures ++ pictures
             }}
          end)

        %{t | said: said}
    end
  end

  defp said(%{"sessionUpdate" => "plan", "entries" => entries}, t) do
    # One plan for each answer, kept up to date.
    asked = Enum.find_index(t.said, &match?({:you, _}, &1)) || length(t.said)

    case Enum.find_index(t.said, &match?({:plan, _}, &1)) do
      at when is_integer(at) and at < asked -> %{t | said: List.replace_at(t.said, at, {:plan, entries})}
      _ -> %{t | said: [{:plan, entries} | t.said]}
    end
  end

  defp said(_, t), do: t

  # What a program printed goes with the step that ran it.
  defp ran(t, terminal, result) do
    said =
      Enum.map(t.said, fn
        {:step, %{ran: [_ | _] = ran} = step} ->
          {:step, %{step | ran: Enum.map(ran, &if(elem(&1, 0) == terminal, do: {terminal, result}, else: &1))}}

        other ->
          other
      end)

    %{t | said: said}
  end
end
