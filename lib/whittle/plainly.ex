defmodule Whittle.Plainly do
  @moduledoc """
  Words that leave no doubt which model a request is for. They're each model's
  own, in its model.json under `route`, `plainly`, so a model that's added takes
  part as Whittle's own never could:

      "plainly": [[["what time", "time is it"], ["{place}"]]]

  That's a list of rules. A rule is a list of groups, and every group must be
  said. A group is a list of words or short phrases, any one of which will do.
  A word of five letters or more may be off by one letter, as people type fast,
  and a phrase is matched word by word.

  It's never a pattern, as a shared model isn't trusted. What words can't say is
  one of a few things Whittle finds itself, named in braces: `{place}`, a place
  Whittle's clock knows, `{time}`, a time of day such as 3pm, `{address}`, a
  web address, and `{sum}`, a sum or unit conversion that Whittle's calculator
  reads whole, such as 17*23, 15% of 80 or 5 miles to km (see
  `Whittle.Calc.read/1`). Its words don't count, so they can't be what's said.
  `{again}` is a request that opens with how often and then says what to do,
  such as "every weekday at 9 summarise the news". What it does then is another
  model's work, so one that's plainly for it is for no other, whatever else it says.

  Work on code or text is never plain, so whatever else is said that sounds like
  it settles nothing.
  """
  alias Whittle.{Calc, Capabilities, Clock, Curl, Jobs, Models, Share}

  @placeholders ~w({place} {time} {address} {sum} {again})
  @most_rules 8
  @most_groups 4
  @most_said 24
  @most_words 4

  # Work for a larger one, whatever else it says.
  @work [
    "implement",
    "refactor",
    "debug",
    "code",
    "coding",
    "codebase",
    "function",
    "functions",
    "class",
    "classes",
    "module",
    "modules",
    "method",
    "methods",
    "test",
    "tests",
    "spec",
    "specs",
    "script",
    "scripts",
    "component",
    "components",
    "api",
    "endpoint",
    "endpoints",
    "library",
    "libraries",
    "package",
    "packages",
    "schema",
    "column",
    "columns",
    "migration",
    "app",
    "apps",
    "project",
    "repo",
    "pull request",
    "pr",
    "prs",
    "yaml",
    "dockerfile",
    "regex",
    "parser",
    "bug",
    "bugs",
    "doc",
    "docs",
    "readme",
    "draft",
    "article",
    "essay",
    "story",
    "blog",
    "explain",
    "fix",
    "write",
    "build",
    "create",
    "add",
    "change",
    "rename",
    "compare",
    "review",
    "configure",
    "install",
    "set up",
    "tutorial",
    "how does",
    "how do",
    "how to"
  ]

  @doc "Why a model's `plainly` can't be used, or nil."
  def wrong(rules) do
    cond do
      not (is_list(rules) and length(rules) in 1..@most_rules) ->
        "has route plainly that isn't a list of up to #{@most_rules} rules"

      not Enum.all?(rules, &(is_list(&1) and length(&1) in 1..@most_groups)) ->
        "has a plainly rule that isn't a list of up to #{@most_groups} groups of words"

      not Enum.all?(rules, fn rule -> Enum.all?(rule, &(is_list(&1) and length(&1) in 1..@most_said)) end) ->
        "has a plainly group that isn't a list of up to #{@most_said} words or phrases"

      bad = Enum.find(for(rule <- rules, group <- rule, said <- group, do: said), &(not said?(&1))) ->
        if is_binary(bad) and String.starts_with?(bad, "{"),
          do: "has a plainly rule with #{inspect(bad)}, which Whittle doesn't know. It knows: #{Enum.join(@placeholders, ", ")}",
          else: "has a plainly rule with #{inspect(bad)}, which isn't a few plain words"

      Enum.any?(rules, &loose?/1) ->
        "has a plainly rule of one group with a single word in it. Say two groups, or phrases of two words or more"

      true ->
        nil
    end
  end

  defp said?(said) when said in @placeholders, do: true

  defp said?(said),
    do:
      is_binary(said) and String.length(said) <= 40 and said =~ ~r/\A[a-z0-9]+(['-][a-z0-9]+)*( [a-z0-9]+(['-][a-z0-9]+)*){0,3}\z/ and
        length(words(said)) <= @most_words

  # One word alone, or one thing found, says too little.
  # How often, and what to do, are two things.
  defp loose?([["{again}"]]), do: false
  defp loose?([group]), do: Enum.any?(group, &(&1 in @placeholders or length(words(&1)) < 2))
  defp loose?(_), do: false

  @doc """
  The one model of `models` that a request is plainly for, or nil, as when it's
  none or more than one. Each is `{name, rules}`. With `work: false`, sounding
  like work doesn't stop it.
  """
  def find(request, models, opts \\ []) do
    said = heard(request)

    plain = for {name, rules} <- models, rule <- rules, rule?(rule, said, opts), do: {name, again?(rule)}
    first = if Enum.any?(plain, &elem(&1, 1)), do: Enum.filter(plain, &elem(&1, 1)), else: plain

    case first |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      [name] -> name
      _ -> nil
    end
  end

  @doc "The one model whose rules say `{again}`, for a request that opens with how often, or nil."
  def again(request, models), do: find(request, for({name, rules} <- models, do: {name, Enum.filter(rules, &again?/1)}))

  @doc "Whether a request says all of one of these rules."
  def match?(request, rules, opts \\ []), do: Enum.any?(rules, &rule?(&1, heard(request), opts))

  # What's said, as words, without its address, and what Whittle finds in it.
  defp heard(request) do
    address = Curl.address(request)
    text = if address, do: Curl.without(request), else: request
    %{words: words(text), request: request, address: address != nil}
  end

  defp rule?(rule, said, opts) do
    case Enum.reduce_while(rule, MapSet.new(), fn group, used ->
           case group(group, said) do
             nil -> {:halt, nil}
             at -> {:cont, MapSet.union(used, at)}
           end
         end) do
      nil -> false
      used -> opts[:work] == false or again?(rule) or not work?(said.words, used, rule)
    end
  end

  defp again?(rule), do: ["{again}"] in rule

  # Where in the words one of the group is said, or nil.
  defp group(group, said), do: Enum.find_value(group, &at(&1, said))

  defp at("{place}", said), do: if(Clock.places(said.request) != [], do: MapSet.new())
  defp at("{time}", said), do: if(Clock.time?(said.request), do: MapSet.new())
  defp at("{address}", said), do: if(said.address, do: MapSet.new())
  defp at("{again}", said), do: if(Jobs.again?(said.request), do: MapSet.new())
  defp at("{sum}", said), do: if(Calc.sum?(said.request), do: MapSet.new())

  defp at(phrase, said) do
    case find_phrase(words(phrase), said.words) do
      nil -> nil
      {from, n} -> MapSet.new(from..(from + n - 1))
    end
  end

  # Where a phrase starts, word by word, and how many words it is.
  defp find_phrase(phrase, words) do
    n = length(phrase)

    words
    |> Enum.chunk_every(n, 1, :discard)
    |> Enum.find_index(fn some -> Enum.zip(phrase, some) |> Enum.all?(fn {want, got} -> near?(want, got) end) end)
    |> case do
      nil -> nil
      i -> {i, n}
    end
  end

  # Work said anywhere the rule's own words aren't. A word of the rule's is never
  # taken for a typo of work, as charge isn't change.
  defp work?(words, used, rule) do
    own = for group <- rule, said <- group, w <- words(said), into: MapSet.new(), do: w
    rest = for {w, i} <- Enum.with_index(words), i not in used, w not in own, do: w
    Enum.any?(@work, &(find_phrase(words(&1), rest) != nil))
  end

  @doc "Whether a word is what's wanted, or a typo of it, when it's long enough for one to be plain."
  def near?(want, got) when want == got, do: true

  def near?(want, got),
    do: String.length(want) >= 5 and abs(String.length(want) - String.length(got)) <= 1 and edits(want, got) <= 1

  # How many letters are added, dropped, changed or swapped to make one from the other.
  defp edits(a, b) do
    a = String.graphemes(a)
    b = String.graphemes(b)

    cond do
      length(a) == length(b) ->
        case for({x, y} <- Enum.zip(a, b), x != y, do: {x, y}) do
          [] -> 0
          [_] -> 1
          [{x, y}, {y, x}] -> if swapped?(a, b), do: 1, else: 2
          _ -> 2
        end

      length(a) > length(b) ->
        if dropped?(a, b), do: 1, else: 2

      true ->
        if dropped?(b, a), do: 1, else: 2
    end
  end

  # Two letters side by side, the other way round.
  defp swapped?([x, y | rest], [y, x | rest]), do: true
  defp swapped?([x | a], [x | b]), do: swapped?(a, b)
  defp swapped?(_, _), do: false

  # The longer with one letter more.
  defp dropped?([_ | rest], rest), do: true
  defp dropped?([x | a], [x | b]), do: dropped?(a, b)
  defp dropped?(_, _), do: false

  defp words(text) do
    text
    |> String.downcase()
    |> String.replace(["'", "’"], "")
    |> then(&Regex.scan(~r/[\p{L}\p{N}]+/u, &1))
    |> List.flatten()
  end

  @doc """
  The rules of these models, as `{name, rules}`, or else of each that's been
  added and is as it was when agreed to. Those only Whittle asks have none.
  """
  def of(models \\ nil) do
    models = models || Enum.filter(Models.all(), &Share.agreed?/1)

    for %{"name" => name, "route" => %{"plainly" => [_ | _] = rules}} = m <- models,
        not Capabilities.internal?(m),
        do: {name, rules}
  end

  @doc "What a model takes without a model being asked, for someone to check, or nil."
  def said(%{"route" => %{"plainly" => [_ | _] = rules}}) do
    "Takes, without asking a model, what says " <>
      Enum.map_join(rules, "; or ", fn rule ->
        Enum.map_join(rule, " and ", fn group -> Enum.map_join(Enum.take(group, 3), " or ", &shown/1) <> more(group) end)
      end) <> "."
  end

  def said(_), do: nil

  defp shown("{place}"), do: "a place"
  defp shown("{time}"), do: "a time"
  defp shown("{address}"), do: "a web address"
  defp shown("{sum}"), do: "a sum or a conversion"
  defp shown("{again}"), do: "how often, and then what to do"
  defp shown(said), do: inspect(said)

  defp more(group) when length(group) > 3, do: " (or #{length(group) - 3} more)"
  defp more(_), do: ""

  @doc "The placeholders a rule can name."
  def placeholders, do: @placeholders
end
