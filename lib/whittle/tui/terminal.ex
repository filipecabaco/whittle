defmodule Whittle.TUI.Terminal do
  @moduledoc """
  The terminal the TUI draws in: Termite's own, without one question.

  Breeze asks the terminal whether it can set the clipboard, as XTGETTCAP `4d73`.
  One that answers with `4D73`, a character at a time, isn't understood by Breeze
  0.6.0, and the rest of its answer (`73=5C455D3532…`) is typed into the prompt.
  Whittle doesn't use what it says, so it's never asked. This can go once Breeze
  reads both.
  """
  @behaviour Termite.Terminal.Adapter
  alias Termite.Terminal.Shell

  @asked "\eP+q4d73\e\\"

  @impl true
  defdelegate start(opts), to: Shell
  @impl true
  defdelegate reader(shell), to: Shell
  @impl true
  defdelegate resize(shell), to: Shell

  @impl true
  def write(shell, @asked), do: {:ok, shell}
  def write(shell, text), do: Shell.write(shell, text)
end
