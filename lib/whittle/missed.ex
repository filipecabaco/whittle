defmodule Whittle.Missed do
  @moduledoc """
  Requests no model was right for, kept on this Mac. They show which model to
  build next, or what an existing one should have taken.

  Only the request is kept, never the file it was about.
  """
  alias Whittle.{Models, Router}

  # Enough to see a pattern, and few enough to sort through.
  @keep 100

  def load do
    case File.read(file()) do
      {:ok, text} -> for line <- String.split(text, "\n", trim: true), {:ok, miss} <- [JSON.decode(line)], do: miss
      _ -> []
    end
  end

  @doc "Notes a request. One asked again is counted, not repeated."
  def add(request) do
    request = request |> String.split() |> Enum.join(" ") |> String.slice(0, 1000)
    all = load()
    today = Date.to_iso8601(Date.utc_today())

    case Enum.split_with(all, &(normal(&1["request"]) == normal(request))) do
      {[miss | _], rest} ->
        save(rest ++ [%{miss | "count" => miss["count"] + 1, "last" => today}])

      {[], rest} ->
        id = rest |> Enum.map(& &1["id"]) |> Enum.max(fn -> 0 end)
        save(rest ++ [%{"id" => id + 1, "request" => request, "count" => 1, "last" => today}])
    end
  end

  @doc "The misses, with like ones together and the biggest group first."
  def groups do
    all = load()
    router = Router.build(Router.known(Models.all()) ++ Enum.map(all, &{&1["request"], nil}))

    router
    |> Router.alike(Enum.map(all, & &1["request"]))
    |> Enum.map(fn requests -> Enum.filter(all, &(&1["request"] in requests)) end)
    |> Enum.sort_by(&(-Enum.sum_by(&1, fn m -> m["count"] end)))
  end

  @doc "The model being built that a request looks like it's for, or nil."
  def draft_for(request) do
    if Models.drafts() != [] do
      {name, _} = Router.build(Router.known(Models.all() ++ Models.drafts())) |> Router.pick(request)
      if Enum.any?(Models.drafts(), &(&1["name"] == name)), do: name
    end
  end

  @doc """
  Which model might take a request, by Whittle's own decision (see
  `Whittle.Decide.pick/2`): `{name, source}`, as it gives them, or
  `{name, :draft}` for a model being built that it looks like it's for, or nil
  when it's for the large model. The decider is only asked if its server is
  running already, so looking doesn't start one; the large model never is.
  `:decider` is for tests.
  """
  def suggester(opts \\ []) do
    decider = Keyword.get_lazy(opts, :decider, &decider/0)

    fn request ->
      case Whittle.Decide.pick(request, decider: decider) do
        %{model: name, source: source} when is_binary(name) -> {name, source}
        _ -> with name when is_binary(name) <- draft_for(request), do: {name, :draft}
      end
    end
  end

  defp decider do
    engine = Whittle.Decider.engine()

    if engine && Whittle.Engine.at(engine) in Whittle.Engine.Served.running(),
      do: &Whittle.Decider.decide/1,
      else: fn _ -> :off end
  rescue
    _ -> fn _ -> :off end
  end

  @doc "Says which model should have taken these. The router learns from them. Returns the requests."
  def teach(name, ids) do
    with {:ok, _} <- Models.find(name), {:ok, misses} <- take(ids) do
      requests = Enum.map(misses, & &1["request"])
      Models.add_requests(name, requests)
      forget(ids)
      {:ok, requests}
    end
  end

  @doc "Starts building a model from these."
  def start(name, about, ids) do
    with {:ok, misses} <- take(ids), :ok <- Models.start(name, about) do
      Models.add_requests(name, Enum.map(misses, & &1["request"]))
      forget(ids)
      {:ok, length(misses)}
    end
  end

  def forget(ids), do: save(Enum.reject(load(), &(&1["id"] in ids)))

  defp take(ids) do
    misses = Enum.filter(load(), &(&1["id"] in ids))

    case ids -- Enum.map(misses, & &1["id"]) do
      [] when ids != [] -> {:ok, misses}
      [] -> {:error, "Give the numbers of the requests. Try: whittle retro"}
      gone -> {:error, "There's no missed request #{Enum.join(gone, ", ")}. Try: whittle retro"}
    end
  end

  defp save(misses), do: Models.write(file(), misses |> Enum.take(-@keep) |> Enum.map(&(JSON.encode!(&1) <> "\n")), private: true)

  defp file, do: Path.join(Models.home(), "missed.jsonl")
  defp normal(text), do: text |> String.downcase() |> String.replace(~r/[\W_]+/u, " ") |> String.trim()
end
