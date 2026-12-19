defmodule Whittle.Service.Specialists do
  @moduledoc """
  For `whittle serve`'s `/v1/chat/completions`: Whittle's decision comes
  first, and a small model answers when it's sure to be the right one and a
  program checked what it said. On unless the person runs
  `whittle serve specialists off`.

  It's tried only when every one of these holds:

    * the request is an agent's turn, with or without tools, that doesn't
      insist on a tool (`tool_choice` "required" or a named one). One with no
      tools and instructions of its own, such as opencode asking for a
      conversation's title, is a side job, left for the large model
    * the last message is the person's: one that ends with a tool's result is
      the large model's task under way. As in ACP, a follow-up such as "and in
      Tokyo?" is decided on its own words
    * that message is short, as `Whittle.Decide.too_long?/1` says
    * `Whittle.Coordinator.decide/2` picks a model, and is sure of it: from a
      rule, a learned rule, the decider or the sorting model, not a guess

  Then `Whittle.Coordinator.answer/2` is asked, and its answer is given only if
  it was checked, and nothing was left for the person to agree to. Anything
  else goes to the large model, as it would have. When the request also asks
  what that model doesn't take (the decision's `also`), its answer goes to
  the large model instead, labelled as a specialist's, with the parts left
  (see `Whittle.Orchestrator.handoff/2`).

  With the orchestrator on (`whittle orchestrator on`), a message the
  decision isn't sure of goes to `Whittle.Orchestrator` instead. What its
  specialists found is added to the large model's system prompt. Its answer
  is given only if it's the person's first message, which is all the
  orchestrator was shown, it's short, and either every fact was checked,
  or Whittle put it together from what specialists found, each part
  labelled checked or not (`Whittle.Orchestrator.compose/2`), as `whittle run`,
  ACP and MCP give it.
  """
  alias Whittle.{Coordinator, Decide, Models, Orchestrator}
  alias Whittle.Coordinator.Result

  @sure [:rule, :learned, :laya, :sort]
  # The most of a first message the orchestrator looks into.
  @most_looked 4000

  @doc "Whether a small model may answer first, as the person said with `whittle serve specialists on`."
  def on?, do: Models.read_json(settings(), %{})["specialists"] != false

  @doc "Turns it on or off."
  def set(on?) do
    Models.write_json(settings(), Map.put(Models.read_json(settings(), %{}), "specialists", on?))
    {:ok, said()}
  end

  @doc "Whether it's on, for someone to read."
  def said do
    if on?(),
      do:
        "Whittle decides first: short requests to whittle serve's /v1 a small model is sure of are answered by it, once checked, and the rest go to the large model. To stop that: whittle serve specialists off",
      else:
        "whittle serve's /v1 passes every request to the large model. To let a small model answer what it's sure of first: whittle serve specialists on"
  end

  defp settings, do: Path.join(Models.home(), "serve.json")

  @doc """
  A checked answer to `asked`, an OpenAI chat request, as `{:ok, model, text}`;
  `{:facts, note}`, what the orchestrator found, for the large model's system
  prompt; `{:facts, note, %{large: name, effort: level}}` when the
  orchestrator also chose which large model takes it, or how much it thinks
  first, either nil if it didn't (`note` may be nil); or `:pass` for the large model to answer
  it as it is. The orchestrator is only offered the choice with
  `choose_large: true`, which the client asks for by not naming a model, and
  on a conversation's first message, so it never switches model partway.
  It chooses the effort unless `choose_effort: false`, as when the client
  said how much itself.
  `opts` also takes `:decide` and `:answer`, in place of those in
  `Whittle.Coordinator`, and `:orchestrator`, options for
  `Whittle.Orchestrator.run/2`, for tests.
  """
  def answer(asked, opts \\ []) do
    if Orchestrator.on?(), do: orchestrated(asked, opts), else: specialist(asked, opts)
  rescue
    _ -> :pass
  catch
    :exit, _ -> :pass
  end

  # `decided`, if it was already, isn't decided again.
  defp specialist(asked, opts, decided \\ nil) do
    decide = fn request -> decided || (opts[:decide] || (&Coordinator.decide/2)).(request, entry: :serve) end
    answer = opts[:answer] || (&Coordinator.answer/2)

    with true <- on?() and askable?(asked),
         {request, _} when is_binary(request) <- last_said(asked["messages"]),
         false <- request == "" or Decide.too_long?(request),
         %{model: name, source: source} = d when is_binary(name) and source in @sure <- decide.(request) do
      case {answer.(request, entry: :serve, decision: d), Map.get(d, :also, [])} do
        {{:ok, %Result{verified: true, proposal: nil, text: text}}, []} when is_binary(text) ->
          {:ok, name, text}

        # It asks more than the model takes: what it said goes to the large model, with what's left.
        {{:ok, %Result{proposal: nil, text: text} = r}, [_ | _] = also} when is_binary(text) ->
          fact = %{model: r.by || name, request: request, text: text, verified: r.verified == true, kind: :specialist}
          {:facts, Orchestrator.handoff([fact], also)}

        _ ->
          :pass
      end
    else
      _ -> :pass
    end
  end

  # What's sure goes as it would. The rest of what the person said is looked into,
  # and only answered here when it's a first message, short, and every fact was
  # checked. The orchestrator sees only the last message, so for a follow-up what
  # it found goes to the large model, which has the whole conversation.
  defp orchestrated(asked, opts) do
    decide = opts[:decide] || (&Coordinator.decide/2)

    with true <- askable?(asked),
         {request, follow_up?} when is_binary(request) <- last_said(asked["messages"]),
         false <- request == "" or byte_size(request) > @most_looked,
         d = decide.(request, entry: :serve),
         {false, _} <- {Orchestrator.sure?(d), d} do
      choose = opts[:choose_large] == true and not Enum.any?(asked["messages"], &(&1["role"] == "assistant"))
      offered = if(choose, do: [], else: [large: []]) ++ if(opts[:choose_effort] == false, do: [effort: false], else: [])
      o = Orchestrator.run(request, [entry: :serve] ++ offered ++ (opts[:orchestrator] || []))

      cond do
        o.kind == :answer and on?() and not follow_up? and not Decide.too_long?(request) and
            (o.composed or Enum.all?(o.facts, & &1.verified)) ->
          {:ok, "orchestrator", o.text}

        o.kind == :hand and (is_binary(o.large) or is_binary(o.effort)) ->
          {:facts, Orchestrator.note(o), %{large: o.large, effort: o.effort}}

        note = Orchestrator.note(o) ->
          {:facts, note}

        true ->
          :pass
      end
    else
      {true, d} -> specialist(asked, opts, d)
      _ -> :pass
    end
  end

  @doc """
  `asked`, with `note` added to its system prompt: to the first message, if
  that's the system's, or else as a system message before the rest. Qwen's
  chat template only takes a system message first.
  """
  def told(asked, note) do
    case asked["messages"] do
      [%{"role" => "system", "content" => content} = first | rest] when is_binary(content) ->
        Map.put(asked, "messages", [%{first | "content" => content <> "\n\n" <> note} | rest])

      [%{"role" => "system", "content" => [_ | _] = parts} = first | rest] ->
        Map.put(asked, "messages", [%{first | "content" => parts ++ [%{"type" => "text", "text" => "\n\n" <> note}]} | rest])

      messages ->
        Map.put(asked, "messages", [%{"role" => "system", "content" => note} | messages || []])
    end
  end

  defp askable?(asked) do
    tools? = asked["tools"] not in [nil, []]
    instructed? = Enum.any?(asked["messages"] || [], &(&1["role"] in ["system", "developer"]))

    cond do
      tools? -> asked["tool_choice"] in [nil, "auto", "none"]
      instructed? -> false
      true -> true
    end
  end

  # What the person just said, and whether anything was said before it. Nil when
  # the last message isn't theirs, such as a tool's result in the middle of a task.
  defp last_said(messages) do
    case Enum.reject(messages, &(&1["role"] in ["system", "developer"])) do
      [] -> nil
      said -> if request = said(List.last(said)), do: {request, length(said) > 1}
    end
  end

  defp said(message) do
    case message do
      %{"role" => "user", "content" => content} when is_binary(content) -> String.trim(content)
      %{"role" => "user", "content" => [_ | _] = parts} -> text(parts)
      _ -> nil
    end
  end

  # Only words: anything else, such as a picture, is for the large model.
  defp text(parts) do
    if Enum.all?(parts, &match?(%{"type" => "text", "text" => t} when is_binary(t), &1)),
      do: parts |> Enum.map_join("\n", & &1["text"]) |> String.trim()
  end

  @doc "The answer as an OpenAI chat completion, from `model`, a small model's name."
  def completion(model, text) do
    %{
      id: id(),
      object: "chat.completion",
      created: System.os_time(:second),
      model: "whittle/#{model}",
      choices: [%{index: 0, message: %{role: "assistant", content: text}, finish_reason: "stop"}]
    }
  end

  @doc "The same, as the parts of an OpenAI stream, each a `data:` line, ending with `[DONE]`."
  def streamed(model, text) do
    base = %{id: id(), object: "chat.completion.chunk", created: System.os_time(:second), model: "whittle/#{model}"}

    parts = [
      Map.put(base, :choices, [%{index: 0, delta: %{role: "assistant", content: text}, finish_reason: nil}]),
      Map.put(base, :choices, [%{index: 0, delta: %{}, finish_reason: "stop"}])
    ]

    Enum.map(parts, &"data: #{JSON.encode!(&1)}\n\n") ++ ["data: [DONE]\n\n"]
  end

  defp id, do: "chatcmpl-whittle-" <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
end
