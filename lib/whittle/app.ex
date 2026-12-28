defmodule Whittle.App do
  @moduledoc """
  What apps built on Whittle read, as data: each is a command's `--json` (see
  "For apps" in the README). Fields may be added, but none is renamed or removed.
  """
  alias Whittle.{Decide, Decider.Rules, Engine, Large, Memory, Models, Plainly, Preflight, Settings, Share, TUI}

  @doc "`whittle check --json`."
  def check do
    {models, parts} = Enum.split_with(Preflight.parts(), &(&1.id == :models))
    {needed, optional} = Enum.split_with(parts, &(not &1.optional))
    names = for {name, e} <- Engine.started(), into: %{}, do: {e["port"], name}

    %{
      version: to_string(Application.spec(:whittle, :vsn)),
      sections:
        for {title, items} <- [
              {"Models", models},
              {"What runs the models", needed},
              {"Optional", optional},
              {"For heavy work", Preflight.checks()}
            ] do
          %{title: title, items: Enum.map(items, &Map.take(&1, [:name, :ok, :detail, :next]))}
        end,
      loaded: for(k <- Engine.kept(), do: %{port: k.port, name: names[k.port], idle: k.idle, left: k.left})
    }
  end

  @doc "`whittle settings --rows --json`: every value of `settings --json`, and `rows`, what each one is, as the TUI's settings has them."
  def settings do
    all = Settings.all()

    rows =
      for row <- TUI.Data.settings(all) do
        options =
          for {label, value} <- row[:options] || [] do
            case value do
              {:url, _} -> %{label: label, value: "url"}
              value -> %{label: label, value: to_string(value)}
            end
          end

        row
        |> Map.take([:key, :name, :kind, :on, :value, :about, :command, :typed])
        |> Map.merge(%{current: row[:current] && to_string(row[:current]), options: options})
      end

    Map.put(all, :rows, rows)
  end

  @doc "`whittle list --json`: every model added here or being built."
  def list do
    installed = Map.new(TUI.Data.installed(), &{&1.name, &1})
    groups = for g <- Decide.all(), m <- g.models, into: %{}, do: {m.name, g.about}

    for m <- Models.all() ++ Models.drafts() do
      row = installed[m["name"]]

      m
      |> Map.take(["name", "about", "draft", "kind"])
      |> Map.merge(%{
        "removable" => Share.added?(m["name"]),
        "access" => Whittle.Connectors.access(m),
        "needs" => row.needs,
        "score" => row.score,
        "adapter" => row.adapter,
        "group" => groups[m["name"]],
        "example" => example(m)
      })
    end
  end

  # A request it takes, for an app that has another model write one.
  defp example(%{"examples" => [[text, _] | _]}) when is_binary(text), do: text
  defp example(_), do: nil

  @doc "`whittle search --json [WORDS]`: the shared models, and whether each is added here."
  def search(words) do
    with {:ok, list} <- Whittle.Index.all() do
      here = MapSet.new(Models.all() ++ Models.drafts(), & &1["name"])

      {:ok,
       for e <- Whittle.Index.search(list, words) do
         %{
           name: e["name"],
           about: e["about"],
           author: e["author"],
           kind: e["kind"],
           readable: Whittle.Index.readable?(e),
           added: e["name"] in here
         }
       end}
    end
  end

  @doc "`whittle large --json`: the large models here, and those that install with one command."
  def large do
    recipes =
      case Large.recipes() do
        {:ok, all} -> all
        _ -> []
      end

    %{default: default, models: models, effort: effort} = Settings.all().large

    %{
      models:
        for {name, e} <- Enum.sort(models) do
          Map.merge(%{name: name, default: name == default, what: Engine.describe(e)}, effort[name])
        end,
      recipes: for(r <- recipes, not is_map_key(models, r["name"]), do: %{name: r["name"], about: Large.Recipe.line(r)}),
      efforts: Large.Effort.scale()
    }
  end

  @doc "`whittle rules --json`: the learned rules in use, by model."
  def rules do
    %{
      rules:
        for(
          {name, rules} <- Rules.of(),
          do: %{model: name, count: length(rules), said: Plainly.said(%{"route" => %{"plainly" => rules}})}
        )
    }
  end

  @doc "`whittle memory --json`, or with words, `whittle memory search --json`."
  def memory(words) do
    found =
      case words do
        "" -> Memory.all(500)
        _ -> with({:ok, found, _} <- Memory.search(words, limit: 50), do: {:ok, found})
      end

    with {:ok, found} <- found,
         do: {:ok, %{memories: Enum.map(found, &Map.take(&1, [:id, :kind, :text, :efforts, :source, :updated, :link]))}}
  end

  @doc """
  `whittle add NAME --json`: what adding a shared model would do, without
  adding it. `agree` names exactly what was shown: `whittle add NAME --agree
  AGREE` adds that and nothing else, once a person has read it and said yes.
  """
  def preview(source) do
    with {:ok, model} <- one(source) do
      {about, question} = Share.asking(model)

      {:ok,
       %{
         name: model["name"],
         about: about,
         question: question,
         lab: Map.has_key?(model, "lab"),
         agree: Share.agreement(model),
         added: match?({:ok, _}, Models.find(model["name"]))
       }}
    end
  end

  @doc "Adds the model `preview/1` showed, if it's still the same. One with a lab is only added in a terminal."
  def add(source, agree) do
    with {:ok, model} <- one(source),
         :ok <-
           (Share.agreement(model) == agree && :ok) ||
             {:error, "#{model["name"]} has changed since you read it, so it wasn't added. Look again."},
         {:ok, said} <- Share.add(model) do
      {:ok, Enum.join([said | Share.after_adding([model["name"]])], "\n")}
    end
  end

  defp one(source) do
    case Share.fetch(source) do
      {:ok, [model]} -> {:ok, model}
      {:ok, _} -> {:error, "#{source} has several models. Add them in a terminal: whittle add #{source}"}
      error -> error
    end
  end
end
