defmodule Whittle.ACP do
  @moduledoc """
  Lets any editor or app that speaks the Agent Client Protocol talk to Whittle:
  https://agentclientprotocol.com. It starts `whittle acp`, and they exchange
  lines of JSON.

  A request becomes a look-up, and its answer. A change is put to the person as a
  permission request, and only runs if they allow it.
  """
  alias Whittle.{ACP.Answer, Kit, Models}

  @version 1

  @doc "Serves until the other end goes away."
  def serve do
    # Only the protocol may go to stdout.
    Logger.configure(level: :none)
    Process.flag(:trap_exit, true)
    main = self()
    spawn_link(fn -> read(main) end)
    loop(new(&IO.write(&1)))
  end

  defp read(main) do
    case IO.read(:stdio, :line) do
      line when is_binary(line) ->
        send(main, {:line, line})
        read(main)

      _ ->
        send(main, :done)
    end
  end

  @doc "Where it starts. `write` is given each line to send, and `answer` works out a reply."
  def new(write, answer \\ &Answer.give/2),
    do: %{write: write, answer: answer, sessions: %{}, turns: %{}, asked: %{}, next: 1, ready: false}

  defp loop(s) do
    receive do
      :done ->
        for {pid, _} <- s.turns, do: stop(pid)
        :ok

      message ->
        loop(handle(message, s))
    end
  end

  ## What can happen

  @doc "Takes in one message, and returns what's changed."
  def handle({:line, line}, s) do
    case JSON.decode(line) do
      {:ok, %{"method" => method, "id" => id} = m} when is_binary(method) -> request(method, params(m), id, s)
      {:ok, %{"method" => method} = m} when is_binary(method) -> notice(method, params(m), s)
      {:ok, %{"id" => id} = m} -> reply(id, m, s)
      {:ok, _} -> error(s, nil, -32600, "That isn't a request.")
      _ -> if String.trim(line) == "", do: s, else: error(s, nil, -32700, "That isn't JSON.")
    end
  end

  # From an answer being worked out.
  def handle({:update, pid, update}, s) do
    if turn = s.turns[pid], do: update(s, turn.session, update)
    s
  end

  def handle({:ask, pid, params}, s) do
    case s.turns[pid] do
      nil ->
        s

      turn ->
        id = "whittle-#{s.next}"
        send_line(s, %{id: id, method: "session/request_permission", params: Map.put(params, :sessionId, turn.session)})
        %{s | next: s.next + 1, asked: Map.put(s.asked, id, pid)}
    end
  end

  def handle({:pending, pid, pending}, s) do
    case s.turns[pid] do
      nil -> s
      turn -> put_in(s.sessions[turn.session].pending, pending)
    end
  end

  # An answer is finished, or it broke.
  def handle({:EXIT, pid, why}, s) do
    case s.turns[pid] do
      nil ->
        s

      turn ->
        if why != :normal, do: update(s, turn.session, text("Something went wrong."))
        result(s, turn.id, %{stopReason: "end_turn"})
        over(s, pid)
    end
  end

  def handle(_, s), do: s

  ## Requests

  defp request("initialize", _, id, s) do
    result(s, id, %{
      protocolVersion: @version,
      agentInfo: %{name: "whittle", title: "Whittle", version: to_string(Application.spec(:whittle, :vsn))},
      agentCapabilities: %{
        loadSession: false,
        promptCapabilities: %{image: false, audio: false, embeddedContext: true},
        sessionCapabilities: %{close: %{}}
      },
      authMethods: []
    })

    %{s | ready: true}
  end

  defp request(_, _, id, %{ready: false} = s), do: error(s, id, -32600, "Send initialize first.")
  defp request("authenticate", _, id, s), do: result(s, id, %{})

  defp request("session/new", params, id, s) do
    case params["cwd"] do
      "/" <> _ = cwd ->
        session = "whittle-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
        s = put_in(s.sessions[session], %{cwd: cwd, pending: nil})
        result(s, id, %{sessionId: session})
        update(s, session, %{sessionUpdate: "available_commands_update", availableCommands: commands()})
        s

      _ ->
        error(s, id, -32602, "cwd must be a full path.")
    end
  end

  defp request("session/prompt", %{"sessionId" => session} = params, id, s) do
    case s.sessions[session] do
      nil ->
        error(s, id, -32602, "There's no session called that.")

      %{cwd: cwd, pending: pending} ->
        if Enum.any?(s.turns, fn {_, t} -> t.session == session end),
          do: error(s, id, -32600, "Whittle is still answering in that session."),
          else: turn(s, session, id, %{prompt: params["prompt"], cwd: cwd, pending: pending})
    end
  end

  defp request("session/close", params, id, s) do
    s = cancel(s, params["sessionId"])
    result(s, id, %{})
    %{s | sessions: Map.delete(s.sessions, params["sessionId"])}
  end

  defp request(method, _, id, s), do: error(s, id, -32601, "Whittle doesn't do #{String.slice(method, 0, 60)}.")

  defp notice("session/cancel", params, s), do: cancel(s, params["sessionId"])
  defp notice(_, _, s), do: s

  # What they said to a permission request.
  defp reply(id, m, s) do
    {pid, asked} = Map.pop(s.asked, id)
    if pid, do: send(pid, {:said, m["result"]["outcome"]})
    %{s | asked: asked}
  end

  defp turn(s, session, id, work) do
    main = self()
    answer = s.answer

    pid =
      spawn_link(fn ->
        receive do: (:go -> :ok)
        Process.put(:whittle_folder, work.cwd)
        answer.(work, main)
      end)

    s = put_in(s.sessions[session].pending, nil)
    s = put_in(s.turns[pid], %{session: session, id: id})
    send(pid, :go)
    s
  end

  defp cancel(s, session) do
    Enum.reduce(s.turns, s, fn {pid, turn}, s ->
      if turn.session == session do
        stop(pid)
        result(s, turn.id, %{stopReason: "cancelled"})
        over(s, pid)
      else
        s
      end
    end)
  end

  defp stop(pid) do
    Process.unlink(pid)
    Process.exit(pid, :kill)
  end

  defp over(s, pid), do: %{s | turns: Map.delete(s.turns, pid), asked: Map.reject(s.asked, fn {_, p} -> p == pid end)}

  ## Saying

  def text(words), do: %{sessionUpdate: "agent_message_chunk", content: %{type: "text", text: words}}

  defp commands do
    models = for m <- Models.all(), m["kind"] in ["cli", "text", "command", "writer"] or m["name"] == "jq", do: m

    for m <- models do
      %{name: m["name"], description: m["about"], input: %{hint: hint(m)}}
    end
  end

  defp hint(%{"name" => "jq"}), do: "what to pick out of the JSON you attach"
  defp hint(%{"examples" => [[text, _] | _]}), do: text
  defp hint(_), do: "what you want"

  @doc "Whether something is one of the models a request can name."
  def named?(name),
    do:
      name == "jq" or Enum.any?(Kit.all(), &(&1["name"] == name)) or
        match?({:ok, %{"kind" => k}} when k in ["text", "command", "writer"], Models.get(name))

  defp params(%{"params" => %{} = p}), do: p
  defp params(_), do: %{}

  defp update(s, session, update), do: send_line(s, %{method: "session/update", params: %{sessionId: session, update: update}})
  defp result(s, id, result), do: tap(s, &send_line(&1, %{id: id, result: result}))
  defp error(s, id, code, why), do: tap(s, &send_line(&1, %{id: id, error: %{code: code, message: why}}))
  defp send_line(s, m), do: s.write.(JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n")
end
