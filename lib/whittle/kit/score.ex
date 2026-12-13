defmodule Whittle.Kit.Score do
  @moduledoc """
  How well a model that runs commands picks the right one: its tests.json is
  `[request, command]` pairs, where the command is one of its own by name, or
  `"none"` for what it shouldn't take.

  It's scored twice: by its examples alone, with no model (`Whittle.Kit.by_examples/2`),
  which whittle-models' CI does for every one, and with a small model picking
  (each as `Whittle.Kit.picked/3` does, so what changes something is refused first)
  (`Whittle.Kit.ask/3`), which `whittle test` does where there's a model to ask:
  a Mac, or an iPhone through its app. What a model picks is only ever a name
  from the list, so nothing it says is run.
  """
  alias Whittle.{Kit, Worker}

  @doc "Whether a model's tests are scored here: one that runs commands and has no reader of its own."
  def part?(%{"kind" => "cli", "commands" => [_ | _]} = kit), do: Whittle.Reads.Score.part(kit) == nil
  def part?(_), do: false

  @doc "Why its tests aren't right, or nil: each a request and one of its commands, or none."
  def wrong(kit, tests) do
    names = ["none" | Enum.map(kit["commands"], & &1["name"])]

    cond do
      not is_list(tests) or tests == [] ->
        "its tests.json should be a list of [request, command]"

      not Enum.all?(tests, &match?([r, c] when is_binary(r) and is_binary(c), &1)) ->
        "its tests.json should be a list of [request, command]"

      bad = Enum.find(tests, fn [_, c] -> c not in names end) ->
        "a test expects #{inspect(List.last(bad))}, which isn't one of its commands"

      true ->
        nil
    end
  end

  @doc """
  Scores `tests` with `pick`, given a request and giving a command's name.
  Gives `%{"tests" => n, "right" => n, "rows" => [%{"request", "want", "got", "right"}]}`.
  """
  def run(tests, pick) do
    rows =
      for [request, want] <- tests do
        got = pick.(request)
        %{"request" => request, "want" => want, "got" => got, "right" => got == want}
      end

    %{"tests" => length(rows), "right" => Enum.count(rows, & &1["right"]), "rows" => rows}
  end

  @doc "By its examples alone, as it picks with no model."
  def by_examples(kit, tests), do: run(tests, &Kit.picked(kit, &1, fn k, r -> Kit.by_examples(k, r) end))

  @doc "With a small model picking, as it does when asked. Nil if there's no model to ask."
  def with_model(kit, tests) do
    Worker.with(fn port ->
      {:ok,
       run(tests, fn request ->
         Kit.picked(kit, request, fn k, r ->
           case Kit.ask(port, k, r) do
             {:ok, name} -> name
             _ -> "none"
           end
         end)
       end)}
    end)
  end
end
