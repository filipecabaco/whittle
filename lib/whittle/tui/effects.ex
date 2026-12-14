defmodule Whittle.TUI.Effects do
  @moduledoc """
  What `whittle tui`'s effects do (see `Whittle.TUI.State`), each by the code
  its command uses: removing is `whittle remove`, teaching, starting a model
  and forgetting are `whittle retro teach`, `new` and `forget`, run through
  `Whittle.CLI.command/1`, and adding is `whittle add`'s own steps, in
  `Whittle.Share`, with the same summary and question.

  Adding a model with a lab shows all `whittle add` shows about what its lab
  runs, to scroll through, and asks the same question. A chain whose steps
  aren't added shows and asks about them with it. Nothing here trains a
  model: what would is only said, with the command to run.

  Each returns what `Whittle.TUI.State.got/2` takes.
  """
  alias Whittle.{CLI, Models, Preflight, Share}
  alias Whittle.TUI.Data

  def run({:load, :installed}), do: {:installed, Data.installed()}
  def run({:load, :index}), do: {:index, Whittle.Index.all()}
  def run({:load, :retro}), do: {:retro, Data.retro()}

  def run({:load, :stats}) do
    # Only what the Stats screen shows: what might take a missed request is the Retro screen's.
    {:stats, {:ok, Whittle.Stats.Query.summary(days: 7, limit: 20, suggest: fn _ -> nil end)}, System.os_time(:second)}
  rescue
    e -> {:stats, {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}, System.os_time(:second)}
  end

  def run({:details, name}), do: {:details, name, with({:ok, m} <- Models.find(name), do: {:ok, details(m)})}

  def run({:fetch, name, :details}) do
    {:details, name,
     with({:ok, [model]} <- one(Share.fetch(name)), do: {:ok, "Not added yet. To add it: a\n\n" <> details(model)})}
  end

  def run({:fetch, name, :add}) do
    {:prepared, name,
     with {:ok, [model]} <- one(Share.fetch(name)),
          {:ok, steps} <- steps(model) do
       models = steps ++ [model]
       asked = Enum.map(models, &Share.asking/1)
       about = Enum.map_join(asked, "\n\n", &elem(&1, 0))

       question =
         case models do
           [_] ->
             asked |> hd() |> elem(1)

           _ ->
             "Only add models from people you trust. Add #{name}, and #{Enum.map_join(steps, ", ", & &1["name"])}, which it uses?"
         end

       {:ok, %{models: models, about: about, question: question}}
     end}
  end

  def run({:add, models}) when is_list(models) do
    {added, said} =
      Enum.reduce_while(models, {[], []}, fn model, {added, said} ->
        case Share.add(model, lab: :agreed) do
          {:ok, message} -> {:cont, {[model["name"] | added], [message | said]}}
          {:error, why} -> {:halt, {added, ["#{model["name"]}: #{why}" | said]}}
        end
      end)

    added = Enum.reverse(added)
    lines = Enum.reverse(said) ++ Share.after_adding(added) ++ CLI.changed()
    result = if length(added) == length(models), do: {:ok, Enum.join(lines, "\n")}, else: {:error, Enum.join(lines, "\n")}
    {:done, "Adding #{List.last(models)["name"]}", result, [:installed]}
  end

  def run({:remove, name}), do: {:done, "Removing #{name}", CLI.command(["remove", name]), [:installed]}

  def run({:teach, name, ids}) do
    said =
      case CLI.command(["retro", "teach", name | Enum.map(ids, &to_string/1)]) do
        {:ok, text} -> {:ok, Enum.join([text | training(text)], "\n")}
        error -> error
      end

    {:done, "Teaching #{name}", said, [:retro, :installed]}
  end

  def run({:new, name, about, ids}),
    do:
      {:done, "Starting #{name}", CLI.command(["retro", "new", name | Enum.map(ids, &to_string/1)] ++ ["--about", about]),
       [:retro, :installed]}

  def run({:forget, ids}) do
    said =
      case CLI.command(["retro", "forget" | Enum.map(ids, &to_string/1)]) do
        :ok -> {:ok, "Forgotten."}
        other -> other
      end

    {:done, "Forgetting", said, [:retro]}
  end

  @doc "What the details of a model say: what `whittle show` does, and what it can do, as `whittle add` shows it."
  def details(%{"draft" => true} = m), do: CLI.shown(m)

  def details(m) do
    can =
      case m |> Share.summary() |> String.split("\n") do
        [_about | rest] when rest != [] -> ["What it can do" | rest]
        _ -> []
      end

    Enum.join([CLI.shown(m) | if(can == [], do: [], else: [Enum.join(can, "\n")])], "\n\n")
  end

  defp one({:ok, [_]} = one), do: one
  defp one({:ok, _}), do: {:error, "It's more than one model. Add it from the command line: whittle add NAME"}
  defp one(error), do: error

  # A chain's steps that aren't added yet, from the index, so they're read and agreed to with it.
  defp steps(%{"kind" => "chain"} = m) do
    Whittle.Chain.missing(m)
    |> Enum.reduce_while({:ok, []}, fn name, {:ok, acc} ->
      case one(Share.fetch(name)) do
        {:ok, [step]} -> {:cont, {:ok, acc ++ [step]}}
        {:error, why} -> {:halt, {:error, "#{m["name"]} uses #{name}, which couldn't be found: #{why}"}}
      end
    end)
  end

  defp steps(_), do: {:ok, []}

  # Teaching the decider trains it on this Mac, so it's only said here, with whether the Mac is fit for it now.
  defp training(text) do
    if text =~ "whittle decider teach" do
      now =
        case Enum.reject(Preflight.checks(), & &1.ok) do
          [] -> "The Mac is ready for it now."
          failed -> "It wouldn't start now: " <> Enum.map_join(failed, " ", &"#{&1.name}: #{String.downcase(&1.detail)}.")
        end

      [
        "",
        "Teaching the decider trains a model on this Mac, for about 5 to 10 minutes, so it isn't done from here.",
        now,
        "To teach it, in a terminal: whittle decider teach"
      ]
    else
      []
    end
  end
end
