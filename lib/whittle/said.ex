defmodule Whittle.Said do
  @moduledoc "Small ways of putting numbers in words, said the same everywhere."

  @doc "A number and what there is of it: `1 file`, `3 files`."
  def plural(1, word), do: "1 #{word}"
  def plural(n, word), do: "#{n} #{word}s"

  @doc "A number in two digits, as in a time or a date: `07`."
  def pad2(n), do: String.pad_leading("#{n}", 2, "0")
end
