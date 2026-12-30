defmodule Whittle.Large.Fit do
  @moduledoc """
  Keeps what a large model is sent within what it can read, leaving room for its answer.

  When it's too much, the oldest goes first: what tools gave back, but the last few, then whole turns
  of the chat, then the middle of whatever is still too long. Nothing goes unsaid: each is left as a
  line saying what it was, and is kept as a ref the model can search with `expand` (see `Whittle.Refs`).
  What the person asked now, and the instructions, stay.

  A server reads again whatever comes after the first change in a prompt, which is slow on a Mac. So
  room is made in large batches, counted from the start: the same things are cleared at the next step
  too, and the prompt goes on starting the same way until another batch is needed.
  """
  import Whittle.Said, only: [plural: 2]

  alias Whittle.ACP.Picture
  alias Whittle.{Engine, Refs}

  # What a model is taken to read when nothing says: a server you run doesn't.
  @usual 32_768
  # What an MLX model made for more is given whatever the memory. mlx_lm.server doesn't look: one that runs out stops.
  @mlx 65_536
  # The last results a model is still working from.
  @latest 3
  # A result this short is worth more than the line in its place.
  @short 600
  # A picture, whatever its size in bytes.
  @picture 1_500

  @doc "Roughly how many tokens something is. A little over, for text and code: about 4 and 3 characters are one."
  def tokens(messages) when is_list(messages), do: messages |> Enum.map(&tokens/1) |> Enum.sum()
  def tokens(%{type: "image_url"}), do: @picture
  def tokens(%{content: content} = m), do: tokens(content) + tokens(m[:tool_calls]) + 8
  def tokens(nil), do: 0
  def tokens(text) when is_binary(text), do: div(byte_size(text) + 2, 3)
  def tokens(other), do: other |> JSON.encode!() |> tokens()

  @doc """
  How many tokens an engine reads. `said` is what its server says, once it's up, which is what counts:
  see `Whittle.Teacher.reads/1`. Without that, it's its recipe's context, what an MLX model says it's
  made for, as far as half this Mac's memory holds it, or what's usual.
  """
  def limit(engine, said \\ nil, memory \\ nil)
  def limit(_, n, _) when is_integer(n) and n > 0, do: n
  def limit(%{"context" => n}, _, _) when is_integer(n), do: n

  def limit(%{"kind" => "mlx", "model" => model} = engine, _, memory) do
    case Engine.reads(model, engine["hub"]) do
      %{made_for: n, each: each, size: size} when is_integer(n) ->
        held = if each, do: div(div(memory || Engine.memory(), 2) - size, each), else: 0
        min(n, max(held, @mlx))

      _ ->
        @usual
    end
  end

  def limit(_, _, _), do: @usual

  @doc """
  `messages` for a model that reads `limit` tokens, `answer` of them for what it writes, sent with
  `tools`. `{messages, nil}` when they fit as they are, or `{messages, said}`, where `said` tells the
  person what was left out. `keep: false` is for a model that has no `expand` to read it back with.
  """
  def fit(messages, tools, limit, answer, opts \\ []) do
    room = max(limit - min(answer, div(limit, 4)) - tokens(tools), div(limit, 4))
    over = tokens(messages) - room

    if over <= 0 do
      {messages, nil}
    else
      batch = div(room * 2, 5)
      wanted = ceil(over / batch) * batch
      keep? = Keyword.get(opts, :keep, true)

      {messages, freed, cleared} = clear(messages, wanted, keep?)
      {messages, turns} = if freed < wanted, do: drop(messages, wanted - freed, keep?), else: {messages, 0}
      {messages, cut} = if tokens(messages) > room, do: shorten(messages, room, keep?), else: {messages, 0}
      {messages, said(cleared, turns, cut)}
    end
  end

  ## What tools gave back

  defp clear(messages, wanted, keep?) do
    results = for {%{role: "tool", content: c}, i} <- Enum.with_index(messages), is_binary(c), do: i
    old = results |> Enum.drop(-@latest) |> MapSet.new()

    {messages, {freed, n}} =
      messages
      |> Enum.with_index()
      |> Enum.map_reduce({0, 0}, fn {m, i}, {freed, n} ->
        if freed < wanted and i in old and String.length(m.content) > @short do
          less = %{m | content: instead(m.content, keep?)}
          {less, {freed + tokens(m) - tokens(less), n + 1}}
        else
          {m, {freed, n}}
        end
      end)

    {messages, freed, n}
  end

  # One that's a ref already needs only its first line, which names it.
  defp instead("[ref " <> _ = text, _),
    do: (text |> String.split("\n") |> hd()) <> "\n[Cleared to make room. Call expand to read it.]"

  defp instead(text, keep?) do
    start = text |> String.slice(0, 200) |> String.trim()
    "#{kept(text, "a tool", keep?)}\nIt started: #{start}…"
  end

  ## Turns of the chat

  # A turn is what was asked and all that followed. The one being answered stays.
  defp drop(messages, wanted, keep?) do
    {system, rest} = Enum.split_while(messages, &(&1.role == "system"))
    turns = turns(rest)
    old = Enum.drop(turns, -1)

    {gone, _} =
      Enum.reduce_while(old, {[], 0}, fn turn, {gone, freed} ->
        if freed >= wanted, do: {:halt, {gone, freed}}, else: {:cont, {[turn | gone], freed + tokens(turn)}}
      end)

    case Enum.reverse(gone) do
      [] ->
        {messages, 0}

      gone ->
        said = gone |> List.flatten() |> Enum.map_join("\n\n", &line/1)

        note =
          "The first #{plural(length(gone), "turn")} of this chat are left out to make room. #{kept(said, "this chat", keep?)}"

        {noted(system, note) ++ (turns |> Enum.drop(length(gone)) |> List.flatten()), length(gone)}
    end
  end

  defp turns(messages) do
    messages
    |> Enum.chunk_while(
      [],
      fn
        # What a tool gave as pictures is part of the turn it was in.
        %{role: "user"} = m, [_ | _] = acc ->
          if Picture.message?(m), do: {:cont, [m | acc]}, else: {:cont, Enum.reverse(acc), [m]}

        m, acc ->
          {:cont, [m | acc]}
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
  end

  defp line(%{role: "user"} = m), do: "# Asked\n" <> words(m.content)
  defp line(%{role: "tool"} = m), do: "# A tool gave\n" <> words(m.content)

  defp line(m) do
    calls = for %{function: f} <- m[:tool_calls] || [], do: "Called #{f.name} #{f.arguments}"
    Enum.join(["# Answered" | Enum.reject([words(m.content) | calls], &(&1 == ""))], "\n")
  end

  defp words(text) when is_binary(text), do: text
  defp words(parts) when is_list(parts), do: Enum.map_join(parts, "\n", &(&1[:text] || "[a picture]"))
  defp words(_), do: ""

  defp noted([], note), do: [%{role: "system", content: note}]
  defp noted([first | rest], note), do: [%{first | content: "#{first.content}\n\n#{note}"} | rest]

  ## What's still too long

  # The longest first, to its start and end, until it all fits. Instructions are never cut.
  defp shorten(messages, room, keep?), do: shorten(messages, room, keep?, 0)
  defp shorten(messages, _, _, 8), do: {messages, 8}

  defp shorten(messages, room, keep?, n) do
    over = tokens(messages) - room

    longest =
      messages
      |> Enum.with_index()
      |> Enum.filter(fn {m, _} -> m.role != "system" and is_binary(words(m.content)) end)
      |> Enum.max_by(fn {m, _} -> byte_size(words(m.content)) end, fn -> nil end)

    with true <- over > 0,
         {m, i} <- longest,
         text = words(m.content),
         # What it may be, leaving room for the line that says what's missing.
         most = max(byte_size(text) - (over + 150) * 3, 1_500),
         true <- byte_size(text) > most + 500 do
      share = most / byte_size(text) * String.length(text) / 2
      {head, tail} = {String.slice(text, 0, trunc(share)), String.slice(text, -trunc(share)..-1//1)}
      whole = "#{head}\n\n[The middle is left out to make room. #{kept(text, "this message", keep?)}]\n\n#{tail}"
      messages |> List.replace_at(i, put_words(m, whole)) |> shorten(room, keep?, n + 1)
    else
      _ -> {messages, n}
    end
  end

  defp put_words(%{content: parts} = m, text) when is_list(parts),
    do: %{m | content: [%{type: "text", text: text} | Enum.filter(parts, &(&1[:type] == "image_url"))]}

  defp put_words(m, text), do: %{m | content: text}

  ## Saying so

  defp kept(text, from, true) do
    case Refs.keep(text, source: from) do
      {:ok, ref} ->
        "[ref #{ref.id} · #{ref.chars} characters from #{from}, kept by Whittle. " <>
          "Call expand with ref \"#{ref.id}\" and question: \"…\" for the parts about something, or lines: \"1-80\". Don't guess what it says.]"

      {:error, _} ->
        kept(text, from, false)
    end
  end

  defp kept(text, from, _),
    do: "[#{String.length(text)} characters from #{from}, cleared to make room. Don't guess what they said.]"

  defp said(0, 0, 0), do: nil

  defp said(results, turns, cut) do
    parts =
      [
        results > 0 && plural(results, "older tool result"),
        turns > 0 && "the first #{plural(turns, "turn")} of the chat",
        cut > 0 && "the middle of #{plural(cut, "long message")}"
      ]
      |> Enum.filter(& &1)

    "This is more than the model reads at once, so Whittle left out #{Enum.join(parts, ", and ")}. It can still look those up."
  end
end
