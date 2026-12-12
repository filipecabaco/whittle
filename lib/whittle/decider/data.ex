defmodule Whittle.Decider.Data do
  @moduledoc """
  What the decider is taught from, made from the models that are installed, so
  no model is named here. For each one `Whittle.Decide.offered/0` offers:

    * the requests under `route.examples`, and those it handles (`requests`,
      with those `whittle retro teach` gave it)
    * its `examples`, where one whose command is `none` is for none

  Then what's for none: Decide's own, near misses written for each model, and
  everyday requests to a coding assistant that are for no helper (see
  `Whittle.Decider.Generate`), with the requests written for each. Each
  request is also written with a typo or two, as people type fast: a letter
  dropped, swapped or doubled, the same each time. A request said to be for
  two different ones is left out, and so is any the gate scores it on
  (`priv/router/tests.txt`, `none.txt` and `fresh.txt`).

  A quarter is held out to score it on, by a hash of the request, so a request
  and its typos are always on the same side, and stay there as more are added.
  Those `whittle retro` was told are never held out, and are taught three times.
  """
  alias Whittle.{Decide, Decider.Generate, Models}

  @instructions "Someone typed this to a coding assistant, maybe with typos. Which helper is it for?"
  @typos 2
  # What retro was told is worth most: it's what's typed here.
  @retro 3

  @doc "The question the decider is asked, offered `offered`: each name, and what it's for."
  def question(offered \\ Decide.offered()) do
    %{
      "type" => "choice",
      "instructions" => @instructions,
      "criteria" => Map.new(offered, fn {name, about, _} -> {name, about} end)
    }
  end

  @doc """
  Every request to teach or score it with, as `%{text, label, eval, retro}`:
  `label` is a name, or "none", `eval` says it's held out, and `retro` that it
  came from `whittle retro`, so it's only taught, three times over.
  """
  def items(offered \\ Decide.offered()) do
    names = Enum.map(offered, &elem(&1, 0))
    gate = gate()

    sources(offered)
    |> Enum.map(fn {text, label, retro} -> {text |> String.split() |> Enum.join(" "), label, retro} end)
    |> Enum.reject(fn {text, label, _} -> text == "" or label not in names or Generate.normal(text) in gate end)
    |> Enum.group_by(fn {text, _, _} -> String.downcase(text) end)
    |> Enum.flat_map(fn {_, same} ->
      case same |> Enum.map(&elem(&1, 1)) |> Enum.uniq() do
        [label] -> [{same |> hd() |> elem(0), label, Enum.any?(same, &elem(&1, 2))}]
        _ -> []
      end
    end)
    |> Enum.sort()
    |> Enum.flat_map(fn {text, label, retro} ->
      eval = not retro and held_out?(text)
      for t <- Enum.uniq([text | typos(text, @typos)]), do: %{text: t, label: label, eval: eval, retro: retro}
    end)
    |> Enum.uniq_by(&String.downcase(&1.text))
    |> Enum.reject(&(Generate.normal(&1.text) in gate))
  end

  @doc """
  Every request it's taught from, as `{text, label, retro}`, as each source
  says it, before any is left out: some are said twice, or for two.
  """
  def sources(offered \\ Decide.offered()) do
    said =
      for {name, _, examples} <- offered, name != "none", model = model(name) do
        pairs = for [asked, did] when is_binary(asked) and is_binary(did) <- model["examples"] || [], do: {asked, did}
        yours = Models.yours(name)

        Enum.map(examples, &{&1, name, false}) ++
          Enum.map(Models.requests(name) -- yours, &{&1, name, false}) ++
          Enum.map(yours, &{&1, name, true}) ++
          Enum.map(pairs, fn {asked, did} -> {asked, if(did == "none", do: "none", else: name), false} end)
      end

    none = for {"none", _, examples} <- offered, text <- examples, do: {text, "none", false}
    generated = for {text, label} <- Generate.rows(offered), do: {text, label, false}
    List.flatten(said) ++ none ++ generated
  end

  @doc """
  The gate's own requests, as they're compared (see `Generate.normal/1`):
  `priv/router/tests.txt`, `none.txt` and `fresh.txt`. None is ever taught.
  """
  def gate do
    fresh = for line <- lines("fresh.txt"), do: line |> String.split("\t", parts: 2) |> List.last()
    MapSet.new(lines("tests.txt") ++ lines("none.txt") ++ fresh, &Generate.normal/1)
  end

  @doc "Whether a request is held out: a quarter are, by a hash that doesn't change."
  def held_out?(text), do: rem(:binary.first(:crypto.hash(:sha256, String.downcase(text))), 4) == 0

  @doc """
  Writes `train.jsonl` and `eval.jsonl` to `dir`, rows as `laya-train` reads
  them. Says how many of each.
  """
  def write(dir, items, question) do
    {eval, train} = Enum.split_with(items, & &1.eval)
    train = Enum.flat_map(train, &List.duplicate(&1, if(&1[:retro], do: @retro, else: 1)))

    for {file, rows} <- [{"train.jsonl", train}, {"eval.jsonl", eval}] do
      Models.write(Path.join(dir, file), Enum.map(rows, &[JSON.encode!(row(&1, question)), "\n"]), private: true)
    end

    %{train: length(train), eval: length(eval)}
  end

  @doc "One row for `laya-train`."
  def row(item, question),
    do: %{"state" => item.text, "questions" => %{"helper" => question}, "expected" => %{"helper" => item.label}}

  @doc """
  `n` misspellings of `text`, each a letter dropped, swapped with the next or
  doubled. The same text always gets the same ones.
  """
  def typos(text, n) do
    letters = String.graphemes(text)
    at = for {g, i} <- Enum.with_index(letters), g =~ ~r/\A\p{L}\z/u, do: i

    if length(at) < 4 do
      []
    else
      seed = :crypto.hash(:sha256, text)
      <<a::32, b::32, c::32, _::binary>> = seed
      state = :rand.seed_s(:exsss, {a, b, c})

      {typos, _} =
        Enum.map_reduce(1..n, state, fn _, state ->
          {pick, state} = :rand.uniform_s(length(at), state)
          {how, state} = :rand.uniform_s(3, state)
          {typo(letters, Enum.at(at, pick - 1), how), state}
        end)

      typos |> Enum.reject(&(&1 == text)) |> Enum.uniq()
    end
  end

  defp typo(letters, i, 1), do: letters |> List.delete_at(i) |> Enum.join()
  defp typo(letters, i, 2) when i + 1 < length(letters), do: letters |> swap(i) |> Enum.join()
  defp typo(letters, i, _), do: letters |> List.insert_at(i, Enum.at(letters, i)) |> Enum.join()

  defp swap(letters, i) do
    {a, b} = {Enum.at(letters, i), Enum.at(letters, i + 1)}
    letters |> List.replace_at(i, b) |> List.replace_at(i + 1, a)
  end

  defp model(name) do
    case Models.find(name) do
      {:ok, m} -> m
      _ -> nil
    end
  end

  @doc "A file of requests in `priv/router`, one to a line, without its comments."
  def lines(file) do
    [Models.priv(), "router", file]
    |> Path.join()
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
  end
end
