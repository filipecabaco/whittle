defmodule Whittle.CLI.Retro do
  @moduledoc "`whittle retro`: what was missed or went wrong, and what to do about it."
  import Whittle.CLI.Terminal
  alias Whittle.{Missed, Models, Orchestrator, Router, Stats, Worker}
  import Whittle.Said, only: [plural: 2]

  # What retro's own words are for, so a model named like one isn't mistaken for it.
  @retro %{
    "teach" => "whittle retro teach NAME 1 2",
    "new" => ~s(whittle retro new NAME 1 2 --about "what it's for"),
    "forget" => "whittle retro forget 1 2",
    "undo" => "whittle retro undo NAME",
    "clear" => "whittle retro clear"
  }

  def run(["retro"]) do
    IO.puts(Whittle.Retro.report())
    IO.puts("\n" <> missed())
    reteach()

    for p <- Whittle.Retro.proposals(), p = shadowed(p) do
      sizes = if p.ladder == [], do: "only its own size", else: "#{Enum.join(p.ladder, " and ")} first"

      if yes?("\n#{p.model}: #{p.why}\nHave it try #{sizes}? [y/N] ") do
        Whittle.Retro.keep(p.model, %{"ladder" => p.ladder})
        IO.puts("Done. To put it back: whittle retro undo #{p.model}")
      end
    end

    {:ok, "\nTo have the larger model suggest better words for one: whittle retro NAME"}
  end

  def run(["retro", "--json"]), do: {:ok, JSON.encode!(%{missed: Missed.groups()})}
  def run(["retro", "clear"]), do: with(:ok <- Whittle.Retro.clear(), do: {:ok, "Forgotten."})
  def run(["retro", "undo", name]), do: Whittle.Retro.undo(name)

  def run(["retro", "teach", name | numbers]) when numbers != [] do
    with {:ok, ids} <- ids(numbers), {:ok, requests} <- Missed.teach(name, ids) do
      case Models.get(name) do
        {:ok, _} ->
          # By the router, or as Whittle decides now: a model with commands is never the router's.
          router = Router.build()
          suggest = Missed.suggester()

          taken =
            Enum.count(requests, &(elem(Router.pick(router, &1), 0) == name or match?({^name, _}, suggest.(&1))))

          {:ok,
           ("#{name} now takes #{taken} of #{length(requests)}." <>
              if(taken < length(requests), do: " Teach it a few more like the rest.", else: ""))
           |> noted()}

        _ ->
          {:ok, "Added to #{name}, which is still being built."}
      end
    end
  end

  def run(["retro", "new", name | rest]) do
    case OptionParser.parse(rest, strict: [about: :string]) do
      {[about: about], [_ | _] = numbers, []} ->
        with {:ok, ids} <- ids(numbers), {:ok, count} <- Missed.start(name, about, ids) do
          {:ok,
           noted(
             "Started #{name} from #{plural(count, "request")}. Next it needs tests and a way to check its answers. Nothing has been trained. First read: whittle guide"
           )}
        end

      _ ->
        run(["retro", "new"])
    end
  end

  def run(["retro", "forget" | numbers]) when numbers != [] do
    with {:ok, ids} <- ids(numbers), do: Missed.forget(ids)
  end

  # These words always mean what they do here. A model named like one is tuned with --model.
  def run(["retro", word | _]) when is_map_key(@retro, word),
    do: {:error, "Try: #{@retro[word]}. For a model called #{word}: whittle retro --model #{word}"}

  def run(["retro", "--model", name]), do: tune(name)
  def run(["retro", "-" <> _ | _]), do: {:error, "Try: whittle retro, or whittle retro NAME"}
  def run(["retro", name]), do: tune(name)

  def run([word | _]), do: Whittle.CLI.unknown(word)

  # Teaching it takes most of an hour, so it's only said.
  defp reteach do
    if said = Orchestrator.Teach.changed(), do: IO.puts("\n" <> said)
  end

  defp tune(name) do
    with {:ok, change, scores} <- Whittle.Retro.suggestion(name) do
      IO.puts(
        "The larger model suggests adding#{if change["more_instructions"], do: " to its instructions:\n  #{change["more_instructions"]}", else: ":"}"
      )

      for [a, b] <- change["more_examples"] || [], do: IO.puts("  Example: #{a}\n    #{b}")
      IO.puts(Whittle.Retro.said(scores))

      keep? = yes?("Keep it? [y/N] ")
      Stats.training("retro #{name}", scores: scores, kept: keep?)

      if keep?,
        do: with(:ok <- Whittle.Retro.keep(name, change), do: {:ok, "Kept. To put it back: whittle retro undo #{name}"}),
        else: {:ok, "Nothing changed."}
    end
  end

  # Trying a smaller size is only offered once it's been seen to say the same.
  defp shadowed(%{shadow: size} = p) do
    {:ok, model} = Models.get(p.model)
    IO.puts("\nTrying #{size} on what #{p.model} got right…")

    case Worker.with(fn port -> Whittle.Retro.shadow(model, size, &Whittle.Retro.tried(port, &1, &2)) end) do
      {same, of} = seen ->
        if Whittle.Retro.same_enough?(seen) do
          %{p | why: "#{size} said the same as #{model["size"]} #{same} times of #{of}."}
        else
          IO.puts("#{size} said the same #{same} times of #{of}, which isn't enough.")
          nil
        end

      _ ->
        nil
    end
  end

  defp shadowed(p), do: p

  defp ids(numbers) do
    parsed = Enum.map(numbers, &Integer.parse/1)

    if numbers != [] and Enum.all?(parsed, &match?({_, ""}, &1)),
      do: {:ok, parsed |> Enum.map(&elem(&1, 0)) |> Enum.uniq()},
      else: {:error, "Give the numbers of the requests. Try: whittle retro"}
  end

  # What retro says of requests no model took, numbered for teach, new and forget.
  defp missed do
    case Missed.groups() do
      [] ->
        "No requests missed."

      groups ->
        "Requests no model was right for\n" <>
          Enum.map_join(groups, "\n\n", &show_group/1) <>
          "\n\nTo have a model take some: whittle retro teach NAME 1 2. To drop them: whittle retro forget 1 2"
    end
  end

  # A handful of like requests is worth a model.
  defp show_group(misses) do
    lines =
      Enum.map_join(
        misses,
        "\n",
        &"#{String.pad_leading("#{&1["id"]}", 4)}  #{&1["request"]}#{if &1["count"] > 1, do: " (#{&1["count"]} times)"}"
      )

    numbers = Enum.map_join(misses, " ", & &1["id"])

    if length(misses) >= 5,
      do:
        lines <>
          "\n      These look alike. To build a model for them:\n      whittle retro new NAME #{numbers} --about \"what it's for\"",
      else: lines
  end
end
