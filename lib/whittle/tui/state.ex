defmodule Whittle.TUI.State do
  @moduledoc """
  What `whittle tui` shows, and what each key does to it. It's plain data and
  pure functions, so it's tested without a terminal: `key/2`, `got/2` and
  `tick/1` each give the new state and a list of effects for
  `Whittle.TUI.View` to carry out, such as `{:load, :stats}` or `{:remove,
  "jq"}`. What an effect finds comes back through `got/2`.

  Nothing that changes anything is an effect of one key: adding, removing,
  teaching, starting a model and forgetting each ask first, with `y`. So does
  what's offered once something's done (see `Whittle.TUI.Effects.offers/1`),
  such as installing what a lab needs, or teaching the orchestrator, which trains
  on this Mac: each is a question of its own, one after the other.

  Settings are the one exception: on the Settings screen, Enter or space
  switches one that's on or off, as its command does, since the same key puts
  it back; one with a value is chosen in a dialog first. Either way, what its
  command says comes back as `{:set, key, value, result}`, and the screen is read again.

  The Evals screen only reads what `whittle eval` kept: an eval loads a model
  and takes minutes, so it's run in a terminal. It has a row for each model
  and effort. Space marks two rows to set side by side, such as one model at
  two efforts, and Enter shows how each case went, attempt by attempt.

  The Jobs screen lists what's scheduled, and what jobs that are gone did.
  Enter reads what one last said. Space pauses one or sets it going again, as
  the same key puts it back; setting, doing one now and cancelling ask first.

  The Projects screen lists the person's projects (`Whittle.Projects`). Enter reads one,
  `c` starts a chat in it, `n` and `e` make and change one in a dialog, which
  saves it, and removing one or bringing Whittle Assistant's over asks first.

  A click or the wheel comes through `Whittle.TUI.Mouse`, which uses `click/2`,
  `show/2` and `chat/2` here.

  The Stats screen lists the latest sessions, and Enter opens one: each request
  with its steps against time. Enter there folds and unfolds the row picked,
  a request or an agent, and Esc goes back.

  The Chat screen is `Whittle.TUI.ChatState`'s. What's typed there is written,
  not a key, until Esc goes to the chats down its side.

  Long work, a job, shows how far it's got in a dialog (`progress/2` takes
  what it reports). Esc hides it, and it carries on, with how far it's got
  at the bottom, until it's done and says so; nothing else that changes
  anything starts meanwhile, and quitting asks first, as it would stop it.
  """
  import Whittle.Said, only: [plural: 2]

  alias Whittle.TUI.{ChatState, Data, Writing}

  # In the order of their numbers. The first is the one it opens on.
  @screens [:chat, :models, :stats, :retro, :settings, :evals, :memory, :jobs, :projects]
  @page 10

  # The keys that start something that changes something, which wait while a job is going.
  @changes ["a", "d", "x", "t", "n", "f", "u", "o", "e", "i", "T", "S"]

  # `taught`: a model was taught on Retro, so whether to teach the orchestrator is
  # asked once, after the last group is taught or on leaving Retro, not after each.
  defstruct screen: :models,
            installed: :loading,
            index: :loading,
            filter: :all,
            stats: :loading,
            updated: nil,
            retro: :loading,
            settings: :loading,
            evals: :loading,
            memory: :loading,
            jobs: :loading,
            projects: :loading,
            mouse: true,
            chat: %ChatState{},
            size: {100, 30},
            effort: nil,
            at: %{models: 0, stats: 0, retro: 0, settings: 0, evals: 0, memory: 0, jobs: 0, projects: 0},
            pair: [],
            marked: MapSet.new(),
            mode: :list,
            flash: nil,
            job: nil,
            taught: false,
            offers: []

  def screens, do: @screens

  @doc "The first state, on `screen`, and what to load for it."
  def start(screen \\ hd(@screens)) do
    more = if screen in [:models, :stats, :retro], do: [], else: [{:load, screen}]
    {%__MODULE__{screen: screen}, more ++ [{:load, :installed}, {:load, :index}, {:load, :stats}, {:load, :retro}]}
  end

  @doc "The models on the Models screen, as the filter has them."
  def models(%__MODULE__{installed: installed, index: index, filter: filter}),
    do: Data.models(if(is_list(installed), do: installed, else: []), index, filter)

  @doc "What can be picked on the Retro screen."
  def retro_items(%__MODULE__{retro: retro}), do: Data.retro_items(retro)

  @doc "The settings on the Settings screen, once they're read (see `Whittle.TUI.Data.settings/1`)."
  def settings(%__MODULE__{settings: rows}) when is_list(rows), do: rows
  def settings(_), do: []

  @doc "The models evaluated, on the Evals screen, once they're read (see `Whittle.TUI.Data.evals/0`)."
  def evals(%__MODULE__{evals: runs}) when is_list(runs), do: runs
  def evals(_), do: []

  @doc "The memories on the Memory screen: every one, or only those of the effort picked with f."
  def memories(%__MODULE__{memory: all, effort: effort}) when is_list(all),
    do: if(effort, do: Enum.filter(all, &(effort in &1.efforts)), else: all)

  def memories(_), do: []

  @doc "The jobs on the Jobs screen, once they're read (see `Whittle.TUI.Data.jobs/0`)."
  def jobs(%__MODULE__{jobs: rows}) when is_list(rows), do: rows
  def jobs(_), do: []

  @doc "The projects on the Projects screen, once they're read (see `Whittle.TUI.Data.projects/0`)."
  def projects(%__MODULE__{projects: rows}) when is_list(rows), do: rows
  def projects(_), do: []

  @doc "The latest sessions on the Stats screen, once they're read (see `Whittle.Stats.Query.sessions/1`)."
  def sessions(%__MODULE__{stats: {:ok, %{sessions: list}}}), do: list
  def sessions(_), do: []

  @doc """
  The rows of the session that's open (see `Whittle.TUI.Data.session_rows/2`).
  """
  def session_rows(%{mode: {:session, %{found: {:ok, session}, folded: folded}}}), do: Data.session_rows(session, folded)
  def session_rows(_), do: []

  @doc "The two runs set side by side
 on the Evals screen (see `Whittle.TUI.Data.pair/2`)."
  def pair(%__MODULE__{} = s), do: Data.pair(evals(s), s.pair)

  @doc "The row picked on a screen, or nil."
  def picked(%__MODULE__{screen: :models} = s), do: Enum.at(models(s), s.at.models)
  def picked(%__MODULE__{screen: :stats} = s), do: Enum.at(sessions(s), Map.get(s.at, :stats, 0))
  def picked(%__MODULE__{screen: :retro} = s), do: Enum.at(retro_items(s), s.at.retro)
  def picked(%__MODULE__{screen: :settings} = s), do: Enum.at(settings(s), s.at.settings)
  def picked(%__MODULE__{screen: :evals} = s), do: Enum.at(evals(s), s.at.evals)
  def picked(%__MODULE__{screen: :memory} = s), do: Enum.at(memories(s), s.at.memory)
  def picked(%__MODULE__{screen: :jobs} = s), do: Enum.at(jobs(s), Map.get(s.at, :jobs, 0))
  def picked(%__MODULE__{screen: :projects} = s), do: Enum.at(projects(s), Map.get(s.at, :projects, 0))
  def picked(_), do: nil

  ## The mouse

  @doc "A click on row `i` of the list, dialog or session shown: it's picked, or if it was already, it's what Enter does."
  def click(%{mode: {:review, %{at: i}}} = s, i), do: key(s, " ")
  def click(%{mode: {:choose, %{at: i, typed: ""}}} = s, i), do: key(s, "Enter")
  def click(%{mode: {:choose, c}} = s, i), do: {%{s | mode: {:choose, %{c | at: i, typed: ""}}}, []}
  def click(%{mode: {kind, %{at: i}}} = s, i) when kind in [:pick, :session], do: key(s, "Enter")
  def click(%{mode: {kind, x}} = s, i) when kind in [:pick, :session, :review], do: {%{s | mode: {kind, %{x | at: i}}}, []}

  def click(%{mode: :list} = s, i) do
    at = Map.get(s.at, s.screen, 0)
    if i == at, do: key(s, "Enter"), else: {move(s, i - at), []}
  end

  def click(s, _), do: {s, []}

  @doc "A click on a screen's name along the top, unless a dialog's open."
  def show(%{mode: mode} = s, screen) when mode == :list or elem(mode, 0) == :session, do: go(%{s | mode: :list}, screen)
  def show(s, _), do: {s, []}

  @doc "What `fun` does to the chat, as `Whittle.TUI.ChatState`'s functions give it."
  def chat(%{mode: :list} = s, fun) do
    {chat, effects} = fun.(s.chat)
    chatted(s, chat, effects)
  end

  def chat(s, _), do: {s, []}

  ## Keys

  @doc "What a key does. Keys are Breeze's names, such as \"ArrowDown\", \"Enter\" or \"q\"."
  def key(%__MODULE__{mode: mode, screen: screen} = s, "SendNow") when mode != :list or screen != :chat, do: key(s, "Enter")
  def key(%__MODULE__{mode: {:busy, _}} = s, _), do: {s, []}
  def key(%__MODULE__{mode: :help} = s, _), do: {%{s | mode: :list}, []}
  def key(%__MODULE__{mode: {:message, _}} = s, _), do: {next(%{s | mode: :list}), []}

  def key(%__MODULE__{mode: :job} = s, k) when k in ["Escape", "q", "Enter"],
    do: {%{s | mode: :list, flash: "It carries on, and says when it's done. p shows it."}, []}

  def key(%__MODULE__{mode: :job} = s, _), do: {s, []}

  def key(%__MODULE__{mode: {:confirm, c}} = s, k) do
    case k do
      y when y in ["y", "Y"] -> start(s, c)
      n when n in ["n", "N", "Escape", "q"] -> {next(%{s | mode: :list, flash: declined(c.effect)}), []}
      k when k in ["ArrowDown", "j"] -> {%{s | mode: {:confirm, Map.update(c, :scroll, 1, &(&1 + 1))}}, []}
      k when k in ["ArrowUp", "k"] -> {%{s | mode: {:confirm, Map.update(c, :scroll, 0, &max(&1 - 1, 0))}}, []}
      "PageDown" -> {%{s | mode: {:confirm, Map.update(c, :scroll, @page, &(&1 + @page))}}, []}
      "PageUp" -> {%{s | mode: {:confirm, Map.update(c, :scroll, 0, &max(&1 - @page, 0))}}, []}
      _ -> {s, []}
    end
  end

  def key(%__MODULE__{mode: {:details, d}} = s, k) do
    case k do
      k when k in ["ArrowDown", "j"] -> {%{s | mode: {:details, %{d | scroll: d.scroll + 1}}}, []}
      k when k in ["ArrowUp", "k"] -> {%{s | mode: {:details, %{d | scroll: max(d.scroll - 1, 0)}}}, []}
      "PageDown" -> {%{s | mode: {:details, %{d | scroll: d.scroll + @page}}}, []}
      "PageUp" -> {%{s | mode: {:details, %{d | scroll: max(d.scroll - @page, 0)}}}, []}
      k when k in ["a", "d", "x"] -> act(%{s | mode: :list}, k)
      k when k in ["Escape", "Enter", "q", "Backspace"] -> {%{s | mode: :list}, []}
      _ -> {s, []}
    end
  end

  # A session: up and down its rows, and Enter folds or unfolds what the one picked holds.
  def key(%__MODULE__{mode: {:session, x}} = s, k) do
    rows = session_rows(s)
    to = &{%{s | mode: {:session, %{x | at: &1 |> min(length(rows) - 1) |> max(0)}}}, []}

    case k do
      k when k in ["ArrowDown", "j"] -> to.(x.at + 1)
      k when k in ["ArrowUp", "k"] -> to.(x.at - 1)
      "PageDown" -> to.(x.at + @page)
      "PageUp" -> to.(x.at - @page)
      k when k in ["Enter", " "] -> {%{s | mode: {:session, %{x | folded: fold(x.folded, Enum.at(rows, x.at))}}}, []}
      k when k in ["Escape", "q", "Backspace"] -> {%{s | mode: :list}, []}
      _ -> {s, []}
    end
  end

  # How each case of a run went, to scroll through.
  def key(%__MODULE__{mode: {:cases, c}} = s, k) do
    case k do
      k when k in ["ArrowDown", "j"] -> {%{s | mode: {:cases, %{c | scroll: c.scroll + 1}}}, []}
      k when k in ["ArrowUp", "k"] -> {%{s | mode: {:cases, %{c | scroll: max(c.scroll - 1, 0)}}}, []}
      "PageDown" -> {%{s | mode: {:cases, %{c | scroll: c.scroll + @page}}}, []}
      "PageUp" -> {%{s | mode: {:cases, %{c | scroll: max(c.scroll - @page, 0)}}}, []}
      k when k in ["Escape", "Enter", "q", "Backspace"] -> {%{s | mode: :list}, []}
      _ -> {s, []}
    end
  end

  # The large model's suggestions, each kept or dropped: y and n say so and go on, space switches.
  def key(%__MODULE__{mode: {:review, r}} = s, k) do
    last = length(r.items) - 1
    at = &%{s | mode: {:review, %{r | at: &1 |> min(last) |> max(0)}}}
    put = fn on -> %{s | mode: {:review, %{r | on: on, at: min(r.at + 1, last)}}} end

    case k do
      k when k in ["ArrowDown", "j"] -> {at.(r.at + 1), []}
      k when k in ["ArrowUp", "k"] -> {at.(r.at - 1), []}
      k when k in ["y", "Y"] -> {put.(MapSet.put(r.on, r.at)), []}
      k when k in ["n", "N"] -> {put.(MapSet.delete(r.on, r.at)), []}
      " " -> {put.(if(MapSet.member?(r.on, r.at), do: MapSet.delete(r.on, r.at), else: MapSet.put(r.on, r.at))), []}
      "Enter" -> keep(s, r)
      k when k in ["Escape", "q"] -> keep(s, %{r | on: MapSet.new()})
      _ -> {s, []}
    end
  end

  def key(%__MODULE__{mode: {:pick, p}} = s, k) do
    last = length(p.options) - 1

    case k do
      k when k in ["ArrowDown", "j"] -> {%{s | mode: {:pick, %{p | at: min(p.at + 1, last)}}}, []}
      k when k in ["ArrowUp", "k"] -> {%{s | mode: {:pick, %{p | at: max(p.at - 1, 0)}}}, []}
      "Enter" -> teach_confirm(s, Enum.at(p.options, p.at), p.items)
      k when k in ["Escape", "q"] -> {%{s | mode: :list}, []}
      _ -> {s, []}
    end
  end

  # A setting's value: one of a few, or for a number, digits typed, which Enter takes over the one picked.
  def key(%__MODULE__{mode: {:choose, c}} = s, k) do
    last = length(c.options) - 1
    put = &{%{s | mode: {:choose, &1}}, []}

    case k do
      k when k in ["ArrowDown", "j"] -> put.(%{c | at: min(c.at + 1, last), typed: ""})
      k when k in ["ArrowUp", "k"] -> put.(%{c | at: max(c.at - 1, 0), typed: ""})
      "Backspace" -> put.(%{c | typed: String.slice(c.typed, 0..-2//1)})
      <<d>> when d in ?0..?9 and is_binary(c.number) -> put.(%{c | typed: String.slice(c.typed <> <<d>>, 0, 5)})
      "Enter" when c.typed != "" -> change(s, c.setting, c.typed)
      "Enter" -> choose(s, c, Enum.at(c.options, c.at))
      k when k in ["Escape", "q"] -> {%{s | mode: :list, flash: "Nothing changed."}, []}
      _ -> {s, []}
    end
  end

  def key(%__MODULE__{mode: {:input, i}} = s, k) do
    field = Enum.at(i.fields, i.at)
    long? = field[:long] != nil and k not in ["Escape", "Enter", "\t", "Tab", "ShiftTab"]

    case k do
      k when long? ->
        k = %{"ArrowUp" => "LineUp", "ArrowDown" => "LineDown"}[k] || k
        t = Writing.key(%{before: field.value, after: field.after}, k)
        fields = List.replace_at(i.fields, i.at, %{field | value: t.before, after: t.after})
        {%{s | mode: {:input, %{i | fields: fields} |> Map.delete(:error)}}, []}

      "Escape" ->
        {%{s | mode: :list, flash: "Nothing changed."}, []}

      "Backspace" ->
        {put_field(s, i, String.slice(field.value, 0..-2//1)), []}

      k when k in ["Enter", "\t", "Tab"] ->
        cond do
          String.trim(field.value) == "" and field[:optional] != true ->
            {%{s | mode: {:input, Map.put(i, :error, "Say #{field.label}.")}}, []}

          i.at < length(i.fields) - 1 ->
            {%{s | mode: {:input, %{i | at: i.at + 1} |> Map.delete(:error)}}, []}

          i[:setting] ->
            change(%{s | mode: :list}, i.setting, String.trim(field.value))

          i[:project] ->
            [name, brief, folders] = Enum.map(i.fields, &(&1.value <> (&1[:after] || "")))

            given =
              %{"name" => name, "brief" => brief, "folders" => folders}
              |> Map.merge(if(i[:was], do: %{"was" => i.was}, else: %{}))

            {%{s | mode: {:busy, "Saving it…"}}, [{:save_project, i, given}]}

          i[:draft] ->
            {%{s | mode: {:busy, "Working out when..."}}, [{:draft_job, Enum.map(i.fields, &String.trim(&1.value))}]}

          true ->
            new_confirm(s, i)
        end

      "ShiftTab" ->
        {%{s | mode: {:input, %{i | at: max(i.at - 1, 0)}}}, []}

      {:text, text} ->
        {put_field(s, i, field.value <> (text |> String.split() |> Enum.join(" "))), []}

      <<_::utf8>> = char when char >= " " ->
        {put_field(s, i, field.value <> char), []}

      _ ->
        {s, []}
    end
  end

  # What's written in a chat comes first, before any key means something else.
  def key(%__MODULE__{mode: :list, screen: :chat} = s, k) do
    case ChatState.key(s.chat, k, s.size) do
      :pass -> chat_key(s, k)
      {chat, effects} -> chatted(s, chat, effects)
    end
  end

  # Pasted anywhere else but where something's written, it's nothing, and never keys.
  def key(s, {:text, _}), do: {s, []}

  # On Retro, Enter asks to teach, forget or ask the large model, so it waits too.
  def key(%__MODULE__{mode: :list} = s, k), do: listed(s, k)

  defp listed(%{job: %{doing: doing}} = s, k)
       when k in ["q", "p"] or k in @changes or (k == "Enter" and s.screen in [:retro, :settings]) or
              (k == " " and s.screen == :settings) do
    case k do
      "p" ->
        {%{s | mode: :job}, []}

      "q" ->
        {%{
           s
           | mode:
               {:confirm,
                %{
                  title: "Quit while it's still going?",
                  lines: ["#{doing} hasn't finished. Quitting stops it, and what it was doing is left as it was."],
                  yes: "quit, and stop it",
                  effect: :quit,
                  doing: "Quitting..."
                }}
         }, []}

      # f filters the Models screen, which changes nothing.
      "f" when s.screen == :models ->
        act(s, k)

      _ ->
        {%{s | flash: "#{doing} is still going. p shows how far."}, []}
    end
  end

  defp listed(s, k) do
    case k do
      "q" -> quitting(s)
      "?" -> {%{s | mode: :help}, []}
      n when n in ["1", "2", "3", "4", "5", "6", "7", "8", "9"] -> go(s, Enum.at(@screens, String.to_integer(n) - 1))
      t when t in ["\t", "Tab", "ArrowRight", "l"] -> go(s, next(s.screen, 1))
      t when t in ["ShiftTab", "ArrowLeft", "h"] -> go(s, next(s.screen, -1))
      "r" -> {%{s | flash: "Reading again..."}, reload(s.screen)}
      # Teaching again is always there, not only when it's out of date, or after a no.
      "T" -> {%{s | flash: "Checking the Mac..."}, [:retrain_offers]}
      "S" -> {%{s | flash: "Unloading the models..."}, [:stop_models]}
      k when k in ["ArrowDown", "j"] -> {move(s, 1), []}
      k when k in ["ArrowUp", "k"] -> {move(s, -1), []}
      "PageDown" -> {move(s, @page), []}
      "PageUp" -> {move(s, -@page), []}
      k when k in ["Home", "g"] -> {move(s, -1_000_000), []}
      k when k in ["End", "G"] -> {move(s, 1_000_000), []}
      _ -> act(s, k)
    end
  end

  @doc "Quits, once it's asked first if a chat is being answered, as that ends with it."
  def quit(%{mode: :list, job: nil} = s), do: quitting(s)
  def quit(%{mode: :list} = s), do: listed(s, "q")
  def quit(s), do: {s, []}

  defp quitting(s) do
    case ChatState.going(s.chat) do
      0 ->
        {s, [:quit]}

      n ->
        lines = [
          "#{plural(n, "chat")} still being answered. Quitting stops that, and what's asked and answered there since isn't kept."
        ]

        confirm = %{
          title: "Quit while it's still answering?",
          lines: lines,
          yes: "quit, and stop it",
          effect: :quit,
          doing: "Quitting..."
        }

        {%{s | mode: {:confirm, confirm}}, []}
    end
  end

  # What every screen does with a key, but for those that would start something from a letter.
  defp chat_key(%{chat: %{focus: :write}} = s, k) when k in ["\t", "ShiftTab"], do: listed(s, k)
  defp chat_key(%{chat: %{focus: :list}} = s, k), do: listed(s, k)
  defp chat_key(s, _), do: {s, []}

  # What it says at the bottom is one of its effects.
  defp chatted(s, chat, effects) do
    {said, effects} = Enum.split_with(effects, &match?({:flash, _}, &1))
    s = %{s | chat: chat, flash: with([{:flash, said} | _] <- said, do: said, else: (_ -> nil))}

    case effects do
      [{:screen, what}] -> asked(s, what)
      effects -> {s, effects}
    end
  end

  # What a `/` command asked for that isn't the chat's own (see `Whittle.TUI.Commands`).
  defp asked(s, :help), do: listed(s, "?")
  defp asked(s, :quit), do: listed(s, "q")
  defp asked(s, {:go, screen}), do: go(s, screen)
  defp asked(s, :mouse), do: {%{s | mouse: not s.mouse}, [{:mouse, not s.mouse}]}
  defp asked(s, {:read, title, args}), do: {%{s | mode: {:busy, "Reading…"}}, [{:read, title, args}]}

  # No to teaching says how to get it back.
  defp declined(effect) when effect == :teach_orchestrator, do: "Nothing changed. T teaches it later."
  defp declined({:on_battery, effect}), do: declined(effect)
  defp declined(_), do: "Nothing changed."

  # Yes to a question: quit, a job, which shows how far it's got, or anything else, shown at the bottom.
  defp start(s, %{effect: :quit}), do: {s, [:quit]}

  defp start(s, %{job: true} = c),
    do: {%{s | mode: :job, job: %{doing: c.doing, progress: %{}}, offers: [], flash: nil}, [c.effect]}

  # Teaching a model is noted, so the orchestrator is asked about once, when it's done.
  defp start(s, %{effect: {:teach, _, _}} = c), do: {%{s | mode: {:busy, c.doing}, offers: [], taught: true}, [c.effect]}
  defp start(s, c), do: {%{s | mode: {:busy, c.doing}, offers: []}, [c.effect]}

  # The next thing offered, if there is one, once the last is answered.
  defp next(%{offers: [offer | rest]} = s), do: %{s | mode: offer, offers: rest, flash: nil}
  defp next(s), do: s

  # Leaving Retro, having taught a model there, asks whether to teach the orchestrator, if it's out of date.
  defp go(%{screen: :retro, taught: true} = s, screen) when screen != :retro do
    {s, effects} = go(%{s | taught: false}, screen)
    {s, [:teach_offers | effects]}
  end

  # Stats, Settings and Evals are read again each time they're shown.
  defp go(s, screen),
    do:
      {%{s | screen: screen, flash: nil},
       if(screen in [:stats, :settings, :evals, :memory, :jobs, :projects, :chat], do: [{:load, screen}], else: [])}

  defp next(screen, by) do
    i = Enum.find_index(@screens, &(&1 == screen))
    Enum.at(@screens, rem(i + by + length(@screens), length(@screens)))
  end

  defp reload(:models), do: [{:load, :installed}, {:load, :index}]
  defp reload(screen), do: [{:load, screen}]

  defp fold(folded, %{key: key, folds: true}),
    do: if(key in folded, do: MapSet.delete(folded, key), else: MapSet.put(folded, key))

  defp fold(folded, _), do: folded

  defp move(%{screen: screen} = s, by) when screen in [:models, :stats, :retro, :settings, :evals, :memory, :jobs, :projects] do
    count =
      length(
        %{
          models: &models/1,
          stats: &sessions/1,
          retro: &retro_items/1,
          settings: &settings/1,
          evals: &evals/1,
          memory: &memories/1,
          jobs: &jobs/1,
          projects: &projects/1
        }[screen].(s)
      )

    at = (Map.get(s.at, screen, 0) + by) |> min(count - 1) |> max(0)
    %{s | at: Map.put(s.at, screen, at), flash: nil}
  end

  defp move(s, _), do: s

  defp put_field(s, i, value),
    do: %{s | mode: {:input, %{i | fields: List.update_at(i.fields, i.at, &%{&1 | value: value})} |> Map.delete(:error)}}

  ## What a key does on a screen

  defp act(%{screen: :models} = s, k) do
    case {k, picked(s)} do
      # Even with none shown, as one filter can show none and the next some.
      {"f", _} ->
        filter = %{all: :added, added: :shared, shared: :all}[s.filter]
        {%{s | filter: filter, at: %{s.at | models: 0}, flash: "Showing #{filter_said(filter)}."}, []}

      {_, nil} ->
        {s, []}

      {"Enter", row} ->
        {%{s | mode: {:details, %{title: row.name, lines: ["Reading #{row.name}..."], scroll: 0}}},
         [if(row.state == :shared, do: {:fetch, row.name, :details}, else: {:details, row.name})]}

      {"a", %{state: :shared, newer: true} = row} ->
        {%{s | flash: "#{row.name} needs a newer Whittle. #{Whittle.Index.update_hint()}"}, []}

      {"a", %{state: :shared} = row} ->
        {%{s | mode: {:busy, "Getting #{row.name} from the shared index, to show you what it does..."}},
         [{:fetch, row.name, :add}]}

      {"a", row} ->
        {%{s | flash: "#{row.name} is added already."}, []}

      {d, %{state: :shared} = row} when d in ["d", "x"] ->
        {%{s | flash: "#{row.name} isn't added."}, []}

      {d, row} when d in ["d", "x"] ->
        again = if row[:listed], do: ["To add it again: whittle add #{row.name}"], else: []

        {%{
           s
           | mode:
               {:confirm,
                %{
                  title: "Remove #{row.name}?",
                  lines: ["It's removed from this Mac, as whittle remove #{row.name} does." | again],
                  yes: "remove it",
                  effect: {:remove, row.name},
                  doing: "Removing #{row.name}..."
                }}
         }, []}

      _ ->
        {s, []}
    end
  end

  defp act(%{screen: :retro} = s, k) do
    marks = MapSet.size(s.marked)

    case {k, picked(s)} do
      {k, _} when k in ["c", "Escape"] and marks > 0 ->
        {%{s | marked: MapSet.new(), flash: "No requests marked."}, []}

      {_, nil} ->
        {s, []}

      # A group: Enter teaches all of it to the model shown, or forgets those for the large model.
      {"Enter", {:group, %{model: nil} = g}} ->
        forget_confirm(s, g.items, large: true)

      {"Enter", {:group, g}} ->
        teach_confirm(s, g.model, g.items)

      {" ", {:group, g}} ->
        ids = MapSet.new(g.items, & &1.id)
        marked = if MapSet.subset?(ids, s.marked), do: MapSet.difference(s.marked, ids), else: MapSet.union(s.marked, ids)
        {%{s | marked: marked}, []}

      {"t", {:group, g}} ->
        pick_model(s, marked_or(s, g.items), g.model)

      {"n", {:group, g}} ->
        new_input(s, marked_or(s, g.items))

      {"f", {:group, g}} ->
        forget_confirm(s, marked_or(s, g.items))

      # A request: Enter does what its group's does, for it alone; the rest act on those marked, if any.
      {"Enter", {:missed, %{model: nil} = i}} ->
        forget_confirm(s, [i], large: true)

      {"Enter", {:missed, i}} ->
        teach_confirm(s, i.model, [i])

      {" ", {:missed, i}} ->
        marked = if MapSet.member?(s.marked, i.id), do: MapSet.delete(s.marked, i.id), else: MapSet.put(s.marked, i.id)
        {move(%{s | marked: marked}, 1), []}

      {"t", {:missed, i}} ->
        pick_model(s, chosen(s, i), i.model)

      {"n", {:missed, i}} ->
        new_input(s, chosen(s, i))

      {"f", {:missed, i}} ->
        forget_confirm(s, chosen(s, i))

      # A model that failed its checks: the large model may suggest better words for it.
      {k, {:failed, f}} when k in ["Enter", "t"] ->
        suggest_offer(s, f)

      {"u", {:failed, %{tuned: true} = f}} ->
        {%{
           s
           | mode:
               {:confirm,
                %{
                  title: "Put #{f.model}'s words back as they came?",
                  lines: [
                    "The words you kept from the large model's suggestions for #{f.model} are dropped, as whittle retro undo #{f.model} does."
                  ],
                  yes: "put them back",
                  effect: {:undo, f.model},
                  doing: "Putting #{f.model} back..."
                }}
         }, []}

      {"u", {:failed, f}} ->
        {%{s | flash: "#{f.model}'s words haven't been changed here."}, []}

      {k, {:failed, f}} when k in ["n", "f", " "] ->
        {%{s | flash: "Failed answers aren't requests to teach. Enter asks the large model for better words for #{f.model}."}, []}

      _ ->
        {s, []}
    end
  end

  defp act(%{screen: :stats} = s, "Enter") do
    case picked(s) do
      nil -> {s, []}
      %{id: id} -> {%{s | mode: {:session, %{id: id, found: :loading, at: 0, folded: MapSet.new()}}}, [{:session, id}]}
    end
  end

  defp act(%{screen: :stats, stats: {:ok, %{recording: false}}} = s, "o") do
    {%{
       s
       | mode:
           {:confirm,
            %{
              title: "Note what Whittle does?",
              lines: [
                "Whittle notes each request it answers or hands on, and which model took it, only on this Mac, so Stats and Retro have something to show. As whittle stats on does.",
                "To stop: whittle stats off."
              ],
              yes: "note them",
              effect: :stats_on,
              doing: "Turning it on..."
            }}
     }, []}
  end

  # A switch changes at once with Enter or space, as it's put back the same way. A value is chosen
  # in a dialog; what's only changed in a terminal says the command.
  defp act(%{screen: :settings} = s, k) do
    case {k, picked(s)} do
      {k, %{kind: :toggle} = row} when k in ["Enter", " "] ->
        change(s, row.key, not row.on)

      {"Enter", %{kind: :choose} = row} ->
        {%{s | mode: {:choose, chooser(row)}}, []}

      {"Enter", %{kind: :fixed} = row} ->
        {%{s | mode: {:message, %{title: "Changing #{row.name}", lines: [row.about, "", "In a terminal: #{row.command}"]}}}, []}

      {" ", %{kind: :choose}} ->
        {%{s | flash: "Enter picks another."}, []}

      _ ->
        {s, []}
    end
  end

  # Only reading: Enter shows a row's cases, space marks two rows to set side by side, c clears the marks.
  defp act(%{screen: :evals} = s, k) do
    case {k, picked(s)} do
      {k, _} when k in ["c", "Escape"] and s.pair != [] ->
        {%{s | pair: [], flash: "The newest two are side by side."}, []}

      {_, nil} ->
        {s, []}

      {"Enter", run} ->
        {%{s | mode: {:cases, %{key: Data.eval_key(run), scroll: 0}}}, []}

      {" ", run} ->
        key = Data.eval_key(run)
        pair = if key in s.pair, do: List.delete(s.pair, key), else: Enum.take(s.pair ++ [key], -2)
        {%{s | pair: pair, flash: nil}, []}

      _ ->
        {s, []}
    end
  end

  # f goes through the efforts, the busiest first, then all again. x forgets, once you've said so.
  defp act(%{screen: :memory} = s, "f") do
    efforts = [nil | Enum.map(Data.efforts(if(is_list(s.memory), do: s.memory, else: [])), &elem(&1, 0))]
    i = Enum.find_index(efforts, &(&1 == s.effort)) || 0
    effort = Enum.at(efforts, rem(i + 1, length(efforts)))
    said = if effort, do: "Showing #{effort}.", else: "Showing every effort."
    {%{s | effort: effort, at: %{s.at | memory: 0}, flash: said}, []}
  end

  defp act(%{screen: :memory} = s, k) do
    case {k, picked(s)} do
      {_, nil} ->
        {s, []}

      {"Enter", m} ->
        {%{s | mode: {:details, %{title: "Memory #{m.id}", lines: Data.memory_lines(m, s.memory), scroll: 0}}}, []}

      {"x", m} ->
        confirm = %{
          title: "Forget memory #{m.id}?",
          lines: [m.text, "", "Every agent on this Mac shares it, and it can't be brought back."],
          yes: "forget it",
          effect: {:forget_memory, m.id},
          doing: "Forgetting..."
        }

        {%{s | mode: {:confirm, confirm}}, []}

      _ ->
        {s, []}
    end
  end

  defp act(%{screen: :jobs} = s, "n") do
    fields = [
      %{label: "when, such as every weekday at 9", value: ""},
      %{label: "what to look up or do", value: ""},
      %{label: "a folder it may read, or nothing, and it can look online", value: "", optional: true}
    ]

    {%{s | mode: {:input, %{title: "A new job", fields: fields, at: 0, draft: true}}}, []}
  end

  defp act(%{screen: :jobs} = s, k) do
    case {k, picked(s)} do
      {_, nil} ->
        {s, []}

      {"Enter", job} ->
        {%{s | mode: {:details, %{title: "Job #{job["id"]}", lines: Data.job_lines(job), scroll: 0}}}, []}

      # It's gone, so there's only what it did.
      {_, %{"gone" => true}} ->
        {s, []}

      {" ", job} ->
        {s, [{:job, if(job["paused"], do: :resume, else: :pause), job["id"]}]}

      {"s", job} ->
        confirm = %{
          title: "Do it now?",
          lines: String.split(job["does"], "\n") ++ ["", "It's done once more, now, and still when it's set for."],
          yes: "do it now",
          effect: {:job_now, job["id"]},
          doing: "Doing #{Data.short(job["what"])}",
          job: true
        }

        {%{s | mode: {:confirm, confirm}}, []}

      {"x", job} ->
        confirm = %{
          title: "Cancel this job?",
          lines: String.split(job["does"], "\n") ++ ["", "What it did so far is kept for 30 days."],
          yes: "cancel it",
          no: "no, keep it",
          effect: {:job, :cancel, job["id"]},
          doing: "Cancelling..."
        }

        {%{s | mode: {:confirm, confirm}}, []}

      _ ->
        {s, []}
    end
  end

  defp act(%{screen: :projects} = s, "n"),
    do: {%{s | mode: {:input, project_input(:new, %{"name" => "", "brief" => "", "folders" => List.wrap(s.chat.here)})}}, []}

  defp act(%{screen: :projects} = s, "i"),
    do: {%{s | mode: {:busy, "Looking for Whittle Assistant's projects…"}}, [:their_projects]}

  defp act(%{screen: :projects} = s, k) do
    case {k, picked(s)} do
      {_, nil} ->
        {s, []}

      {"Enter", p} ->
        {%{s | mode: {:details, %{title: p["name"], lines: Data.project_lines(p), scroll: 0}}}, []}

      {"c", p} ->
        # The chat may not have been read yet, or not since the project was made.
        projects = Enum.map(projects(s), &Map.take(&1, ~w(id name brief folders tag)))
        go(%{s | chat: ChatState.in_project(%{s.chat | projects: projects}, p["id"])}, :chat)

      {"e", p} ->
        {%{s | mode: {:input, p["id"] |> project_input(p) |> Map.put(:was, p["brief"])}}, []}

      {"x", p} ->
        confirm = %{
          title: "Remove #{p["name"]}?",
          lines: ["Its brief goes. Its chats, its folders and what's remembered of it stay, and its chats are in no project."],
          yes: "remove it",
          effect: {:remove_project, p["id"]},
          doing: "Removing #{p["name"]}…"
        }

        {%{s | mode: {:confirm, confirm}}, []}

      _ ->
        {s, []}
    end
  end

  defp act(s, _), do: {s, []}

  defp project_input(id, p) do
    %{
      title: if(id == :new, do: "A new project", else: "Change #{p["name"]}"),
      project: id,
      wide: 80,
      at: 0,
      fields: [
        %{label: "its name", value: p["name"]},
        %{
          label: "its brief: what it's for, its plan, how you like things done",
          value: p["brief"],
          after: "",
          long: 8,
          optional: true
        },
        %{
          label: "its folders, one a line; chats work in the first",
          value: Enum.join(p["folders"], "\n"),
          after: "",
          long: 3,
          optional: true
        }
      ]
    }
  end

  # The dialog to choose a setting's value in, starting at the one it has.
  defp chooser(row) do
    %{
      title: "#{String.capitalize(row.name)}: #{row.value}",
      setting: row.key,
      options: row.options,
      current: row.current,
      at: Enum.find_index(row.options, &current?(row.current, elem(&1, 1))) || 0,
      typed: "",
      number: row[:typed],
      address: if(row.key == :websearch and row.current == :url, do: row.value, else: "")
    }
  end

  @doc "Whether `value`, one of a setting's options, is what it is now, `current`."
  def current?(:url, {:url, _}), do: true
  def current?(current, value), do: current == value

  # An address is typed for some values, such as a SearXNG's.
  defp choose(s, c, {_, {:url, label}}) do
    {%{
       s
       | mode:
           {:input,
            %{
              title: c.title,
              fields: [%{label: label, value: c.address}],
              at: 0,
              setting: c.setting
            }}
     }, []}
  end

  defp choose(s, c, {label, value}) do
    if current?(c.current, value),
      do: {%{s | mode: :list, flash: "It's #{label} already."}, []},
      else: change(s, c.setting, value)
  end

  # A setting changed as its command changes it, which says how it went.
  defp change(s, key, value) do
    name = with(%{name: name} <- Enum.find(settings(s), &(&1.key == key)), do: name, else: (_ -> "the setting"))

    doing =
      case value do
        on when is_boolean(on) -> "Turning #{name} #{if on, do: "on", else: "off"}…"
        _ -> "Changing #{name}…"
      end

    {%{s | mode: {:busy, doing}}, [{:setting, key, value}]}
  end

  # Those marked, or else the one picked.
  defp chosen(s, picked), do: marked_or(s, [picked])

  defp marked_or(s, otherwise) do
    missed = for {:missed, i} <- retro_items(s), do: i

    case Enum.filter(missed, &MapSet.member?(s.marked, &1.id)) do
      [] -> otherwise
      marked -> marked
    end
  end

  defp them([i]), do: "request #{i.id}"
  defp them(items), do: "these #{length(items)} requests"

  defp item_line(i), do: "  #{String.pad_leading("#{i.id}", 4)}  #{i.request}"

  # Which model takes them, from those added, starting at the one suggested.
  defp pick_model(s, items, suggested) do
    names = s.installed |> List.wrap() |> Enum.filter(&is_map/1) |> Enum.map(& &1.name)
    first = Enum.find_index(names, &(&1 == suggested)) || 0

    if names == [],
      do: {%{s | flash: "No models are added to teach. Add some on the Models screen."}, []},
      else:
        {%{s | mode: {:pick, %{title: "Which model should take #{them(items)}?", options: names, at: first, items: items}}}, []}
  end

  defp new_input(s, items) do
    {%{
       s
       | mode:
           {:input,
            %{
              title: "Start a new model from #{them(items)}",
              fields: [%{label: "its name, such as git-helper", value: ""}, %{label: "what it's for", value: ""}],
              at: 0,
              items: items
            }}
     }, []}
  end

  defp forget_confirm(s, items, opts \\ []) do
    why =
      if opts[:large],
        do:
          "No small model does #{if length(items) == 1, do: "it", else: "these"}: the large model answers them, as it did. Forgetting drops them from this list, as whittle retro forget does.",
        else: "They're dropped from this list, as whittle retro forget does."

    {%{
       s
       | mode:
           {:confirm,
            %{
              title: "Forget #{them(items)}?",
              lines: Enum.map(items, &item_line/1) ++ ["", why],
              yes: "forget",
              no: if(opts[:large], do: "keep them", else: "no, change nothing"),
              effect: {:forget, Enum.map(items, & &1.id)},
              doing: "Forgetting..."
            }}
     }, []}
  end

  defp teach_confirm(s, name, items) do
    {%{
       s
       | mode:
           {:confirm,
            %{
              title: "Teach #{name} #{them(items)}?",
              lines:
                Enum.map(items, &item_line/1) ++
                  [
                    "",
                    "#{name} takes them from now on: they're added to the requests it takes, which the router learns from, as whittle retro teach does.",
                    "Nothing is trained now."
                  ],
              yes: "teach #{name}",
              effect: {:teach, name, Enum.map(items, & &1.id)},
              doing: "Teaching #{name}..."
            }}
     }, []}
  end

  # Asking the large model for better words, if there's one to ask and words to change.
  defp suggest_offer(s, %{tunable: false} = f) do
    {%{
       s
       | mode:
           {:message,
            %{
              title: "#{f.model} has no words to change",
              lines: [
                "Only text models and writers are told what to do in words the large model could improve. #{f.model} isn't one, so what failed is its commands or its checks.",
                "Enter on it on the Models screen shows its checks and how it scored."
              ]
            }}
     }, []}
  end

  defp suggest_offer(%{retro: %{large: false}} = s, f) do
    {%{
       s
       | mode: {:message, %{title: "No large model to ask about #{f.model}", lines: String.split(Whittle.Retro.no_large(), "\n")}}
     }, []}
  end

  defp suggest_offer(s, f) do
    such = if f.examples != [], do: [~s(Such as: "#{hd(f.examples)}"), ""], else: [""]

    {%{
       s
       | mode:
           {:confirm,
            %{
              title: "Have the large model suggest better words for #{f.model}?",
              lines:
                ["#{f.model} failed its checks #{plural(f.failed, "time")} lately." | such] ++
                  [
                    "The large model reads the requests #{f.model} got wrong, kept on this Mac, and suggests a sentence for its instructions or a few examples. They're tried on failed requests it never saw, and then you keep or drop each.",
                    "It runs on this Mac, and can take a few minutes. Nothing changes until you say which to keep."
                  ],
              yes: "ask it",
              effect: {:suggest, f.model},
              doing: "Asking the large model about #{f.model}",
              job: true
            }}
     }, []}
  end

  # What was ticked of the large model's suggestions, kept; with none ticked, nothing changes, and that's noted.
  defp keep(s, r) do
    kept = for {item, i} <- Enum.with_index(r.items), MapSet.member?(r.on, i), do: item

    change =
      %{
        "more_instructions" => Enum.find_value(kept, &(&1.kind == :instructions && &1.text)),
        "more_examples" => for(%{kind: :example} = e <- kept, do: [e.request, e.reply])
      }
      |> Map.reject(&(elem(&1, 1) in [nil, []]))

    if change == %{},
      do: {%{s | mode: :list, flash: "Nothing changed."}, [{:not_kept, r.model, r.scores}]},
      else: {%{s | mode: {:busy, "Keeping #{r.model}'s new words..."}}, [{:keep, r.model, change, r.scores}]}
  end

  defp new_confirm(s, i) do
    [name, about] = Enum.map(i.fields, &String.trim(&1.value))

    {%{
       s
       | mode:
           {:confirm,
            %{
              title: "Start #{name} from #{them(i.items)}?",
              lines:
                Enum.map(i.items, &item_line/1) ++
                  [
                    "",
                    "For: #{about}",
                    "It's a model being built, as whittle retro new does. It can't answer until it has tests and a way to check its answers.",
                    "Nothing is trained."
                  ],
              yes: "start #{name}",
              effect: {:new, name, about, Enum.map(i.items, & &1.id)},
              doing: "Starting #{name}..."
            }}
     }, []}
  end

  defp filter_said(:all), do: "every model, added or shared"
  defp filter_said(:added), do: "only models added here"
  defp filter_said(:shared), do: "only shared models not added yet"

  ## What effects found

  @doc "What an effect found."
  def got(s, {:flash, said}), do: {%{s | flash: said}, []}
  def got(s, {:installed, rows}), do: {kept(s, &%{&1 | installed: rows}), []}
  def got(s, {:index, result}), do: {kept(s, &%{&1 | index: result}), []}
  # The session picked stays picked as newer ones come above it.
  def got(s, {:stats, result, at}) do
    was = with %{id: id} <- picked(%{s | screen: :stats}), do: id
    s = %{s | stats: result, updated: at}
    i = was && Map.get(s.at, :stats, 0) > 0 && Enum.find_index(sessions(s), &(&1.id == was))
    {clamp(if(i, do: %{s | at: Map.put(s.at, :stats, i)}, else: s)), []}
  end

  # The agents' own calls start folded, and all but the last request, which is picked.
  def got(%{mode: {:session, %{id: id} = x}} = s, {:session, id, {:ok, session}}) do
    s = %{s | mode: {:session, %{x | found: {:ok, session}, folded: Data.folded(session)}}}
    last = with %{id: last} <- List.last(session.requests), do: last
    at = Enum.find_index(session_rows(s), &(&1.key == {:request, last})) || 0
    {%{s | mode: {:session, %{elem(s.mode, 1) | at: at}}}, []}
  end

  def got(%{mode: {:session, %{id: id} = x}} = s, {:session, id, error}), do: {%{s | mode: {:session, %{x | found: error}}}, []}
  def got(s, {:session, _, _}), do: {s, []}
  def got(s, {:settings, result}), do: {clamp(%{s | settings: result}), []}

  # Marks on rows no longer there are dropped.
  def got(s, {:evals, result}) do
    s = clamp(%{s | evals: result})
    keys = Enum.map(evals(s), &Data.eval_key/1)
    {%{s | pair: Enum.filter(s.pair, &(&1 in keys))}, []}
  end

  # An effort with nothing left in it goes back to all of them.
  def got(s, {:memory, result}) do
    left? = is_list(result) and Enum.any?(result, &(s.effort in &1.efforts))
    {clamp(%{s | memory: result, effort: if(left?, do: s.effort)}), []}
  end

  # Read again, the same job stays picked, wherever it is now.
  def got(s, {:jobs, result}) do
    was = with %{"id" => id} <- picked(%{s | screen: :jobs}), do: id
    s = %{s | jobs: result}
    i = was && Enum.find_index(jobs(s), &(&1["id"] == was))
    {clamp(if(i, do: %{s | at: Map.put(s.at, :jobs, i)}, else: s)), []}
  end

  # Read again, the same project stays picked, wherever it is now.
  def got(s, {:projects, result}) do
    was = with %{"id" => id} <- picked(%{s | screen: :projects}), do: id
    s = %{s | projects: result}
    i = was && Enum.find_index(projects(s), &(&1["id"] == was))
    {clamp(if(i, do: %{s | at: Map.put(s.at, :projects, i)}, else: s)), []}
  end

  def got(s, {:saved_project, input, {:error, why}}), do: {%{s | mode: {:input, Map.put(input, :error, why)}}, []}

  def got(s, {:saved_project, _, {:ok, p}}),
    do: {%{s | mode: :list, flash: "#{p["name"]} is saved. c starts a chat in it."}, [{:load, :projects}, {:load, :chat}]}

  def got(s, {:their_projects, {:ok, []}}),
    do: {%{s | mode: :list, flash: "Whittle Assistant has no projects that aren't here already."}, []}

  def got(s, {:their_projects, {:ok, projects}}) do
    confirm = %{
      title: "Bring over #{plural(length(projects), "project")} from Whittle Assistant?",
      lines: Enum.map(projects, & &1["name"]) ++ ["", "They're copied, so a change made in one isn't made in the other."],
      yes: "copy them",
      effect: {:bring_projects, projects},
      doing: "Copying them…"
    }

    {%{s | mode: {:confirm, confirm}}, []}
  end

  def got(s, {:their_projects, error}), do: {%{s | mode: {:message, %{title: "That didn't work", lines: lines(error)}}}, []}

  def got(s, {:chats, found}), do: {%{s | chat: ChatState.loaded(s.chat, found)}, []}

  def got(s, {:chat, event}) do
    {chat, effects} = ChatState.got(s.chat, event)
    {%{s | chat: chat}, effects}
  end

  def got(s, {:job_said, {:ok, said}}), do: {%{s | mode: :list, flash: said}, [{:load, :jobs}]}

  def got(s, {:job_said, error}),
    do: {%{s | mode: {:message, %{title: "That didn't work", lines: lines(error)}}}, [{:load, :jobs}]}

  def got(s, {:drafted_job, {:ok, job, shown}}) do
    confirm = %{
      title: "Set this job?",
      lines: String.split(shown, "\n"),
      yes: "set it",
      effect: {:set_job, job},
      doing: "Setting it..."
    }

    {%{s | mode: {:confirm, confirm}}, []}
  end

  def got(s, {:drafted_job, error}), do: {%{s | mode: {:message, %{title: "Nothing was set", lines: lines(error)}}}, []}

  # Done now, it's opened to read, unless something else is being looked at.
  def got(s, {:job_ran, run}) do
    if s.mode in [:list, :job],
      do:
        {%{s | job: nil, mode: {:details, %{title: "Job #{run["job"]}", lines: Data.run_lines(run), scroll: 0}}},
         [{:load, :jobs}]},
      else: {%{s | job: nil, flash: "#{Data.short(run["what"])}: #{Data.how(run)}."}, [{:load, :jobs}]}
  end

  # A setting changed, or not, said so; read again either way, and Stats with what it notes.
  # A switch says which way it went; anything else, the first of what its command says.
  def got(s, {:set, key, value, result}) do
    s = if match?({:busy, _}, s.mode), do: %{s | mode: :list}, else: s
    name = with(%{name: name} <- Enum.find(settings(s), &(&1.key == key)), do: name, else: (_ -> "the setting"))
    reload = [{:load, :settings} | if(key in [:stats, :stats_keep], do: [{:load, :stats}], else: [])]

    case result do
      {:error, _} ->
        {%{s | mode: {:message, %{title: "#{String.capitalize(name)} didn't change", lines: lines(result)}}}, reload}

      _ when is_boolean(value) ->
        {%{s | flash: "#{String.capitalize(name)} is #{if value, do: "on", else: "off"}."}, reload}

      {:ok, said} when is_binary(said) ->
        {%{s | flash: said |> String.split(~r/(?<=\.)\s/, parts: 2) |> hd()}, reload}

      _ ->
        {%{s | flash: "Done."}, reload}
    end
  end

  def got(s, {:retro, result}) do
    s = clamp(%{s | retro: result, marked: MapSet.new()})

    # Every group with a model to teach is taught: the orchestrator's asked about now, rather than after each.
    if s.taught and is_map(result) and not Enum.any?(result.groups, & &1.model),
      do: {%{s | taught: false}, [:teach_offers]},
      else: {s, []}
  end

  # What's offered once teaching's done, now or after what's shown is answered.
  def got(s, {:offered, []}), do: {s, []}
  def got(%{mode: :list} = s, {:offered, offers}), do: {next(%{s | offers: offers}), []}
  def got(s, {:offered, offers}), do: {%{s | offers: s.offers ++ offers}, []}

  # The large model's suggestions, each to keep or drop, all ticked to start with, as that's how they were scored.
  def got(s, {:suggested, name, {:ok, change, scores}}) do
    items =
      if(change["more_instructions"], do: [%{kind: :instructions, text: change["more_instructions"]}], else: []) ++
        for [request, reply] <- change["more_examples"] || [], do: %{kind: :example, request: request, reply: reply}

    review = %{model: name, items: items, on: MapSet.new(0..(length(items) - 1)//1), at: 0, scores: scores}
    {%{s | mode: {:review, review}, job: nil}, []}
  end

  def got(s, {:suggested, name, {:error, why}}),
    do: {%{s | mode: {:message, %{title: "No better words for #{name}", lines: lines({:error, why})}}, job: nil}, []}

  def got(%{mode: {:details, %{title: name} = d}} = s, {:details, name, result}),
    do: {%{s | mode: {:details, %{d | lines: lines(result)}}}, []}

  def got(s, {:details, _, _}), do: {s, []}

  def got(s, {:prepared, name, {:ok, %{about: about, question: question, models: models}}}) do
    {%{
       s
       | mode:
           {:confirm,
            %{
              title: question,
              lines: String.split(about, "\n"),
              yes: if(length(models) > 1, do: "add all #{length(models)}", else: "add #{name}"),
              effect: {:add, models},
              doing: "Adding #{name}...",
              scroll: 0
            }}
     }, []}
  end

  def got(s, {:prepared, name, {:error, why}}),
    do: {%{s | mode: {:message, %{title: "Couldn't get #{name}", lines: String.split(why, "\n")}}}, []}

  def got(s, {:done, title, result, reload}), do: got(s, {:done, title, result, reload, []})

  # What was done, and the first thing offered with it, if anything is; the rest follow, each answered in turn.
  def got(s, {:done, title, result, reload, offers}) do
    said = lines(result)

    mode =
      case offers do
        [] -> {:message, %{title: title, lines: said}}
        [{kind, o} | _] -> {kind, %{o | lines: said ++ [""] ++ o.lines}}
      end

    {%{s | mode: mode, job: nil, offers: Enum.drop(offers, 1)}, Enum.map(reload, &{:load, &1})}
  end

  def got(s, _), do: {s, []}

  defp lines({:ok, text}) when is_binary(text), do: String.split(text, "\n")
  defp lines({:error, why}) when is_binary(why), do: String.split(why, "\n")
  defp lines(:ok), do: ["Done."]
  defp lines(other), do: [inspect(other)]

  # Read again, the Models list keeps the model picked on it, wherever it is now;
  # one that's gone leaves the pick on the row nearest where it was.
  defp kept(s, change) do
    name = with %{name: name} <- Enum.at(models(s), s.at.models), do: name
    s = change.(s)

    case name && Enum.find_index(models(s), &(&1.name == name)) do
      nil -> clamp(s)
      i -> clamp(%{s | at: %{s.at | models: i}})
    end
  end

  # A list that got shorter keeps what's picked on it.
  defp clamp(s) do
    at = %{
      models: s.at.models |> min(length(models(s)) - 1) |> max(0),
      stats: Map.get(s.at, :stats, 0) |> min(length(sessions(s)) - 1) |> max(0),
      retro: s.at.retro |> min(length(retro_items(s)) - 1) |> max(0),
      settings: Map.get(s.at, :settings, 0) |> min(length(settings(s)) - 1) |> max(0),
      evals: Map.get(s.at, :evals, 0) |> min(length(evals(s)) - 1) |> max(0),
      memory: Map.get(s.at, :memory, 0) |> min(length(memories(s)) - 1) |> max(0),
      jobs: Map.get(s.at, :jobs, 0) |> min(length(jobs(s)) - 1) |> max(0),
      projects: Map.get(s.at, :projects, 0) |> min(length(projects(s)) - 1) |> max(0)
    }

    %{s | at: at}
  end

  @doc """
  What a job reported, in order, each as `Whittle.Progress.report/1` takes it,
  put together with what it had reported before. With no job, it's too late, and
  it's let go.
  """
  def progress(%__MODULE__{job: nil} = s, _), do: s

  def progress(%__MODULE__{job: job} = s, updates),
    do: %{s | job: %{job | progress: Enum.reduce(updates, job.progress, &Whittle.Progress.read(&2, &1))}}

  @doc "Every few seconds: the Stats and Jobs screens read again, while they're shown."
  def tick(%__MODULE__{screen: :stats, mode: :list} = s), do: {s, [{:load, :stats}]}
  def tick(%__MODULE__{screen: :jobs, mode: :list} = s), do: {s, [{:load, :jobs}]}
  def tick(s), do: {s, []}
end
