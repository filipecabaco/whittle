defmodule Whittle.Decide do
  @moduledoc """
  Which model a request needs, and no more than it needs. From the least work
  for this Mac to the most:

    * `none`: a program settles it, such as `date` or a fixed list
    * `tiny` and `medium`: a small model
    * `large`: the larger model

  What's plain from the words is settled first, however long the request. What
  only looks alike must be short. Anything else is for the larger one, as a
  wrong answer costs more than a slow one.
  """
  alias Whittle.{Capabilities, Chain, Decider.Rules, Harness, Kit, Models, Plainly, Router}

  @groups [
    {"look-up", "Look something up on this Mac"},
    {"online", "Look something up online"},
    {"words", "Say or sort a few words"},
    {"data", "Pick apart or tidy data"},
    {"code", "Write code"}
  ]

  # Work on something being made, whatever else it mentions.
  @making ~r/\b(implement\w*|refactor\w*|debug\w*|cod(e|ing)|codebase|functions?|class(es)?|modules?|methods?|tests?|specs?|scripts?|components?|api(?!\.)|endpoints?|librar(y|ies)|packages?|schemas?|columns?|migrations?|apps?|projects?|repos?|pull requests?|prs?|yaml|dockerfile|regex|parser?|bugs?|docs?|readme|draft\w*|article|essay|story|blog|explain|fix(es|ing)?|write|build|create|add|change|rename|compare|review)\b/i

  # Work for a large one, whatever else it mentions, when there's no model to ask.
  @work ~r/\b(fix|implement|write|draft|refactor|edit|tests?|debug|explain|cod(e|ing)|files?|functions?|class|modules?|bugs?|why|should|(?<!my )review|docs?|document|readme|design|plan|change|add|create|make|update|build|install|remove|rename|compare|summari[sz]e|help|improve|how (to|do|does|can|would|could|should)|(this|the|our|my) (project|app|library|codebase)|and then|script|dockerfile|compose|yaml|manifest)\b/i

  @doc """
  What to use, as a map: `model`, or nil if it's for a larger one, what that
  `needs`, `why`, and the `source` of the answer, as `Whittle.Coordinator`
  names them. What's certain comes first: the words each model's model.json
  says leave no doubt, under `route`, `asks` and `plainly` (see
  `Whittle.Plainly`), and then the rules learned here (see
  `Whittle.Decider.Rules`), or `:learned`, as `{name, rules}`. Then, when there's
  a model to ask, one of a model's own examples said as it is needs no asking.
  Then a model is
  asked: `:sort`, such as `sort/2`. Only without it is it guessed, from what
  it's like. `:exclude` lists models not to use: whatever names one is passed
  over for what comes next. Option `:claim` is for tests.
  """
  def pick(request, opts \\ []) do
    request = String.trim(request)
    allowed = &allowed(&1, opts)

    {name, why, source} =
      cond do
        name = allowed.(asked(request)) || allowed.(own(request)) ->
          {name, "That's plainly what it asks.", :rule}

        name = allowed.(learned(request, opts)) ->
          {name, "That's plainly what it asks.", :learned}

        too_long?(request) ->
          {nil, "It's too long to be sure a small one would do.", :none}

        # With a model to ask, a model's own example, said as it is, needn't be asked about.
        name = opts[:sort] && allowed.(example(request)) ->
          {name, "That's one of its own examples.", :rule}

        asked = sorted(request, opts) ->
          case asked do
            {nil, _} -> {nil, "No small model does that.", :sorted}
            {name, source} -> {name, "A small model says that's what it's for.", source}
          end

        name = quick?(request) && allowed.((opts[:claim] || (&Kit.claim/1)).(request)) ->
          {name, "It's like what that's for.", :claim}

        request =~ @making ->
          {nil, "It looks like work for a larger one.", :none}

        true ->
          {nil, "No small model does that.", :none}
      end

    # None from the sorting model is surer than none because nothing was asked.
    sorted? = source == :sorted
    Map.merge(of(name), %{model: name, why: why, source: if(sorted?, do: :none, else: source), sorted: sorted?})
  end

  @doc """
  Whether `request` is too long, or has too much in it, such as code or an
  address, to be sure a small model would do. Then only a model's own words
  can settle it.
  """
  def too_long?(request), do: long?(request, 40) or String.contains?(request, ["@", "\n", "`"])

  @doc """
  The model a request is plainly for, from words alone, as `pick/2` settles it
  first: `{name, :rule}` from each model's own `route` (`asks` and `plainly`),
  `{name, :learned}` from the rules learned here (see `Whittle.Decider.Rules`),
  or nil. Options: `:learned`, as `pick/2` takes it, and `:exclude`.
  """
  def plainly(request, opts \\ []) do
    request = String.trim(request)

    cond do
      name = allowed(asked(request), opts) || allowed(own(request), opts) -> {name, :rule}
      name = allowed(learned(request, opts), opts) -> {name, :learned}
      true -> nil
    end
  end

  # Nil for a model that's not to be used.
  defp allowed(name, opts), do: if(name not in List.wrap(opts[:exclude]), do: name)

  # Short and plain enough that a small model may be all it needs.
  defp quick?(request) do
    length(String.split(request)) in 2..14 and String.length(request) <= 120 and not (request =~ @work)
  end

  # What the sort that was given says, as `{name, :sort}`, or nil when there's
  # none, or it couldn't be asked. A model that's not to be used is passed over, so what's like it is
  # guessed instead.
  defp sorted(request, opts) do
    said = if opts[:sort], do: {opts[:sort].(request), :sort}

    case said do
      {:unsorted, _} -> nil
      {name, _} when is_binary(name) -> if allowed(name, opts), do: said
      _ -> said
    end
  end

  # What's never for a small model. Those about a file or code need more than what's said.
  @none {"none", "anything else: questions about how something works or why, and any work on code or text",
         [
           "how do containers work",
           "why is my container slow to start",
           "what's the best timezone to store in a database",
           "make the battery icon blue",
           "why does the login page return json",
           "run the tests",
           "thanks, that's it",
           "what's a good name for this variable",
           "which emoji should the button use",
           "is our site handling time zones right"
         ]}

  @doc """
  What the sorter is offered: each model whose model.json says, under `route`,
  what it's for and some requests, and then none.
  """
  def offered do
    for(
      %{"route" => %{"about" => about, "examples" => [_ | _] = said}} = m <- Models.all(),
      usable?(m),
      do: {m["name"], about, said}
    ) ++ [@none]
  end

  @doc """
  Asks a small model that's open which of them a request is for, or nil for
  none. It must say the same twice. `:unsorted` when it couldn't be asked.
  """
  def sort(port, request) do
    offered = offered()
    # What it might be, each in turn, so the last isn't what it's likeliest to say.
    examples = for n <- 0..9, {name, _, said} <- offered, text = Enum.at(said, n), do: [text, name]

    fields = %{
      model: Models.base(%{"size" => "medium"}),
      instructions:
        "Someone's said something to #{if Whittle.Device.phone?(), do: "the assistant on their phone", else: "a coding assistant"}. Say which helper it's for, by name. Each helper only looks things up, or says a few words. People type fast, so read past typos. If it isn't plainly for one, say none.\n" <>
          Enum.map_join(offered, "\n", fn {name, about, _} -> "#{name}: #{about}" end),
      examples: examples,
      most: 12
    }

    h = %{hint: nil, check: ["listed", "agree"], tries: 0, finish: []}

    case Harness.run(h, request, Harness.asking(port, fields), names: Enum.map(offered, &elem(&1, 0))) do
      {:ok, "none", _} -> nil
      {:ok, name, _} -> name
      {:wrong, _, _, _} -> nil
      _ -> :unsorted
    end
  end

  # Words that leave no doubt: each model's own, and then those learned here.
  # Only those that say what to turn into something else (`asked/1`) may be in
  # a whole sentence.
  defp own(request), do: if(not long?(request, 40), do: Plainly.find(request, Plainly.of()))

  # One of a model's own examples of what it runs, said as it is, give or take
  # "please": no one else's, or it isn't plain.
  defp example(request) do
    said = Whittle.Own.words(request)

    case for(
           kit <- Kit.all(),
           [text, pick] <- kit["examples"] || [],
           pick != "none",
           Whittle.Own.words(text) == said,
           uniq: true,
           do: kit["name"]
         ) do
      [name] -> name
      _ -> nil
    end
  end

  defp learned(request, opts),
    do: if(not long?(request, 40), do: Plainly.find(request, Keyword.get_lazy(opts, :learned, &Rules.of/0)))

  # Something to be turned into something else, which is all in the request. The
  # words that say so are each model's own, under `asks` in its `route`.
  defp asked(request) do
    first = request |> String.split(~r/[:\n"“]/, parts: 2) |> hd()

    if String.length(request) > 4000 or long?(first, 16) or not (request =~ ~r/[:\n"“]\s*\S/) do
      nil
    else
      asks =
        for %{"route" => %{"asks" => [_ | _] = asks}} = m <- Models.all(), m["kind"] in ["text", "writer"], do: {m["name"], asks}

      cond do
        # Sorting a bug isn't working on one.
        name = choosing(first) || Enum.find_value(asks, fn {name, asks} -> Enum.any?(asks, &starts?(first, &1)) && name end) ->
          name

        # What's after it is what it's about, so it isn't about a file or code.
        first =~ @making and not (first =~ ~r/\Awrite (this|it)\b/i) ->
          nil

        true ->
          Enum.find_value(asks, fn {name, asks} -> Enum.any?(asks, &says?(first, &1)) && name end)
      end
    end
  end

  defp starts?(text, words), do: text =~ ~r/\A\W*#{Regex.escape(words)}\b/i
  defp says?(text, words), do: text =~ ~r/\b#{Regex.escape(words)}\b/i

  # A text model that only ever answers one word of a few, offered two of them to choose from.
  defp choosing(first) do
    Enum.find_value(Models.all(), fn
      %{"kind" => "text", "examples" => [_, _ | _] = examples} = m ->
        answers = examples |> Enum.map(&List.last/1) |> Enum.uniq()
        one = "\\b(#{Enum.map_join(answers, "|", &Regex.escape/1)})\\b"

        if Enum.all?(answers, &(&1 =~ ~r/\A[a-z]+\z/)) and length(answers) > 1 and
             first =~ Regex.compile!("#{one}.*(\\bor\\b|,).*#{one}", "i"),
           do: m["name"]

      _ ->
        nil
    end)
  end

  defp long?(text, most), do: length(String.split(text)) > most or (most < 41 and String.contains?(text, ["```"]))

  @doc "How much work a model is for this Mac, its group, and how it scored."
  def of(nil), do: %{needs: "large"}

  def of(name) do
    case Models.find(name) do
      {:ok, m} -> %{needs: needs(m), group: group(m)}
      _ -> %{needs: "tiny"}
    end
  end

  # What a model needs to run.
  defp needs(%{"pick" => "examples"}), do: "none"
  defp needs(%{"kind" => "chain"} = m), do: Chain.needs(m, &of(&1)[:needs])

  # A program works these out, and a model's only asked if it can't.
  # One that has a model read what the words don't settle needs that, the tiny one.
  defp needs(model),
    do: if(Capabilities.settled?(model) and Whittle.Reads.of(model) == nil, do: "none", else: model["size"] || "tiny")

  # What sort of thing a model does: as its model.json says, or else from its kind.
  defp group(%{"route" => %{"group" => group}}) when is_binary(group), do: group
  defp group(%{"kind" => "cli"}), do: "online"
  defp group(%{"kind" => "writer"}), do: "code"
  defp group(%{"kind" => "command"}), do: "code"
  defp group(%{"kind" => "chain"}), do: "data"
  defp group(_), do: "words"

  @doc "Every model that can answer, in its group, with those that need least first."
  def all do
    models = for m <- Models.all(), usable?(m), do: m

    for {group, about} <- @groups do
      list =
        for m <- models,
            group(m) == group,
            do: %{
              name: m["name"],
              about: m["about"],
              kind: m["kind"],
              needs: needs(m),
              reads: Map.has_key?(m, "reads"),
              score: score(m)
            }

      %{
        group: group,
        about: about,
        models: Enum.sort_by(list, &{Enum.find_index(~w(none tiny medium large), fn n -> n == &1.needs end), &1.name})
      }
    end
    |> Enum.reject(&(&1.models == []))
  end

  # Only those added as they were agreed to, and a chain whose steps all are.
  defp usable?(%{"kind" => "cli"} = m), do: m["name"] in Enum.map(Kit.all(), & &1["name"])
  defp usable?(m), do: Chain.offered?(m)

  defp score(%{"score" => [passed, of]}), do: "#{passed} of #{of}"
  defp score(_), do: nil

  @doc "The same, for someone to read."
  def said do
    Enum.map_join(all(), "\n\n", fn g ->
      "#{g.about}\n" <>
        Enum.map_join(g.models, "\n", fn m ->
          "  #{String.pad_trailing(m.name, 14)}#{String.pad_trailing(needed(m), 14)}#{m.about}#{if m.score, do: " (#{m.score} right)"}" <>
            reader(m.name)
        end)
    end)
  end

  # What `whittle train` taught it to read, if anything.
  defp reader(name) do
    with {:ok, model} <- Models.find(name),
         said when is_binary(said) <- Whittle.Reads.Adapter.said(model),
         do: "\n" <> String.duplicate(" ", 30) <> said,
         else: (_ -> "")
  end

  # A chain is other models in turn, so it's that, whatever they need.
  defp needed(%{kind: "chain"}), do: "chain"
  defp needed(%{needs: "none"}), do: "no model"
  defp needed(%{needs: size}), do: "#{size} model"

  @doc """
  The one that says a few words, if any would: a guess from what the request is
  like, for `Whittle.Coordinator` to fall back on.
  """
  def words(request) do
    {name, _} = Router.pick(Router.build(), request)
    name
  end
end
