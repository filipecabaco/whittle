defmodule Whittle.CLI.Terminal do
  @moduledoc "Asking whoever's at the terminal, and what a command gives back."
  alias Whittle.{Orchestrator}

  # Once what the orchestrator chooses between has changed, a line says so. Only said, never asked.
  def noted(said), do: Enum.join([said | changed()], "\n")

  @doc "A line if the orchestrator is out of date, as what it chooses between has changed. `whittle tui` says it too."
  def changed, do: Enum.reject([Orchestrator.Teach.changed()], &is_nil/1)

  def yes?(question), do: match?("y" <> _, IO.gets(question))

  def or_say({:ok, _} = ok, _), do: ok
  def or_say(_, why), do: {:error, why}

  def json(data), do: {:ok, JSON.encode!(data)}

  # As adding always took it: any y, or Y.
  def agree?(question) do
    answer = IO.gets(question)
    is_binary(answer) and answer =~ ~r/\Ay/i
  end

  # Run from an editor or a script, nobody's there to ask. Packed, this needs Ampoule 0.1.17 or later.
  def terminal?, do: :prim_tty.isatty(:stdin) == true
end
