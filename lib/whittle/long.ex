defmodule Whittle.Long do
  @moduledoc """
  What a request is about, when it's longer than a small model does well with.

  A model that writes the text again, such as `plain` (`"only": "text"`), is given it a part at a time, and its
  answers are put together in order. One that writes a command is given the start, as the command itself runs on
  all of it. Any other gives one short answer, so it's given the start and the end, with a line where the middle
  was, and whoever asked is told how much wasn't read.
  """

  alias Whittle.Models

  # Characters given whole. Measured on Whittle's own bases. Asked 12 things that are in 100,000 characters of
  # its docs, the 4B got 11 right given all of it, in 13 s each and 4.8 GB, and 3 given 32,000 of its start and
  # end. Of 6 things hidden in 200,000 characters of its source, it found all 6, in 43 s each. The 0.8B found about one fact in three from 3,000 on, whole or not, so it's given less, which is quicker.
  @whole 8_000
  @whole_larger 200_000
  # A part, short enough that what's written of it fits in the most a model may write.
  @part 3_000
  @parts 12
  # What a model that writes a command needs to see of it.
  @sample 2_000

  @doc """
  Asks `ask` about `text`, and gives `{:ok, answer, note}`, where `note` says what wasn't read, or is nil, or
  `{:error, why}`. `ask` is given the text, or a part of it, and gives `{:ok, answer}` or an error.
  """
  def ask(%{"only" => "text"} = model, text, ask) do
    case parts(text) do
      [one] ->
        with {:ok, answer} <- ask.(one), do: {:ok, answer, nil}

      parts when length(parts) > @parts ->
        {:error,
         "That's too long for #{model["name"]}: it takes about #{@part * @parts} characters, and this has #{String.length(text)}."}

      parts ->
        parts
        |> Enum.with_index(1)
        |> Enum.reduce_while({:ok, []}, fn {part, n}, {:ok, done} ->
          case ask.(part) do
            {:ok, answer} -> {:cont, {:ok, [answer | done]}}
            {:error, why} -> {:halt, {:error, "Part #{n} of #{length(parts)} couldn't be done, so none of it was. #{why}"}}
          end
        end)
        |> case do
          {:ok, done} -> {:ok, done |> Enum.reverse() |> Enum.join("\n\n"), nil}
          error -> error
        end
    end
  end

  def ask(%{"kind" => "command"}, text, ask), do: with({:ok, answer} <- ask.(sample(text)), do: {:ok, answer, nil})

  def ask(model, text, ask) do
    {given, left} = ends(text, whole(model))

    with {:ok, answer} <- ask.(given),
         do: {:ok, answer, if(left > 0, do: "Only the start and end were read: #{left} characters in the middle weren't.")}
  end

  @doc "The start of `text`, for what only needs to see what it's like, saying when there's more."
  def sample(text), do: first(text, @sample)

  @doc "The first `most` characters of `text`, saying how many more there are."
  def first(text, most) do
    left = String.length(text) - most
    if left > 0, do: "#{String.slice(text, 0, most)}\n[… #{left} more characters]", else: text
  end

  @doc "How many characters `model` is given whole: more when it's made from a larger base."
  def whole(model),
    do: if(Models.base(model) in [Models.base(%{"size" => "medium"}), Models.larger()], do: @whole_larger, else: @whole)

  @doc "`text`, or its start and end if it's longer than `whole`, with how many characters that leaves out."
  def ends(text, whole \\ @whole) do
    left = String.length(text) - whole
    half = div(whole, 2)

    if left > 0,
      do: {"#{String.slice(text, 0, half)}\n[… #{left} characters left out here …]\n#{String.slice(text, -half, half)}", left},
      else: {text, 0}
  end

  @doc "`text` in parts of at most #{@part} characters, cut between paragraphs if it can be, or else lines, sentences or words."
  def parts(text), do: split(String.trim(text), [~r/\n\s*\n/, ~r/\n/, ~r/(?<=[.!?])\s+/u, ~r/\s+/u])

  defp split(text, seams) do
    cond do
      String.length(text) <= @part ->
        [text]

      seams == [] ->
        text |> String.graphemes() |> Enum.chunk_every(@part) |> Enum.map(&Enum.join/1)

      true ->
        [seam | finer] = seams

        # Each piece keeps what parted it from the next, so pieces put back together are as they were.
        seam
        |> Regex.split(text, include_captures: true)
        |> Enum.chunk_every(2)
        |> Enum.map(&Enum.join/1)
        |> Enum.flat_map(&if(String.length(&1) > @part, do: split(&1, finer), else: [&1]))
        |> together()
    end
  end

  defp together(pieces) do
    pieces
    |> Enum.chunk_while(
      "",
      fn piece, acc ->
        if acc != "" and String.length(acc) + String.length(piece) > @part, do: {:cont, acc, piece}, else: {:cont, acc <> piece}
      end,
      &{:cont, &1, ""}
    )
    |> Enum.reject(&(String.trim(&1) == ""))
  end
end
