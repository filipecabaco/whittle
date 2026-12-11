defmodule Whittle.ACP do
  @moduledoc """
  Lets any editor or app that speaks the Agent Client Protocol talk to Whittle:
  https://agentclientprotocol.com. It starts `whittle acp`, and they exchange
  lines of JSON.

  A request becomes a look-up, and its answer. A change is put to the person as a
  permission request, and only runs if they allow it.

  What no small model does goes to Pi, if it's installed: see `Whittle.ACP.Pi`.
  Each prompt is put to the smallest that would do, as `Whittle.Decide` says,
  so the large model is only used when it's needed. `/large` sends one to Pi
  anyway, and `/NAME` to the small model called that.
  """
  alias Whittle.{ACP.Answer, ACP.Pi, ACP.Store, Decide, Kit, Models, Runner}

  @version 1

  @doc "Serves until the other end goes away."
  def serve do
    listen()
    # Small models share the Runner's model process, so one needn't load again each time.
    Runner.started()
    loop(new(&IO.write(&1), &Answer.give/2, pi: Pi.ready?(), sort: &Runner.sort/1))
  end

  @doc """
  Sends this process each line read, as `{:line, line}`, then `:done`. They're
  read apart, so what's said during a long answer gets through. What it starts
  is linked to it, so exits come as messages.
  """
  def listen do
    # Only the protocol may go to stdout.
    Logger.configure(level: :none)
    Process.flag(:trap_exit, true)
    main = self()
    spawn_link(fn -> read(main) end)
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

  @doc """
  Where it starts. `write` is given each line to send, and `answer` works out a
  reply. Options: `:pi`, whether Pi takes what small models don't, and `:sort`,
  to ask a small model which one a request is for.
  """
  def new(write, answer \\ &Answer.give/2, opts \\ []),
    do: %{
      write: write,
      answer: answer,
      pi: opts[:pi] || false,
      sort: opts[:sort],
      sessions: %{},
      turns: %{},
      asked: %{},
      ports: %{},
      next: 1,
      ready: false
    }

  defp loop(s) do
    receive do
      :done ->
        for {pid, _} <- s.turns, do: stop(pid)
        for {port, _} <- s.ports, do: Pi.close(port)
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

  # From Pi.
  def handle({port, {:data, {kind, part}}}, s) when is_port(port) do
    case s.ports[port] do
      nil ->
        s

      session ->
        {line, s} = line(s, session, kind, part)
        if line, do: from_pi(s, session, line), else: s
    end
  end

  def handle({port, {:exit_status, _}}, s) when is_port(port) do
    case s.ports[port] do
      nil -> s
      session -> pi_gone(s, session)
    end
  end

  def handle(_, s), do: s

  ## Requests

  defp request("initialize", _, id, s) do
    result(s, id, %{
      protocolVersion: @version,
      agentInfo: %{name: "whittle", title: "Whittle", version: to_string(Application.spec(:whittle, :vsn))},
      agentCapabilities: %{
        loadSession: s.pi,
        mcpCapabilities: %{http: s.pi, sse: false},
        promptCapabilities: %{image: s.pi, audio: false, embeddedContext: true},
        sessionCapabilities: if(s.pi, do: %{close: %{}, list: %{}, additionalDirectories: %{}}, else: %{close: %{}})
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
        s = put_in(s.sessions[session], %{cwd: cwd, pending: nil, folders: folders(params), servers: params["mcpServers"]})

        case if(s.pi, do: start_pi(s, session, nil), else: {:ok, s, nil}) do
          {:ok, s, options} ->
            result(s, id, Map.reject(%{sessionId: session, configOptions: options}, fn {_, v} -> v == nil end))
            commands(s, session)

          {:error, s} ->
            error(s, id, -32603, "Pi didn't start. Run `#{System.get_env("WHITTLE_PI") || "pi"}` in that folder to see why.")
        end

      _ ->
        error(s, id, -32602, "cwd must be a full path.")
    end
  end

  defp request("session/load", %{"sessionId" => session, "cwd" => "/" <> _ = cwd} = params, id, %{pi: true} = s) do
    case Store.find(session) do
      %{"file" => file} when is_binary(file) ->
        s = put_in(s.sessions[session], %{cwd: cwd, pending: nil, folders: folders(params), servers: params["mcpServers"]})

        case start_pi(s, session, file) do
          {:ok, s, options} ->
            {messages, s} = ask_pi(s, session, %{type: "get_messages"})
            for u <- Pi.replay((messages || %{})["messages"]), do: update(s, session, u)
            s |> commands(session) |> result(id, %{configOptions: options})

          {:error, s} ->
            error(s, id, -32603, "Pi couldn't open that session.")
        end

      _ ->
        error(s, id, -32602, "There's no session called that.")
    end
  end

  defp request("session/list", params, id, %{pi: true} = s) do
    sessions =
      for x <- Store.all(), params["cwd"] in [nil, x["cwd"]] do
        %{
          sessionId: x["id"],
          cwd: x["cwd"],
          title: x["title"],
          updatedAt: x["updatedAt"],
          additionalDirectories: x["folders"] || []
        }
      end

    result(s, id, %{sessions: Enum.take(sessions, 200)})
  end

  defp request("session/set_config_option", %{"sessionId" => session, "configId" => "model", "value" => value}, id, s)
       when is_binary(value) do
    with %{port: _} <- s.sessions[session],
         [provider, model] <- String.split(value, "/", parts: 2),
         {%{} = _, s} <- ask_pi(s, session, %{type: "set_model", provider: provider, modelId: model}) do
      {s, options} = options(s, session)
      result(s, id, %{configOptions: options})
    else
      {nil, s} -> error(s, id, -32602, "Pi couldn't use that model.")
      _ -> error(s, id, -32602, "There's no model called that.")
    end
  end

  defp request("session/prompt", %{"sessionId" => session} = params, id, s) do
    case s.sessions[session] do
      nil ->
        error(s, id, -32602, "There's no session called that.")

      %{cwd: cwd, pending: pending} = here ->
        cond do
          Enum.any?(s.turns, fn {_, t} -> t.session == session end) or here[:turn] != nil ->
            error(s, id, -32600, "Whittle is still answering in that session.")

          true ->
            case route(params["prompt"], s) do
              {:pi, message, images} ->
                Pi.send_to(here.port, %{type: "prompt", message: message, images: images})
                Store.touched(session, title(message))
                put_in(s.sessions[session][:turn], id)

              :small ->
                turn(s, session, id, %{prompt: params["prompt"], cwd: cwd, pending: pending})
            end
        end
    end
  end

  defp request("session/close", params, id, s) do
    s = cancel(s, params["sessionId"])

    s =
      with(
        %{port: port} <- s.sessions[params["sessionId"]],
        do: tap(%{s | ports: Map.delete(s.ports, port)}, fn _ -> Pi.close(port) end),
        else: (_ -> s)
      )

    result(s, id, %{})
    %{s | sessions: Map.delete(s.sessions, params["sessionId"])}
  end

  defp request(method, _, id, s), do: error(s, id, -32601, "Whittle doesn't do #{String.slice(method, 0, 60)}.")

  defp notice("session/cancel", params, s) do
    session = params["sessionId"]

    s =
      case s.sessions[session] do
        %{port: port, turn: turn} when port != nil and turn != nil ->
          Pi.send_to(port, %{type: "abort"})
          put_in(s.sessions[session][:stopped], true)

        _ ->
          s
      end

    cancel(s, session)
  end

  defp notice(_, _, s), do: s

  # What they said to a permission request.
  defp reply(id, m, s) do
    {pid, asked} = Map.pop(s.asked, id)

    case pid do
      {:pi, session, ui} ->
        yes = match?(%{"outcome" => "selected", "optionId" => "yes"}, m["result"]["outcome"])

        with %{port: port} when port != nil <- s.sessions[session],
             do: Pi.send_to(port, %{type: "extension_ui_response", id: ui, confirmed: yes})

      pid when is_pid(pid) ->
        send(pid, {:said, m["result"]["outcome"]})

      _ ->
        :ok
    end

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

  ## Which takes it

  @doc """
  Whether a small model or Pi takes a prompt: `:small`, or `{:pi, message,
  images}`. Pi only takes it if there is one.
  """
  def route(prompt, s) do
    {words, files, images} = Pi.prompt(prompt)
    words = String.trim(words)

    cond do
      not s.pi ->
        :small

      Regex.match?(~r/\A\/(large|pi)\b/i, words) ->
        {:pi, Pi.message(Regex.replace(~r/\A\/(large|pi)\s*/i, words, ""), files), images}

      words =~ ~r/\A\/([a-z][a-z0-9-]*)/ ->
        [_, name] = Regex.run(~r/\A\/([a-z][a-z0-9-]*)/, words)
        if named?(name), do: :small, else: {:pi, Pi.message(words, files), images}

      images != [] or files != [] or words == "" ->
        {:pi, Pi.message(words, files), images}

      Decide.pick(words, sort: s.sort).model != nil ->
        :small

      true ->
        {:pi, words, images}
    end
  end

  ## Pi

  defp folders(params), do: for(d <- List.wrap(params["additionalDirectories"]), is_binary(d), String.starts_with?(d, "/"), do: d)

  defp start_pi(s, session, file) do
    here = s.sessions[session]

    case open_pi(here, file) do
      {port, ext} -> started_pi(s, session, here, port, ext)
      nil -> {:error, %{s | sessions: Map.delete(s.sessions, session)}}
    end
  end

  # Such as when someone else made the folder its extension goes in.
  defp open_pi(here, file) do
    Pi.open(here.cwd, here.servers, here.folders, file)
  rescue
    _ -> nil
  end

  defp started_pi(s, session, here, port, ext) do
    s = %{s | ports: Map.put(s.ports, port, session)}
    s = put_in(s.sessions[session], Map.merge(here, %{port: port, buffer: "", turn: nil, waiting: nil}))
    {state, s} = ask_pi(s, session, %{type: "get_state"})
    # Pi has loaded its extensions once it answers, so what they were given goes.
    File.rm(ext)

    case state do
      %{} ->
        Store.put(session, %{"cwd" => here.cwd, "folders" => here.folders, "file" => state["sessionFile"]})
        {s, options} = options(s, session)
        {:ok, s, options}

      nil ->
        if s.sessions[session].port, do: Pi.close(port)
        {:error, %{s | ports: Map.delete(s.ports, port), sessions: Map.delete(s.sessions, session)}}
    end
  end

  defp options(s, session) do
    {state, s} = ask_pi(s, session, %{type: "get_state"})
    {models, s} = ask_pi(s, session, %{type: "get_available_models"})
    {s, List.wrap(Pi.models(models, state["model"]))}
  end

  # Waits for Pi's answer to one command. Whatever else it says meanwhile is passed on.
  defp ask_pi(s, session, command) do
    id = "whittle-#{s.next}"
    s = %{s | next: s.next + 1}
    port = s.sessions[session].port
    Pi.send_to(port, Map.put(command, :id, id))
    await(s, session, port, id)
  end

  defp await(s, session, port, id) do
    receive do
      {^port, {:data, {kind, part}}} ->
        case line(s, session, kind, part) do
          {nil, s} ->
            await(s, session, port, id)

          {line, s} ->
            case JSON.decode(line) do
              {:ok, %{"type" => "response", "id" => ^id} = r} -> {if(r["success"], do: r["data"] || %{}), s}
              _ -> await(from_pi(s, session, line), session, port, id)
            end
        end

      {^port, {:exit_status, _}} ->
        {nil, pi_gone(s, session)}
    after
      30_000 -> {nil, s}
    end
  end

  # Long lines come in parts.
  defp line(s, session, :noeol, part), do: {nil, update_in(s.sessions[session].buffer, &(&1 <> part))}

  defp line(s, session, :eol, part) do
    whole = s.sessions[session].buffer <> part
    {whole, put_in(s.sessions[session].buffer, "")}
  end

  defp from_pi(s, session, line) do
    case JSON.decode(line) do
      {:ok, %{"type" => "extension_ui_request"} = r} ->
        ui(s, session, r)

      {:ok, %{} = record} ->
        {updates, done} = Pi.updates(record)
        for u <- updates, do: update(s, session, u)

        case {done, s.sessions[session][:turn]} do
          {{:done, why}, id} when id != nil ->
            # Once it's been stopped, that's how it ended, even if Pi finished first.
            why = if s.sessions[session][:stopped], do: "cancelled", else: why
            result(s, id, %{stopReason: why})
            update_in(s.sessions[session], &Map.merge(&1, %{turn: nil, stopped: false}))

          _ ->
            s
        end

      _ ->
        s
    end
  end

  # Pi's extensions can ask. Only a yes or no can be put to the person here.
  defp ui(s, session, %{"id" => id, "method" => "confirm"} = r) do
    asked = "pi-#{s.next}"

    send_line(s, %{
      id: asked,
      method: "session/request_permission",
      params: %{
        sessionId: session,
        toolCall: %{
          toolCallId: "pi-ui-#{id}",
          title: r["title"] || "Pi asks",
          content: Answer.words(r["message"] || "")
        },
        options: [%{optionId: "yes", name: "Yes", kind: "allow_once"}, %{optionId: "no", name: "No", kind: "reject_once"}]
      }
    })

    %{s | next: s.next + 1, asked: Map.put(s.asked, asked, {:pi, session, id})}
  end

  defp ui(s, session, %{"id" => id, "method" => method}) when method in ~w(select input editor) do
    Pi.send_to(s.sessions[session].port, %{type: "extension_ui_response", id: id, cancelled: true})
    s
  end

  defp ui(s, session, %{"method" => "notify", "message" => m}) when is_binary(m) do
    update(s, session, %{sessionUpdate: "agent_thought_chunk", content: %{type: "text", text: "\n#{m}\n"}})
    s
  end

  defp ui(s, _, _), do: s

  defp pi_gone(s, session) do
    here = s.sessions[session]
    s = %{s | ports: Map.reject(s.ports, fn {_, x} -> x == session end)}

    if here[:turn] do
      update(s, session, text("\n\nPi stopped."))
      result(s, here.turn, %{stopReason: "end_turn"})
    end

    put_in(s.sessions[session], Map.merge(here, %{turn: nil, port: nil}))
  end

  defp title(message), do: message |> String.split("\n") |> hd() |> String.slice(0, 80)

  ## Saying

  def text(words), do: %{sessionUpdate: "agent_message_chunk", content: %{type: "text", text: words}}

  defp commands(s, session),
    do: tap(s, &update(&1, session, %{sessionUpdate: "available_commands_update", availableCommands: commands()}))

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
