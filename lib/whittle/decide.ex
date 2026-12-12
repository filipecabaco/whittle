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
  alias Whittle.{Clock, Harness, Kit, Models, Router}

  @groups [
    {"look-up", "Look something up on this Mac"},
    {"online", "Look something up online"},
    {"words", "Say or sort a few words"},
    {"data", "Pick apart or tidy data"},
    {"code", "Write code"}
  ]
  # A program works these out, and a model's only asked if it can't.
  @programs ~w(timezone curl schedule)
  @here ~w(mac bluetooth docker k8s timezone schedule git)
  @data ~w(jq to-json leak-guard)

  # Work on something being made, whatever else it mentions.
  @making ~r/\b(implement\w*|refactor\w*|debug\w*|cod(e|ing)|codebase|functions?|class(es)?|modules?|methods?|tests?|specs?|scripts?|components?|api(?!\.)|endpoints?|librar(y|ies)|packages?|schemas?|columns?|migrations?|apps?|projects?|repos?|pull requests?|prs?|yaml|dockerfile|regex|parser?|bugs?|docs?|readme|draft\w*|article|essay|story|blog|explain|fix(es|ing)?|write|build|create|add|change|rename|compare|review)\b/i

  @one_line ~r/\A.{0,20}\b(jq|curl) (command|one-liner|filter|for|to|that)\b/i
  @charge ~r/\b(batter(y|ies)|charged?|charging)\b/i
  @device ~r/\b(mouse|keyboard|trackpad|airpods?|headphones|headset|earbuds)\b/i
  @languages ~w(elixir rust typescript sql react)

  @doc """
  What to use, as a map: `model`, or nil if it's for a larger one, what that
  `needs`, and `why`. Options: `:sort`, for asking a model about one that isn't
  plain, such as `sort/2`, and `:claim`, for tests.
  """
  def pick(request, opts \\ []) do
    request = String.trim(request)
    claim = opts[:claim] || (&Kit.claim/1)

    {name, why} =
      cond do
        name = plainly(request) ->
          {name, "That's plainly what it asks."}

        long?(request, 40) or String.contains?(request, ["@", "\n", "`"]) ->
          {nil, "It's too long to be sure a small one would do."}

        name = quick?(request) && claim.(request) ->
          {name, "It's like what that's for."}

        request =~ @making ->
          {nil, "It looks like work for a larger one."}

        name = opts[:sort] && opts[:sort].(request) ->
          {name, "A small model says that's what it's for."}

        true ->
          {nil, "No small model does that."}
      end

    Map.merge(of(name), %{model: name, why: why})
  end

  defp quick?(request), do: Whittle.Desk.quick?(request)

  # It's offered these. Those about a file or code need more than what's said.
  @offered [
    {"timezone", "the time now, here or somewhere else, a time in another place, or when people in different places could meet",
     ["what's the hour in oslo right now", "would 8 in the morning in lima be too early for a chat", "waht tiem is it"]},
    {"mac", "this computer itself: battery, speed, what's using it, disk space, ports in use, VPN, sound, screen, sleep",
     ["is my laptop nearly out of juice", "who's hogging port 8080", "what's making the fan spin"]},
    {"bluetooth", "headphones, mouse and other Bluetooth devices, and their battery",
     ["are my airpods connected", "how charged is my keyboard"]},
    {"docker", "containers and images running on this computer", ["is the redis container up"]},
    {"k8s", "pods, deployments and events in the local cluster", ["any pods crashing"]},
    {"curl", "looking at a website: is it up, its headers, when its certificate ends", ["is example.org reachable"]},
    {"schedule", "reminders", ["nudge me about lunch at noon"]},
    {"emoji", "showing something as emoji", ["sum up my holiday in emoji"]},
    {"namer", "ideas for what to call a project", ["what could I call my weather thing"]},
    {"none", "anything else: questions about how something works or why, and any work on code or text",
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
  ]

  @doc """
  Asks a small model that's open which of them a request is for, or nil. It must
  say the same twice.
  """
  def sort(port, request) do
    here = Enum.map(Models.all(), & &1["name"])
    offered = Enum.filter(@offered, fn {name, _, _} -> name == "none" or name in here end)
    # What it might be, each in turn, so the last isn't what it's likeliest to say.
    examples = for n <- 0..9, {name, _, said} <- offered, text = Enum.at(said, n), do: [text, name]

    fields = %{
      model: Models.base(%{"size" => "medium"}),
      instructions:
        "Someone's said something to a coding assistant. Say which helper it's for, by name. Each helper only looks things up, or says a few words. People type fast, so read past typos. If it isn't plainly for one, say none.\n" <>
          Enum.map_join(offered, "\n", fn {name, about, _} -> "#{name}: #{about}" end),
      examples: examples,
      most: 12
    }

    h = %{hint: nil, check: ["listed", "agree"], tries: 0, finish: []}

    case Harness.run(h, request, Harness.asking(port, fields), names: Enum.map(offered, &elem(&1, 0))) do
      {:ok, "none", _} -> nil
      {:ok, name, _} -> name
      _ -> nil
    end
  end

  # Words that leave no doubt. These may be in a whole sentence.
  defp plainly(request) do
    cond do
      name = asked(request) -> name
      long?(request, 40) -> nil
      request =~ @one_line -> "shell-helper"
      request =~ @making -> nil
      request =~ @charge and request =~ @device -> "bluetooth"
      Clock.plainly?(request) -> "timezone"
      true -> nil
    end
  end

  # Something to be turned into something else, which is all in the request.
  defp asked(request) do
    first = request |> String.split(~r/[:\n"“]/, parts: 2) |> hd()

    cond do
      String.length(request) > 4000 or long?(first, 16) or not (request =~ ~r/[:\n"“]\s*\S/) ->
        nil

      # Sorting a bug isn't working on one.
      first =~ ~r/\b(bug|feature|question|thanks)\b.*(\bor\b|,).*\b(bug|feature|question|thanks)\b/i or
          first =~ ~r/\A\W*triage\b/i ->
        "triage"

      # What's after it is what it's about, so it isn't about a file or code.
      first =~ @making and not (first =~ ~r/\Awrite (this|it)\b/i) ->
        nil

      first =~ ~r/\b(plain (words|english|language)|simpler words|less jargon|without (the )?jargon)\b/i ->
        "plain"

      first =~ ~r/\b(to|into|as|in|give me|valid|make (this|it|that)) (a )?json\b/i ->
        "to-json"

      true ->
        nil
    end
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
  defp needs(%{"name" => name}) when name in @programs, do: "none"
  defp needs(%{"pick" => "examples"}), do: "none"
  defp needs(model), do: model["size"] || "tiny"

  # What sort of thing a model does.
  defp group(%{"name" => name}) when name in @data, do: "data"
  defp group(%{"name" => name}) when name in @languages, do: "code"
  defp group(%{"name" => name}) when name in @here, do: "look-up"
  defp group(%{"kind" => "cli"}), do: "online"
  defp group(%{"kind" => "writer"}), do: "code"
  defp group(%{"kind" => "command"}), do: "code"
  defp group(_), do: "words"

  @doc "Every model that can answer, in its group, with those that need least first."
  def all do
    models = for m <- Models.all(), m["kind"] != "cli" or m["name"] in Enum.map(Kit.all(), & &1["name"]), do: m

    for {group, about} <- @groups do
      list =
        for m <- models, group(m) == group, do: %{name: m["name"], about: m["about"], needs: needs(m), score: score(m)}

      %{
        group: group,
        about: about,
        models: Enum.sort_by(list, &{Enum.find_index(~w(none tiny medium large), fn n -> n == &1.needs end), &1.name})
      }
    end
    |> Enum.reject(&(&1.models == []))
  end

  defp score(%{"score" => [passed, of]}), do: "#{passed} of #{of}"
  defp score(_), do: nil

  @doc "The same, for someone to read."
  def said do
    Enum.map_join(all(), "\n\n", fn g ->
      "#{g.about}\n" <>
        Enum.map_join(g.models, "\n", fn m ->
          "  #{String.pad_trailing(m.name, 14)}#{String.pad_trailing(needed(m.needs), 14)}#{m.about}#{if m.score, do: " (#{m.score} right)"}"
        end)
    end)
  end

  defp needed("none"), do: "no model"
  defp needed(size), do: "#{size} model"

  @doc """
  What `whittle route` and `whittle run` use: `pick/2`'s, or, when that leaves
  it to a larger model, the one that says a few words if any would.
  """
  def choose(request, opts \\ []) do
    d = pick(request, opts)

    case d.model || words(request) do
      nil -> d
      name when name == d.model -> d
      name -> Map.merge(of(name), %{model: name, why: "It's like what that's for."})
    end
  end

  @doc "The one that says a few words, if any would."
  def words(request) do
    {name, _} = Router.pick(Router.build(), request)
    name
  end
end
