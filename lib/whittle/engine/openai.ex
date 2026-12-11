defmodule Whittle.Engine.OpenAI do
  @moduledoc """
  Runs Whittle's requests on a server with an OpenAI-style address, as the
  Python worker does on MLX: `generate` writes a reply to each input, and
  `predict` picks a label by the likeliest letter. Always the likeliest word, so
  runs repeat.
  """

  @letters Enum.map(?A..?Z, &<<&1>>)

  @doc "Takes the same fields as the worker, and answers as it does."
  def call(url, engine, "generate", fields, on_event) do
    inputs = fields[:inputs] || []

    inputs
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {text, n}, {:ok, texts} ->
      messages = messages(fields[:instructions], fields[:examples] || [], text)

      case ask(url, engine, %{messages: messages, max_tokens: fields[:most] || 200}) do
        {:ok, %{"choices" => [%{"message" => %{"content" => said}} | _]}} ->
          if rem(n, 10) == 0, do: on_event.(%{"event" => "progress", "done" => n, "total" => length(inputs)})
          {:cont, {:ok, [unthought(said) | texts]}}

        other ->
          {:halt, failed(other)}
      end
    end)
    |> case do
      {:ok, texts} -> {:ok, %{"texts" => Enum.reverse(texts)}}
      error -> error
    end
  end

  def call(url, engine, "predict", fields, _) do
    names = Enum.map(fields[:labels], &(&1["name"] || &1[:name]))
    letters = Enum.take(@letters, length(names))
    system = system(fields[:instructions], fields[:labels])
    examples = for [text, label] <- fields[:examples] || [], do: [text, Enum.at(letters, Enum.find_index(names, &(&1 == label)))]

    Enum.reduce_while(fields[:inputs] || [], {:ok, [], plain?(engine)}, fn text, {:ok, results, plain} ->
      body = %{messages: messages(system, examples, text), max_tokens: 1}
      {reply, plain} = likely(url, engine, body, plain)

      case reply do
        {:ok, %{"choices" => [choice | _]}} ->
          {best, confidence} = pick(choice, letters)
          {:cont, {:ok, [%{"label" => Enum.at(names, best), "confidence" => confidence} | results], plain}}

        other ->
          {:halt, failed(other)}
      end
    end)
    |> case do
      {:ok, results, _} -> {:ok, %{"results" => Enum.reverse(results)}}
      error -> error
    end
  end

  def call(_, _, op, _, _), do: {:error, "#{op} needs MLX: run whittle setup."}

  # A server that won't say how likely (splash, for one) is asked for just the
  # letter. Once it's said so, it isn't asked again: not for the other inputs,
  # and, for one Whittle starts itself, not while Whittle runs.
  defp likely(url, engine, body, true), do: {ask(url, engine, body), true}

  defp likely(url, engine, body, false) do
    case ask(url, engine, Map.merge(body, %{logprobs: true, top_logprobs: 20})) do
      {:error, "the model server said 400" <> _} ->
        reply = ask(url, engine, body)
        plain = match?({:ok, _}, reply)
        if plain and Whittle.Engine.start(engine), do: :persistent_term.put({__MODULE__, :plain, engine}, true)
        {reply, plain}

      reply ->
        {reply, false}
    end
  end

  defp plain?(engine), do: :persistent_term.get({__MODULE__, :plain, engine}, false)

  @doc false
  # The letters' chances among themselves, from what the server says was likeliest.
  def pick(choice, letters) do
    seen =
      for %{"token" => t, "logprob" => lp} <- get_in(choice, ["logprobs", "content", Access.at(0), "top_logprobs"]) || [],
          letter = String.trim(t),
          letter in letters,
          reduce: %{} do
        acc -> Map.update(acc, letter, :math.exp(lp), &(&1 + :math.exp(lp)))
      end

    said = choice |> get_in(["message", "content"]) |> to_string() |> String.trim() |> String.first()

    case Enum.max_by(seen, &elem(&1, 1), fn -> nil end) do
      {letter, p} -> {Enum.find_index(letters, &(&1 == letter)), Float.round(p / Enum.sum(Map.values(seen)), 4)}
      # A server that doesn't say how likely: what it said, with nothing known.
      nil -> {Enum.find_index(letters, &(&1 == said)) || 0, 0.0}
    end
  end

  defp system(instructions, labels) do
    lines =
      for {l, letter} <- Enum.zip(labels, @letters),
          do: "#{letter}. #{l["name"] || l[:name]}: #{l["description"] || l[:description]}"

    Enum.join([String.trim(instructions || ""), "", "Reply with one letter:" | lines], "\n")
  end

  @doc "The instructions, then each example as said and answered, then `text`."
  def messages(system, examples, text) do
    shown = for [asked, answer] <- examples, m <- [%{role: "user", content: asked}, %{role: "assistant", content: answer}], do: m
    [%{role: "system", content: system || ""}] ++ shown ++ [%{role: "user", content: text}]
  end

  defp ask(url, engine, body), do: chat(url, Map.put(body, :model, engine["model"] || "local"), Whittle.Engine.auth(engine))

  @doc """
  Asks a server's `/chat/completions`, for the likeliest word unless `body`
  says otherwise, and without thinking first. Models that can think needn't;
  others pay no attention to it. `req` is more for Req.
  """
  def chat(url, body, req \\ []) do
    body = Map.merge(%{temperature: 0, chat_template_kwargs: %{enable_thinking: false}}, body)

    case Req.post(
           url <> "/chat/completions",
           Keyword.merge([json: body, retry: false, redirect: false, receive_timeout: 300_000], req)
         ) do
      {:ok, %{status: 200, body: %{} = reply}} -> {:ok, reply}
      {:ok, %{status: status, body: said}} -> {:error, "the model server said #{status}: #{why(said)}"}
      {:error, _} -> {:error, "the model server didn't answer"}
    end
  end

  defp why(%{"error" => %{"message" => m}}) when is_binary(m), do: String.slice(m, 0, 300)
  defp why(%{"error" => m}) when is_binary(m), do: String.slice(m, 0, 300)
  defp why(said) when is_binary(said), do: String.slice(said, 0, 300)
  defp why(_), do: "no reason given"

  defp failed({:error, _} = error), do: error
  defp failed(_), do: {:error, "the model server's answer made no sense"}

  # Some servers leave a thinking model's thoughts in.
  defp unthought(text), do: text |> to_string() |> String.replace(~r|<think>.*?</think>|s, "") |> String.trim()
end
