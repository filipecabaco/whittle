defmodule Whittle.Capabilities do
  @moduledoc """
  What of Whittle's own a model may use. Whittle has no models of its own: every
  one is added, the same way, from a file, a folder or the index. What stays in
  Whittle is the code some of them lean on, such as its clock, its scheduler or
  its JSON picker. A model names that code, and only what's here can be named.

  A command uses one with `"own": NAME`, a web address with `"curl": KIND`, and a
  whole model, of kind `tool` or `command`, with `"own": NAME` at its top. What
  each command does, and whether it only looks, is Whittle's to say, never the
  model's. Readings, searches and programs are checked in `Whittle.Share`.

  How a request finds a model, such as how a time is asked for, is in the model's
  own `route`, so it only applies once that model is added: see `Whittle.Plainly`.
  """
  alias Whittle.{Calc, Clock, Jobs, Kit, Models, Share}

  # Used by a command. What it can be called, and those that only look.
  @commands %{
    "clock" => %{
      module: Clock,
      about: "clock, for the time here and in other places",
      names: ~w(now convert difference meet places save forget),
      looks: ~w(now convert difference meet places)
    },
    "jobs" => %{
      module: Jobs,
      about: "scheduler, for reminders, and for looking things up or having the large model do something later",
      names: ~w(remind look list last cancel pause resume now),
      looks: ~w(list last)
    },
    "calc" => %{
      module: Calc,
      about: "calculator, for sums, percentages and unit conversions, worked out by the Mac's bc and units",
      names: ~w(calculate convert),
      looks: ~w(calculate convert)
    },
    "actions" => %{
      module: Whittle.Actions,
      about: "controls for this Mac's sound, sleep and screen",
      names: ~w(volume louder quieter mute unmute awake sleep screen),
      looks: []
    }
  }

  # What `"curl": KIND` can do to an address in the request.
  @web ~w(get up headers redirects certificate send save)
  @web_looks ~w(get up headers redirects certificate)

  # Used by a whole model. Those not `asked` only work for Whittle itself, for apps.
  @models %{
    "jq" => %{kind: "tool", about: "picks things out of JSON", asked: true},
    "clean" => %{kind: "tool", about: "hides private things in text", asked: true},
    "screen" => %{kind: "tool", about: "lays out answers for apps", asked: false},
    # Whittle Assistant makes widgets now. Kept so a widget-maker someone added still reads.
    "widget" => %{kind: "tool", about: "chooses what a widget shows", asked: false},
    "shell" => %{kind: "command", about: "writes one jq or curl command", asked: true}
  }

  # Programs that only ever reach this Mac. Kubernetes and Docker are held to it by `Whittle.Share`.
  @local ~w(docker kubectl orb)

  @doc "Every name a model can use, for someone to read."
  def all, do: %{commands: Map.keys(@commands), web: @web, models: Map.keys(@models)}

  @doc "The capabilities a model of a kind can name at its top."
  def for_kind(kind), do: for({name, %{kind: ^kind}} <- @models, do: name) |> Enum.sort()

  def module(own), do: @commands[own][:module]

  @doc "Why a command's use of Whittle's own isn't allowed, or nil."
  def wrong(%{"own" => own, "name" => name} = c) do
    cond do
      not is_map_key(@commands, own) ->
        "uses #{inspect(own)}, and a command can only use Whittle's #{Enum.join(Enum.sort(Map.keys(@commands)), ", ")}"

      name not in @commands[own].names ->
        "has a command, #{name}, that Whittle's #{own} doesn't do. It does: #{Enum.join(@commands[own].names, ", ")}"

      Enum.any?(~w(run read search curl send then), &is_map_key(c, &1)) ->
        "has a command that uses #{own} and something else as well"

      true ->
        nil
    end
  end

  def wrong(%{"curl" => kind} = c) do
    cond do
      kind not in @web ->
        "uses curl in a way Whittle doesn't know. It can: #{Enum.join(@web, ", ")}"

      Enum.any?(~w(run read search own send then), &is_map_key(c, &1)) ->
        "has a command that uses curl and something else as well"

      true ->
        nil
    end
  end

  @doc "Why a model's use of Whittle's own, at its top, isn't allowed, or nil."
  def wrong_model(%{"kind" => kind} = m) when kind in ["tool", "command"] do
    names = for_kind(kind)
    if m["own"] not in names, do: "is a #{kind}, so it says which of Whittle's own it is for: #{Enum.join(names, ", ")}"
  end

  def wrong_model(%{"own" => _}), do: "says it's for part of Whittle, and only a tool or a command can"
  def wrong_model(_), do: nil

  @doc "Whether a command that uses Whittle's own only looks. Whittle says, not the model."
  def looks?(%{"own" => own, "name" => name}), do: name in (@commands[own][:looks] || [])
  def looks?(%{"curl" => kind}), do: kind in @web_looks

  @doc "What a command does, for someone to check."
  def said(%{"own" => own}), do: "Whittle's own #{@commands[own][:about] || own}"
  def said(%{"curl" => kind}), do: "curl, to #{kind} the address you give"

  @doc "What a tool or command is for, for someone to check."
  def said_model(%{"own" => own}), do: "Works for Whittle's own #{own}, which #{@models[own][:about]}."

  @doc "The capabilities a model uses: those of its commands, and its own."
  def of(model) do
    commands = if is_list(model["commands"]), do: model["commands"], else: []

    for(c <- commands, cap = (c["curl"] && "curl") || c["own"], uniq: true, do: cap) ++
      if(model["kind"] in ["tool", "command"] and model["own"], do: [model["own"]], else: [])
  end

  def uses?(model, cap), do: is_map(model) and cap in of(model)

  @doc "Whether a model's commands are each worked out by a program, so it needs no model to run."
  def settled?(%{"kind" => "cli", "commands" => [_ | _] = commands}),
    do: Enum.all?(commands, &(&1["curl"] != nil or &1["own"] in ["clock", "jobs", "calc"]))

  def settled?(_), do: false

  @doc """
  Whether a model that runs commands needs nothing but this Mac: it reads it,
  uses Whittle's own, or runs Docker or Kubernetes here. Git isn't, as a
  repository's own settings can have it run programs.
  """
  def local?(%{"kind" => "cli", "commands" => [_ | _] = commands}),
    do: Enum.all?(commands, &(&1["read"] != nil or &1["own"] != nil or program(&1) in @local))

  def local?(_), do: false

  @doc "Whether any of a model's commands run a program, such as git."
  def runs?(%{"commands" => commands}, name) when is_list(commands), do: Enum.any?(commands, &(program(&1) == name))
  def runs?(_, _), do: false

  defp program(%{"run" => [p | _]}) when is_binary(p), do: Path.basename(p)
  defp program(_), do: nil

  @doc "Whether only Whittle asks it, as to lay out an answer for an app. Nobody else can name it."
  def internal?(%{"kind" => "tool", "own" => own}), do: @models[own][:asked] == false
  def internal?(_), do: false

  @doc """
  The model that's been added for a capability, or nil. Only one that's as it
  was when it was agreed to.
  """
  def model(cap) do
    Enum.find(Models.all(), &(uses?(&1, cap) and Share.agreed?(&1)))
  end

  def name(cap), do: with(%{"name" => n} <- model(cap), do: n)

  @doc "The model, of those that run commands, that reads something of this Mac's, or nil."
  def reads(reading) do
    with %{"name" => n} <- Enum.find(Kit.all(), fn k -> Enum.any?(k["commands"], &(reading in (&1["read"] || []))) end),
         do: n
  end
end
