defmodule Whittle.Practice do
  @moduledoc "A model's practice examples. Each batch is saved as it's written, so you can stop and carry on."
  alias Whittle.{Models, Preflight, Shell}

  # Mostly jq, which the untrained model is worst at.
  @kinds {"jq", "curl", "jq", "both", "jq"}
  @max_failures 5

  def load(name) do
    case File.read(Models.work(name, "practice.jsonl")) do
      {:ok, text} -> text |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)
      _ -> []
    end
  end

  # Written to one side first, so stopping can't leave half a file.
  def save(name, examples) do
    file = Models.work(name, "practice.jsonl")
    File.mkdir_p!(Path.dirname(file))
    File.write!(file <> ".new", Enum.map(examples, &(JSON.encode!(&1) <> "\n")))
    File.rename!(file <> ".new", file)
  end

  def kept(examples), do: Enum.reject(examples, &(&1["review"] == "removed"))

  def review(name, id, verdict) when verdict in ["ok", "removed"] do
    save(name, Enum.map(load(name), &if(&1["id"] == id, do: Map.put(&1, "review", verdict), else: &1)))
  end

  @doc "Writes until there are `target` examples. `say` gets each batch's outcome."
  def write(name, target, say, opts \\ []) do
    batch = opts[:batch] || (&Shell.Practice.batch/2)
    unsafe = opts[:unsafe] || (&Preflight.unsafe/0)
    examples = load(name)
    loop(name, target, %{examples: examples, turn: length(examples), failures: 0}, batch, unsafe, say)
  end

  defp loop(name, target, s, batch, unsafe, say) do
    count = length(kept(s.examples))

    cond do
      count >= target -> {:ok, "Done: #{count} examples."}
      s.failures >= @max_failures -> {:error, "stopped after #{@max_failures} errors in a row. Everything so far is saved"}
      why = unsafe.() -> {:error, "stopped to be safe: #{why}. Everything so far is saved"}
      true -> loop(name, target, one(name, target, s, batch, say), batch, unsafe, say)
    end
  end

  defp one(name, target, s, batch, say) do
    kind = elem(@kinds, rem(s.turn, tuple_size(@kinds)))
    {good, bad} = batch.(kind, s.turn)
    examples = add(s.examples, good, target)
    save(name, examples)

    say.(%{
      kind: kind,
      kept: length(examples) - length(s.examples),
      dropped: length(bad),
      count: length(kept(examples)),
      target: target
    })

    %{s | examples: examples, turn: s.turn + 1, failures: 0}
  rescue
    error ->
      say.(%{error: Exception.message(error)})
      %{s | turn: s.turn + 1, failures: s.failures + 1}
  end

  # Leaves out repeats and anything in the tests, so the final score stays fair.
  defp add(examples, good, target) do
    tests = MapSet.new(Shell.tests(), &normal(&1.request))

    Enum.reduce(good, examples, fn example, examples ->
      # Through JSON, so new examples look the same as loaded ones.
      example = example |> Map.drop([:files]) |> JSON.encode!() |> JSON.decode!()
      key = normal(example["request"])
      repeat? = key in tests or Enum.any?(examples, &(normal(&1["request"]) == key and &1["about"] == example["about"]))

      if repeat? or length(kept(examples)) >= target do
        examples
      else
        id = examples |> Enum.map(& &1["id"]) |> Enum.max(fn -> 0 end)
        examples ++ [Map.merge(example, %{"id" => id + 1, "review" => nil})]
      end
    end)
  end

  defp normal(text), do: text |> String.downcase() |> String.replace(~r/\W+/, " ") |> String.trim()
end
