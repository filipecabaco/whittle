defmodule Whittle.TUI.Chat do
  @moduledoc """
  The app side of the chat in `whittle tui`. It's `Whittle.ACP`, what editors
  talk to, run in a process of its own, so a request goes to the same small or
  large model, asks before the same things, and is kept in the same sessions.

  As an editor does, it lends the session its files to read and a terminal,
  which runs programs in the session's folder as the person would. What needs
  a yes is passed on for the person to answer, and never answered here.

  It's told what to do with `tell/2`, and sends the view `{:tui, {:chat,
  event}}`, which `Whittle.TUI.ChatState.got/2` takes in. What a model writes
  is sent at most about fifteen times a second, however fast it writes.
  """
  alias Whittle.{ACP, Host, Runner}
  alias Whittle.ACP.{Answer, Files}
  alias Whittle.TUI.Output

  @every 65

  @doc """
  Starts one for `view`, and ends with it. Options are for tests: `:answer`,
  `:large`, `:sort` and `:coordinator`, as `Whittle.ACP.new/3` takes them.
  """
  def start(view, opts \\ []) do
    spawn(fn ->
      Process.flag(:trap_exit, true)
      Process.monitor(view)
      # Whatever's printed on the way isn't drawn over the screen.
      Process.group_leader(self(), Output.start(view))
      if opts == [], do: Runner.started()
      me = self()

      acp =
        ACP.new(&send(me, {:acp, &1}), opts[:answer] || (&Answer.give/2), [sort: opts[:sort] || (&Runner.sort/1)] ++ opts)

      %{view: view, acp: acp, next: 1, waiting: %{}, muted: MapSet.new(), looking: %{}, said: [], timer: nil, terminals: %{}}
      |> request("initialize", %{
        protocolVersion: 1,
        clientInfo: %{name: "whittle chat"},
        clientCapabilities: %{terminal: true, fs: %{readTextFile: true, writeTextFile: false}}
      })
      |> loop()
    end)
  end

  @doc """
  Tells it what the person wants:

    * `{:new, cwd, text, options}`: start a chat in a folder with what's
      asked, with `options`, a map of `model` and `effort`, if they picked any,
      and `project`, the id of the one it's in
    * `{:open, id, cwd}`: a kept chat, to read and carry on
    * `{:prompt, id, cwd, text}`, `{:stop, id}`: ask in it, or stop its answer
    * `{:answer, ask, option}`: what they said to a question, nil for no
    * `{:option, id, name, value}`: its `model` or `effort`
    * `{:skills, cwd}`: the skills there are in a folder, before there's a chat in it
  """
  def tell(pid, what), do: send(pid, {:tell, what})

  defp loop(s) do
    receive do
      {:DOWN, _, :process, pid, _} when pid == s.view ->
        # Not normally, so that what's linked, an answer or a program, ends too.
        exit(:shutdown)

      {:tell, what} ->
        s |> flush() |> told(what) |> loop()

      {:acp, line} ->
        line |> JSON.decode!() |> heard(s) |> loop()

      :flush ->
        loop(flush(s))

      {:ended, id, exit, out, cut} ->
        s |> flush() |> ended(id, exit, out, cut) |> loop()

      message ->
        loop(%{s | acp: ACP.handle(message, s.acp)})
    end
  end

  defp event(s, event), do: tap(s, &send(&1.view, {:tui, {:chat, event}}))

  ## What the person wants

  defp told(s, {:new, cwd, text, options}) do
    {project, options} = Map.pop(options, "project")
    of = if project, do: %{_meta: %{whittle: %{project: project}}}, else: %{}
    request(s, "session/new", Map.merge(%{cwd: cwd, mcpServers: []}, of), {:new, cwd, text, options})
  end

  defp told(s, {:open, id, cwd}), do: load(s, id, cwd, {:open, id})

  # One this process doesn't have open, as it was started again, is opened first, with nothing shown twice.
  defp told(s, {:prompt, id, cwd, text}) do
    if is_map_key(s.acp.sessions, id),
      do: prompt(s, id, text),
      else: load(%{s | muted: MapSet.put(s.muted, id)}, id, cwd, {:prompt, id, text})
  end

  defp told(s, {:stop, id}), do: notify(s, "session/cancel", %{sessionId: id})

  defp told(s, {:answer, ask, option}) do
    outcome = if option, do: %{outcome: "selected", optionId: option}, else: %{outcome: "cancelled"}
    answer(s, ask, {:ok, %{outcome: outcome}})
  end

  defp told(s, {:option, id, name, value}), do: option(s, id, name, value)

  # Whittle finds a session's skills, so one is opened for it, with no servers started, and closed again.
  defp told(s, {:skills, cwd}) do
    params = %{cwd: cwd, mcpServers: [], _meta: %{whittle: %{servers: false, listed: false}}}
    request(s, "session/new", params, {:skills, cwd})
  end

  defp load(s, id, cwd, then), do: request(s, "session/load", %{sessionId: id, cwd: cwd, mcpServers: []}, then)

  defp prompt(s, id, text),
    do: request(s, "session/prompt", %{sessionId: id, prompt: [%{type: "text", text: text}]}, {:turn, id})

  defp option(s, id, name, value),
    do: request(s, "session/set_config_option", %{sessionId: id, configId: name, value: value}, {:option, id})

  ## Speaking the protocol

  defp request(s, method, params, then \\ nil) do
    id = "chat-#{s.next}"
    say(%{s | next: s.next + 1, waiting: Map.put(s.waiting, id, then)}, %{id: id, method: method, params: params})
  end

  defp notify(s, method, params), do: say(s, %{method: method, params: params})
  defp answer(s, id, {:ok, result}), do: say(s, %{id: id, result: result})
  defp answer(s, id, {:error, why}), do: say(s, %{id: id, error: %{code: -32000, message: why}})
  defp say(s, m), do: %{s | acp: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0"))}, s.acp)}

  ## What Whittle says

  defp heard(%{"method" => "session/update", "params" => %{"sessionId" => id, "update" => update}}, s)
       when is_map_key(s.looking, id) do
    case update do
      %{"_meta" => %{"whittle" => %{"finding" => true}}} ->
        s

      %{"availableCommands" => list} ->
        skills =
          for %{"_meta" => %{"whittle" => %{"kind" => "skill"}}} = c <- list,
              do: %{name: c["name"], about: c["description"], kind: :skill}

        {cwd, looking} = Map.pop(s.looking, id)
        %{s | looking: looking} |> event({:skills, cwd, skills}) |> request("session/close", %{sessionId: id})

      _ ->
        s
    end
  end

  defp heard(%{"method" => "session/update", "params" => %{"sessionId" => id, "update" => update}}, s) do
    if id in s.muted,
      do: s,
      else: %{s | said: [{id, update} | s.said], timer: s.timer || Process.send_after(self(), :flush, @every)}
  end

  defp heard(%{"method" => "session/request_permission", "id" => ask, "params" => p}, s) do
    asked = %{id: ask, call: p["toolCall"] || %{}, options: p["options"] || []}
    s |> flush() |> event({:ask, p["sessionId"], asked})
  end

  defp heard(%{"method" => "$/cancel_request", "params" => %{"requestId" => id}}, s) do
    s = update_in(s.terminals, &Map.new(&1, fn {t, ran} -> {t, %{ran | asked: List.keydelete(ran.asked, id, 0)}} end))
    event(s, {:unask, id})
  end

  defp heard(%{"method" => "fs/read_text_file", "id" => id, "params" => p}, s) do
    at = for {key, name} <- [line: "line", limit: "limit"], is_integer(p[name]), into: %{}, do: {key, p[name]}

    said =
      case read(p["path"]) do
        {:ok, text} -> if String.valid?(text), do: {:ok, %{content: Files.lines(text, at)}}, else: {:error, "it isn't text"}
        {:error, why} -> {:error, to_string(:file.format_error(why))}
      end

    answer(s, id, said)
  end

  defp heard(%{"method" => "terminal/create", "id" => id, "params" => p}, s) do
    terminal = "chat-term-#{System.unique_integer([:positive])}"
    me = self()
    worker = spawn_link(fn -> run(me, terminal, p) end)
    ran = %{pid: worker, session: p["sessionId"], said: nil, stopped: false, asked: []}
    s |> put_in([:terminals, terminal], ran) |> answer(id, {:ok, %{terminalId: terminal}})
  end

  defp heard(%{"method" => "terminal/" <> what, "id" => id, "params" => %{"terminalId" => t}}, s)
       when is_map_key(s.terminals, t) do
    ran = s.terminals[t]

    case what do
      # One that's been stopped is about to end, and what it printed comes with that.
      what when (what == "wait_for_exit" or (what == "output" and ran.stopped)) and ran.said == nil ->
        put_in(s.terminals[t].asked, [{id, what} | ran.asked])

      what when what in ["wait_for_exit", "output"] ->
        answer(s, id, {:ok, about(what, ran.said)})

      "kill" ->
        s |> stopped(t) |> answer(id, {:ok, %{}})

      "release" ->
        s |> stopped(t) |> Map.update!(:terminals, &Map.delete(&1, t)) |> answer(id, {:ok, %{}})
    end
  end

  # Only what was offered is done.
  defp heard(%{"method" => _, "id" => id}, s), do: answer(s, id, {:error, "whittle chat doesn't do that"})
  defp heard(%{"method" => _}, s), do: s

  defp heard(%{"id" => id} = m, s) do
    {then, waiting} = Map.pop(s.waiting, id)
    result = if m["error"], do: {:error, m["error"]["message"]}, else: {:ok, m["result"]}
    %{s | waiting: waiting} |> flush() |> after_that(then, result)
  end

  defp after_that(s, {:new, cwd, text, options}, {:ok, %{"sessionId" => id} = r}) do
    s = event(s, {:opened, :new, id, picked(r)})
    # What was picked before there was a session to set it in.
    s = Enum.reduce(options, s, fn {name, value}, s -> option(s, id, to_string(name), value) end)
    if is_map_key(s.acp.sessions, id), do: prompt(s, id, text), else: event(s, {:failed, id, "Couldn't start in #{cwd}."})
  end

  defp after_that(s, {:skills, cwd}, {:ok, %{"sessionId" => id}}), do: put_in(s.looking[id], cwd)
  defp after_that(s, {:skills, cwd}, _), do: event(s, {:skills, cwd, []})
  defp after_that(s, {:new, _, _, _}, {:error, why}), do: event(s, {:failed, :new, why})
  defp after_that(s, {:open, id}, {:ok, r}), do: event(s, {:opened, id, id, picked(r)})
  defp after_that(s, {:prompt, id, text}, {:ok, _}), do: prompt(%{s | muted: MapSet.delete(s.muted, id)}, id, text)

  defp after_that(s, {what, id, _}, {:error, why}) when what == :prompt,
    do: event(%{s | muted: MapSet.delete(s.muted, id)}, {:failed, id, why})

  defp after_that(s, {:option, id}, {:ok, r}), do: event(s, {:picked, id, picked(r)})
  defp after_that(s, {:option, id}, {:error, why}), do: event(s, {:not_picked, id, why})

  defp after_that(s, {:turn, id}, {:ok, r}),
    do: event(s, {:done, id, if(r["_meta"]["whittle/broke"], do: "broke", else: r["stopReason"])})

  defp after_that(s, {_, id}, {:error, why}), do: event(s, {:failed, id, why})
  defp after_that(s, _, _), do: s

  # The session's options, as they are now.
  defp picked(r), do: for(%{"id" => id, "currentValue" => value} <- r["configOptions"] || [], into: %{}, do: {id, value})

  # In order: what's been said goes before whatever comes next.
  defp flush(%{said: []} = s), do: s

  defp flush(s) do
    s.said
    |> Enum.reverse()
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.each(fn [{id, _} | _] = said -> event(s, {:said, id, Enum.map(said, &elem(&1, 1))}) end)

    if s.timer, do: Process.cancel_timer(s.timer)
    %{s | said: [], timer: nil}
  end

  # Packed, Whittle sees only the folder it was run in, so what's in a project's other folders is read by `cat`,
  # as an editor would read it. Which files may be read was settled before it was asked for.
  defp read(path) do
    with {:error, :enoent} <- File.read(path),
         false <- Whittle.ACP.Folders.whole_view?(),
         ^path <- Host.first([path]),
         {text, 0} <- System.cmd("/bin/cat", [path]) do
      {:ok, text}
    else
      {:ok, text} -> {:ok, text}
      {:error, why} -> {:error, why}
      _ -> {:error, :enoent}
    end
  end

  ## The terminal

  defp run(main, id, p) do
    most = if is_integer(p["outputByteLimit"]), do: p["outputByteLimit"], else: 1_000_000

    {exit, out, cut} =
      case program(p["command"]) do
        nil ->
          {%{"exitCode" => 127}, "#{p["command"]} isn't installed.", false}

        path ->
          "/usr/bin/env"
          |> Host.open(["PWD=#{p["cwd"]}", path | p["args"] || []], port: [:stderr_to_stdout, cd: p["cwd"]])
          |> Host.collect(most)
      end

    send(main, {:ended, id, exit, out, cut})
  rescue
    e -> send(main, {:ended, id, %{"exitCode" => 126}, "It couldn't be run in #{p["cwd"]}: #{Exception.message(e)}", false})
  end

  defp program("/" <> _ = path), do: path
  defp program(name), do: System.find_executable(name)

  defp stopped(s, t) do
    ran = s.terminals[t]
    if ran.said == nil, do: send(ran.pid, :stop)
    put_in(s.terminals[t].stopped, true)
  end

  # What was let go already is still shown, with what it printed.
  defp ended(s, id, _, _, _) when not is_map_key(s.terminals, id), do: s

  defp ended(s, id, exit, out, cut) do
    ran = s.terminals[id]
    said = {exit, out, cut}
    s = event(put_in(s.terminals[id], %{ran | said: said, asked: []}), {:ran, ran.session, id, exit, out, cut})
    Enum.reduce(ran.asked, s, fn {ask, what}, s -> answer(s, ask, {:ok, about(what, said)}) end)
  end

  defp about("wait_for_exit", {exit, _, _}), do: exit
  defp about("output", nil), do: %{output: "", truncated: false, exitStatus: nil}
  defp about("output", {exit, out, cut}), do: %{output: out, truncated: cut, exitStatus: exit}
end
