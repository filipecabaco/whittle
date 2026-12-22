defmodule Whittle.Decider do
  @moduledoc """
  What's learned, and measured, about deciding which small model a request is
  for, once the plain rules in `Whittle.Decide` haven't settled it. The medium
  model decides (`Whittle.Decide.sort/2`). This has:

    * the rules learned here (`learn/1`, `whittle rules learn`), which settle a
      request before any model is asked (see `Whittle.Decider.Rules`)
    * the requests a way of deciding is scored on (`sets/1`), and how it did on
      them (`score/4`), as `whittle orchestrator score` uses them

  Everything is kept in `~/.whittle/decider`: the rules (`rules.json`) and the
  requests written to check them (`data/generated`).
  """
  alias Whittle.{Decide, Decider.Data, Decider.Generate, Decider.Rules, Models, Preflight}

  ## Learning rules

  @doc """
  Has the model that writes requests (see `Whittle.Decider.Generate`) write them
  for models that are new or changed, and propose `plainly` rules for each (see
  `Whittle.Decider.Rules`), keeping those that are never wrong. Options, for
  tests: `:write` asks that model, as `Generate.refresh/3` does, nil for none;
  `:say` prints a line; `:ready` checks the Mac is fit for heavy work.
  """
  def learn(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    offered = Decide.offered()

    with :ok <- (length(offered) > 1 && :ok) || {:error, "There are no models to learn rules for. Add some: whittle setup"},
         :ok <- (opts[:ready] || (&ready/0)).() do
      if Keyword.has_key?(opts, :write),
        do: propose(offered, opts[:write], say),
        else: Generate.with_writer(fn ask, _ -> propose(offered, ask, say) end)

      {:ok, said()}
    end
  end

  defp propose(offered, ask, say) do
    Generate.refresh(offered, ask, say)
    Rules.learn(offered, ask, labelled(Data.items(offered), offered), say)
  end

  @doc "What `whittle rules` says."
  def said do
    case Rules.of() do
      [] ->
        "No learned rules. To have a model on this Mac propose some: whittle rules learn"

      learned ->
        "Learned rules, used after each model's own:\n" <>
          Enum.map_join(learned, "\n", fn {name, rules} -> "  #{name}: #{length(rules)}" end) <>
          "\n\nTo forget them: whittle rules remove [NAME]. To propose more: whittle rules learn"
    end
  end

  @doc "What `whittle decider` says, now there's only the medium model."
  def removed,
    do:
      "Laya and SystemOne servers were removed: the medium model decides which small model a request is for. " <>
        "Learned rules are now: whittle rules, whittle rules learn, whittle rules remove [NAME]. " <>
        "To free the disk Laya used, delete base, model and kept in #{Path.join(Models.home(), "decider")}."

  @doc """
  Every request there's an answer for, as `{text, name}` with nil for none: what
  the gate scores on, what's taught, and everything written or said for a
  model, even what was left out for being said for two. A learned rule must
  never be wrong on any of them.
  """
  def labelled(items, offered) do
    label = fn l -> if l == "none", do: nil, else: l end
    scored = for {_, rows} <- sets(items), row <- rows, do: row
    taught = for i <- items, do: {i.text, label.(i.label)}
    said = for {text, l, _} <- Data.sources(offered), do: {text, label.(l)}
    Enum.uniq(scored ++ taught ++ said)
  end

  defp ready do
    case Enum.reject(Preflight.checks(), & &1.ok) do
      [] -> :ok
      failed -> {:error, Preflight.not_started(failed)}
    end
  end

  ## Scoring

  # How `Whittle.Decide.pick/2` goes for each of `texts`, trimmed, with the
  # `learned` rules: `:asked` when it goes as far as asking a model, which then
  # settles it, or else `{:settled, name}`. So each is only picked once,
  # however many ways it's scored.
  defp outcomes(texts, learned) do
    Map.new(texts, fn text ->
      text = String.trim(text)
      {me, ref} = {self(), make_ref()}

      model =
        Decide.pick(text,
          sort: fn _ ->
            send(me, ref)
            nil
          end,
          learned: learned
        ).model

      receive do
        ^ref -> {text, :asked}
      after
        0 -> {text, {:settled, model}}
      end
    end)
  end

  defp picked(outcomes, text, sort) do
    text = String.trim(text)

    case outcomes[text] do
      :asked -> sort.(text)
      {:settled, name} -> name
    end
  end

  defp texts(rows), do: for({text, _} <- rows, uniq: true, do: String.trim(text))

  @doc """
  The requests a way of deciding is scored on, by set, as `{text, name}` with nil for none: the
  held-out ones, `priv/router/tests.txt` and `none.txt`, and the hand-written
  `fresh.txt`, of those for models that are installed.
  """
  def sets(items) do
    installed = Enum.map(Models.all(), & &1["name"])

    fresh =
      for line <- Data.lines("fresh.txt"),
          [label, text] <- [String.split(line, "\t", parts: 2)],
          label == "none" or label in installed,
          do: {text, if(label == "none", do: nil, else: label)}

    [
      {"held-out", for(i <- items, i.eval, do: {i.text, if(i.label == "none", do: nil, else: i.label)})},
      {"none", Enum.map(Data.lines("tests.txt") ++ Data.lines("none.txt"), &{&1, nil})},
      {"fresh", fresh}
    ]
  end

  @doc """
  How the whole of `Whittle.Decide.pick/2` does on each set, with `sort` and
  the `learned` rules: helpers right of those for a helper, and none right of
  those for none.
  """
  def score(sets, sort, learned \\ [], outcomes \\ nil) do
    outcomes = outcomes || outcomes(texts(for {_, rows} <- sets, row <- rows, do: row), learned)

    scored =
      for {name, rows} <- sets, into: %{} do
        got = for {text, want} <- rows, do: {want, picked(outcomes, text, sort)}

        {helpers, none} = Enum.split_with(got, fn {want, _} -> want != nil end)

        {name,
         %{
           "helpers" => [Enum.count(helpers, fn {w, g} -> w == g end), length(helpers)],
           "none" => [Enum.count(none, fn {_, g} -> g == nil end), length(none)]
         }}
      end

    total =
      for key <- ["helpers", "none"], into: %{} do
        {key, Enum.reduce(Map.values(scored), [0, 0], fn s, [r, of] -> [r + hd(s[key]), of + List.last(s[key])] end)}
      end

    Map.put(scored, "total", total)
  end
end
