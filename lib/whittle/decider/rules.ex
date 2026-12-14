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
                  {kept, wrong} = judge(name, rules, labelled)
                  say.("  #{name}: kept #{rules(length(kept))} of #{length(rules) + length(rejected)} proposed")
                  for {rule, why} <- rejected ++ wrong, do: say.("    rejected #{shown(rule)}: #{why}")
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

  defp shown(rule) do
    text = if is_binary(rule), do: inspect(rule), else: JSON.encode!(rule)
    if String.length(text) > 100, do: String.slice(text, 0, 99) <> "…", else: text
  end

  @doc """
  Asks for rules for a model: `{:ok, rules, rejected}`, the rejected as
  `{rule, why}`, or `{:error, why}`. A rule that isn't plain words is left out,
  not the whole answer.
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
      Answer with only the JSON list of rules, as in the example.
      """

    with {:ok, text} <- ask.(instructions(), prompt, :rules),
         {:ok, rules} <- parse(text) do
      {valid, rejected} = check(rules)
      own_rules = route["plainly"] || []
      {:ok, Enum.reject(Enum.uniq(valid), &(&1 in own_rules)), rejected}
    end
  end

  # Every rule here passes `Plainly.wrong/1`, as the test checks.
  @example ~s([[["what time", "time is it"], ["{place}"]], [["world clock", "my time zones"]]])

  @doc "The example of an answer the writer is shown: rules `Whittle.Plainly` accepts."
  def example, do: @example

  defp instructions do
    """
    You write routing rules, as JSON, and nothing else.

    The answer is one JSON list of rules. A rule is a list of groups, and every group must be said in the request. A group is a list of words or short phrases, any one of which will do. For a helper that says the time somewhere, this answer is right, exactly as it is written:
    #{@example}
    The first rule says "what time" or "time is it", and a place. The second says "world clock" or "my time zones".

    Each word or phrase:
    - is lowercase letters and digits, with spaces between words, and up to 4 words. An apostrophe or hyphen only inside a word, as in "what's" or "wi-fi".
    - is never a pattern: no . * ? | ( ) \\ or other symbols.
    - may instead be one of these, which stand for what's found in the request: #{Enum.join(Plainly.placeholders(), ", ")} (a place, a time of day, a web address, a sum or unit conversion). No others.

    A rule of only one group has only phrases of two words or more, and no placeholder. Up to #{@most} rules, up to 4 groups to a rule, and up to 24 words or phrases to a group.

    These are wrong, and would be thrown away:
    [[["What time"], ["{place}"]]]  (capital letters)
    [[["time.*"], ["{place}"]]]  (a pattern)
    [[["clock"]]]  (one group with a single word)
    [[["weather"], ["{city}"]]]  ({city} isn't one of the placeholders)

    Answer with the JSON list only: no words before or after it, and no code block.
    """
  end

  @doc """
  The rules in what the model said, read leniently: the whole answer as JSON (a
  list of rules, or an object with `plainly` or `rules`), or else the first JSON
  list in it, even in a code block, after its thinking, or cut short, when the
  rules in it that are whole are taken. A single rule on its own is taken as a
  list of one. Words are lowercased and trimmed. Anything in the list that
  isn't JSON is kept, as text, for `check/1` to reject. `{:ok, list}` or
  `{:error, why}`.
  """
  def parse(text) do
    # What it thought before it answered isn't the answer.
    text = text |> String.split("</think>") |> List.last() |> String.replace(~r/<think>.*\z/s, "")

    found =
      case JSON.decode(String.trim(text)) do
        {:ok, list} when is_list(list) -> list
        {:ok, %{"plainly" => list}} when is_list(list) -> list
        {:ok, %{"rules" => list}} when is_list(list) -> list
        _ -> first_list(text)
      end

    case found do
      list when is_list(list) ->
        list = if list != [] and Enum.all?(list, &group?/1), do: [list], else: list
        {:ok, Enum.map(list, &tidy/1)}

      _ ->
        said = text |> String.trim() |> String.slice(0, 80)
        {:error, "it didn't answer with a list of rules (it said: #{inspect(said)})"}
    end
  end

  defp group?(group), do: is_list(group) and group != [] and Enum.all?(group, &is_binary/1)

  # Case and spaces don't change what's matched, so they're tidied, not rejected.
  defp tidy(list) when is_list(list), do: Enum.map(list, &tidy/1)

  defp tidy(said) when is_binary(said) do
    said
    |> String.downcase()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.trim_trailing(".")
    |> String.trim_trailing("?")
    |> String.trim_trailing("!")
    |> String.trim_trailing(",")
  end

  defp tidy(other), do: other

  # The first JSON list in `text` that has a list in it, as far as it goes: what
  # in it is whole, each as it decodes, or as text when it doesn't.
  defp first_list(text) do
    text
    |> :binary.matches("[")
    |> Enum.find_value(fn {at, _} ->
      list = elements(binary_part(text, at + 1, byte_size(text) - at - 1), 0, false, "", [])
      if Enum.any?(list, &is_list/1), do: list
    end)
  end

  # Reads a list's elements: how deep it is, whether in a string, the element so far, and those done.
  defp elements(<<>>, _, _, _, done), do: Enum.reverse(done)

  defp elements(<<?\\, c, rest::binary>>, depth, true, el, done), do: elements(rest, depth, true, <<el::binary, ?\\, c>>, done)
  defp elements(<<?", rest::binary>>, depth, string, el, done), do: elements(rest, depth, not string, el <> "\"", done)
  defp elements(<<c, rest::binary>>, depth, true, el, done), do: elements(rest, depth, true, <<el::binary, c>>, done)

  defp elements(<<c, rest::binary>>, 0, false, el, done) when c in [?,, ?]] do
    done = if String.trim(el) == "", do: done, else: [decoded(el) | done]
    if c == ?], do: Enum.reverse(done), else: elements(rest, 0, false, "", done)
  end

  defp elements(<<c, rest::binary>>, depth, false, el, done) when c in [?[, ?{],
    do: elements(rest, depth + 1, false, <<el::binary, c>>, done)

  defp elements(<<c, rest::binary>>, depth, false, el, done) when c in [?], ?}],
    do: elements(rest, depth - 1, false, <<el::binary, c>>, done)

  defp elements(<<c, rest::binary>>, depth, false, el, done), do: elements(rest, depth, false, <<el::binary, c>>, done)

  defp decoded(el) do
    case JSON.decode(String.trim(el)) do
      {:ok, value} -> value
      _ -> String.trim(el)
    end
  end

  @doc "Each rule as `Plainly.wrong/1` checks a model's: `{valid, [{rule, why}]}`."
  def check(rules) do
    {valid, rejected} = Enum.split_with(rules, &(Plainly.wrong([&1]) == nil))
    {valid, Enum.map(rejected, &{&1, why(&1)})}
  end

  defp why(rule) do
    if is_list(rule),
      do: Plainly.wrong([rule]) |> String.replace_prefix("has a ", "") |> String.replace_prefix("has ", ""),
      else: "isn't a list of groups of words"
  end

  @doc """
  The rules for `name` that say nothing of `labelled` that isn't its own, and
  at least #{@least} of its own: those that say most of its own first, up to
  #{@most}.
  """
  def keep(name, rules, labelled), do: elem(judge(name, rules, labelled), 0)

  @doc "As `keep/3`, with those left out and why: `{kept, [{rule, why}]}`."
  def judge(name, rules, labelled) do
    labelled = Enum.uniq(labelled)

    {right, wrong} =
      for rule <- Enum.uniq(rules), Plainly.wrong([rule]) == nil do
        said = for {text, want} <- labelled, Plainly.match?(text, [rule]), do: {text, want}
        theirs = for {text, want} <- said, want != name, do: text
        own = length(said) - length(theirs)

        cond do
          theirs != [] -> {:wrong, rule, "says #{length(theirs)} not for #{name}, such as #{inspect(hd(theirs))}"}
          own < @least -> {:wrong, rule, "says only #{own} of #{name}'s own, fewer than #{@least}"}
          true -> {:right, rule, own}
        end
      end
      |> Enum.split_with(&(elem(&1, 0) == :right))

    {kept, extra} = right |> Enum.sort_by(fn {_, _, n} -> -n end) |> Enum.map(&elem(&1, 1)) |> Enum.split(@most)
    {kept, Enum.map(wrong, fn {_, rule, why} -> {rule, why} end) ++ Enum.map(extra, &{&1, "more than #{@most} were right"})}
  end
end
