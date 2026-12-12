defmodule Whittle.Decider.Rules do
  @moduledoc """
  `plainly` rules learned here, the user's own, never shared. While
  `whittle decider teach` runs, the model that writes requests (see
  `Whittle.Decider.Generate`) proposes rules for each model, in the format of a
  model's own `route.plainly` (see `Whittle.Plainly`), and each is checked as
  one would be.

  A rule is kept only if, on every request the gate scores on and every one
  written or taught, it says nothing that isn't that model's, and says at least
  a few of its own. `Whittle.Decide.pick/2` uses them after each model's own
  `plainly`, through the same matcher and limits.

  They're kept in `~/.whittle/decider/rules.json`, by model, with a hash of
  the model's `route`, so a model that changes drops its rules till they're
  proposed again.
  """
  alias Whittle.{Capabilities, Models, Plainly, Share}

  # It must say at least this many of the model's own requests.
  @least 3
  @most 8

  def file, do: Path.join([Models.home(), "decider", "rules.json"])

  @doc "What's kept, by model: `%{name => %{\"key\" => key, \"rules\" => rules}}`."
  def stored do
    case Models.read_json(file(), %{}) do
      %{"models" => %{} = models} -> models
      _ -> %{}
    end
  end

  defp save(models), do: Models.write_json(file(), %{"models" => models}, private: true)

  @doc "What a model's learned rules are kept under: a hash of its `route`."
  def key(model) do
    model["route"]
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  # The models rules may be learned for and used with: those whose own rules
  # would be, as `Plainly.of/1` takes them.
  defp models, do: for(m <- Models.all(), Share.agreed?(m), not Capabilities.internal?(m), do: m)

  @doc """
  The learned rules in use, as `{name, rules}`, as `Plainly.find/3` takes them:
  those of models that are there, and as they were when the rules were learned.
  """
  def of do
    stored = stored()
    # Each model is only looked at when there's something learned to use.
    models = if Enum.any?(Map.values(stored), &match?(%{"rules" => [_ | _]}, &1)), do: models(), else: []

    for m <- models,
        %{"key" => key, "rules" => [_ | _] = rules} <- [stored[m["name"]]],
        key == key(m),
        Plainly.wrong(rules) == nil,
        do: {m["name"], rules}
  end

  @doc "How many learned rules are in use, and for how many models."
  def count do
    of = of()
    {Enum.sum_by(of, &length(elem(&1, 1))), length(of)}
  end

  @doc "Forgets the learned rules: all of them, or one model's."
  def clear(name \\ nil) do
    stored = stored()

    cond do
      name == nil ->
        File.rm(file())

        {:ok,
         "Removed #{rules(Enum.sum_by(Map.values(stored), &length(&1["rules"] || [])))}. The next whittle decider teach proposes them again."}

      match?(%{"rules" => [_ | _]}, stored[name]) ->
        save(Map.delete(stored, name))

        {:ok,
         "Removed #{rules(length(stored[name]["rules"] || []))} for #{name}. The next whittle decider teach proposes them again."}

      true ->
        {:error, "There are no learned rules for #{name}."}
    end
  end

  defp rules(1), do: "1 learned rule"
  defp rules(n), do: "#{n} learned rules"

  @doc """
  Has `ask` propose rules for each model offered that has none for what it is
  now, checks every rule against `labelled`, `{text, name}` with nil for none,
  keeps those that are never wrong, and says what it did. Returns them, as
  `of/0` does. With `ask` nil, only those kept before are checked again.
  """
  def learn(offered, ask, labelled, say \\ fn _ -> :ok end) do
    names = for {name, _, _} <- offered, name != "none", do: name
    stored = stored()

    if ask, do: say.("Proposing rules for each model, and keeping those that are never wrong…")

    learned =
      for %{"name" => name} = m <- models(), name in names, reduce: %{} do
        acc ->
          key = key(m)

          # Those kept before are checked again, as what they're checked on may have changed.
          case stored[name] do
            %{"key" => ^key, "rules" => rules} when is_list(rules) ->
              Map.put(acc, name, %{"key" => key, "rules" => keep(name, rules, labelled)})

            _ when ask == nil ->
              acc

            _ ->
              case propose(m, labelled, ask) do
                {:ok, rules, rejected} ->
                  kept = keep(name, rules, labelled)

                  say.(
                    "  #{name}: kept #{rules(length(kept))} of #{length(rules) + length(rejected)} proposed" <>
                      if(rejected != [], do: " (#{length(rejected)} weren't plain words)", else: "")
                  )

                  Map.put(acc, name, %{"key" => key, "rules" => kept})

                {:error, why} ->
                  say.("  #{name}: no rules proposed (#{why})")
                  acc
              end
          end
      end

    save(learned)
    of()
  end

  @doc """
  Asks for rules for a model: `{:ok, rules, rejected}`, the rejected as
  `{rule, why}`, or `{:error, why}`.
  """
  def propose(%{"name" => name} = m, labelled, ask) do
    route = m["route"] || %{}
    own = for {text, ^name} <- labelled, do: text
    others = for {text, other} <- labelled, other != name, do: text
    pick = fn list, n -> list |> Enum.uniq() |> Enum.sort_by(&:crypto.hash(:sha256, &1)) |> Enum.take(n) end

    prompt =
      """
      A helper on a Mac called #{name}: #{route["about"] || m["about"]}.
      Requests it takes:
      #{Enum.map_join(pick.((route["examples"] || []) ++ own, 20), "\n", &"- #{&1}")}

      Requests that are NOT for it:
      #{Enum.map_join(pick.(others, 20), "\n", &"- #{&1}")}

      Write up to #{@most} rules that say a request is plainly for #{name}. Only what's certain: a rule must never say a request that isn't for it.
      """

    case ask.(instructions(), prompt, :rules) do
      {:ok, text} ->
        case parse(text) do
          {:ok, rules} ->
            {valid, rejected} = check(rules)
            {:ok, Enum.reject(Enum.uniq(valid), &(&1 in (route["plainly"] || []))), rejected}

          error ->
            error
        end

      error ->
        error
    end
  end

  defp instructions do
    """
    You write routing rules, as JSON, and nothing else. A rule is a list of groups, and every group must be said in the request. A group is a list of words or short phrases, any one of which will do. Each word or phrase is lowercase letters and digits, up to 4 words. Never a pattern. These may stand for what's found in the request: #{Enum.join(Plainly.placeholders(), ", ")} (a place, a time of day, a web address). A rule of one group has only phrases of two words or more. Up to 4 groups, and 24 words or phrases to a group.

    For example, for a helper that says the time somewhere:
    [[["what time", "time is it"], ["{place}"]], [["world clock", "my time zones"]]]

    Answer with one JSON list of rules.
    """
  end

  @doc """
  The rules in what the model said: a JSON list of rules, or an object with
  `plainly`, maybe in a code block. `{:ok, list}` or `{:error, why}`.
  """
  def parse(text) do
    decoded =
      case JSON.decode(String.trim(text)) do
        {:ok, _} = ok ->
          ok

        _ ->
          case {:binary.match(text, "["), :binary.matches(text, "]")} do
            {{at, _}, [_ | _] = ends} ->
              {last, _} = List.last(ends)
              if last > at, do: JSON.decode(binary_part(text, at, last - at + 1)), else: :error

            _ ->
              :error
          end
      end

    case decoded do
      {:ok, rules} when is_list(rules) -> {:ok, rules}
      {:ok, %{"plainly" => rules}} when is_list(rules) -> {:ok, rules}
      _ -> {:error, "it didn't answer with a list of rules"}
    end
  end

  @doc "Each rule as `Plainly.wrong/1` checks a model's: `{valid, [{rule, why}]}`."
  def check(rules) do
    {valid, rejected} = Enum.split_with(rules, &(Plainly.wrong([&1]) == nil))
    {valid, Enum.map(rejected, &{&1, Plainly.wrong([&1])})}
  end

  @doc """
  The rules for `name` that say nothing of `labelled` that isn't its own, and
  at least #{@least} of its own: those that say most of its own first, up to
  #{@most}.
  """
  def keep(name, rules, labelled) do
    labelled = Enum.uniq(labelled)

    for rule <- Enum.uniq(rules), Plainly.wrong([rule]) == nil do
      said = for {text, want} <- labelled, Plainly.match?(text, [rule]), do: want
      {rule, Enum.all?(said, &(&1 == name)), length(said)}
    end
    |> Enum.filter(fn {_, right, n} -> right and n >= @least end)
    |> Enum.sort_by(fn {_, _, n} -> -n end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.take(@most)
  end
end
