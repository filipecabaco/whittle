defmodule Whittle.TUI.Writing do
  @moduledoc """
  Writing text in `whittle tui`, for a chat's message and for a dialog's longer
  fields: any map with `:before` and `:after`, what's written each side of the cursor.
  """
  alias Whittle.Output

  @doc "What a key does to it. One that writes nothing leaves it as it is."
  def key(t, k) do
    case k do
      "Backspace" -> %{t | before: String.slice(t.before, 0..-2//1)}
      k when k in ["Delete", "^d"] -> %{t | after: String.slice(t.after, 1..-1//1)}
      k when k in ["ArrowLeft", "^b"] -> back(t, String.slice(t.before, -1..-1//1))
      k when k in ["ArrowRight", "^f"] -> on(t, String.slice(t.after, 0, 1))
      "WordLeft" -> back(t, last_word(t.before))
      "WordRight" -> on(t, Regex.run(~r/\A\s*\S*/u, t.after) |> hd())
      k when k in ["Home", "^a"] -> back(t, last_line(t.before))
      k when k in ["End", "^e"] -> on(t, first_line(t.after))
      "LineUp" -> up(t)
      "LineDown" -> down(t)
      "^w" -> %{t | before: String.replace_suffix(t.before, last_word(t.before), "")}
      "^u" -> %{t | before: String.replace_suffix(t.before, last_line(t.before), "")}
      "^k" -> %{t | after: String.replace_prefix(t.after, first_line(t.after), "")}
      "NewLine" -> write(t, "\n")
      # What's pasted.
      {:text, text} -> write(t, Output.drawable(text))
      k -> if is_binary(k) and String.length(k) == 1 and String.printable?(k), do: write(t, k), else: t
    end
  end

  defp write(t, text), do: %{t | before: t.before <> text}

  # The line above or below, as far along it, or as near as it goes.
  defp up(t) do
    here = last_line(t.before)

    case String.split(String.replace_suffix(t.before, here, ""), "\n") do
      [""] -> t
      lines -> back(t, String.slice(Enum.at(lines, -2), String.length(here)..-1//1) <> "\n" <> here)
    end
  end

  defp down(t) do
    case String.split(t.after, "\n", parts: 3) do
      [_] -> t
      [rest, next | _] -> on(t, rest <> "\n" <> String.slice(next, 0, String.length(last_line(t.before))))
    end
  end

  defp back(t, text), do: %{t | before: String.replace_suffix(t.before, text, ""), after: text <> t.after}
  defp on(t, text), do: %{t | before: t.before <> text, after: String.replace_prefix(t.after, text, "")}
  defp last_word(text), do: Regex.run(~r/\S*\s*\z/u, text) |> hd()
  defp last_line(text), do: text |> String.split("\n") |> List.last()
  defp first_line(text), do: text |> String.split("\n") |> hd()
end
