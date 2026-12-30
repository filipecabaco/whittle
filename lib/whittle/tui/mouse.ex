defmodule Whittle.TUI.Mouse do
  @moduledoc """
  What a click or the wheel does in `whittle tui`. It does what a key would, never
  more: `Whittle.TUI.Draw` marks what can be clicked with `Draw.hit/2`, and
  this finds the mark under the mouse and hands `Whittle.TUI.State` the key for it.

  A click picks a row, and one on the row that's picked is Enter, so nothing's agreed
  to by a click that lands wrong: an answer to a question takes two, or one on
  the `y` that says what it does. The screens along the top, the keys along the bottom
  and a chat in the list take one.
  """
  alias Whittle.TUI.{ChatState, Draw, State}

  # The keys the bottom line names, as they're pressed. One that isn't a single key can't be clicked.
  @keys %{
    "enter" => "Enter",
    "esc" => "Escape",
    "space" => " ",
    "tab" => "\t",
    "PgDn" => "PageDown",
    "▴" => "ArrowUp",
    "any key" => "Escape"
  }

  # Lines a turn of the wheel scrolls.
  @lines 3

  @doc """
  What it does: `event` is Breeze's, with `x` and `y` from the window's top
  left. `inside` is where it is among an open dialog's lines, `{x, y}`, or nil.
  """
  def event(%State{} = s, %{"action" => "press", "button" => "left"} = e, inside), do: click(s, found(s, e, inside))
  def event(%State{} = s, %{"action" => "press", "button" => "wheel_up"} = e, inside), do: wheel(s, found(s, e, inside), -1)
  def event(%State{} = s, %{"action" => "press", "button" => "wheel_down"} = e, inside), do: wheel(s, found(s, e, inside), 1)
  def event(s, _, _), do: {s, []}

  # What's there: a mark `Draw.hit/2` made, or nil.
  defp found(s, %{"x" => x, "y" => y}, inside) do
    drawn = Draw.marked(s, s.size)

    cond do
      y == drawn.height - 1 -> mark(drawn.footer, x)
      drawn.dialog && inside -> with({x, y} when x >= 0 and y >= 0 <- inside, do: drawn.dialog.lines |> Enum.at(y) |> mark(x))
      drawn.dialog -> nil
      y == 0 -> mark(drawn.tabs, x)
      y >= 2 -> drawn.rows |> Draw.screen_lines() |> Enum.at(y - 2) |> mark(x)
      true -> nil
    end
  end

  defp mark(nil, _), do: nil

  defp mark(pieces, x) do
    Enum.reduce_while(pieces, 0, fn {text, tone}, at ->
      next = at + Draw.width(text)
      if x < next, do: {:halt, {:at, tone}}, else: {:cont, next}
    end)
    |> case do
      {:at, {:hit, what, _}} -> what
      _ -> nil
    end
  end

  # A click anywhere puts these away, as any key does.
  defp click(%{mode: mode} = s, _) when mode == :help or elem(mode, 0) == :message, do: State.key(s, "Escape")
  defp click(s, nil), do: {s, []}
  defp click(s, {:key, "^c"}), do: State.quit(s)

  defp click(s, {:key, name}) do
    case @keys[name] || name do
      <<"^", _::utf8>> = key -> State.key(s, key)
      <<_::utf8>> = key -> State.key(s, key)
      key -> if key in Map.values(@keys), do: State.key(s, key), else: {s, []}
    end
  end

  defp click(s, {:screen, screen}), do: State.show(s, screen)
  defp click(s, {:chat, what}), do: State.chat(s, &ChatState.click(&1, what, s.size))
  defp click(s, {:row, i}), do: State.click(s, i)

  # The keys at the bottom don't scroll, nor does what's waiting for something to be typed or done.
  defp wheel(%{mode: :list, screen: :chat} = s, what, by), do: State.chat(s, &ChatState.wheel(&1, what, by, @lines, s.size))
  defp wheel(%{mode: mode} = s, _, by) when mode == :list, do: State.key(s, arrow(by))
  defp wheel(%{mode: {mode, _}} = s, _, by) when mode in [:pick, :choose, :review, :session], do: State.key(s, arrow(by))

  defp wheel(%{mode: {mode, _}} = s, _, by) when mode in [:details, :cases, :confirm] do
    {Enum.reduce(1..@lines, s, fn _, s -> s |> State.key(arrow(by)) |> elem(0) end), []}
  end

  defp wheel(s, _, _), do: {s, []}

  defp arrow(by), do: if(by > 0, do: "ArrowDown", else: "ArrowUp")
end
