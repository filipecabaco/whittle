defmodule Whittle.Reads do
  @moduledoc """
  A tiny model that reads a request into a little JSON, for a part of Whittle
  that works the rest out itself: its clock, its scheduler or its curl. The
  model never works anything out, runs anything or reaches anything. Its JSON
  is only a suggestion, which that part checks as strictly as its own rules,
  and turns down if anything in it is wrong or unknown.

  It's in a model's model.json, under `reads`:

      "reads": {"instructions": "...", "examples": [["request", "{...}"]], "on": false}

  It's only asked when the rules can't tell, as they're exact on what they know,
  and only once it's on: one with `"on": false` is kept to be scored, and not
  used. It's switched on once it does at least as well as the rules alone on its
  model's tests.json, and nothing it read was let through wrongly. `whittle
  train NAME` teaches it an adapter, and scores it so: one that passes switches
  it on on this Mac, with the adapter (see `Whittle.Reads.Adapter`).
  """
  alias Whittle.{Models, Worker}
  alias Whittle.Reads.Adapter

  @most_examples 40
  @most_words 4000

  @doc "What a model says about reading, or nil if it doesn't read, or that's off."
  def of(%{"reads" => %{"on" => false}} = model), do: if(Adapter.on?(model), do: drafted(model))
  def of(model), do: drafted(model)

  @doc "The same, whether it's on or not, to score it."
  def drafted(%{"reads" => %{"instructions" => i, "examples" => e}}) when is_binary(i) and is_list(e),
    do: %{instructions: i, examples: e}

  def drafted(_), do: nil

  @doc "Why a model's `reads` isn't right, or nil."
  def wrong(nil), do: nil

  def wrong(%{"instructions" => i, "examples" => e} = r) do
    cond do
      Map.keys(r) -- ["instructions", "examples", "on"] != [] ->
        "reads with something Whittle doesn't know. It has instructions, examples and on"

      r["on"] not in [nil, true, false] ->
        "has reading that's neither on nor off"

      not (is_binary(i) and String.length(i) in 1..@most_words) ->
        "has reading instructions that aren't a few lines"

      not (is_list(e) and length(e) <= @most_examples) ->
        "has more reading examples than Whittle takes, #{@most_examples}"

      not Enum.all?(e, &match?([a, b] when is_binary(a) and is_binary(b), &1)) ->
        "has reading examples that aren't a request and its JSON"

      not Enum.all?(e, fn [_, b] -> match?({:ok, %{}}, JSON.decode(b)) end) ->
        "has a reading example whose answer isn't a JSON object"

      true ->
        nil
    end
  end

  def wrong(_), do: "reads with something Whittle doesn't know. It has instructions and examples"

  @doc """
  What the model reads `input` as: `{:ok, map}`, or `{:error, why}` when it gave
  no JSON object, or couldn't be asked. `kit` is the model, with its `reads`.

  It's asked twice, the second time with its examples the other way round, and
  only an answer it gives both times is taken: a small model that isn't sure
  often says something different the second time.

  With an adapter, shared with its model or taught here, it's asked with the
  one in use (see `Whittle.Reads.Adapter.of/1`) and without the examples, which
  it was taught from, as it was taught. `adapter: false` asks it without, and
  `adapter: FOLDER` with that one, to score it.
  """
  def ask(kit, input, opts \\ []) do
    adapter =
      case Keyword.get(opts, :adapter, true) do
        true -> Adapter.of(kit)
        folder when is_binary(folder) -> folder
        _ -> nil
      end

    with %{} = reads <- drafted(kit) || {:error, "It doesn't read requests."},
         {:ok, [first, second]} <- Worker.with(&both(&1, kit, reads, input, adapter)),
         {:ok, said} <- json(first),
         {:ok, ^said} <- json(second) do
      {:ok, said}
    else
      {:error, why} -> {:error, why}
      _ -> {:error, "The model wasn't sure."}
    end
  end

  defp both(port, kit, reads, input, adapter) do
    [fields, again] = prompts(Models.base(kit), reads, adapter)
    fields = Map.merge(fields, %{inputs: [input], most: 160})
    again = Map.merge(again, %{inputs: [input], most: 160})

    with {:ok, %{"texts" => [first]}} <- Worker.call(port, "generate", fields),
         {:ok, %{"texts" => [second]}} <- Worker.call(port, "generate", again),
         do: {:ok, [first, second]}
  end

  @doc """
  The two ways it's asked, as the worker is sent them, without the input. An
  adapter is taught with these too, so it's asked as it was taught.
  """
  def prompts(base, reads, adapter \\ nil) do
    examples = if adapter, do: [], else: reads.examples
    first = %{model: base, instructions: reads.instructions, examples: examples}

    second = %{
      first
      | instructions: reads.instructions <> "\nRead the request twice before answering.",
        examples: Enum.reverse(examples)
    }

    if adapter, do: Enum.map([first, second], &Map.put(&1, :adapter, adapter)), else: [first, second]
  end

  @doc "The one JSON object in what a model said, or `{:error, why}`."
  def json(text) when is_binary(text) do
    text = text |> String.trim() |> String.replace(~r/\A```(?:json)?\s*|\s*```\z/, "")

    case JSON.decode(text) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> {:error, "The model's answer wasn't JSON."}
    end
  end

  def json(_), do: {:error, "The model's answer wasn't JSON."}

  @doc """
  Whether every word of `text` was said in `request`, so nothing in it is made
  up. A few words people swap when they say it back, such as my and your, are
  let through.
  """
  def grounded?(text, request) do
    said = MapSet.new(words(request))
    allowed = ~w(a an the to my your me you i of for and at on in)
    Enum.all?(words(text), &(&1 in said or &1 in allowed))
  end

  defp words(text), do: Regex.scan(~r/[\p{L}\p{N}]+/u, String.downcase(to_string(text))) |> List.flatten()
end
