defmodule Whittle.TUI.EveryKey do
  @moduledoc """
  Has Breeze give `Whittle.TUI.View` every key, Tab and Shift+Tab too.

  Breeze keeps those two for moving between its own controls, unless the
  control that has the focus asks for them. Whittle draws its screens itself
  and has none, so this is one that asks, round the screen and in each
  dialog, and passes on all it's given.
  """
  @behaviour Breeze.Implicit

  @impl true
  def init(_children, _attrs, last), do: {:ok, last || %{}, captures_focus_keys: true}

  @impl true
  def handle_event(_, _, state), do: {:noreply, state, consumed: false}

  @impl true
  # A dialog's frame would have the focus first, and the first Tab with it.
  def handle_modifiers(_, _, _), do: [default_focus: true]
end
