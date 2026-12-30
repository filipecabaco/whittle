defmodule Whittle.Engine.OpenAI do
  @moduledoc """
  Runs Whittle's requests on a server with an OpenAI-style address, as the
  Python worker does on MLX: `generate` writes a reply to each input, and
  `predict` picks a label by the likeliest letter. Always the likeliest word, so
  runs repeat.
  """

  @letters Enum.map(?A..?Z, &<<&1>>)
  # What's asked unless said otherwise: not to think first.
  @unthinking %{"chat_template_kwargs" => %{"enable_thinking" => false}}

  # How long the server may say nothing: a large model on this Mac can take over
  # half an hour to read the longest prompts before its first word. Whoever wants less says so.
  @silent 3 * 60 * 60_000

  @doc "Takes the same fields as the worker, and answers as it does."
  def call(url, engine, "generate", fields, on_event) do
    inputs = fields[:inputs] || []

    inputs
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {text, n}, {:ok, texts} ->
      messages = messages(fields[:instructions], fields[:examples] || [], text)

      case ask(url, engine, %{messages: messages, max_tokens: fields[:most] || 200}) do
        {:ok, %{"choices" => [%{"message" => %{"content" => said}} = choice | _]}} ->
          if rem(n, 10) == 0, do: on_event.(%{"event" => "progress", "done" => n, "total" => length(inputs)})
          {:cont, {:ok, [{unthought(said), cut?(choice)} | texts]}}

        other ->
          {:halt, failed(other)}
      end
    end)
    |> case do
      {:ok, said} ->
        {:ok, said |> Enum.reverse() |> Enum.unzip() |> then(fn {texts, cut} -> %{"texts" => texts, "cut" => cut} end)}

      error ->
        error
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
          {:cont, {:ok, [%{"label" => best && Enum.at(names, best), "confidence" => confidence} | results], plain}}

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
  # The letters' chances among themselves, from what the server says was likeliest: `{which, chance}`,
  # and `{nil, 0.0}` when it said something that isn't one of them.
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
      nil -> {Enum.find_index(letters, &(&1 == said)), 0.0}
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
  others pay no attention to it. A field that's nil in `body` isn't sent, so
  `temperature: nil` leaves it to the server. `req` is more for Req, and
  `thinking:` in it, the fields that say how much to think first, in place of
  `enable_thinking` false: as `Whittle.Large.Effort.fields/2` gives them,
  which a model with effort levels needs, as it ignores `enable_thinking`.
  """
  def chat(url, body, req \\ []) do
    {thinking, req} = Keyword.pop(req, :thinking, @unthinking)
    body = %{temperature: 0} |> Map.merge(thinking) |> Map.merge(body) |> Map.reject(&is_nil(elem(&1, 1)))

    case Req.post(
           url <> "/chat/completions",
           Keyword.merge([json: body, retry: false, redirect: false, receive_timeout: @silent], req)
         ) do
      {:ok, %{status: 200, body: %{} = reply}} -> {:ok, reply}
      {:ok, %{status: status, body: said}} -> {:error, "the model server said #{status}: #{why(said)}"}
      {:error, _} -> {:error, "the model server didn't answer"}
    end
  end

  @doc "Whether a server's choice stopped because it reached the most it may write, not because it was done."
  def cut?(%{"finish_reason" => "length"}), do: true
  def cut?(_), do: false

  # How servers say a request is longer than the model can read. A limit on how often it's asked isn't that.
  @too_long ~r/\A(?!.*(rate limit|too many requests)).*(context (size|length|window)|exceed_context|(prompt|input|request|messages?)[^.]{0,60}(too long|too large|exceed)|too many tokens|maximum number of tokens)/is

  @doc "Whether a server turned a request away for being longer than the model can read."
  def too_long?("the model server said " <> <<code::binary-size(3)>> <> ": " <> why) when code in ~w(400 413 422 500),
    do: why =~ @too_long

  def too_long?(_), do: false

  @doc """
  How many tokens the server at `url` says it reads at once, or nil if it doesn't. splash, vLLM and
  others say with their models. llama.cpp's own number is each of its slots', in `/props`, as what it
  says there is shared or may be only what the model was made for.
  """
  def reads(url, engine) do
    req = [retry: false, redirect: false, receive_timeout: 2000] ++ Whittle.Engine.auth(engine)

    if engine["kind"] == "llama.cpp" do
      case Req.get(String.replace_suffix(url, "/v1", "/props"), req) do
        {:ok, %{status: 200, body: %{"default_generation_settings" => %{"n_ctx" => n}}}} when is_integer(n) and n > 0 -> n
        _ -> nil
      end
    else
      with {:ok, %{status: 200, body: %{"data" => [_ | _] = models}}} <- Req.get(url <> "/models", req),
           %{} = m <- Enum.find(models, hd(models), &(is_map(&1) and &1["id"] == engine["model"])) do
        Enum.find([m["context_length"], m["max_model_len"]], &(is_integer(&1) and &1 > 0))
      else
        _ -> nil
      end
    end
  end

  @doc "How many tokens a server said a request was, and how many it reads: `{was, reads}`, or nil. llama.cpp says."
  def tokens_said(why) do
    case Regex.run(~r/\((\d+) tokens\)[^(]*\((\d+) tokens\)/, why) do
      [_, was, reads] -> {String.to_integer(was), String.to_integer(reads)}
      _ -> nil
    end
  end

  # What a stream has said, before any of it has come.
  @nothing %{rest: "", text: [], calls: %{}, usage: nil, timings: nil, ended: nil, broke: nil}

  @doc """
  The same, for an answer as it's written, also without thinking first unless
  `req` says (`thinking:`, as for `chat/3`). `said`
  is given each part, as `{:text, words}`, or `{:thought, words}` from a model
  that thinks all the same.
  Returns `{:ok, %{text: all_it_wrote, calls: tool_calls, usage:, timings:, cut:}}`,
  each call put together from its parts as `%{id, name, arguments}`, `usage`
  and `timings` as the server said them last (llama.cpp says `timings`), or
  nil, and `cut` whether it stopped at the most it may write, or
  `{:error, why}`. An error the server sends partway, or an answer that stops
  with neither a reason nor the end of the stream, is an error too: what it
  wrote before that isn't the answer.
  """
  def stream(url, body, req, said) do
    {thinking, req} = Keyword.pop(req, :thinking, @unthinking)
    body = Map.merge(thinking, body)

    into = fn
      {:data, data}, {r, %{status: 200} = resp} ->
        got = resp |> Req.Response.get_private(:got, @nothing) |> heard(data, said)
        {:cont, {r, Req.Response.put_private(resp, :got, got)}}

      {:data, data}, {r, resp} ->
        {:cont, {r, %{resp | body: resp.body <> data}}}
    end

    opts = [json: Map.put(body, :stream, true), retry: false, redirect: false, receive_timeout: @silent, into: into]

    case Req.post(url <> "/chat/completions", Keyword.merge(opts, req)) do
      {:ok, %{status: 200} = resp} -> resp |> Req.Response.get_private(:got, @nothing) |> whole()
      {:ok, %{status: status, body: said}} -> {:error, "the model server said #{status}: #{why(decoded(said))}"}
      {:error, _} -> {:error, "the model server didn't answer"}
    end
  end

  # Each whole line is taken as it comes; the rest waits for more.
  defp heard(got, data, said) do
    {lines, [rest]} = (got.rest <> data) |> String.split("\n") |> Enum.split(-1)
    for line <- lines, part <- part(line), reduce: %{got | rest: rest}, do: (got -> took(part, got, said))
  end

  defp took({:call, i, delta}, got, _) do
    so_far = Map.get(got.calls, i, %{id: nil, name: nil, arguments: ""})
    put_in(got.calls[i], call(so_far, delta))
  end

  # The end of the stream says nothing more about why.
  defp took({:meta, :ended, why}, got, _), do: %{got | ended: got.ended || why}
  defp took({:meta, key, value}, got, _), do: Map.replace!(got, key, value)

  defp took({kind, words} = part, got, said) do
    said.(part)
    if kind == :text, do: %{got | text: [got.text | words]}, else: got
  end

  defp whole(%{broke: broke}) when broke != nil, do: {:error, "the model server stopped partway: #{why(broke)}"}
  defp whole(%{ended: nil}), do: {:error, "the model server stopped before its answer was done"}

  defp whole(got) do
    calls = got.calls |> Enum.sort() |> Enum.map(&elem(&1, 1))

    {:ok,
     %{text: IO.iodata_to_binary(got.text), calls: calls, usage: got.usage, timings: got.timings, cut: got.ended == "length"}}
  end

  # A call comes in parts: its id and name first, then its arguments a bit at a time.
  defp call(acc, delta) do
    f = delta["function"] || %{}
    %{id: acc.id || delta["id"], name: acc.name || f["name"], arguments: acc.arguments <> (f["arguments"] || "")}
  end

  defp part("data:" <> json) do
    case json |> String.trim() |> decoded() do
      "[DONE]" -> [{:meta, :ended, "stop"}]
      %{"error" => said} = chunk when said != nil -> [{:meta, :broke, chunk}]
      %{} = chunk -> meta(chunk) ++ delta(chunk) ++ ended(chunk)
      _ -> []
    end
  end

  # llama.cpp has sent an error partway as an event of its own.
  defp part("error:" <> json), do: [{:meta, :broke, %{"error" => json |> String.trim() |> decoded()}}]
  defp part(_), do: []

  # Why it stopped comes with the last part, before [DONE].
  defp ended(%{"choices" => [%{"finish_reason" => why} | _]}) when is_binary(why), do: [{:meta, :ended, why}]
  defp ended(_), do: []

  # How many tokens, and how fast, if the server says: usage in a chunk of its
  # own at the end, when asked for, and llama.cpp's timings with the last part.
  defp meta(chunk), do: for(key <- [:usage, :timings], %{} = v <- [chunk[to_string(key)]], do: {:meta, key, v})

  defp delta(chunk) do
    case chunk do
      %{"choices" => [%{"delta" => delta} | _]} ->
        # Thoughts are `reasoning_content` from most servers, `reasoning` from mlx_lm.server.
        words =
          for {key, kind} <- [{"reasoning_content", :thought}, {"reasoning", :thought}, {"content", :text}],
              text = delta[key],
              is_binary(text) and text != "",
              do: {kind, text}

        words ++ for(%{} = c <- List.wrap(delta["tool_calls"]), do: {:call, c["index"] || 0, c})

      _ ->
        []
    end
  end

  # Req has read it already when the server says it's JSON.
  defp decoded(said) when not is_binary(said), do: said

  defp decoded(said) do
    case JSON.decode(said) do
      {:ok, m} -> m
      _ -> said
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
