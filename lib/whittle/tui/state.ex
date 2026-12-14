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
  such as installing what a lab needs, or teaching the decider, which trains
  on this Mac: each is a question of its own, one after the other.

  Long work, a job, shows how far it's got in a dialog (`progress/2` takes
  what it reports). Esc hides it, and it carries on, with how far it's got
  at the bottom, until it's done and says so; nothing else that changes
  anything starts meanwhile, and quitting asks first, as it would stop it.
  """
  alias Whittle.TUI.Data

  @screens [:models, :stats, :retro]
  @page 10

  # The keys that start something that changes something, which wait while a job is going.
  @changes ["a", "d", "x", "t", "n", "f"]

  defstruct screen: :models,
            installed: :loading,
            index: :loading,
            filter: :all,
            stats: :loading,
            updated: nil,
            retro: :loading,
            at: %{models: 0, retro: 0},
            marked: MapSet.new(),
            mode: :list,
            flash: nil,
            job: nil,
            offers: []

  def screens, do: @screens

  @doc "The first state, and what to load for it."
  def start, do: {%__MODULE__{}, [{:load, :installed}, {:load, :index}, {:load, :stats}, {:load, :retro}]}

  @doc "The models on the Models screen, as the filter has them."
  def models(%__MODULE__{installed: installed, index: index, filter: filter}),
    do: Data.models(if(is_list(installed), do: installed, else: []), index, filter)

  @doc "What can be picked on the Retro screen."
  def retro_items(%__MODULE__{retro: retro}), do: Data.retro_items(retro)

  @doc "The row picked on a screen, or nil."
  def picked(%__MODULE__{screen: :models} = s), do: Enum.at(models(s), s.at.models)
  def picked(%__MODULE__{screen: :retro} = s), do: Enum.at(retro_items(s), s.at.retro)
  def picked(_), do: nil

  ## Keys

  @doc "What a key does. Keys are Breeze's names, such as \"ArrowDown\", \"Enter\" or \"q\"."
  def key(%__MODULE__{mode: {:busy, _}} = s, _), do: {s, []}
  def key(%__MODULE__{mode: :help} = s, _), do: {%{s | mode: :list}, []}
  def key(%__MODULE__{mode: {:message, _}} = s, _), do: {next(%{s | mode: :list}), []}

  def key(%__MODULE__{mode: :job} = s, k) when k in ["Escape", "q", "Enter"],
    do: {%{s | mode: :list, flash: "It carries on, and says when it's done. p shows it."}, []}

  def key(%__MODULE__{mode: :job} = s, _), do: {s, []}

  def key(%__MODULE__{mode: {:confirm, c}} = s, k) do
    case k do
      y when y in ["y", "Y"] -> start(s, c)
      n when n in ["n", "N", "Escape", "q"] -> {next(%{s | mode: :list, flash: "Nothing changed."}), []}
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

  def key(%__MODULE__{mode: {:input, i}} = s, k) do
    field = Enum.at(i.fields, i.at)

    case k do
      "Escape" ->
        {%{s | mode: :list, flash: "Nothing changed."}, []}

      "Backspace" ->
        {put_field(s, i, String.slice(field.value, 0..-2//1)), []}

      k when k in ["Enter", "\t", "Tab"] ->
        cond do
          String.trim(field.value) == "" -> {%{s | mode: {:input, Map.put(i, :error, "Say #{field.label}.")}}, []}
          i.at < length(i.fields) - 1 -> {%{s | mode: {:input, %{i | at: i.at + 1} |> Map.delete(:error)}}, []}
          true -> new_confirm(s, i)
        end

      "ShiftTab" ->
        {%{s | mode: {:input, %{i | at: max(i.at - 1, 0)}}}, []}

      <<_::utf8>> = char when char >= " " ->
        {put_field(s, i, field.value <> char), []}

      _ ->
        {s, []}
    end
  end

  def key(%__MODULE__{mode: :list, job: %{doing: doing}} = s, k) when k in ["q", "p"] or k in @changes do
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

  def key(%__MODULE__{mode: :list} = s, k) do
    case k do
      "q" -> {s, [:quit]}
      "?" -> {%{s | mode: :help}, []}
      n when n in ["1", "2", "3"] -> go(s, Enum.at(@screens, String.to_integer(n) - 1))
      t when t in ["\t", "Tab", "ArrowRight", "l"] -> go(s, next(s.screen, 1))
      t when t in ["ShiftTab", "ArrowLeft", "h"] -> go(s, next(s.screen, -1))
      "r" -> {%{s | flash: "Reading again..."}, reload(s.screen)}
      k when k in ["ArrowDown", "j"] -> {move(s, 1), []}
      k when k in ["ArrowUp", "k"] -> {move(s, -1), []}
      "PageDown" -> {move(s, @page), []}
      "PageUp" -> {move(s, -@page), []}
      k when k in ["Home", "g"] -> {move(s, -1_000_000), []}
      k when k in ["End", "G"] -> {move(s, 1_000_000), []}
      _ -> act(s, k)
    end
  end

  # Yes to a question: quit, a job, which shows how far it's got, or anything else, shown at the bottom.
  defp start(s, %{effect: :quit}), do: {s, [:quit]}

  defp start(s, %{job: true} = c),
    do: {%{s | mode: :job, job: %{doing: c.doing, progress: %{}}, offers: [], flash: nil}, [c.effect]}

  defp start(s, c), do: {%{s | mode: {:busy, c.doing}, offers: []}, [c.effect]}

  # The next thing offered, if there is one, once the last is answered.
  defp next(%{offers: [offer | rest]} = s), do: %{s | mode: offer, offers: rest, flash: nil}
  defp next(s), do: s

  defp go(s, screen), do: {%{s | screen: screen, flash: nil}, if(screen == :stats, do: [{:load, :stats}], else: [])}

  defp next(screen, by) do
    i = Enum.find_index(@screens, &(&1 == screen))
    Enum.at(@screens, rem(i + by + length(@screens), length(@screens)))
  end

  defp reload(:models), do: [{:load, :installed}, {:load, :index}]
  defp reload(screen), do: [{:load, screen}]

  defp move(%{screen: screen} = s, by) when screen in [:models, :retro] do
    count = length(if screen == :models, do: models(s), else: retro_items(s))
    at = (s.at[screen] + by) |> min(count - 1) |> max(0)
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
    case {k, picked(s)} do
      {_, nil} ->
        {s, []}

      {k, {:failed, f}} when k in ["t", "n", "f", " "] ->
        {%{
           s
           | mode:
               {:message,
                %{
                  title: "#{f.model} failed its checks #{Data.plural(f.failed, "time")}",
                  lines: [
                    "Failed requests aren't kept to teach from, only counted.",
                    "To have the large model suggest better words for #{f.model}, and say yes or no to them:",
                    "  whittle retro #{f.model}"
                  ]
                }}
         }, []}

      {" ", {:missed, i}} ->
        marked = if MapSet.member?(s.marked, i.id), do: MapSet.delete(s.marked, i.id), else: MapSet.put(s.marked, i.id)
        {move(%{s | marked: marked}, 1), []}

      {"t", {:missed, i}} ->
        items = chosen(s, i)
        names = s.installed |> List.wrap() |> Enum.filter(&is_map/1) |> Enum.map(& &1.name)
        first = Enum.find_index(names, &(&1 == i.model)) || 0

        if names == [],
          do: {%{s | flash: "No models are added to teach. Add some on the Models screen."}, []},
          else:
            {%{s | mode: {:pick, %{title: "Which model should take #{them(items)}?", options: names, at: first, items: items}}},
             []}

      {"n", {:missed, i}} ->
        items = chosen(s, i)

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

      {"f", {:missed, i}} ->
        items = chosen(s, i)

        {%{
           s
           | mode:
               {:confirm,
                %{
                  title: "Forget #{them(items)}?",
                  lines: Enum.map(items, &item_line/1) ++ ["", "They're dropped from retro, as whittle retro forget does."],
                  yes: "forget",
                  effect: {:forget, Enum.map(items, & &1.id)},
                  doing: "Forgetting..."
                }}
         }, []}

      _ ->
        {s, []}
    end
  end

  defp act(s, _), do: {s, []}

  # Those marked, or else the one picked.
  defp chosen(s, picked) do
    missed = for {:missed, i} <- retro_items(s), do: i

    case Enum.filter(missed, &MapSet.member?(s.marked, &1.id)) do
      [] -> [picked]
      marked -> marked
    end
  end

  defp them([i]), do: "request #{i.id}"
  defp them(items), do: "requests #{Enum.map_join(items, ", ", & &1.id)}"

  defp item_line(i), do: "  #{String.pad_leading("#{i.id}", 4)}  #{i.request}"

  defp teach_confirm(s, name, items) do
    {%{
       s
       | mode:
           {:confirm,
            %{
              title: "Have #{name} take #{them(items)} from now on?",
              lines:
                Enum.map(items, &item_line/1) ++
                  [
                    "",
                    "They're added to the requests #{name} takes, which the router learns from, as whittle retro teach does.",
                    "Nothing is trained."
                  ],
              yes: "teach #{name}",
              effect: {:teach, name, Enum.map(items, & &1.id)},
              doing: "Teaching #{name}..."
            }}
     }, []}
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
  def got(s, {:installed, rows}), do: {kept(s, &%{&1 | installed: rows}), []}
  def got(s, {:index, result}), do: {kept(s, &%{&1 | index: result}), []}
  def got(s, {:stats, result, at}), do: {%{s | stats: result, updated: at}, []}
  def got(s, {:retro, result}), do: {clamp(%{s | retro: result, marked: MapSet.new()}), []}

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
      retro: s.at.retro |> min(length(retro_items(s)) - 1) |> max(0)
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

  @doc "Every few seconds: the Stats screen reads again, while it's shown."
  def tick(%__MODULE__{screen: :stats, mode: :list} = s), do: {s, [{:load, :stats}]}
  def tick(s), do: {s, []}
end
