defmodule Whittle.Writer do
  @moduledoc """
  Medium models, which write something longer, such as a React component.

  Each has notes beside its model.json, in notes.jsonl. The few that suit a
  request are given to the model along with it, so it needn't know it all. It
  only writes: nothing here runs what it wrote.
  """
  alias Whittle.{Harness, Ladder, Models, Router, Skills}

  # More than one was found to distract it.
  @few 1
  @most 3000

  @doc "Asks one that's open already."
  def say(port, model, request, opts \\ []) do
    case Ladder.run(model, request, &write(port, &1, request, opts)) do
      {:ok, text, %{unchecked: []}} ->
        {:ok, text}

      {:ok, text, %{unchecked: list}} ->
        {:ok, "#{text}\n\nWhittle couldn't check: #{Enum.join(list, ", ")}."}

      # Someone can still make use of most of it.
      {:wrong, text, why, _} ->
        if String.trim(text) == "",
          do: {:error, "#{model["name"]} couldn't answer this."},
          else: {:ok, "#{String.trim(text)}\n\nThis isn't right yet: #{why}"}

      error ->
        error
    end
  end

  @doc "The same, as `Whittle.Harness.run/4` says it. Its options can be given too."
  def write(port, model, request, opts \\ []) do
    h = Harness.of(model)
    notes = opts[:notes] || notes(model) ++ Skills.notes(h.skills, model)
    fields = fields(model, request, notes)
    # What it's told of at first was chosen by what was asked. This is by what went wrong.
    help = fn why -> with([note | _] <- suited(notes, why), do: said(note), else: (_ -> nil)) end

    Harness.run(
      h,
      request,
      opts[:ask] || Harness.asking(port, Map.delete(fields, :inputs)),
      Keyword.merge([help: help, model: model], opts)
    )
  end

  @doc "What it's asked."
  def fields(model, request, notes) do
    %{
      model: Models.base(model),
      adapter: Models.adapter(model),
      instructions: instructions(model, notes |> suited(request)),
      examples: model["examples"] || [],
      inputs: [request],
      most: @most
    }
  end

  @doc "What it's told, with any notes."
  def instructions(model, []), do: model["instructions"]

  def instructions(model, notes) do
    """
    #{model["instructions"]}

    These notes may help. Use only what suits what's asked, and ignore the rest.

    #{Enum.map_join(notes, "\n\n", &said/1)}
    """
  end

  defp said(note), do: "## #{note["title"]}\n#{note["text"]}"

  @doc "The few notes that suit a request."
  def suited([], _), do: []

  def suited(notes, request) do
    # What a note's about counts for more than what else it says.
    texts = Enum.map(notes, &"#{&1["title"]} #{&1["words"]} #{&1["title"]} #{&1["words"]} #{&1["text"]}")
    # Words are weighed by how few notes have them. With one note, every word
    # is in all of them and weighs nothing, so it would never suit: an empty
    # one beside it keeps its words rare, and is never given.
    texts = if length(texts) == 1, do: texts ++ [""], else: texts
    for i <- Router.closest(texts, request, @few), i < length(notes), do: Enum.at(notes, i)
  end

  @doc "A model's notes. A shared one has them in its model.json."
  def notes(%{"notes" => notes}) when is_list(notes), do: notes
  def notes(%{"dir" => nil}), do: []
  def notes(model) when not is_map_key(model, "dir"), do: []

  def notes(model) do
    case File.read(Path.join(model["dir"], "notes.jsonl")) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true), {:ok, %{"text" => _} = note} <- [JSON.decode(line)], do: note

      _ ->
        []
    end
  end
end
