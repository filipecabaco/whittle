defmodule Whittle.TUI.Data do
  @moduledoc """
  What `whittle tui` shows, put in shape. The functions that read from this
  Mac (`installed/0`, `retro/0`) are kept apart from those that only shape
  what they're given, which are tested without any of it.
  """
  alias Whittle.{Decide, Missed, Models, Router}
  alias Whittle.Reads.Adapter

  ## Models

  @doc "A row for each model added here, or being built."
  def installed do
    for m <- Models.all() ++ Models.drafts() do
      draft = m["draft"] == true

      %{
        name: m["name"],
        about: m["about"] || "",
        kind: m["kind"] || if(draft, do: "draft", else: "text"),
        needs: if(draft, do: nil, else: Decide.of(m["name"]).needs),
        score: score(m["score"], Whittle.Shell.Score.last(m["name"])),
        adapter: adapter(Map.has_key?(m, "reads"), Adapter.of(m), Adapter.trained(m)),
        state: if(draft, do: :building, else: :added)
      }
    end
  end

  @doc """
  How a model scored, short: on Whittle's tests (its `"score"`), and when it
  was last tested here. Nil if it hasn't been.
  """
  def score([passed, of], _) when is_integer(passed) and is_integer(of), do: "#{passed} of #{of}"
  def score(_, %{"rows" => rows, "passed" => passed}) when is_list(rows), do: "#{passed} of #{length(rows)} here"
  def score(_, _), do: nil

  @doc """
  The adapter its reader uses: the one taught here, a shared one, none yet,
  or nil for a model with no reader to teach.
  """
  def adapter(false, _, _), do: nil
  def adapter(true, nil, _), do: "none"
  def adapter(true, used, used), do: "taught here"
  def adapter(true, _, _), do: "shared"

  @doc """
  Every model to show: those here, then those in the index that aren't, with
  `filter` `:all`, `:added` (here, or being built) or `:shared` (only those
  not added). `index` is `{:ok, list}` once it's read.
  """
  def models(installed, index, filter \\ :all) do
    here = MapSet.new(installed, & &1.name)
    listed = with {:ok, list} <- index, do: list, else: (_ -> [])
    names = MapSet.new(listed, & &1["name"])

    shared =
      for e <- listed, not MapSet.member?(here, e["name"]) do
        %{
          name: e["name"],
          about: e["about"] || "",
          kind: e["kind"] || "",
          needs: nil,
          score: nil,
          adapter: if(is_map(e["adapter"]), do: "shared"),
          state: :shared,
          newer: not Whittle.Index.readable?(e)
        }
      end

    added = for row <- installed, do: Map.merge(%{newer: false}, Map.put(row, :listed, MapSet.member?(names, row.name)))
    order = %{added: 0, building: 1, shared: 2}

    (added ++ shared)
    |> Enum.filter(&(filter == :all or filter == :added == (&1.state != :shared)))
    |> Enum.sort_by(&{order[&1.state], &1.name})
  end

  @doc "What a model needs to run, for someone to read."
  def needs(nil), do: ""
  def needs("none"), do: "no model"
  def needs(size), do: size

  @doc "How many are added, and how many more are shared, for the top line."
  def counts(rows) do
    added = Enum.count(rows, &(&1.state == :added))
    shared = Enum.count(rows, &(&1.state == :shared))
    {added, shared}
  end

  ## Retro

  @doc """
  The requests no model took, with the model the router says might take each,
  and the models whose answers failed their checks lately, from the stats.
  """
  def retro do
    missed = Missed.load()
    router = if missed != [], do: Router.build(Router.known(Models.all() ++ Models.drafts()))
    suggest = fn text -> router && text |> then(&Router.pick(router, &1)) |> elem(0) end

    failed =
      try do
        Whittle.Stats.Query.retro(suggest: fn _ -> nil end) |> Enum.filter(&(&1.failed > 0))
      rescue
        _ -> []
      end

    shape(missed, suggest, failed)
  end

  @doc """
  Missed requests in groups, one for each model that might take them (nil for
  none), the biggest first, and the models that failed. `suggest` gives a
  request's model, or nil.
  """
  def shape(missed, suggest, failed) do
    groups =
      missed
      |> Enum.map(fn m ->
        %{id: m["id"], request: m["request"], count: m["count"] || 1, model: safely(suggest, m["request"])}
      end)
      |> Enum.group_by(& &1.model)
      |> Enum.map(fn {model, items} -> %{model: model, items: Enum.sort_by(items, &{-&1.count, &1.id})} end)
      |> Enum.sort_by(&{&1.model == nil, -Enum.sum_by(&1.items, fn i -> i.count end), &1.model})

    %{groups: groups, failed: Enum.map(failed, &Map.take(&1, [:model, :failed, :examples]))}
  end

  defp safely(suggest, text) do
    case suggest.(text) do
      name when is_binary(name) and name != "none" -> name
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc "What can be picked on the retro screen, in order: each missed request, then each model that failed."
  def retro_items(%{groups: groups, failed: failed}),
    do: for(g <- groups, i <- g.items, do: {:missed, i}) ++ for(f <- failed, do: {:failed, f})

  def retro_items(_), do: []

  ## Words and numbers

  @doc "How long, for someone to read."
  def time(nil), do: "-"
  def time(ms) when ms < 1000, do: "#{ms} ms"
  def time(ms) when ms < 60_000, do: "#{:erlang.float_to_binary(ms / 1000, decimals: 1)} s"
  def time(ms), do: "#{div(ms, 60_000)} min"

  @doc "A share, as a percentage."
  def pct(nil), do: "-"
  def pct(r), do: "#{round(r * 100)}%"

  def plural(1, what), do: "1 #{what}"
  def plural(n, what), do: "#{n} #{what}s"

  @doc "The hour and minute something happened, on this Mac's clock, and the second with `seconds: true`."
  def clock(at, opts \\ [])

  def clock(at, opts) when is_integer(at) do
    {{_, _, _}, {h, m, sec}} =
      :calendar.universal_time_to_local_time(:calendar.gregorian_seconds_to_datetime(at + 62_167_219_200))

    "#{pad2(h)}:#{pad2(m)}" <> if(opts[:seconds], do: ":#{pad2(sec)}", else: "")
  end

  def clock(_, _), do: "--:--"

  def pad2(n), do: String.pad_leading("#{n}", 2, "0")
end
