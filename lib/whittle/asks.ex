defmodule Whittle.Asks do
  @moduledoc """
  What else a request asks, past the part the model decided on takes, so a
  request that needs two specialists isn't settled by one of them, and the
  other half dropped.

  It's conservative, and the same for every model: the request (up to any
  `: `, new line or quote, after which it's what's worked on) is split into
  parts on `;`, `and`, `also`, `plus`, and a `?` with more after it. Only with
  two parts or more is anything left. A part is the chosen model's when one of
  its own rules, or rules learned here, matches it (see `Whittle.Plainly`). A
  part asks something when it starts with a question word ("what", "how",
  "is", "are", "any"…, past an "also" or "please"), or another model's rule
  matches it. What's left is each part that asks something and isn't the
  chosen model's. When none of the parts is the chosen model's, as when the
  decider or sorting model chose it, the first that asks something is taken
  to be.

  So "what time is it in tokyo and how much battery is left" leaves "how much
  battery is left", while "time in tokyo and london" and "remind me at 9 to
  call mum and buy milk" leave nothing.
  """
  alias Whittle.{Decider.Rules, Plainly}

  @split ~r/\s*(?:;|\band\b|\balso\b|\bplus\b|\?(?=\s*\S))[\s,]*/iu
  @joined ~r/;|\band\b|\balso\b|\bplus\b|\?\s*\S/iu
  @filler ~r/\A(?:(?:and|also|plus|then|so|oh|btw|please|pls)\b[\s,]*)+/iu
  @question ~r/\A(?:what|whats|when|where|which|who|whom|whose|why|how|is|isn't|isnt|are|aren't|arent|am|do|does|did|can|could|will|would|should|shall|has|have|was|were|any)\b/iu

  @doc """
  The parts of `request` that ask something `model` doesn't take, as they
  were said, or `[]`. `opts`: `:learned`, the rules learned here, as
  `{name, rules}`, and `:rules`, every model's own, for tests.
  """
  def also(request, model, opts \\ [])
  def also(_, nil, _), do: []

  def also(request, model, opts) do
    text = asked(request)

    # Most requests are one thing, and are settled without reading further.
    if text =~ @joined do
      rest(clauses(text), model, opts)
    else
      []
    end
  end

  defp rest(clauses, _, _) when length(clauses) < 2, do: []

  defp rest(clauses, model, opts) do
    rules = Keyword.get_lazy(opts, :rules, &Plainly.of/0) ++ Keyword.get_lazy(opts, :learned, &learned/0)
    mine = for {^model, r} <- rules, rule <- r, do: rule
    others = for {name, r} <- rules, name != model, do: r

    own = Enum.filter(clauses, &(mine != [] and Plainly.match?(&1, mine, work: false)))
    asking = Enum.filter(clauses, &(&1 in own or question?(&1) or Enum.any?(others, fn r -> Plainly.match?(&1, r) end)))
    own = if own == [], do: Enum.take(asking, 1), else: own
    asking -- own
  end

  defp learned do
    Rules.of()
  rescue
    _ -> []
  end

  @doc "The request split into its parts, each trimmed, without the words that joined them."
  def clauses(request) do
    request
    |> String.split(@split, trim: true)
    |> Enum.map(&(&1 |> String.replace(@filler, "") |> String.trim() |> String.trim_trailing("?") |> String.trim()))
    |> Enum.reject(&(&1 == ""))
  end

  # Up to what's worked on, as in "rewrite in plain words: this and that".
  defp asked(request), do: request |> String.split(~r/:\s|\n|["“]/u, parts: 2) |> hd() |> String.trim()

  @doc "Whether a part asks something: it starts with a question word."
  def question?(part), do: String.replace(part, @filler, "") =~ @question

  @plain ~w(the a an and also plus then what whats when where which who whom whose why how is isnt are arent am
            do does did can could will would should shall has have was were any it its i me my mine you your
            we our us they them this that these those there here in on at to of for from with by about or
            right now just please pls tell show give let know much many some still)

  @doc """
  The parts of `request` none of `asked` answered: when it's two parts or
  more, each that shares no word that matters with anything a specialist was
  asked. `[]` when it's one part.
  """
  def unanswered(request, asked) do
    case parts(request, asked) do
      [_, _ | _] = parts -> for {part, []} <- parts, do: part
      _ -> []
    end
  end

  @doc """
  Each part of `request`, in order, with the indexes of what was `asked`
  that answer it, as `[{part, [index]}]`: those that share a word that
  matters with it. A request of one part is answered by everything asked.
  When the parts nothing shares a word with are as many as what was asked
  that shares a word with no part, they're paired in order, as a specialist
  is asked in its own words, which needn't be the person's ("how much
  battery is left" for "is my laptop going to die soon").
  """
  def parts(request, asked) do
    indexes = Enum.to_list(0..(length(asked) - 1)//1)

    case pieces(request) do
      [_, _ | _] = parts ->
        words = Enum.map(asked, &MapSet.new(said(&1)))

        shared =
          for p <- parts, w = MapSet.new(said(p)), do: for({a, i} <- Enum.zip(words, indexes), not MapSet.disjoint?(w, a), do: i)

        free = indexes -- List.flatten(shared)
        none = for {[], at} <- Enum.with_index(shared), do: at

        shared =
          if free != [] and length(free) == length(none),
            do: Enum.reduce(Enum.zip(none, free), shared, fn {at, i}, s -> List.replace_at(s, at, [i]) end),
            else: shared

        Enum.zip(parts, shared)

      [part] ->
        [{part, indexes}]

      [] ->
        [{String.trim(request), indexes}]
    end
  end

  # Finer than `clauses/1`, for saying what answered what: a part is split
  # again where a comma is followed by another question, as in "what time is
  # it in lisbon, how much battery do I have".
  defp pieces(request) do
    request
    |> clauses()
    |> Enum.flat_map(&String.split(&1, ~r/\s*,\s*(?=(?:what|whats|what's|how|is|are|any|which|when|where|who|do|does|can)\b)/iu))
    |> Enum.map(&(&1 |> String.trim() |> String.trim_trailing(",") |> String.trim_trailing("?") |> String.trim()))
    |> Enum.reject(&(&1 == ""))
  end

  # Asking for more than facts: writing, reasoning, advice, or a judgement on a
  # fact, such as whether it's late somewhere.
  @judgement ~r/\b(?:should|shall|why|explain\w*|compar\w+|write|writing|rewrite|rewriting|draft\w*|suggest\w*|recommend\w*|outline|summar\w+|sum (?:it |them |this |that )?up|advi[cs]e\w*|opinion|mean|means|meaning|how (?:do|can|could|should|would) (?:i|we|you)|how to|fix|plan|ideas?|worth|better|best|pros and cons|come up with|generat\w*|titles?|headings?|slogans?|taglines?|captions?|catchy|poem|essay|email|letter)\b|\bis it\b[^,;?.]*\b(?:late|early|night|morning|evening|bedtime)\b|\b(?:awake|asleep)\b/iu

  @doc """
  Whether `request` asks for more than what specialists found: something
  written, explained, compared or advised, or a judgement on a fact, such as
  "is it late in tokyo" or "is anyone awake in sydney". It's conservative:
  what it's unsure of counts, and is left to a model.
  """
  def judgement?(request), do: to_string(request) =~ @judgement

  @sum ~r/\b(?:how long|how many (?:hours|days|minutes|weeks|months|years|times|more)|how much (?:each|per|left|more|in all|altogether|in total)|each pay|split|per (?:hour|day|person|week|month)|an hour|a day|altogether|in total)\b/iu

  @doc """
  Whether `request` asks for a number worked out from others, such as how
  long a battery lasts at 10% an hour, which only a sum answers: what a
  specialist found, such as the battery's charge, isn't the answer on its
  own. It needs a number said, and words that ask for one worked out.
  """
  def sum?(request) do
    text = to_string(request)
    # A time of day, such as 9am, isn't a number to work with.
    numbers = Regex.replace(~r/\b\d{1,2}(?::\d\d)?\s*(?:am|pm)\b|\b\d{1,2}:\d\d\b/iu, text, " ")
    numbers =~ ~r/\d/ and text =~ @sum
  end

  # The words that matter.
  defp said(text) do
    words = Regex.scan(~r/[\p{L}\p{N}]+/u, String.downcase(String.replace(to_string(text), ["'", "’"], ""))) |> List.flatten()
    Enum.reject(words, &(&1 in @plain or String.length(&1) < 3))
  end

  @doc """
  What the person's told when only part of what they asked was answered,
  and the orchestrator, which would ask the rest, is off. Nil when nothing
  was left.
  """
  def note([]), do: nil
  def note(nil), do: nil

  def note(also) do
    parts = Enum.map_join(also, "; ", &~s("#{&1}"))

    "Whittle only answered part of that. Not answered: #{parts}. Ask it on its own, " <>
      "or have Whittle ask several specialists at once: whittle orchestrator on"
  end
end
