defmodule Whittle.Ladder do
  @moduledoc """
  Tries a smaller model first, and goes up a size when it's wrong.

  Only where a program can tell it's wrong: JSON that doesn't parse, an answer
  that isn't on the list, code that fails its lab, or a model that says
  something else when asked again. Without that, a wrong small answer would be
  shown as if it were right.

  A model's `ladder` says which smaller sizes to try, such as `["tiny"]`. A size
  that's been wrong more often than right, over enough tries, is mostly skipped:
  trying it only adds time. It's still tried now and then, so it can do better.
  """
  alias Whittle.{Harness, Retro}

  @order ~w(tiny medium large)
  # Checks a program does, which tell a wrong answer from a right one.
  @telling ~w(listed json agree grounded command emoji react usable elixir rust sql typescript same)
  @enough 10
  @now_and_then 20

  def sizes, do: @order

  @doc "Whether a program can tell when the model's wrong."
  # Only its own checks: what it's linked to may not be found yet.
  def telling?(model) do
    own = Map.update(model, "harness", %{}, &Map.delete(&1 || %{}, "like"))
    Enum.any?(Harness.of(own).check, &(&1 in @telling))
  end

  @doc "Why a model's ladder can't be used, or nil."
  def wrong(%{"ladder" => list} = m) when list not in [nil, []] do
    cond do
      not is_list(list) or length(list) > 2 or list != Enum.uniq(list) ->
        "has a ladder that isn't a list of sizes"

      not Enum.all?(list, &(&1 in @order and index(&1) < index(m["size"] || "tiny"))) ->
        "has a ladder with sizes that aren't smaller than its own"

      m["kind"] not in ["text", "writer"] ->
        "has a ladder, and only text models and writers can"

      m["base"] != nil ->
        "has a ladder, and is made from one model only"

      not telling?(m) ->
        "has a ladder, and nothing that'd tell when a smaller size is wrong"

      true ->
        nil
    end
  end

  def wrong(_), do: nil

  @doc "The sizes to try, smallest first, and those skipped this time."
  def rungs(model, tally \\ nil) do
    tally = tally || Retro.tally(model["name"])
    below = if wrong(model), do: [], else: Enum.sort_by(model["ladder"] || [], &index/1)
    {tried, skipped} = Enum.split_with(below, &worth?(tally[&1]))
    {tried ++ [model["size"] || "tiny"], skipped}
  end

  defp worth?(nil), do: true

  defp worth?(%{"passed" => passed, "of" => of} = t),
    do: of < @enough or passed * 2 >= of or rem((t["skipped"] || 0) + 1, @now_and_then) == 0

  @doc """
  Has `write` answer with each size in turn, until one's right. It's given the
  model at that size, and returns what `Whittle.Harness.run/4` does. Each is noted
  for `whittle retro`.
  """
  def run(model, request, write) do
    {tried, skipped} = rungs(model)
    for size <- skipped, do: Retro.skipped(model["name"], size)
    climb(tried, model, request, write, nil)
  end

  defp climb([size | rest], model, request, write, before) do
    result = write.(at(model, size))
    Retro.note(model["name"], size, request, result)

    cond do
      right?(result) -> result
      rest == [] -> best(result, before)
      true -> climb(rest, model, request, write, best(result, before))
    end
  end

  defp right?({:ok, _, %{unchecked: []}}), do: true
  defp right?(_), do: false

  # If the larger one couldn't answer at all, what a smaller one said is better than nothing.
  defp best({:error, _}, before) when before != nil, do: before
  defp best(result, _), do: result

  @doc "The model, at another size."
  def at(model, size) do
    if size == (model["size"] || "tiny"), do: model, else: Map.merge(model, %{"size" => size, "rung" => true})
  end

  defp index(size), do: Enum.find_index(@order, &(&1 == size)) || -1
end
