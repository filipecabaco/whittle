defmodule Whittle.CLI.Orchestrator do
  @moduledoc "`whittle orchestrator`."
  alias Whittle.{Orchestrator}

  def run(["orchestrator"]), do: {:ok, Orchestrator.said()}
  def run(["orchestrator", on_off]) when on_off in ["on", "off"], do: Orchestrator.set(on_off == "on")

  def run(["orchestrator", "identify"]), do: {:ok, Whittle.Identify.said()}

  def run(["orchestrator", "identify", on_off]) when on_off in ["on", "off"],
    do: Whittle.Identify.set(on_off == "on")

  def run(["orchestrator", "agents"]), do: {:ok, Orchestrator.Split.said()}
  def run(["orchestrator", "agents", on_off]) when on_off in ["on", "off"], do: Orchestrator.Split.set(on_off == "on")
  def run(["orchestrator", "agents", "score"]), do: Orchestrator.Split.score()

  def run(["orchestrator", "skills", "score"]), do: Orchestrator.Advice.score()
  def run(["orchestrator", "servers", "score"]), do: Orchestrator.Advice.score(kind: "server")

  def run(["orchestrator", "score" | rest]) do
    case OptionParser.parse(rest, strict: [apply: :boolean]) do
      {opts, [], []} ->
        IO.puts("Press Ctrl-C to stop; nothing changes until it's scored.")
        Orchestrator.Score.run(apply: opts[:apply] == true, say: &IO.puts/1)

      _ ->
        {:error, "Try: whittle orchestrator score [--apply]"}
    end
  end

  def run(["orchestrator", "teach" | rest]) do
    case OptionParser.parse(rest, strict: [apply: :boolean, write: :boolean, score: :boolean]) do
      {opts, [], []} ->
        IO.puts("Press Ctrl-C to stop; nothing half taught is used.")
        opts = [apply: opts[:apply] == true, write: opts[:write] == true, say: &IO.puts/1] ++ Keyword.take(opts, [:score])
        if opts[:score], do: Orchestrator.Teach.rescore(opts), else: Orchestrator.Teach.run(opts)

      _ ->
        {:error, "Try: whittle orchestrator teach [--apply] [--write], or whittle orchestrator teach --score"}
    end
  end

  def run(["orchestrator" | _]),
    do:
      {:error,
       "Try: whittle orchestrator, orchestrator on, orchestrator off, orchestrator score [--apply], orchestrator identify [on|off], orchestrator agents [on|off|score], or orchestrator teach [--apply]"}

  def run([word | _]), do: Whittle.CLI.unknown(word)
end
