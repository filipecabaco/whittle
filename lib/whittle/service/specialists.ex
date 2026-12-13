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
    * it's the person's first message, after any system ones: a follow-up,
      such as "and in Tokyo?", needs what came before, which a specialist
      doesn't read
    * that message is short, as `Whittle.Decide.too_long?/1` says
    * `Whittle.Coordinator.decide/2` picks a model, and is sure of it: from a
      rule, a learned rule, the decider or the sorting model, not a guess

  Then `Whittle.Coordinator.answer/2` is asked, and its answer is given only if
  it was checked, and nothing was left for the person to agree to. Anything
  else goes to the large model, as it would have.
  """
  alias Whittle.{Coordinator, Decide, Models}
  alias Whittle.Coordinator.Result

  @sure [:rule, :learned, :laya, :sort]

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
  A checked answer to `asked`, an OpenAI chat request, as `{:ok, model, text}`,
  or `:pass` for the large model to answer it. `opts` takes `:decide` and
  `:answer`, in place of those in `Whittle.Coordinator`, for tests.
  """
  def answer(asked, opts \\ []) do
    decide = opts[:decide] || (&Coordinator.decide/2)
    answer = opts[:answer] || (&Coordinator.answer/2)

    with true <- on?() and askable?(asked),
         request when is_binary(request) <- last_said(asked["messages"]),
         false <- request == "" or Decide.too_long?(request),
         %{model: name, source: source} = d when is_binary(name) and source in @sure <- decide.(request, entry: :serve),
         {:ok, %Result{verified: true, proposal: nil, text: text}} when is_binary(text) <-
           answer.(request, entry: :serve, decision: d) do
      {:ok, name, text}
    else
      _ -> :pass
    end
  rescue
    _ -> :pass
  catch
    :exit, _ -> :pass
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

  # What the person said, if it's all they've said so far.
  defp last_said(messages) do
    case Enum.reject(messages, &(&1["role"] in ["system", "developer"])) do
      [only] -> said(only)
      _ -> nil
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
