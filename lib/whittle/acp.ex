defmodule Whittle.ACP do
  @moduledoc """
  Lets any editor or app that speaks the Agent Client Protocol talk to Whittle:
  https://agentclientprotocol.com. It starts `whittle acp`, and they exchange
  lines of JSON.

  Each prompt is put to the smallest model that would do, as `Whittle.Coordinator`
  says. A request becomes a look-up, and its answer. A change is put to the
  person as a permission request, and only runs if they allow it.

  What no small model does, and anything after `/large`, goes to the session's
  large model (`Whittle.Teacher`), which Whittle starts when it's wanted: the
  default, unless another is picked with the session's `model` option, or
  `/large:NAME` for one prompt. How much it thinks first is the session's
  `effort` option (`Whittle.Large.Effort`); left at default, the orchestrator
  may choose, else it's the model's default. It's given what was said earlier
  in the session. Sessions are kept, and can be opened again: see `Whittle.ACP.Sessions`. It works through what
  the app lends it: its files, its terminal and its MCP servers, beside the
  person's own (`Whittle.MCPServers`), in the
  session's folders, and the app asks the person before anything changes. See
  `Whittle.ACP.Tools`. A session can belong to one of the person's projects
  (`Whittle.Projects`), named in `_meta.whittle.project`: the large model is told its
  brief and what's remembered of it as the session opens, and can use its folders. `/NAME` asks the small model called that, or has the
  large model use the skill called that.

  Only what the person asked is routed. A chat handed over from another agent
  comes with what was said so far: the large model is told it, all session
  long, and no small model ever sees it. See `Whittle.ACP.Prompt`.

  Each turn is one task for `Whittle.Coordinator`, kept until the turn ends.
  When the small model a prompt went to can't answer it, the prompt goes to the
  session's large model, if there is one, told what was tried.
  """
  alias Whittle.{
    ACP.Answer,
    ACP.Attached,
    ACP.Folders,
    ACP.Open,
    ACP.MCPClient,
    ACP.Picture,
    ACP.Prompt,
    ACP.Sessions,
    ACP.SkillFinder,
    Coordinator,
    Projects,
    Orchestrator,
    Scan,
    Refs,
    Runner,
    Teacher
  }

  alias Whittle.Large.Effort

  @version 1
  # Turns of a session that are kept. The large model's given all of them, and `Whittle.Large.Fit` makes room
  # only when they're more than it reads, saying so.
  @stored 2_000

  @doc "Serves until the other end goes away."
  def serve do
    listen()
    # Small models share the Runner's model process, so one needn't load again each time.
    Runner.started()
    loop(new(&IO.write(&1), &Answer.give/2, sort: &Runner.sort/1))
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
  small model's reply. Options: `:large`, which works out the large model's,
  `:sort`, to ask a small model which one a request is for, `:named`, the one
  small model that takes every prompt, and `:coordinator`, more for
  `Whittle.Coordinator.answer/2`, for tests.
  """
  def new(write, answer \\ &Answer.give/2, opts \\ []),
    do: %{
      write: write,
      answer: answer,
      large: opts[:large] || (&Answer.large/2),
      sort: opts[:sort],
      coordinator: opts[:coordinator] || [],
      # The one small model that takes every prompt, for `Whittle.MCP.Agent`, which has decided already.
      named: opts[:named],
      # The version installed since this Whittle started, if any (`Whittle.Installed`).
      installed: opts[:installed] || fn -> Whittle.Installed.newer() end,
      caps: %{},
      sessions: %{},
      turns: %{},
      finding: %{},
      asked: %{},
      next: 1,
      ready: false
    }

  defp loop(s) do
    receive do
      :done ->
        for {pid, _} <- Map.merge(s.turns, s.finding), do: stop(pid)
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

  # From an answer being worked out. What it says is kept, for the large model next time.
  def handle({:update, pid, update}, s) do
    case s.turns[pid] do
      nil ->
        s

      turn ->
        update(s, turn.session, update)

        case update do
          %{sessionUpdate: "agent_message_chunk", content: %{text: text}} -> update_in(s.turns[pid].said, &[&1 | text])
          _ -> s
        end
    end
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

  # A tool the large model uses, asked of the app.
  # Or of finding a session's skills.
  def handle({:call, pid, ref, method, params}, s) do
    case s.turns[pid] || s.finding[pid] do
      nil ->
        s

      %{session: session} ->
        id = "whittle-#{s.next}"
        send_line(s, %{id: id, method: method, params: Map.put(params, :sessionId, session)})
        s = if method == "terminal/release", do: terminals(s, pid, &List.delete(&1, params.terminalId)), else: s
        %{s | next: s.next + 1, asked: Map.put(s.asked, id, {pid, ref, method})}
    end
  end

  # A session's skills are found. A turn waiting for them hears too.
  def handle({:skills, pid, skills}, s) do
    case Map.pop(s.finding, pid) do
      {nil, _} ->
        s

      {%{session: session}, finding} ->
        for {turn, %{session: ^session}} <- s.turns, do: send(turn, {:skills, skills})
        s = %{s | finding: finding}
        # The list of what can follow a `/` is sent again, with them in it.
        if s.sessions[session], do: s.sessions[session].skills |> put_in(skills) |> commands(session), else: s
    end
  end

  def handle({:allow, pid, tool}, s) do
    case s.turns[pid] do
      nil -> s
      turn -> update_in(s.sessions[turn.session].allowed, &MapSet.put(&1, tool))
    end
  end

  # Where paths the app's terminal resolved really are, kept for the session's next turns.
  def handle({:known, pid, found}, s) when is_map(found) do
    case s.turns[pid] do
      nil -> s
      turn -> update_in(s.sessions[turn.session].known, &Folders.remember(&1, found))
    end
  end

  def handle({:kept, pid, messages}, s), do: if(s.turns[pid], do: put_in(s.turns[pid].messages, messages), else: s)

  # What was asked, as the model was given it: with the pictures sent, and the text of the files it links to.
  def handle({:given, pid, message}, s), do: if(s.turns[pid], do: put_in(s.turns[pid][:given], message), else: s)

  # What's above the chat, for its next turn to start the same way (see `Whittle.ACP.Answer`). It counts once the turn's kept.
  def handle({:told, pid, told}, s), do: if(s.turns[pid], do: put_in(s.turns[pid][:told], told), else: s)

  # Why the turn ends, when it isn't that the answer's done, such as the step cap: ACP's max_turn_requests.
  def handle({:stop_reason, pid, why}, s) when is_binary(why),
    do: if(s.turns[pid], do: put_in(s.turns[pid][:stop], why), else: s)

  # An MCP server is connected, or couldn't be. A turn waiting for it hears too.
  def handle({:mcp, session, name, said}, s) do
    case s.sessions[session] do
      nil ->
        with {:ok, server} <- said, do: spawn(fn -> MCPClient.close(server) end)
        s

      _ ->
        for {pid, %{session: ^session}} <- s.turns, do: send(pid, {:mcp, name, said})
        put_in(s.sessions[session].mcp[name], said)
    end
  end

  def handle({:pending, pid, pending}, s) do
    case s.turns[pid] do
      nil -> s
      turn -> put_in(s.sessions[turn.session].pending, pending)
    end
  end

  # An answer is finished, or it broke.
  # Finding skills broke, so there are none. Whatever ends, nothing it asked is waited for.
  def handle({:EXIT, pid, why}, s) do
    case s.turns[pid] do
      nil when is_map_key(s.finding, pid) ->
        s |> unrun(s.finding[pid]) |> then(&handle({:skills, pid, []}, &1)) |> unask(pid)

      nil ->
        unask(s, pid)

      turn ->
        if why != :normal, do: update(s, turn.session, text("Something went wrong."))
        # The app shows what was said; one that reads the result, as `whittle mcp` does, sees it broke.
        broke = if why != :normal, do: %{_meta: %{"whittle/broke" => true}}, else: %{}
        stop = if why == :normal, do: turn[:stop] || "end_turn", else: "end_turn"
        # Kept before it's said to be done, as the app may open the session again, or delete it, at once.
        s = if why == :normal, do: kept(s, turn), else: unrun(s, turn)
        result(s, turn.id, Map.put(broke, :stopReason, stop))
        Coordinator.finish(turn.task)
        over(s, pid)
    end
  end

  def handle(_, s), do: s

  # Each turn is kept whole, so a tool's result never loses the call it answers.
  # The history is what the model was sent, to the letter: its server reads again all
  # that follows what changed, which on a full Mac can be the whole chat. So a long
  # result stays as it was, until `Whittle.Large.Fit` needs the room. On disk it's a
  # ref (see `Whittle.Refs`), which says what it is and how to read more, and a chat
  # opened again starts from that.
  defp kept(s, %{session: session, asked: asked, said: said} = turn) do
    said = IO.iodata_to_binary(said)
    messages = turn.messages || [%{role: "assistant", content: said}]

    if s.sessions[session] && (said != "" or turn.messages != nil) do
      here = s.sessions[session]
      given = [%{role: "user", content: turn[:given] || asked} | messages]
      saved = [%{role: "user", content: asked} | messages |> Enum.reject(&Picture.message?/1) |> referred()]
      history = Picture.latest_of(here.history ++ [given])

      s =
        put_in(
          s.sessions[session],
          Map.merge(here, %{
            history: Enum.take(history, -@stored),
            told: Map.get(turn, :told, here[:told]),
            saved: Enum.take((here[:saved] || here.history) ++ [saved], -@stored)
          })
        )

      # Named once, by the first thing asked, so the name stays as older turns go.
      s = update_in(s.sessions[session].title, &(&1 || Sessions.title(s.sessions[session].saved)))
      Sessions.save(session, %{s.sessions[session] | history: s.sessions[session].saved})
      s
    else
      s
    end
  end

  # Each result is matched to the calls just before it, as ids can repeat from one step to the next.
  defp referred(messages) do
    messages
    |> Enum.map_reduce(%{}, fn
      %{role: "tool", content: content} = m, names when is_binary(content) ->
        {%{m | content: Refs.maybe(content, source: names[m[:tool_call_id]])}, names}

      %{tool_calls: [_ | _] = calls} = m, _ ->
        {m, Map.new(calls, &{&1[:id], get_in(&1, [:function, :name])})}

      m, names ->
        {m, names}
    end)
    |> elem(0)
  end

  ## Requests

  # What the app can do for its agent says which tools the large model has.
  defp request("initialize", params, id, s) do
    # Who's asking, for `whittle stats`.
    with %{"name" => name} <- params["clientInfo"], do: Whittle.Stats.client(name)

    result(s, id, %{
      protocolVersion: @version,
      agentInfo: %{name: "whittle", title: "Whittle", version: to_string(Application.spec(:whittle, :vsn))},
      agentCapabilities: %{
        loadSession: true,
        mcpCapabilities: %{http: true, sse: false},
        promptCapabilities: %{image: Teacher.sees?() or Scan.here?(), audio: false, embeddedContext: true},
        sessionCapabilities: %{close: %{}, list: %{}, systemPrompt: %{}, additionalDirectories: %{}}
      },
      authMethods: []
    })

    caps = params["clientCapabilities"]
    %{s | ready: true, caps: if(is_map(caps), do: caps, else: %{})}
  end

  defp request(_, _, id, %{ready: false} = s), do: error(s, id, -32600, "Send initialize first.")
  defp request("authenticate", _, id, s), do: result(s, id, %{})

  defp request("session/new", params, id, s) do
    session = "whittle-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))

    case open(s, session, params, %{history: [], model: nil}) do
      {:ok, s} -> s |> result(id, %{sessionId: session, configOptions: options(s, session)}) |> commands(session)
      {:error, why} -> error(s, id, -32602, why)
    end
  end

  # A kept session: what was said is sent again, then it carries on.
  defp request("session/load", params, id, s) do
    with {:ok, kept} <- Sessions.load(params["sessionId"]),
         {:ok, s} <-
           open(s, kept["id"], params, %{
             history: kept["turns"],
             model: kept["model"],
             effort: if(Effort.level?(kept["effort"]), do: kept["effort"]),
             title: kept["title"],
             listed: kept["listed"] != false,
             project: kept["project"],
             earlier: if(is_binary(kept["earlier"]), do: kept["earlier"])
           }) do
      for update <- Sessions.replay(kept["turns"]), do: update(s, kept["id"], update)
      s |> result(id, %{configOptions: options(s, kept["id"])}) |> commands(kept["id"])
    else
      :error -> error(s, id, -32602, "There's no session called that.")
      {:error, why} -> error(s, id, -32602, why)
    end
  end

  defp request("session/list", params, id, s), do: result(s, id, %{sessions: Sessions.list(params["cwd"])})

  defp request("session/set_config_option", %{"sessionId" => session, "configId" => "model", "value" => name}, id, s) do
    cond do
      s.sessions[session] == nil ->
        error(s, id, -32602, "There's no session called that.")

      not is_map_key(Teacher.all(), name) ->
        error(s, id, -32602, "There's no large model called that.")

      true ->
        s = put_in(s.sessions[session].model, name)
        Sessions.save(session, s.sessions[session])
        result(s, id, %{configOptions: options(s, session)})
    end
  end

  # How much the large model thinks first, all session long: a level, or default for the model's own.
  defp request("session/set_config_option", %{"sessionId" => session, "configId" => "effort", "value" => level}, id, s) do
    cond do
      s.sessions[session] == nil ->
        error(s, id, -32602, "There's no session called that.")

      Teacher.all() == %{} or level not in ["default" | Effort.scale()] ->
        error(s, id, -32602, "Say how much it thinks first: default, #{Enum.join(Effort.scale(), ", ")}.")

      true ->
        s = put_in(s.sessions[session][:effort], if(level != "default", do: level))
        Sessions.save(session, s.sessions[session])
        result(s, id, %{configOptions: options(s, session)})
    end
  end

  defp request("session/set_config_option", _, id, s), do: error(s, id, -32602, "The options are model and effort.")

  defp request("session/prompt", %{"sessionId" => session} = params, id, s) do
    cond do
      s.sessions[session] == nil ->
        error(s, id, -32602, "There's no session called that.")

      Enum.any?(s.turns, fn {_, t} -> t.session == session end) ->
        error(s, id, -32600, "Whittle is still answering in that session.")

      true ->
        s |> heard(session, params["prompt"]) |> outdated(session) |> prompted(session, params, id)
    end
  end

  defp request("session/close", params, id, s) do
    s = s |> cancel(params["sessionId"]) |> unfind(params["sessionId"])

    for {_, said} <- (s.sessions[params["sessionId"]] || %{mcp: %{}}).mcp do
      case said do
        {:ok, server} -> spawn(fn -> MCPClient.close(server) end)
        {:connecting, pid} -> stop(pid)
        _ -> :ok
      end
    end

    result(s, id, %{})
    %{s | sessions: Map.delete(s.sessions, params["sessionId"])}
  end

  # What the person said of an answer, as `whittle good` and `whittle bad` take it:
  # `{"request": ID, "good": true, "note": "..."}`, the last this Whittle answered without a request.
  defp request("_whittle/feedback", params, id, s) when is_map(params) do
    case Whittle.Stats.feedback_json(params, last: :here) do
      {:ok, said} -> result(s, id, %{noted: true, said: said})
      {:error, why} -> error(s, id, -32602, why)
    end
  end

  defp request(method, _, id, s), do: error(s, id, -32601, "Whittle doesn't do #{String.slice(method, 0, 60)}.")

  # Starts the session's turn, with what answers it: `route/2` says which.
  defp prompted(s, session, params, id) do
    # The first thing asked orders the skills the model's told of, all chat long. An opened chat has it in what was said.
    s = update_in(s.sessions[session], &Map.put_new(&1, :first, if(&1.history == [], do: asked(params["prompt"]))))
    here = s.sessions[session]
    # Files it links to are read through the app as the turn starts (`Whittle.ACP.Attached`).
    attached = Attached.reader(params["prompt"], lent(s, here))
    images = Prompt.split(params["prompt"]).images

    case to_open(s, here, params["prompt"]) || route(params["prompt"], s) do
      {:open, message, file} ->
        work = Map.merge(large_work(s, here, message, nil, images), %{attached: attached, asked: message, open: file})
        turn(s, session, id, message, &Answer.open(&1, &2, straight(s.large)), work)

      {:small, message, decision} ->
        work = %{
          prompt: params["prompt"],
          cwd: here.cwd,
          auto: here[:auto],
          pending: here.pending,
          decision: decision,
          named: s[:named],
          coordinator: coordinator(s),
          escalate: if(Teacher.all() != %{}, do: {s.large, large_work(s, here, message, nil, images) |> wanted(here, params)}),
          # The orchestrator may choose the large model only where the default would be
          # used, and only on a session's first turn, so it doesn't switch model partway.
          choose_large: not is_map_key(Teacher.all(), here[:model]) and here.history == [],
          # And how much it thinks first, unless that was picked for the session.
          choose_effort: here[:effort] == nil,
          attached: attached
        }

        turn(s, session, id, message, s.answer, work)

      {:words, message, nil} ->
        work = Map.put(large_work(s, here, message, nil, images), :attached, attached)
        turn(s, session, id, message, &Answer.words(&1, &2, straight(s.large)), work)

      {:skill, message, name} ->
        work = Map.merge(large_work(s, here, message, nil, images), %{attached: attached, skill: name, asked: message})
        turn(s, session, id, message, &Answer.skill(&1, &2, straight(s.large)), work)

      {:large, message, name} ->
        if unknown?(name),
          do: error(s, id, -32602, "There's no large model called #{String.slice(name, 0, 40)}. See: whittle large"),
          else:
            turn(
              s,
              session,
              id,
              message,
              straight(s.large),
              s
              |> large_work(here, message, name, images)
              |> wanted(here, params)
              |> Map.merge(%{attached: attached, asked: asked(params["prompt"])})
            )
    end
  end

  # "open the report" needs no model when it's one file for sure (see `Whittle.ACP.Open`). What came with
  # it, or a question still waiting for its answer, makes it more than that.
  defp to_open(s, here, prompt) do
    with %{files: [], images: [], before: [], handoff: nil, rest: "", request: words} when words != "" <- Prompt.split(prompt),
         true <- s[:named] == nil and here.pending == nil and s.caps["terminal"] == true and Scan.here?(),
         file when is_binary(file) <- Open.file(words, here.history, here.cwd) do
      {:open, words, file}
    else
      _ -> nil
    end
  end

  # Once a session, if a newer Whittle was installed since this one started: what this one
  # does may be out of date, such as how it starts a large model added since.
  defp outdated(s, session) do
    with false <- s.sessions[session][:outdated] == true,
         v when is_binary(v) <- s.installed.() do
      update(s, session, text(Whittle.Installed.restart(v, Whittle.Installed.own())))
      put_in(s.sessions[session][:outdated], true)
    else
      _ -> s
    end
  end

  # What came with a prompt for the agent is kept in the session, for the
  # large model, this turn and later ones: what was said before it was handed
  # over, which a newer hand-off replaces, and instructions, which are added to
  # what the app adds to the system prompt, as yaah's would have been.
  defp heard(s, session, blocks) do
    p = Prompt.split(blocks)

    s =
      case Prompt.earlier(p.handoff) do
        nil -> s
        earlier -> update_in(s.sessions[session], &Map.put(&1, :earlier, earlier))
      end

    Enum.reduce(p.instructions, s, fn told, s ->
      update_in(s.sessions[session].system, fn
        nil -> told
        system -> if String.contains?(system, told), do: system, else: system <> "\n\n" <> told
      end)
    end)
  end

  # What the large model's given: what was said before, and the tools the app lends it.
  defp large_work(s, here, message, name, images) do
    %{
      message: message,
      images: images,
      system: here.system,
      earlier: here[:earlier],
      history: List.flatten(here.history),
      first: here[:first],
      told: here[:told],
      tools: lent(s, here),
      model: name || model(here),
      effort: here[:effort]
    }
  end

  # What the person typed, which a skill is chosen by (`Whittle.Orchestrator.Advice`).
  defp wanted(work, here, params), do: if(here[:advice] == false, do: work, else: Map.put(work, :wanted, asked(params["prompt"])))

  # What the app lends a session's turn.
  defp lent(s, here) do
    %{
      caps: s.caps,
      cwd: here.cwd,
      folders: here.folders,
      roots: here.roots,
      allowed: here.allowed,
      auto: here[:auto] != false and Whittle.Auto.on?(),
      topic: here[:topic],
      mcp: for({name, {:ok, server}} <- here.mcp, into: %{}, do: {name, server}),
      own: here.own,
      broken: for({name, {:error, why}} <- here.mcp, name in here.own, do: {name, why}),
      pending: for({name, {:connecting, _}} <- here.mcp, do: name),
      skills: here.skills,
      known: here.known,
      coordinator: coordinator(s)
    }
  end

  # How the session decides, for the coordinator to decide again the same way.
  defp coordinator(s), do: (s[:coordinator] || []) ++ [sort: s.sort]

  # A large model named for one prompt that isn't one. With none at all, the turn says how to add one.
  defp unknown?(nil), do: false
  defp unknown?(name), do: Teacher.all() != %{} and not is_map_key(Teacher.all(), name)

  # Its MCP servers connect meanwhile, each on its own, so a slow one holds nothing up.
  defp open(s, session, params, kept) do
    with "/" <> _ = cwd <- params["cwd"],
         {:ok, system} <- system(params),
         {:ok, project} <- project(params, kept) do
      theirs = for d <- List.wrap(params["additionalDirectories"]), is_binary(d), String.starts_with?(d, "/"), do: d
      folders = Enum.uniq([cwd | theirs] ++ if(project, do: project["folders"], else: []))
      # Told once, as the session opens, so each prompt starts as the last did.
      system = if project, do: Enum.join(List.wrap(system) ++ [Projects.about(project)], "\n\n"), else: system

      main = self()

      # The person's own servers, then the app's, whose names win. Of the app's, only web ones.
      theirs =
        for %{"type" => "http", "name" => name} = server <- List.wrap(params["mcpServers"]),
            is_binary(name),
            into: %{},
            do: {name, server}

      # An app can do without them for what they're no use to, as each is started for the session.
      without? = get_in(params, ["_meta", "whittle", "servers"]) == false

      own =
        for {name, server} <- Whittle.MCPServers.all(),
            not without?,
            into: %{},
            do: {name, Whittle.MCPServers.given(name, server)}

      mcp =
        for {name, server} <- Map.merge(own, theirs), into: %{} do
          {name, {:connecting, spawn_link(fn -> send(main, {:mcp, session, name, MCPClient.connect(server)}) end)}}
        end

      here = %{
        cwd: cwd,
        folders: folders,
        roots: Folders.roots(folders),
        mcp: mcp,
        # The person's, whose names the app didn't take.
        own: Map.keys(own) -- Map.keys(theirs),
        allowed: MapSet.new(),
        # An app says when nobody asked, such as for what it does on its own: auto mode isn't for that.
        auto: if(get_in(params, ["_meta", "whittle", "auto"]) == false, do: false),
        # What its memories are about, when the folder's name doesn't say.
        topic: if(project, do: project["tag"], else: get_in(params, ["_meta", "whittle", "effort"])),
        # An app that keeps its own chats, with its own words around what was asked, can leave them out of the list.
        listed: get_in(params, ["_meta", "whittle", "listed"]) != false,
        skills: [],
        # An app can say that what it asks here, in words of its own, needs no skill chosen for it.
        advice: get_in(params, ["_meta", "whittle", "skills"]) != false,
        known: %{}
      }

      s = put_in(s.sessions[session], Map.merge(here, Map.merge(%{pending: nil, system: system, title: nil}, kept)))
      s = put_in(s.sessions[session][:project], project && project["id"])
      {:ok, find(s, session)}
    else
      {:error, why} -> {:error, why}
      _ -> {:error, "cwd must be a full path."}
    end
  end

  # The project a new session names has to be there. A kept one whose project is gone carries on without it.
  defp project(params, kept) do
    case get_in(params, ["_meta", "whittle", "project"]) do
      nil ->
        {:ok, Projects.get(kept[:project])}

      id ->
        with(%{} = project <- Projects.get(id), do: {:ok, project}, else: (nil -> {:error, "There's no project called that."}))
    end
  end

  # Its skills are found through the app meanwhile, so the session isn't held up.
  # A session opened again starts afresh.
  defp find(s, session) do
    s = unfind(s, session)

    if SkillFinder.can?(s.caps) do
      main = self()
      %{cwd: cwd, folders: folders} = s.sessions[session]
      caps = s.caps
      # Tests have a home of their own.
      home = Application.get_env(:whittle, :home, System.user_home!())
      pid = spawn_link(fn -> send(main, {:skills, self(), SkillFinder.find(main, caps, cwd, folders, home)}) end)
      s = put_in(s.sessions[session].skills, :finding)
      %{s | finding: Map.put(s.finding, pid, %{session: session, terminals: []})}
    else
      s
    end
  end

  # Stops finding a session's skills, and what it asked of the app.
  defp unfind(s, session) do
    Enum.reduce(s.finding, s, fn {pid, found}, s ->
      if found.session == session do
        stop(pid)
        s |> unask_app(pid) |> unrun(found) |> unask(pid) |> Map.update!(:finding, &Map.delete(&1, pid))
      else
        s
      end
    end)
  end

  # The large model a session uses: the one picked, while it's there, or the default.
  defp model(here), do: if(is_map_key(Teacher.all(), here[:model]), do: here.model, else: Teacher.default())

  # The large models to pick from, and how much the one used thinks first.
  defp options(s, session) do
    case Teacher.all() |> Map.keys() |> Enum.sort() do
      [] ->
        []

      names ->
        here = s.sessions[session]
        default = with(%{} = e <- Teacher.engine(model(here)), do: Effort.default(e), else: (_ -> "none"))

        [
          %{
            id: "model",
            name: "Large model",
            category: "model",
            type: "select",
            # With no default, the first, as one is always shown chosen.
            currentValue: model(s.sessions[session]) || hd(names),
            options: for(n <- names, do: %{value: n, name: n})
          },
          %{
            id: "effort",
            name: "Effort",
            description: "How much the large model thinks first",
            category: "thought_level",
            type: "select",
            currentValue: here[:effort] || "default",
            options: [%{value: "default", name: "Its default (#{default})"} | for(l <- Effort.scale(), do: %{value: l, name: l})]
          }
        ]
    end
  end

  defp notice("session/cancel", params, s), do: cancel(s, params["sessionId"])
  defp notice(_, _, s), do: s

  # What they said to a permission request, or to what the large model asked of the app.
  defp reply(id, m, s) do
    {pid, asked} = Map.pop(s.asked, id)
    s = %{s | asked: asked}

    case pid do
      {pid, ref, method} ->
        said =
          if is_map_key(m, "result"), do: {:ok, m["result"]}, else: {:error, get_in(m, ["error", "message"]) || "the app said no"}

        send(pid, {:client, ref, said})

        case said do
          {:ok, %{"terminalId" => t}} when method == "terminal/create" ->
            terminals(s, pid, &[t | &1])

          _ ->
            s
        end

      pid when is_pid(pid) ->
        send(pid, {:said, m["result"]["outcome"]})
        s

      nil ->
        s
    end
  end

  # Sent to a large model with nothing to decide: noted as that, so the session has it (see `Whittle.Stats`).
  # Only what was asked is noted, not the instructions or the chat so far that an app sent before it.
  defp straight(large) do
    fn work, main ->
      opts = [model: work[:model] || Teacher.default(), source: :named]

      Whittle.Stats.request(:acp, work[:asked] || work.message, opts, fn ->
        Whittle.Stats.saw(:large, size: "large")
        large.(work, main)
      end)
    end
  end

  # One task for the coordinator, all turn long.
  defp turn(s, session, id, asked, answer, work) do
    main = self()
    task = make_ref()
    work = Map.put(work, :task, task)

    pid =
      spawn_link(fn ->
        receive do: (:go -> :ok)
        if work[:cwd], do: Process.put(:whittle_folder, work.cwd)
        Whittle.Stats.session_here(session)
        answer.(Attached.fill(work, main), main)
      end)

    s = put_in(s.sessions[session].pending, nil)
    s = put_in(s.turns[pid], %{session: session, id: id, asked: asked, said: [], messages: nil, terminals: [], task: task})
    send(pid, :go)
    s
  end

  # The terminals a turn, or what's finding skills, has open.
  defp terminals(s, pid, change) do
    cond do
      is_map_key(s.turns, pid) -> update_in(s.turns[pid].terminals, change)
      is_map_key(s.finding, pid) -> update_in(s.finding[pid].terminals, change)
      true -> s
    end
  end

  # Stopping the answer stops the large model's writing too, as the connection to it closes.
  # What it still waits for from the app is cancelled, and a late reply is dropped.
  defp cancel(s, session) do
    Enum.reduce(s.turns, s, fn {pid, turn}, s ->
      if turn.session == session do
        stop(pid)
        unask_app(s, pid)
        result(s, turn.id, %{stopReason: "cancelled"})
        Coordinator.finish(turn.task)
        s |> unrun(turn) |> over(pid)
      else
        s
      end
    end)
  end

  defp stop(pid) do
    Process.unlink(pid)
    Process.exit(pid, :kill)
  end

  # A command still running when its answer stops is stopped too.
  defp unrun(s, turn) do
    Enum.reduce(turn.terminals, s, fn t, s ->
      for {method, n} <- [{"terminal/kill", s.next}, {"terminal/release", s.next + 1}],
          do: send_line(s, %{id: "whittle-#{n}", method: method, params: %{sessionId: turn.session, terminalId: t}})

      %{s | next: s.next + 2}
    end)
  end

  defp over(s, pid), do: unask(%{s | turns: Map.delete(s.turns, pid)}, pid)

  # What a process asked of the app, by its id: a permission (`pid`), or a call (`{pid, ref, method}`).
  defp asked_by(s, pid), do: for({id, by} <- s.asked, by == pid or match?({^pid, _, _}, by), do: id)

  defp unask(s, pid), do: %{s | asked: Map.drop(s.asked, asked_by(s, pid))}

  defp unask_app(s, pid) do
    for id <- asked_by(s, pid), do: send_line(s, %{method: "$/cancel_request", params: %{requestId: id}})
    s
  end

  ## Which takes it

  # Asked of a large model by name.
  @large ~r/\A\/large(?::([\w.-]+))?(?=\s|\z)\s*/i
  # Or a skill by name, whose plugin comes first (`plugin:skill`). A path has more after it, so it isn't one.
  @named ~r/\A\/([a-z0-9][\w.-]*(?::[\w.-]+)?)(?=\s|\z)\s*/i

  @doc """
  Whether a small model or a large one takes a prompt, with what was asked:
  `{:small, message, decision}`, or `{:large, message, name}`, with the large
  model's name after `/large:`, or nil for the session's. It's `{:words, message,
  nil}` when all that's asked is what a picture says, which macOS reads
  (`Whittle.Scan`), and `{:skill, message, name}` for any other name after `/`:
  whether there's a skill called that is known once they're found
  (`Whittle.ACP.Answer.skill/3`). Small models aren't asked by name. The
  decision is `Whittle.Coordinator`'s, made once here and passed on, or nil
  when nothing was asked.
  """
  def route(prompt, s) do
    p = Prompt.split(prompt)
    {words, files} = {p.request, p.files}
    # What was asked is all that's routed, and only the start of it if it's long. The large model's
    # given all of it, and what came before it too.
    message = &message(Enum.join(p.before ++ [&1 <> p.rest], "\n\n"), files)

    cond do
      s[:named] != nil ->
        {:small, message.(words), nil}

      m = Regex.run(@large, words) ->
        {:large, message.(String.replace_prefix(words, hd(m), "")), Enum.at(m, 1)}

      m = Regex.run(@named, words) ->
        name = Enum.at(m, 1)
        rest = Regex.replace(@named, words, "")
        {:skill, message.(if(rest == "", do: "Use the #{name} skill.", else: rest)), name}

      words == "" ->
        {:small, message.(words), nil}

      # What a picture says, macOS reads itself. Told by plain words, not by a model.
      p.images != [] and files == [] and Scan.here?() and Scan.only_words?(words) ->
        {:words, message.(words), nil}

      # A small model reads only words, so an image goes to a large model: one that sees,
      # or else it's told the words in it.
      p.images != [] and (Teacher.sees?() or (Scan.here?() and Teacher.all() != %{})) ->
        {:large, message.(words), nil}

      # About Whittle itself, or what it never does, is answered with nothing decided.
      Whittle.Own.asked(words) ->
        {:small, message.(words), nil}

      true ->
        json = Enum.find_value(files, fn {_, text} = f -> json?(f) && text end)
        d = Coordinator.decide(words, entry: :acp, sort: s.sort, data: json)
        # A JSON file is picked from, by a small model, whatever's decided. With the
        # orchestrator on, what isn't sure is looked into first (see `Whittle.Orchestrator`).
        if d.model != nil || json || Orchestrator.takes?(d),
          do: {:small, message.(words), d},
          else: {:large, message.(words), nil}
    end
  end

  # What was typed, without /large, or with nothing typed, the names of the files. Nil if there's neither.
  defp asked(prompt) do
    p = Prompt.split(prompt)

    case {p.request |> String.replace(@large, "") |> String.trim(), p.files} do
      {"", []} -> nil
      {"", files} -> "Attached: " <> Enum.map_join(files, ", ", fn {uri, _} -> Path.basename(uri) end)
      {words, _} -> words
    end
  end

  defp json?({_, text}), do: is_binary(text) and match?({:ok, x} when is_list(x) or is_map(x), JSON.decode(text))

  @doc """
  What was asked, and the files attached, from an ACP prompt. Only what was
  asked: not what was said before a hand-off, nor instructions for the agent.
  See `Whittle.ACP.Prompt`.
  """
  def prompt(blocks) do
    p = Prompt.split(blocks)
    {p.request, p.files}
  end

  @doc "What was typed, then what was attached."
  def message(words, files) do
    attached =
      Enum.map(files, fn
        {uri, nil} -> link(uri)
        {uri, :binary} -> unread(uri)
        {uri, text} -> embedded(uri, text)
      end)

    Enum.join([words | attached], "\n\n") |> String.trim()
  end

  @doc "`message`, with the text of the file at `uri` in place of its link, or of saying it wasn't read."
  def embedded(message, uri, text) do
    message |> String.replace(link(uri), embedded(uri, text)) |> String.replace(unread(uri), embedded(uri, text))
  end

  defp embedded(uri, text), do: "Attached #{uri}:\n```\n#{text}\n```"
  defp link(uri), do: "Attached: #{uri}"
  defp unread(uri), do: "Attached #{uri}, which isn't text, so it wasn't read."

  # What the app adds to the agent's instructions: only added to, and only words.
  defp system(%{"systemPrompt" => nil}), do: {:ok, nil}
  defp system(params) when not is_map_key(params, "systemPrompt"), do: {:ok, nil}

  defp system(%{"systemPrompt" => %{"mode" => "append", "content" => [_ | _] = content}}) do
    if Enum.all?(content, &match?(%{"type" => "text", "text" => t} when is_binary(t), &1)),
      do: {:ok, Enum.map_join(content, "\n\n", & &1["text"])},
      else: {:error, "Only text can be added to the system prompt."}
  end

  defp system(%{"systemPrompt" => %{"mode" => "append"}}), do: {:error, "The system prompt has nothing in it."}
  defp system(_), do: {:error, "Whittle only adds to its system prompt: mode must be append."}

  ## Saying

  def text(words), do: %{sessionUpdate: "agent_message_chunk", content: %{type: "text", text: words}}

  # Sent as the session opens, and again once its skills are found. Until then it says they're being looked for.
  defp commands(s, session) do
    skills = s.sessions[session].skills
    update = %{sessionUpdate: "available_commands_update", availableCommands: commands(skills)}
    update = if skills == :finding, do: Map.put(update, :_meta, %{whittle: %{finding: true}}), else: update
    tap(s, &update(&1, session, update))
  end

  @doc """
  What a prompt can start with after a `/`: `large`, and the `skills` a session
  has. Each says which it is in `_meta.whittle.kind`.
  """
  def commands(skills \\ []) do
    large = %{
      name: "large",
      description: "Have the large model answer (/large:NAME for another)",
      input: %{hint: "what you want"},
      _meta: kind("large")
    }

    skills =
      for %{name: name, description: about} <- List.wrap(if(is_list(skills), do: skills)),
          Regex.run(@named, "/" <> name) == ["/" <> name, name],
          String.downcase(name) != "large",
          do: %{name: name, description: about, input: %{hint: "what to use it for"}, _meta: kind("skill")}

    [large | skills]
  end

  defp kind(kind), do: %{whittle: %{kind: kind}}

  defp params(%{"params" => %{} = p}), do: p
  defp params(_), do: %{}

  defp update(s, session, update), do: send_line(s, %{method: "session/update", params: %{sessionId: session, update: update}})
  defp result(s, id, result), do: tap(s, &send_line(&1, %{id: id, result: result}))
  defp error(s, id, code, why), do: tap(s, &send_line(&1, %{id: id, error: %{code: code, message: why}}))
  defp send_line(s, m), do: s.write.(JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n")
end
