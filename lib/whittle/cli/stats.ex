defmodule Whittle.CLI.Stats do
  @moduledoc "`whittle stats`."
  alias Whittle.{Stats}

  def run(["stats", "off"]), do: Stats.set(false)
  def run(["stats", "on"]), do: Stats.set(true)
  def run(["stats", "forget"]), do: Stats.forget()
  def run(["stats", "keep", days]), do: Stats.keep(days)

  def run(["stats", "sessions" | rest]) do
    case OptionParser.parse(rest, strict: [json: :boolean, days: :integer]) do
      {opts, [], []} ->
        list = Stats.Query.sessions(days: max(opts[:days] || 7, 1))
        {:ok, if(opts[:json], do: JSON.encode!(list), else: Stats.Report.sessions(list))}

      _ ->
        {:error, "Try: whittle stats sessions [--json] [--days N]"}
    end
  rescue
    e -> {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}
  end

  def run(["stats", "session" | rest]) do
    with {opts, args, []} when length(args) <= 1 <- OptionParser.parse(rest, strict: [json: :boolean]),
         %{} = s <- Stats.Query.session(List.first(args)) do
      {:ok, if(opts[:json], do: JSON.encode!(s), else: Stats.Report.session(s))}
    else
      nil -> {:error, "There's no session like that. See: whittle stats sessions"}
      _ -> {:error, "Try: whittle stats session [NUMBER] [--json]"}
    end
  rescue
    e -> {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}
  end

  def run(["stats" | rest]) do
    case OptionParser.parse(rest, strict: [json: :boolean, days: :integer]) do
      {opts, args, []} when length(args) <= 1 ->
        s = Stats.Query.summary(days: max(opts[:days] || 7, 1), model: List.first(args))
        {:ok, if(opts[:json], do: JSON.encode!(s), else: Stats.Report.said(s))}

      _ ->
        {:error, "Try: whittle stats [--json] [--days N] [MODEL], or whittle stats off, on, keep DAYS or forget"}
    end
  rescue
    e -> {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}
  end

  def run([word | _]), do: Whittle.CLI.unknown(word)
end
