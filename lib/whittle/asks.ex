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
    asked = asked |> Enum.flat_map(&said/1) |> MapSet.new()

    case clauses(request) do
      [_, _ | _] = parts -> Enum.filter(parts, &MapSet.disjoint?(MapSet.new(said(&1)), asked))
      _ -> []
    end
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
