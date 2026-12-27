defmodule Whittle.Chain do
  @moduledoc """
  A model that's other models, one after the other. Its model.json has
  `"kind": "chain"` and `steps`, each the name of a model and what to ask it:

      "steps": [
        {"model": "curl", "request": "get https://api.github.com/repos/{repo}"},
        {"model": "jq", "request": "stargazers_count and forks_count"}
      ]

  What a step gives is what the next is about, as `--file` would give it. In a
  step's request, `{request}` is what was asked, `{repo}` an owner/name said in
  it, and `{data}` what the step before gave, cut short.

  A chain only names models, so it runs nothing that they wouldn't alone: a
  step that changes something asks first, as that model would. It can't name a
  chain, so there's no going round, and it has at most 6 steps. Whittle never
  splits a request into steps itself: a chain runs when it's picked, as any
  model is, or named.
  """
  alias Whittle.{Cleaner, Jq, Kit, Long, Models, Screen, Share, Shell}

  @most_steps 6
  # As much as small_model takes, and no more is passed from one step to the next.
  @most 200_000
  # What goes into a step's request.
  @in_request 500
  @places ~w({request} {repo} {data})

  def most_steps, do: @most_steps

  @doc "Why a chain's model.json can't be used, or nil."
  def wrong(%{"steps" => steps} = m) when is_list(steps) do
    cond do
      Enum.any?(~w(commands lists own lab needs harness instructions), &is_map_key(m, &1)) ->
        "is a chain, so it only names models and what to ask them"

      length(steps) not in 2..@most_steps ->
        "has #{length(steps)} steps, and a chain has 2 to #{@most_steps}"

      not Enum.all?(steps, &step?/1) ->
        ~s(has a step that isn't {"model": NAME, "request": "what to ask it"})

      Enum.any?(steps, &(&1["model"] == m["name"])) ->
        "names itself as a step"

      bad = steps |> Enum.flat_map(&places(&1["request"])) |> Enum.find(&(&1 not in @places)) ->
        "uses #{bad}, which Whittle doesn't know. A step can use: #{Enum.join(@places, ", ")}"

      "{data}" in places(hd(steps)["request"]) ->
        "uses {data} in its first step, which has nothing before it"

      true ->
        nil
    end
  end

  def wrong(_), do: "is a chain with no steps"

  defp step?(%{"model" => model, "request" => request} = s) when map_size(s) == 2,
    do: is_binary(model) and model =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/ and is_binary(request) and String.length(request) in 1..300

  defp step?(_), do: false

  defp places(request), do: Regex.scan(~r/\{[a-z_]+\}/, request) |> List.flatten()

  @doc "What a chain does, for someone to check."
  def said(m) do
    steps = m["steps"] |> Enum.with_index(1) |> Enum.map_join("\n", fn {s, n} -> "    #{n}. #{s["model"]}: #{s["request"]}" end)

    "#{m["name"]}: #{m["about"]}\n  Asks these models in turn, each about what the one before gave:\n#{steps}\n" <>
      "  It runs nothing of its own. A step that changes something asks you first, as that model would alone."
  end

  @doc "The models a chain names that haven't been added."
  def missing(m), do: m["steps"] |> Enum.map(& &1["model"]) |> Enum.uniq() |> Enum.reject(&match?({:ok, _}, Models.find(&1)))

  @doc "Whether every model a chain names is there, as it was agreed to, and none is a chain."
  def ready?(m), do: ready(m) == :ok

  defp ready(m) do
    Enum.reduce_while(m["steps"], :ok, fn %{"model" => name}, :ok ->
      case Models.get(name) do
        {:ok, %{"kind" => "chain"}} ->
          {:halt, {:error, "#{m["name"]} names #{name}, which is a chain itself, and a chain can't."}}

        {:ok, step} ->
          if Share.agreed?(step),
            do: {:cont, :ok},
            else:
              {:halt,
               {:error, "#{m["name"]} uses #{name}, which has changed since it was added. Add it again: whittle add #{name}"}}

        _ ->
          {:halt, {:error, "#{m["name"]} uses #{name}, which isn't added. To add it: whittle add #{name}"}}
      end
    end)
  end

  @doc """
  Runs a chain on a request and, for its first step, `data`, such as what was
  piped in. It gives `{:ok, text}`, `{:declined, step}` when a step that
  changes something wasn't agreed to, or `{:error, why}`.

  `io` says how each step runs. `:step` takes one whole, as `small_model`
  does. Otherwise `:plan`, `:go`, `:ask` (a model that answers), `:agree` (to
  a change, shown), `:say` and `:jq` (what runs jq) are each used, and `:raw`
  leaves the last answer as it came, not laid out to read.
  """
  def run(m, request, data \\ nil, io \\ %{}) do
    io = Map.merge(defaults(), io)
    last = length(m["steps"])

    with :ok <-
           if(Share.agreed?(m),
             do: :ok,
             else: {:error, "#{m["name"]} has changed since it was added. Add it again: whittle add #{m["name"]}"}
           ),
         :ok <- ready(m) do
      m["steps"]
      |> Enum.with_index(1)
      |> Enum.reduce_while({:ok, data}, fn {s, n}, {:ok, data} ->
        with {:ok, asked} <- filled(s["request"], request, data),
             step = %{n: n, model: s["model"], request: asked, data: data, last: n == last},
             {:ok, out} <- (io[:step] || (&step(&1, io))).(step),
             :ok <- fits(out) do
          {:cont, {:ok, out}}
        else
          {:declined, _} = no -> {:halt, no}
          {:error, why} -> {:halt, {:error, "Step #{n} of #{m["name"]}, #{s["model"]}: #{why}"}}
        end
      end)
    end
  end

  defp defaults do
    %{
      plan: &Kit.plan/2,
      go: &Kit.go/1,
      ask: fn _, _ -> {:error, "Nothing here can ask a model."} end,
      agree: fn _ -> false end,
      say: fn _ -> :ok end,
      jq: &System.cmd(&1, &2, stderr_to_stdout: true),
      raw: false
    }
  end

  defp fits(out) when is_binary(out) and byte_size(out) <= @most, do: :ok
  defp fits(_), do: {:error, "It gave more than a chain passes on, which is #{div(@most, 1000)} KB."}

  # What a step's asked, with what's known put in its places.
  defp filled(text, request, data) do
    repo = Regex.run(~r"(?<![\w./-])([A-Za-z0-9][\w-]{0,38})/([\w.-]{1,100})(?![\w/])", request)

    cond do
      String.contains?(text, "{repo}") and repo == nil ->
        {:error, "Say which repository, as owner/name."}

      true ->
        {:ok,
         text
         |> String.replace("{repo}", fn _ -> repo |> hd() |> String.trim_trailing(".") end)
         |> String.replace("{request}", fn _ -> request end)
         |> String.replace("{data}", fn _ -> in_request(data) end)}
    end
  end

  # Only words: what came back can't become more than a line of the request.
  defp in_request(nil), do: ""

  defp in_request(data) do
    # A string, as jq gives one, goes in without its quotes.
    data = with {:ok, text} when is_binary(text) <- JSON.decode(data), do: text, else: (_ -> data)

    data
    |> String.replace(~r/[\p{Cc}\p{Cf}]+/u, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> String.slice(0, @in_request)
  end

  ## Each step, as it would run alone

  defp step(%{model: name} = s, io) do
    raw = io.raw or not s.last

    case Models.get(name) do
      {:ok, %{"kind" => "cli"}} -> s.request |> io.plan.(model: name) |> planned(s, io, raw)
      {:ok, %{"kind" => "tool", "own" => "jq"}} -> picked(s, io, raw)
      {:ok, %{"kind" => "tool", "own" => "clean"}} -> cleaned(s.data || s.request, io)
      {:ok, %{"kind" => "tool"}} -> {:error, "#{name} only works for Whittle itself."}
      {:ok, m} -> told(m, s, io)
      error -> error
    end
  end

  # What it couldn't check is said, as the next step can't tell.
  defp cleaned(text, io) do
    with :ok <- Cleaner.fits(text) do
      found = Cleaner.clean(text)
      if found.warning, do: io.say.(found.warning)
      {:ok, found.text}
    end
  end

  defp planned({:ok, plan}, s, io, raw), do: went(plan, s, io, raw)

  defp planned({:ask, plan}, s, io, raw) do
    if (io[:goes] && io.goes.(plan)) || io.agree.(Kit.shown(plan)),
      do: went(plan, s, io, raw),
      else: {:declined, %{step: s.n, model: s.model, shown: Kit.shown(plan)}}
  end

  defp planned({:choose, _, names}, _, _, _), do: {:error, "It could be any of: #{names |> Enum.take(30) |> Enum.join(", ")}"}
  defp planned({_, why}, _, _, _), do: {:error, why}

  defp went(plan, s, io, raw) do
    with {:ok, out} <- io.go.(Map.put(plan, :raw, raw)) do
      io.say.("#{s.n}. #{plan.kit["name"]}: #{Kit.shown(plan)}")
      {:ok, if(raw, do: out, else: Screen.text(plan.command, out))}
    end
  end

  defp picked(s, io, raw) do
    with true <- s.data not in [nil, ""] || {:error, "There's nothing to pick from."},
         {:ok, filter, out} <- Jq.ask(s.request, s.data, io.jq) do
      io.say.("#{s.n}. jq '#{filter}'")
      {:ok, if(raw, do: String.trim(out), else: Jq.shown(out))}
    end
  end

  # A model that answers is told it as with --file (see `Whittle.Long`).
  defp told(m, %{data: data} = s, io) do
    ask = fn said -> with {:ok, %{answer: answer}} <- io.ask.(s.request, model: s.model, data: said), do: {:ok, answer} end

    if data == nil do
      ask.(nil)
    else
      with {:ok, answer, note} <- Long.ask(m, shortened(data), &ask.("What the step before gave: #{&1}")) do
        if note, do: io.say.("#{s.n}. #{note}")
        {:ok, answer}
      end
    end
  end

  defp shortened(data) do
    try do
      if match?({:ok, v} when is_map(v) or is_list(v), JSON.decode(data)), do: Shell.shorten(data), else: data
    rescue
      _ -> data
    end
  end

  @doc "Whether a model is a chain whose steps are ready, so it can be offered."
  def offered?(%{"kind" => "chain"} = m), do: Share.agreed?(m) and ready?(m)
  def offered?(_), do: true

  @doc "How much work a chain is for this Mac: the most any of its steps is."
  def needs(m, of) do
    m["steps"]
    |> Enum.map(&of.(&1["model"]))
    |> Enum.max_by(&Enum.find_index(~w(none tiny medium large), fn n -> n == &1 end), fn -> "none" end)
  end
end
