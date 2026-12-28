defmodule Whittle.Service.Kept do
  @moduledoc """
  Large tool results kept out of what `whittle serve` passes to a large model,
  behind refs it reads again with `expand` (see `Whittle.Refs`).

  A tool's result over `Refs.threshold/0` characters is given as a ref once
  the model has been called `steps/0` times since, or it's older than the
  person's last `turns/0` messages. Most of an agent's results come in one long
  run of calls between two of the person's messages, so counting calls is what
  saves the most: replaying this Mac's recorded sessions
  (`priv/bench/refs_replay.exs`), 4 calls saved about a third of what was sent,
  and 2 messages a tenth. Results newer than both are passed as they are. The same result is always written the same way, byte for
  byte, and once it's old enough it's written that way in every later request,
  so a prompt cache keeps matching.

  `expand` is added at the end of the tools whenever the request has tools or
  holds a ref. The model's calls to it are answered here, in a hidden loop
  (`answer/2`), and the client only sees the answer that comes after.
  """
  import Plug.Conn
  alias Whittle.Refs

  # The person's last messages, and all that came after them, are passed as they are,
  @turns 2
  # unless the model has been called this many times since a result.
  @steps 4
  # The most times the model reads a ref before it answers.
  @rounds 3

  def turns, do: @turns
  def steps, do: @steps
  def rounds, do: @rounds

  @doc """
  The body to pass on, and whether `expand` was added to it. A client with its
  own tool called expand gets its body back as it was.
  """
  def prepare(body) do
    if Enum.any?(tools(body), &(name(&1) == "expand")) do
      {body, false}
    else
      body = Map.update!(body, "messages", &rewritten/1)

      if tools(body) != [] or Enum.any?(body["messages"], &ref?/1),
        do: {Map.put(body, "tools", tools(body) ++ [tool()]), true},
        else: {body, false}
    end
  end

  @doc "The expand tool, as an OpenAI function."
  def tool do
    %{name: name, description: description, parameters: parameters} = Refs.tool()
    %{type: "function", function: %{name: name, description: description, parameters: parameters}}
  end

  defp tools(body), do: if(is_list(body["tools"]), do: body["tools"], else: [])
  defp name(%{"function" => %{"name" => name}}), do: name
  defp name(_), do: nil

  # Only tool results before the person's last @turns messages, or with @steps
  # of the model's calls after them. Either only grows, so once a result is a
  # ref it stays one.
  defp rewritten(messages) when is_list(messages) do
    users = for {%{"role" => "user"}, i} <- Enum.with_index(messages), do: i

    cut =
      case Enum.reverse(users) |> Enum.drop(@turns - 1),
        do: (
          [c | _] -> c
          [] -> -1
        )

    named = names(messages)

    # How many of the model's calls come after each message.
    {after_it, _} =
      messages
      |> Enum.reverse()
      |> Enum.map_reduce(0, fn m, n -> {n, if(m["role"] == "assistant", do: n + 1, else: n)} end)

    messages
    |> Enum.zip(Enum.reverse(after_it))
    |> Enum.with_index()
    |> Enum.map(fn
      {{%{"role" => "tool"} = m, calls}, i} when i < cut or calls >= @steps -> kept(m, named[m["tool_call_id"]])
      {{m, _}, _} -> m
    end)
  end

  defp rewritten(messages), do: messages

  # Each call's tool, by its id, so a ref says which tool it came from.
  defp names(messages) do
    for %{"role" => "assistant", "tool_calls" => [_ | _] = calls} <- messages,
        %{"id" => id, "function" => %{"name" => name}} when is_binary(id) and is_binary(name) <- calls,
        into: %{},
        do: {id, name}
  end

  defp kept(%{"content" => text} = m, source) when is_binary(text), do: %{m | "content" => maybe(text, source)}

  defp kept(%{"content" => [_ | _] = parts} = m, source) do
    %{
      m
      | "content" =>
          Enum.map(parts, fn
            %{"type" => "text", "text" => t} = p when is_binary(t) -> %{p | "text" => maybe(t, source)}
            p -> p
          end)
    }
  end

  defp kept(m, _), do: m

  defp maybe(text, source) do
    cond do
      String.starts_with?(text, "[ref r") -> text
      String.length(text) <= Refs.threshold() -> text
      true -> remembered(text, source)
    end
  end

  ## What's been kept, remembered

  # `whittle serve` sees the same old results in every request. Each is kept
  # once and its description remembered here, for a day at most, so refs.db
  # still notes it as used and doesn't drop it.
  @table __MODULE__
  @remembered 2_000
  @day 86_400

  defp remembered(text, source) do
    key = {Refs.file(), :crypto.hash(:sha256, [source || "", 0, text])}
    now = System.os_time(:second)

    case :ets.lookup(table(), key) do
      [{^key, said, at}] when now - at < @day ->
        said

      _ ->
        said = Refs.maybe(text, source: source)
        # Only what was kept: if it couldn't be, it's tried again next time.
        if said != text, do: remember(key, said, now)
        said
    end
  end

  defp remember(key, said, now) do
    if :ets.info(@table, :size) >= @remembered do
      oldest = :ets.tab2list(@table) |> Enum.sort_by(&elem(&1, 2)) |> Enum.take(div(@remembered, 4))
      for {k, _, _} <- oldest, do: :ets.delete(@table, k)
    end

    :ets.insert(@table, {key, said, now})
  end

  # Owned by a process of its own, so it outlives the request that made it.
  defp table do
    if :ets.whereis(@table) == :undefined do
      me = self()

      spawn(fn ->
        try do
          :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
          send(me, {@table, :ready})
          Process.sleep(:infinity)
        rescue
          # Another request made it first.
          ArgumentError -> send(me, {@table, :ready})
        end
      end)

      receive do
        {@table, :ready} -> :ok
      after
        1_000 -> :ok
      end
    end

    @table
  end

  defp ref?(%{"role" => "tool", "content" => text}) when is_binary(text), do: String.starts_with?(text, "[ref r")

  defp ref?(%{"role" => "tool", "content" => parts}) when is_list(parts),
    do: Enum.any?(parts, &match?(%{"text" => "[ref r" <> _}, &1))

  defp ref?(_), do: false

  ## The loop

  # What to do with the model's calls. While it calls only expand, they're
  # answered here and it's asked again, at most @rounds times, and not again
  # if it asks for something it already had. When it calls expand along with
  # the client's tools, nothing is answered here: the client gets only its own
  # calls, as it can't give a result for expand, and the model can ask again
  # next time. Whatever ends the loop goes to the client without expand calls.
  defp decide(calls, rounds, seen) do
    {expands, theirs} = Enum.split_with(calls, &(name(&1) == "expand"))
    asked = MapSet.new(expands, &get_in(&1, ["function", "arguments"]))

    cond do
      expands == [] -> {:done, calls, false}
      theirs != [] or rounds == 0 or not MapSet.disjoint?(asked, seen) -> {:done, theirs, true}
      true -> {:again, expands, MapSet.union(seen, asked)}
    end
  end

  defp results(expands), do: Enum.map(expands, &%{"role" => "tool", "tool_call_id" => &1["id"], "content" => read(&1)})

  @doc """
  Asks the model with `ask`, a function that takes a body and gives back
  `{:ok, reply}`, the decoded completion, or anything else, which is given
  back as it is. The model's calls to expand are answered here, as `decide/3`
  says, and the reply that ends it is `{:ok, reply}`.
  """
  def answer(body, ask), do: answer(body, ask, @rounds, MapSet.new())

  defp answer(body, ask, rounds, seen) do
    with {:ok, reply} <- ask.(body) do
      message = get_in(reply, ["choices", Access.at(0), "message"]) || %{}
      calls = if is_list(message["tool_calls"]), do: message["tool_calls"], else: []

      case decide(calls, rounds, seen) do
        {:again, expands, seen} ->
          body = Map.update!(body, "messages", &(&1 ++ [message | results(expands)]))
          answer(body, ask, rounds - 1, seen)

        {:done, theirs, stripped?} ->
          {:ok, without_expand(reply, theirs, stripped?)}
      end
    end
  end

  defp without_expand(reply, _, false), do: reply

  defp without_expand(reply, theirs, true) do
    update_in(reply, ["choices", Access.at(0)], fn choice ->
      message =
        if theirs == [], do: Map.delete(choice["message"], "tool_calls"), else: Map.put(choice["message"], "tool_calls", theirs)

      finish = if theirs == [], do: "stop", else: choice["finish_reason"]
      %{choice | "message" => message} |> Map.put("finish_reason", finish)
    end)
  end

  # What expand gives, or why not, as the tool's result.
  defp read(call) do
    args =
      case JSON.decode(get_in(call, ["function", "arguments"]) || "") do
        {:ok, %{} = args} -> args
        _ -> %{}
      end

    case args do
      %{"ref" => id} when is_binary(id) ->
        case Refs.expand(id, Map.take(args, ~w(question section lines jq))) do
          {:ok, text} -> text
          {:error, why} -> why
        end

      _ ->
        "Say which ref, in ref."
    end
  end

  ## The loop, streamed

  @doc """
  Streams the model's answer to the client as it comes, with `req`, the
  request to its server. Its words go on at once, byte for byte. Its tool
  calls are held until it's done: calls to expand are answered as
  `decide/3` says, and the model is asked again on the same stream, so the
  client sees one answer, with one role and one `[DONE]`. Once the client has
  gone, the model is stopped writing.
  """
  def relay(conn, req, body), do: relay(conn, req, body, @rounds, MapSet.new(), false)

  defp relay(conn, req, body, rounds, seen, role?) do
    # Later rounds go on the same stream, so their role isn't said again.
    again? = rounds < @rounds

    s = %{
      conn: conn,
      rest: "",
      calls: %{},
      said: [],
      finish: nil,
      usage: nil,
      base: nil,
      role?: role?,
      again?: again?,
      gone?: false
    }

    Process.put(@table, s)
    reply = Req.post(Keyword.merge(req, json: body, into: &collect/2))
    s = Process.delete(@table)

    case reply do
      _ when s.gone? ->
        s.conn

      {:ok, %{status: 200}} ->
        calls = s.calls |> Enum.sort() |> Enum.map(&elem(&1, 1))

        case decide(calls, rounds, seen) do
          {:again, expands, seen} -> relay(s.conn, req, expanded(body, s, expands), rounds - 1, seen, s.role?)
          {:done, theirs, stripped?} -> ended(s, theirs, finish(s, theirs, stripped?))
        end

      {:ok, %{status: status, body: said}} when s.conn.state != :chunked ->
        s.conn |> put_resp_content_type("application/json") |> send_resp(status, said)

      {:error, _} when s.conn.state != :chunked ->
        error = %{error: %{message: "The large model's server didn't answer.", type: "server_error"}}
        s.conn |> put_resp_content_type("application/json") |> send_resp(502, JSON.encode!(error))

      # Cut off after the client had some of it: it's told it's over.
      _ ->
        ended(s, [], "stop")
    end
  end

  # An answer goes on to the client as it comes. What went wrong is kept whole.
  defp collect({:data, data}, {r, %{status: 200} = resp}) do
    s = events(Process.get(@table), data)
    Process.put(@table, s)
    if s.gone?, do: {:halt, {r, resp}}, else: {:cont, {r, resp}}
  end

  defp collect({:data, data}, {r, resp}), do: {:cont, {r, %{resp | body: resp.body <> data}}}

  # The request, with what the model said and what its refs hold, to be asked again.
  defp expanded(body, s, expands) do
    said = IO.iodata_to_binary(s.said)
    message = %{"role" => "assistant", "content" => if(said == "", do: nil, else: said), "tool_calls" => expands}
    Map.update!(body, "messages", &(&1 ++ [message | results(expands)]))
  end

  # Why it stopped, as the client's told: not for calls it never sees.
  defp finish(_, [], true), do: "stop"
  defp finish(%{finish: why}, _, _) when why != nil, do: why
  defp finish(_, [], _), do: "stop"
  defp finish(_, _, _), do: "tool_calls"

  # Whole events, each ended by a blank line; the rest waits for more.
  defp events(s, data) do
    [rest | whole] = String.split(s.rest <> String.replace(data, "\r\n", "\n"), "\n\n") |> Enum.reverse()
    Enum.reduce(Enum.reverse(whole), %{s | rest: rest}, &event/2)
  end

  defp event(_, %{gone?: true} = s), do: s

  defp event(raw, s) do
    payload = for "data:" <> d <- String.split(raw, "\n"), into: "", do: String.trim_leading(d)

    case JSON.decode(payload) do
      {:ok, %{} = chunk} -> chunked(s, raw, chunk)
      # [DONE], a comment, or what isn't JSON: [DONE] is sent once, at the end.
      _ -> s
    end
  end

  defp chunked(s, raw, chunk) do
    s = %{s | base: s.base || Map.take(chunk, ~w(id object created model system_fingerprint))}
    s = if is_map(chunk["usage"]), do: %{s | usage: chunk["usage"]}, else: s

    case chunk["choices"] do
      [%{} = choice | _] ->
        delta = if is_map(choice["delta"]), do: choice["delta"], else: %{}
        calls = if is_list(delta["tool_calls"]), do: delta["tool_calls"], else: []
        s = %{held(s, calls) | finish: choice["finish_reason"] || s.finish}
        s = if is_binary(delta["content"]), do: %{s | said: [s.said, delta["content"]]}, else: s
        shown = delta |> Map.delete("tool_calls") |> then(&if(s.again? and s.role?, do: Map.delete(&1, "role"), else: &1))

        cond do
          # As it came, when nothing in it is held.
          shown == delta and choice["finish_reason"] == nil and not is_map(chunk["usage"]) ->
            sent(s, raw <> "\n\n", delta)

          Enum.any?(shown, fn {_, v} -> v not in [nil, ""] end) ->
            part = Map.put(Map.delete(chunk, "usage"), "choices", [%{choice | "delta" => shown} |> Map.put("finish_reason", nil)])
            sent(s, "data: #{JSON.encode!(part)}\n\n", shown)

          true ->
            s
        end

      _ ->
        s
    end
  end

  # Tool calls come in pieces, by index: its id, type and name first, then its arguments a bit at a time.
  defp held(s, calls) do
    Enum.reduce(calls, s, fn piece, s ->
      i = piece["index"] || map_size(s.calls)
      call = s.calls[i] || %{"id" => nil, "type" => "function", "function" => %{"name" => "", "arguments" => ""}}
      f = piece["function"] || %{}

      call = %{
        call
        | "id" => call["id"] || piece["id"],
          "function" => %{
            "name" => if(call["function"]["name"] == "", do: f["name"] || "", else: call["function"]["name"]),
            "arguments" => call["function"]["arguments"] <> (f["arguments"] || "")
          }
      }

      %{s | calls: Map.put(s.calls, i, call)}
    end)
  end

  defp sent(s, bytes, delta) do
    case chunk(started(s.conn), bytes) do
      {:ok, conn} -> %{s | conn: conn, role?: s.role? or Map.has_key?(delta, "role")}
      {:error, _} -> %{s | gone?: true}
    end
  end

  # The client's calls, numbered from 0, why it stopped, how much it used, and [DONE].
  defp ended(s, calls, finish) do
    Whittle.Stats.used(s.usage)
    base = Map.put(s.base || %{}, "object", "chat.completion.chunk")
    role = if s.role?, do: %{}, else: %{"role" => "assistant"}
    part = fn delta, finish -> Map.put(base, "choices", [%{"index" => 0, "delta" => delta, "finish_reason" => finish}]) end

    calls =
      for {call, i} <- Enum.with_index(calls),
          do: part.(Map.merge(if(i == 0, do: role, else: %{}), %{"tool_calls" => [Map.put(call, "index", i)]}), nil)

    done = part.(if(calls == [], do: role, else: %{}), finish)
    used = if s.usage, do: [Map.merge(base, %{"choices" => [], "usage" => s.usage})], else: []

    parts = Enum.map(calls ++ [done] ++ used, &"data: #{JSON.encode!(&1)}\n\n") ++ ["data: [DONE]\n\n"]

    Enum.reduce_while(parts, started(s.conn), fn p, c ->
      case chunk(c, p) do
        {:ok, c} -> {:cont, c}
        {:error, _} -> {:halt, c}
      end
    end)
  end

  @doc "A connection that's sending events, started if it wasn't."
  def started(%{state: :chunked} = conn), do: conn

  def started(conn) do
    conn |> put_resp_content_type("text/event-stream") |> put_resp_header("cache-control", "no-cache") |> send_chunked(200)
  end
end
