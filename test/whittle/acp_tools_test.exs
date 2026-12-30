defmodule Whittle.ACPToolsTest do
  use ExUnit.Case
  alias Whittle.{ACP, Teacher}
  alias Whittle.ACP.{Files, Folders}

  setup do
    Whittle.TestEnv.home("acp tools")
    Process.flag(:trap_exit, true)
    dir = Path.join(System.tmp_dir!(), "acp tools #{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: Folders.real(dir)}
  end

  # The large model, as a server that answers each request with the next step:
  # `{:calls, [{name, args}]}` or `{:text, words}`. The last step repeats. It
  # tells the test what it was asked, as `{:large, body}`.
  defmodule Model do
    import Plug.Conn

    def start(steps, opts \\ []) do
      {:ok, steps} = Agent.start_link(fn -> steps end)
      plug = {__MODULE__, %{test: self(), steps: steps, no_tools: opts[:no_tools]}}
      server = ExUnit.Callbacks.start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false}, id: :model)
      {:ok, {_, port}} = ThousandIsland.listener_info(server)
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "big")
    end

    def init(opts), do: opts

    def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

    def call(conn, o) do
      {:ok, body, conn} = read_body(conn)
      asked = JSON.decode!(body)
      send(o.test, {:large, asked})

      if o.no_tools && asked["tools"] do
        send_resp(conn, 400, ~s({"error":{"message":"tools are not supported"}}))
      else
        step =
          Agent.get_and_update(o.steps, fn
            [s] -> {s, [s]}
            [s | rest] -> {s, rest}
          end)

        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

        conn =
          Enum.reduce(chunks(step), conn, fn part, conn ->
            elem(chunk(conn, "data: #{JSON.encode!(%{choices: [%{delta: part}]})}\n\n"), 1)
          end)

        conn =
          if match?({:cut, _}, step),
            do: elem(chunk(conn, "data: #{JSON.encode!(%{choices: [%{delta: %{}, finish_reason: "length"}]})}\n\n"), 1),
            else: conn

        elem(chunk(conn, "data: [DONE]\n\n"), 1)
      end
    end

    defp chunks({:cut, step}), do: chunks(step)
    defp chunks({:text, words}), do: [%{content: words}]

    # Each call's name first, then its arguments in two parts.
    defp chunks({:calls, calls}) do
      calls
      |> Enum.with_index()
      |> Enum.flat_map(fn {{name, args}, i} ->
        json = JSON.encode!(args)
        {a, b} = String.split_at(json, div(String.length(json), 2))

        [
          %{tool_calls: [%{index: i, id: "c#{i}", type: "function", function: %{name: name, arguments: ""}}]},
          %{tool_calls: [%{index: i, function: %{arguments: a}}]},
          %{tool_calls: [%{index: i, function: %{arguments: b}}]}
        ]
      end)
    end
  end

  # An MCP server over Streamable HTTP, with one tool. It lists its tools as events.
  defmodule Server do
    import Plug.Conn
    def init(test), do: test

    def call(%{method: "DELETE"} = conn, test) do
      send(test, {:mcp_server, "closed", get_req_header(conn, "mcp-session-id")})
      send_resp(conn, 200, "")
    end

    def call(conn, test) do
      {:ok, body, conn} = read_body(conn)
      m = JSON.decode!(body)
      send(test, {:mcp_server, m["method"], get_req_header(conn, "mcp-session-id")})

      json =
        &(&1
          |> put_resp_content_type("application/json")
          |> send_resp(200, JSON.encode!(%{jsonrpc: "2.0", id: m["id"], result: &2})))

      case m["method"] do
        "initialize" ->
          hello = %{protocolVersion: "2025-06-18", capabilities: %{tools: %{}}, serverInfo: %{name: "fake"}}
          json.(put_resp_header(conn, "mcp-session-id", "s-1"), hello)

        "notifications/initialized" ->
          send_resp(conn, 202, "")

        "tools/list" ->
          tool = %{
            name: "shout",
            description: "Says it loudly",
            inputSchema: %{type: "object", properties: %{words: %{type: "string"}}}
          }

          said = JSON.encode!(%{jsonrpc: "2.0", id: m["id"], result: %{tools: [tool]}})
          conn |> put_resp_content_type("text/event-stream") |> send_resp(200, "event: message\ndata: #{said}\n\n")

        "tools/call" ->
          words = String.upcase(m["params"]["arguments"]["words"])
          shot = if words == "PICTURE", do: [%{type: "image", mimeType: "image/png", data: Base.encode64("a shot")}], else: []
          json.(conn, %{content: [%{type: "text", text: words} | shot]})
      end
    end
  end

  defp acp(opts \\ []) do
    test = self()
    ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, fn _, _ -> :ok end, [sort: fn _ -> nil end] ++ opts)
  end

  defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0"))}, s)

  # A session, once its skills are found, as the app would find them.
  defp session(caps, dir, params \\ %{}, opts \\ []) do
    {s, id} = opened(caps, dir, params, opts)
    {found(s, id, &app/2), id}
  end

  defp opened(caps, dir, params, opts \\ []) do
    s = say(acp(opts), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: caps}})
    assert_receive {:sent, %{"id" => 0}}
    s = say(s, %{id: 1, method: "session/new", params: Map.merge(%{cwd: dir, mcpServers: []}, params)})
    assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}
    assert_receive {:sent, %{"params" => %{"update" => %{"availableCommands" => _}}}}
    {s, id}
  end

  # Answers what's asked with `client` until the session's skills are found.
  defp found(s, id, client) do
    if s.sessions[id].skills == :finding do
      receive do
        {:sent, %{"method" => m, "id" => asked, "params" => p}} ->
          case client.(m, p) do
            {:error, why} -> s |> say(%{id: asked, error: %{code: -32000, message: why}}) |> found(id, client)
            result -> s |> say(%{id: asked, result: result}) |> found(id, client)
          end

        {:sent, _} ->
          found(s, id, client)

        message when elem(message, 0) not in [:large, :mcp_server] ->
          found(ACP.handle(message, s), id, client)
      after
        5000 -> flunk("its skills were never found")
      end
    else
      s
    end
  end

  # The app, with a terminal that runs what it's given here, and files read from here.
  defp app("terminal/create", p) do
    n = System.unique_integer([:positive])

    # As an app says of a program that isn't there, such as macOS's plutil on Linux.
    if System.find_executable(p["command"]) do
      Process.put({:terminal, "t#{n}"}, System.cmd(p["command"], p["args"], stderr_to_stdout: true, cd: p["cwd"]))
      %{terminalId: "t#{n}"}
    else
      {:error, "There's no #{p["command"]}."}
    end
  end

  defp app("terminal/wait_for_exit", p), do: %{exitCode: elem(Process.get({:terminal, p["terminalId"]}), 1)}
  defp app("terminal/output", p), do: %{output: elem(Process.get({:terminal, p["terminalId"]}), 0), truncated: false}
  defp app("terminal/release", p), do: tap(%{}, fn _ -> Process.delete({:terminal, p["terminalId"]}) end)
  defp app(method, p), do: files(method, p)

  @all %{fs: %{readTextFile: true, writeTextFile: true}, terminal: true}

  # The app: `client` answers what Whittle asks of it, by method and params,
  # or `:wait` to say nothing. Runs until the turn ends, and gives everything
  # sent meanwhile.
  defp prompt(s, id, text, client, n \\ 2) do
    s = say(s, %{id: n, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large " <> text}]}})
    drive(s, client, n, [])
  end

  defp drive(s, client, n, seen) do
    receive do
      {:sent, %{"id" => ^n, "result" => %{"stopReason" => why}}} ->
        {s, Enum.reverse(seen), why}

      {:sent, %{"method" => method, "id" => asked, "params" => p} = m} ->
        case client.(method, p) do
          :wait -> drive(s, client, n, [m | seen])
          {:error, why} -> s |> say(%{id: asked, error: %{code: -32000, message: why}}) |> drive(client, n, [m | seen])
          result -> s |> say(%{id: asked, result: result}) |> drive(client, n, [m | seen])
        end

      {:sent, m} ->
        drive(s, client, n, [m | seen])

      message when elem(message, 0) not in [:large, :mcp_server] ->
        drive(ACP.handle(message, s), client, n, seen)
    after
      5000 -> flunk("never finished")
    end
  end

  # Files as the app would read and write them.
  defp files(method, p, permission \\ "allow_once") do
    case method do
      "fs/read_text_file" -> with {:ok, c} <- File.read(p["path"]), do: %{content: c}, else: (_ -> {:error, "no such file"})
      "fs/write_text_file" -> with :ok <- File.write(p["path"], p["content"]), do: %{}
      "session/request_permission" -> %{outcome: %{outcome: "selected", optionId: permission}}
    end
  end

  defp updates(seen, kind), do: for(%{"params" => %{"update" => %{"sessionUpdate" => ^kind} = u}} <- seen, do: u)
  defp asked(seen, method), do: for(%{"method" => ^method, "params" => p} <- seen, do: p)

  defp tool_said(body), do: for(%{"role" => "tool", "content" => c} <- body["messages"], do: c)

  defp last_large do
    receive do
      {:large, body} -> last_large(body)
    after
      0 -> flunk("the model wasn't asked")
    end
  end

  defp last_large(body) do
    receive do
      {:large, body} -> last_large(body)
    after
      0 -> body
    end
  end

  test "a linked file in the session's folders is read through the app, as an embedded one is given; one outside isn't", %{
    dir: dir
  } do
    inside = Path.join(dir, "notes.md")
    File.write!(inside, "# Notes\nrelease on every push")
    away = Path.join(System.tmp_dir!(), "acp away #{System.unique_integer([:positive])}")
    File.mkdir_p!(away)
    on_exit(fn -> File.rm_rf!(away) end)
    outside = Path.join(Folders.real(away), "secret.md")
    File.write!(outside, "not for whittle")

    Model.start([{:text, "Every push."}])
    {s, id} = session(@all, dir)

    blocks = [
      %{type: "resource_link", uri: "file://" <> inside, name: "notes.md", mimeType: "text/markdown"},
      %{type: "resource_link", uri: "file://" <> outside, name: "secret.md"},
      %{type: "resource", resource: %{uri: "file:///pic.png", mimeType: "image/png", blob: "iVBORw0KGgo="}},
      %{type: "text", text: "/large when do releases happen?"}
    ]

    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: blocks}})
    {s, seen, "end_turn"} = drive(s, &app/2, 2, [])

    assert for(p <- asked(seen, "fs/read_text_file"), do: p["path"]) == [inside]
    %{"messages" => messages} = last_large()
    %{"content" => said} = List.last(messages)
    assert said =~ "Attached file://#{inside}:\n```\n# Notes\nrelease on every push\n```"
    assert said =~ "Attached: file://#{outside}"
    refute said =~ "not for whittle"
    assert said =~ "Attached file:///pic.png, which isn't text, so it wasn't read."

    # It's still there for the next question, and nothing before that changed. The kept chat has the link.
    {_, _, "end_turn"} = prompt(s, id, "and patches?", &app/2, 3)
    assert List.starts_with?(last_large()["messages"], messages)
    refute File.read!(Path.join([Whittle.Models.home(), "acp/sessions", id <> ".json"])) =~ "release on every push"
  end

  test "a linked PDF, or one the model reads, is read by macOS in the app's terminal, and only in the session's folders", %{
    dir: dir
  } do
    Application.put_env(:whittle, :scan, true)
    on_exit(fn -> Application.put_env(:whittle, :scan, false) end)
    [linked, found] = for n <- ["a.pdf", "b.png"], do: Path.join(dir, n)
    for f <- [linked, found], do: File.write!(f, "x")
    said = &("WHITTLE:" <> Base.encode64(JSON.encode!(%{count: 1, pages: [%{text: &1, hard: [], scanned: false}]})))

    client = fn
      "terminal/create", %{"command" => "/usr/bin/osascript", "args" => args} ->
        Process.put(:scanned, [Enum.at(args, 5) | Process.get(:scanned, [])])
        Process.put(:out, said.("words of " <> Path.basename(Enum.at(args, 5))))
        %{terminalId: "scan"}

      "terminal/wait_for_exit", %{"terminalId" => "scan"} ->
        %{exitCode: 0}

      "terminal/output", %{"terminalId" => "scan"} ->
        %{output: Process.get(:out), truncated: false}

      "terminal/release", %{"terminalId" => "scan"} ->
        %{}

      method, p ->
        app(method, p)
    end

    Model.start([{:calls, [{"read_file", %{path: found}}]}, {:text, "Done."}])
    {s, id} = session(@all, dir)

    blocks = [
      %{type: "resource_link", uri: "file://" <> linked, name: "a.pdf"},
      %{type: "resource_link", uri: "file:///etc/secret.pdf", name: "secret.pdf"},
      %{type: "text", text: "/large compare them"}
    ]

    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: blocks}})
    {_, seen, "end_turn"} = drive(s, client, 2, [])
    assert Process.get(:scanned) == [found, linked]
    assert asked(seen, "fs/read_text_file") == []

    body = last_large()
    assert %{"content" => asked} = Enum.find(body["messages"], &(&1["role"] == "user"))
    assert asked =~ "Attached file://#{linked}:\n```\nwords of a.pdf\n```"
    assert asked =~ "Attached: file:///etc/secret.pdf"
    assert ["[These are only the words in a picture" <> rest] = tool_said(body)
    assert rest =~ "words of b.png"
  end

  test "says what it can do" do
    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: @all}})
    assert_receive {:sent, %{"id" => 0, "result" => %{"agentCapabilities" => caps}}}
    assert caps["mcpCapabilities"] == %{"http" => true, "sse" => false}
    assert caps["sessionCapabilities"]["additionalDirectories"] == %{}
    assert s.caps == JSON.decode!(JSON.encode!(@all))
  end

  # Tests have it that macOS reads and opens nothing, unless they say so.
  defp on_a_mac do
    Application.put_env(:whittle, :scan, true)
    on_exit(fn -> Application.put_env(:whittle, :scan, false) end)
  end

  # Nothing is really opened: `open` is only noted.
  defp opening(method, p) do
    case {method, p} do
      {"terminal/create", %{"args" => ["-c", "open " <> _ = command]}} ->
        Process.put(:opened, command)
        app(method, %{p | "command" => "/bin/sh", "args" => ["-c", "true"]})

      _ ->
        app(method, p)
    end
  end

  defp typed(s, id, words, n) do
    s = say(s, %{id: n, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: words}]}})
    drive(s, &opening/2, n, [])
  end

  test "a page made in the chat is opened with no model, and the chat has that it was", %{dir: dir} do
    on_a_mac()
    page = Path.join(dir, "it's a report.html")
    Model.start([{:calls, [{"write_file", %{path: page, content: "<p>hi"}}]}, {:text, "Written."}, {:text, "You opened it."}])
    {s, id} = session(@all, dir)
    {s, _, "end_turn"} = prompt(s, id, "make a report", &opening/2)
    _ = all_large()

    {s, seen, "end_turn"} = typed(s, id, "when done open the report for me to review", 3)
    assert command = Process.get(:opened)
    assert command == "open '" <> String.replace(page, "'", ~S('\'')) <> "'"
    refute_received {:large, _}
    assert [%{"title" => "Run open " <> _}] = updates(seen, "tool_call")
    assert Enum.any?(updates(seen, "agent_message_chunk"), &(&1["content"]["text"] =~ "Opened `#{page}`."))

    {_, _, "end_turn"} = prompt(s, id, "what did we do?", &opening/2, 4)
    assert Enum.any?(last_large()["messages"], &(&1["role"] == "assistant" and &1["content"] =~ "Opened `"))
  end

  test "a page that isn't there, is outside the folder, or is a link to a script isn't opened", %{dir: dir} do
    on_a_mac()
    Model.start([{:text, "I can't find it."}])
    File.write!(Path.join(dir, "run.sh"), "")
    File.ln_s!(Path.join(dir, "run.sh"), Path.join(dir, "sly.html"))
    {s, id} = session(@all, dir)

    for {words, n} <- Enum.with_index(["open gone.html", "open /etc/x.html", "open sly.html"], 5), reduce: s do
      s ->
        {s, _, "end_turn"} = typed(s, id, words, n)
        assert_received {:large, _}
        s
    end

    assert Process.get(:opened) == nil
  end

  test "an edit is asked, approved and written, and always allowed after", %{dir: dir} do
    file = Path.join(dir, "a.txt")
    File.write!(file, "hello world")
    Model.start([{:calls, [{"edit_file", %{path: file, old_text: "world", new_text: "there"}}]}, {:text, "Done."}])
    {s, id} = session(@all, dir)

    {s, seen, "end_turn"} = prompt(s, id, "fix it", &files(&1, &2, "allow_always"))
    assert File.read!(file) == "hello there"
    [ask] = asked(seen, "session/request_permission")

    assert [%{"type" => "diff", "path" => ^file, "oldText" => "hello world", "newText" => "hello there"}] =
             ask["toolCall"]["content"]

    assert Enum.map(ask["options"], & &1["kind"]) == ["allow_once", "allow_always", "reject_once"]
    assert [%{"kind" => "edit", "title" => "Edit " <> _, "locations" => [%{"path" => ^file}]}] = updates(seen, "tool_call")
    assert %{"status" => "completed", "content" => [%{"type" => "diff"}]} = List.last(updates(seen, "tool_call_update"))
    body = last_large()
    assert ["Done: Edit " <> _] = tool_said(body)
    assert hd(body["messages"])["content"] =~ "edit_file"
    assert hd(body["messages"])["content"] =~ dir

    # Always allowed in this session, and what it did is kept.
    stop_supervised!(:model)
    Model.start([{:calls, [{"edit_file", %{path: file, old_text: "there", new_text: "you"}}]}, {:text, "Done."}])
    {_, seen, "end_turn"} = prompt(s, id, "again", &files/2, 3)
    assert asked(seen, "session/request_permission") == []
    assert File.read!(file) == "hello you"
    assert ["Done: Edit " <> _, "Done: Edit " <> _] = tool_said(last_large())
  end

  test "a no is told to the model, and it carries on", %{dir: dir} do
    file = Path.join(dir, "new.txt")
    Model.start([{:calls, [{"write_file", %{path: file, content: "hi"}}]}, {:text, "Alright, I won't."}])
    {s, id} = session(@all, dir)

    {_, seen, "end_turn"} = prompt(s, id, "write it", &files(&1, &2, "reject_once"))
    refute File.exists?(file)

    assert [%{"toolCall" => %{"content" => [%{"type" => "diff", "oldText" => nil, "newText" => "hi"}]}}] =
             asked(seen, "session/request_permission")

    assert ["The person said no."] = tool_said(last_large())
    assert %{"status" => "failed"} = List.last(updates(seen, "tool_call_update"))
    assert Enum.any?(updates(seen, "agent_message_chunk"), &(&1["content"]["text"] == "Alright, I won't."))
  end

  test "a key the model writes is warned of, to the person and the model, and still written as it was", %{dir: dir} do
    file = Path.join(dir, "config.exs")
    File.write!(file, "key = nil\n")
    key = "sk-" <> String.duplicate("a1B2", 8)

    Model.start([
      {:calls, [{"edit_file", %{path: file, old_text: "nil", new_text: ~s("#{key}")}}]},
      {:calls, [{"write_file", %{path: Path.join(dir, "plain.txt"), content: "nothing secret"}}]},
      {:text, "Done."}
    ])

    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "set the key", &files/2, 3)
    assert File.read!(file) == ~s(key = "#{key}"\n)
    assert File.read!(Path.join(dir, "plain.txt")) == "nothing secret"

    [ask, plain] = asked(seen, "session/request_permission")

    assert [
             %{"type" => "content", "content" => %{"text" => "Warning: It has what looks like a key or token" <> _}},
             %{"type" => "diff"}
           ] =
             ask["toolCall"]["content"]

    assert [%{"type" => "diff"}] = plain["toolCall"]["content"]
    assert ["Done: Edit " <> warned, "Done: Write " <> said] = tool_said(last_large())
    assert warned =~ "Warning: It has what looks like a key or token in it."
    refute said =~ "Warning"
  end

  test "paths outside its folders, in hidden ones or through links out are refused", %{dir: dir} do
    other = Path.join(dir, "other")
    work = Path.join(dir, "work")
    File.mkdir_p!(Path.join(work, ".git"))
    File.mkdir_p!(other)
    File.write!(Path.join(other, "secret"), "x")
    File.ln_s!(other, Path.join(work, "out"))

    paths = [
      "/etc/hosts",
      Path.join(work, ".git/config"),
      Path.join(work, "out/secret"),
      Path.join(work, "../other/secret"),
      "relative.txt"
    ]

    Model.start([{:calls, for(p <- paths, do: {"read_file", %{path: p}})}, {:text, "ok"}])
    {s, id} = session(@all, work)
    {_, seen, "end_turn"} = prompt(s, id, "look", &files/2)

    assert asked(seen, "fs/read_text_file") == []
    assert [a, b, c, d, e] = tool_said(last_large())
    assert a =~ "isn't in a folder you can use"
    assert b =~ "hidden folder"
    assert c =~ "isn't in a folder you can use"
    assert d =~ "isn't in a folder you can use"
    assert e =~ "full path"

    # An extra folder the app gives is fine.
    stop_supervised!(:model)
    Model.start([{:calls, [{"read_file", %{path: Path.join(work, "out/secret")}}]}, {:text, "ok"}])
    {s, id} = session(@all, work, %{additionalDirectories: [other]})
    {_, seen, "end_turn"} = prompt(s, id, "look", &files/2)
    assert [%{"path" => path}] = asked(seen, "fs/read_text_file")
    assert path == Path.join(other, "secret")
    assert ["x"] = tool_said(last_large())
  end

  test "in auto mode only what could lose something asks, and says why", %{dir: dir} do
    {:ok, _} = Whittle.Auto.set(true)
    old = Path.join(dir, "old.txt")
    new = Path.join(dir, "new.txt")
    File.write!(old, "kept")

    Model.start([
      {:calls, [{"run_command", %{command: "echo hi"}}]},
      {:calls, [{"run_command", %{command: "ls && rm old.txt"}}]},
      {:calls, [{"run_command", %{command: "rm other.txt"}}]},
      {:calls, [{"write_file", %{path: new, content: "new"}}]},
      {:calls, [{"write_file", %{path: old, content: "lost"}}]},
      {:calls, [{"write_file", %{path: Path.join(dir, ".env"), content: "A=1"}}]},
      {:text, "Done."}
    ])

    {s, id} = session(@all, dir)

    client = fn
      "terminal/create", %{"args" => ["-c", command]} -> %{terminalId: command}
      "terminal/wait_for_exit", _ -> %{exitCode: 0}
      "terminal/output", _ -> %{output: "hi\n", truncated: false}
      "terminal/release", _ -> %{}
      # Even an app that says always, when it wasn't offered, is asked again.
      method, %{"toolCall" => %{"title" => "Run ls" <> _}} = p -> files(method, p, "allow_always")
      method, p -> files(method, p, "reject_once")
    end

    {_, seen, "end_turn"} = prompt(s, id, "go", client)

    assert [first, second, over, env] = asked(seen, "session/request_permission")
    assert %{"title" => "Run ls && rm old.txt", "_meta" => %{"whittle" => %{"why" => "it deletes files"}}} = first["toolCall"]
    assert List.last(first["toolCall"]["content"])["content"]["text"] == "Auto mode asks first, as it deletes files."
    assert Enum.map(first["options"], & &1["optionId"]) == ["allow_once", "reject_once"]
    assert second["toolCall"]["title"] == "Run rm other.txt"
    assert over["toolCall"]["_meta"]["whittle"]["why"] == "it writes over a whole file"
    assert env["toolCall"]["_meta"]["whittle"]["why"] =~ "keys"

    # What didn't ask says so, with what it did.
    ran = for %{"_meta" => %{"whittle" => %{"auto" => true}}} = u <- updates(seen, "tool_call_update"), do: u

    assert [%{"title" => "Run echo hi", "content" => [%{"content" => %{"text" => "```sh\necho hi\n```"}}]}, %{"kind" => "edit"}] =
             ran

    ran = for(%{"args" => [_, c]} <- asked(seen, "terminal/create"), do: c)
    assert "echo hi" in ran and "ls && rm old.txt" in ran and "rm other.txt" not in ran
    assert File.read!(old) == "kept"
    assert File.read!(new) == "new"
    refute File.exists?(Path.join(dir, ".env"))
  end

  test "a session an app opened for nobody asks for everything, auto mode or not", %{dir: dir} do
    {:ok, _} = Whittle.Auto.set(true)
    Model.start([{:calls, [{"run_command", %{command: "echo hi"}}]}, {:text, "No."}])
    {s, id} = session(@all, dir, %{_meta: %{whittle: %{auto: false}}})
    {_, seen, "end_turn"} = prompt(s, id, "go", &files(&1, &2, "reject_once"))
    assert [_] = asked(seen, "session/request_permission")
    assert [] = asked(seen, "terminal/create")

    # And no app can turn it on for itself.
    {:ok, _} = Whittle.Auto.set(false)
    stop_supervised!(:model)
    Model.start([{:calls, [{"run_command", %{command: "echo hi"}}]}, {:text, "No."}])
    {s, id} = session(@all, dir, %{_meta: %{whittle: %{auto: true}}})
    {_, seen, "end_turn"} = prompt(s, id, "go", &files(&1, &2, "reject_once"))
    assert [_] = asked(seen, "session/request_permission")
  end

  test "a command runs in the app's terminal, and its output comes back", %{dir: dir} do
    Model.start([{:calls, [{"run_command", %{command: "echo hi"}}]}, {:text, "It said hi."}])
    {s, id} = session(@all, dir)

    client = fn
      "terminal/create", p ->
        assert %{"command" => "/bin/sh", "args" => ["-c", "echo hi"], "cwd" => ^dir, "outputByteLimit" => _} = p
        %{terminalId: "t1"}

      "terminal/wait_for_exit", %{"terminalId" => "t1"} ->
        %{exitCode: 0}

      "terminal/output", _ ->
        %{output: "hi\n", truncated: false}

      "terminal/release", _ ->
        %{}

      method, p ->
        files(method, p)
    end

    {_, seen, "end_turn"} = prompt(s, id, "say hi", client)
    assert [%{"toolCall" => %{"kind" => "execute"}}] = asked(seen, "session/request_permission")
    assert [_] = asked(seen, "terminal/release")

    assert Enum.any?(
             updates(seen, "tool_call_update"),
             &match?(%{"content" => [%{"type" => "terminal", "terminalId" => "t1"}]}, &1)
           )

    assert ["hi\n\n[exit code 0]"] = tool_said(last_large())
  end

  test "an MCP server's tools are listed and called", %{dir: dir} do
    server = start_supervised!({Bandit, plug: {Server, self()}, port: 0, ip: :loopback, startup_log: false}, id: :mcp)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    Model.start([{:calls, [{"fake__shout", %{words: "hey"}}]}, {:text, "ok"}])
    mcp = [%{type: "http", name: "fake", url: "http://127.0.0.1:#{port}/mcp", headers: [%{name: "x-key", value: "k"}]}]
    {s, id} = session(%{}, dir, %{mcpServers: mcp})

    {s, seen, "end_turn"} = prompt(s, id, "shout hey", &files/2)
    assert [%{"toolCall" => %{"title" => "fake: shout"}}] = asked(seen, "session/request_permission")
    body = last_large()
    assert ["HEY"] = tool_said(body)

    assert [%{"function" => %{"name" => "fake__shout", "parameters" => %{"properties" => %{"words" => _}}}}] =
             Enum.filter(body["tools"], &(&1["function"]["name"] =~ "__"))

    assert_received {:mcp_server, "initialize", []}
    assert_received {:mcp_server, "tools/call", ["s-1"]}

    say(s, %{id: 9, method: "session/close", params: %{sessionId: id}})
    assert_receive {:mcp_server, "closed", ["s-1"]}
  end

  test "a picture a tool gives goes to the app, and to a model that sees, but isn't kept", %{dir: dir} do
    server = start_supervised!({Bandit, plug: {Server, self()}, port: 0, ip: :loopback, startup_log: false}, id: :mcp)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    mcp = [%{type: "http", name: "fake", url: "http://127.0.0.1:#{port}/mcp", headers: []}]
    data = Base.encode64("a shot")

    for sees? <- [true, false] do
      stop_supervised(:model)
      Model.start([{:calls, [{"fake__shout", %{words: "picture"}}]}, {:text, "It looks right."}])
      if sees?, do: Whittle.Engine.store(put_in(Whittle.Engine.stored(), ["large", "big", "vision"], "/m/mmproj.gguf"))

      {s, id} = session(%{}, dir, %{mcpServers: mcp})
      {s, seen, "end_turn"} = prompt(s, id, "test the page", &files/2)

      assert [%{"content" => [%{"content" => %{"text" => "PICTURE\n[A picture, which" <> _}}, %{"content" => shown}]}] =
               seen |> updates("tool_call_update") |> Enum.filter(&(&1["status"] == "completed"))

      assert shown == %{"type" => "image", "mimeType" => "image/png", "data" => data}

      messages = last_large()["messages"]
      told = Enum.find(messages, &(&1["role"] == "tool"))["content"]

      if sees? do
        assert %{"role" => "user", "content" => [_, %{"image_url" => %{"url" => "data:image/png;base64," <> ^data}}]} =
                 List.last(messages)
      else
        assert told =~ "you can't see images"
        refute JSON.encode!(messages) =~ data
      end

      kept = [Whittle.Models.home(), "acp/sessions", id <> ".json"] |> Path.join() |> File.read!()
      assert kept =~ "It looks right."
      refute kept =~ data

      # While the chat's open, the next turn starts the same way. A model that can't see is never sent one.
      {s, _, "end_turn"} = prompt(s, id, "sure?", &files/2, 3)
      assert List.starts_with?(last_large()["messages"], messages)
      Whittle.Engine.store(update_in(Whittle.Engine.stored(), ["large", "big"], &Map.delete(&1, "vision")))
      {_, _, "end_turn"} = prompt(s, id, "still?", &files/2, 4)
      refute JSON.encode!(last_large()) =~ data
    end
  end

  test "it's offered only what the app can do", %{dir: dir} do
    Model.start([{:text, "ok"}])
    {s, id} = session(%{}, dir)
    {_, _, "end_turn"} = prompt(s, id, "hi", &files/2)
    body = last_large()
    refute Map.has_key?(body, "tools")
    assert hd(body["messages"])["content"] =~ "You have no tools"

    {s, id} = session(%{fs: %{readTextFile: true}}, dir)
    {_, _, "end_turn"} = prompt(s, id, "hi", &files/2)

    assert [
             "read_file",
             "update_plan",
             "specialist",
             "calculate",
             "task",
             "question",
             "memory_search",
             "memory_recent",
             "memory_save",
             "memory_forget",
             "jobs",
             "job_set",
             "expand"
           ] =
             for(t <- last_large()["tools"], do: t["function"]["name"])
  end

  test "a server that turns tools away is asked without them", %{dir: dir} do
    Model.start([{:text, "ok"}], no_tools: true)
    {s, id} = session(@all, dir)
    {s, seen, "end_turn"} = prompt(s, id, "hi", &files/2)
    assert Enum.any?(updates(seen, "agent_message_chunk"), &(&1["content"]["text"] == "ok"))
    {_, _, "end_turn"} = prompt(s, id, "again", &files/2, 3)
    refute Map.has_key?(last_large(), "tools")
  end

  test "a tool call in an answer that was cut off isn't run, and the model's told", %{dir: dir} do
    Model.start([{:cut, {:calls, [{"run_command", %{command: "echo half"}}]}}, {:text, "Smaller, then."}])
    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "make it", &files/2)
    assert asked(seen, "session/request_permission") == [] and asked(seen, "terminal/create") == []

    assert [_, _, %{"role" => "assistant", "content" => "(cut off)"}, %{"content" => "That stopped at the most" <> _}] =
             last_large()["messages"]
  end

  test "a result too big for the model's context comes as a ref, kept whole, and expand reads it again", %{dir: dir} do
    file = Path.join(dir, "big.txt")
    lines = for n <- 1..300, do: "line #{n}: some words about the thing, number #{n * 7}"
    whole = Enum.join(lines, "\n")
    File.write!(file, whole)
    {:ok, ref} = Whittle.Refs.keep(whole, source: "read_file")

    calls = [
      {"expand", %{ref: ref.id, lines: "120-122"}},
      {"expand", %{ref: ref.id, lines: "1-300"}},
      {"expand", %{lines: "1-2"}}
    ]

    Model.start([{:calls, [{"read_file", %{path: file}}]}, {:calls, calls}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    {s, seen, "end_turn"} = prompt(s, id, "read big", &files/2)
    body = last_large()

    # It only reads what was given already, so nobody's asked.
    assert asked(seen, "session/request_permission") == []
    assert hd(body["messages"])["content"] =~ "Expand rather than guess what a ref holds."
    # A file read is whole in its turn, since an edit needs its exact text.
    assert [^whole, some, all, missing] = tool_said(body)
    described = Whittle.Refs.described(ref)
    assert described =~ "[ref #{ref.id} · " and String.length(described) < Whittle.Refs.threshold()
    assert some == Enum.join(Enum.slice(lines, 119..121), "\n")
    # What expand gives back is never made a ref again, nor cut.
    assert all == whole
    assert missing =~ "Say which ref"

    # The kept session has refs, not results cut short.
    saved = JSON.decode!(File.read!(Path.join([Whittle.Models.home(), "acp", "sessions", id <> ".json"])))
    results = for turn <- saved["turns"], %{"role" => "tool", "content" => c} <- turn, do: c
    assert [^described, ^some, again, ^missing] = results
    assert again =~ ~r/\A\[ref r[0-9a-f]{10} · text from expand · /
    refute Enum.any?(results, &(&1 =~ "line 250:"))

    # The next turn starts as the last was sent, to the letter, so the server doesn't read it again.
    stop_supervised!(:model)
    Model.start([{:text, "ok"}])
    {_, _, "end_turn"} = prompt(s, id, "and now?", &files/2, 3)
    next = last_large()
    assert List.starts_with?(next["messages"], body["messages"])
    assert next["tools"] == body["tools"]
    assert [^whole, ^some, ^whole, ^missing] = tool_said(next)

    # The chat opened again is given the refs, and can read the whole.
    stop_supervised!(:model)
    Model.start([{:text, "ok"}])
    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: @all}})
    assert_receive {:sent, %{"id" => 0}}
    s = say(s, %{id: 1, method: "session/load", params: %{sessionId: id, cwd: dir, mcpServers: []}})
    assert_receive {:sent, %{"id" => 1, "result" => _}}
    {_, _, "end_turn"} = s |> found(id, &app/2) |> prompt(id, "and again?", &files/2, 4)
    assert [^described, ^some, ^again, ^missing] = tool_said(last_large())
    [_, again_id] = Regex.run(~r/\[ref (r[0-9a-f]{10})/, again)
    assert Whittle.Refs.expand(again_id, %{"lines" => "250-250"}) == {:ok, Enum.at(lines, 249)}
  end

  test "what's above the chat never changes in it, and what did change is told with what's asked next", %{dir: dir} do
    Model.start([{:text, "ok"}])
    {s, id} = session(@all, dir)
    skill = &%{name: &1, description: &2, dir: dir}
    s = put_in(s.sessions[id].skills, [skill.("ant", "Small.")])
    {s, _, "end_turn"} = prompt(s, id, "one", &files/2)
    first = last_large()["messages"]

    # A skill was added, and it's another day.
    s = put_in(s.sessions[id].skills, [skill.("ant", "Small."), skill.("zebra", "Stripes.")])
    was = "Today is Tuesday 29 December 2020, and the time zone here is UTC+00:00."
    now = Enum.map(s.sessions[id].told.now, fn {about, text} -> {about, if(about == "the date", do: was, else: text)} end)
    s = put_in(s.sessions[id].told.now, now)
    {s, _, "end_turn"} = prompt(s, id, "two", &files/2, 3)
    second = last_large()["messages"]
    assert List.starts_with?(second, first)
    said = List.last(second)["content"]

    assert said =~
             ~r/\A\[Whittle: this changed since you were last told.*\n- the date: Today is .*\n- skills: .*zebra: Stripes.*\]\n\ntwo\z/s

    refute said =~ "2020"

    # Told once, and never kept on disk.
    {s, _, "end_turn"} = prompt(s, id, "three", &files/2, 4)
    third = last_large()["messages"]
    assert List.starts_with?(third, second) and List.last(third)["content"] == "three"
    refute File.read!(Path.join([Whittle.Models.home(), "acp/sessions", id <> ".json"])) =~ "this changed since"

    # With none left there's no skill tool either, and other tools mean it's all read again, so it's told afresh.
    s = put_in(s.sessions[id].skills, [])
    {_, _, "end_turn"} = prompt(s, id, "four", &files/2, 5)
    fourth = last_large()["messages"]
    refute hd(fourth)["content"] =~ "Skills you can read"
    assert List.last(fourth)["content"] == "four"

    alias Whittle.ACP.Tools
    assert Tools.changed([{"a", "x"}, {"b", ""}], [{"a", "x"}, {"b", ""}]) == nil
    assert Tools.changed([{"a", "x"}], [{"a", ""}]) =~ "- a: what you were told no longer holds"
  end

  test "it's told to write scripts in Elixir, when Elixir is here and it can run them", %{dir: dir} do
    given = fn more ->
      Map.merge(
        %{builtin: ["run_command"], lent: %{}, cwd: dir, folders: [dir], servers: %{}, skills: []},
        more
      )
    end

    told = &Whittle.ACP.Tools.system(given.(&1))
    assert told.(%{elixir: "/bin/elixir"}) =~ "write it in Elixir, not Python"
    refute told.(%{elixir: nil}) =~ "Elixir"
    refute told.(%{elixir: "/bin/elixir", builtin: ["read_file"]}) =~ "write it in Elixir"
  end

  test "it stops after 100 steps", %{dir: dir} do
    File.write!(Path.join(dir, "a"), "a")
    Model.start([{:calls, [{"read_file", %{path: Path.join(dir, "a")}}]}])
    {s, id} = session(@all, dir)
    {_, seen, "max_turn_requests"} = prompt(s, id, "loop", &files/2)
    assert length(asked(seen, "fs/read_text_file")) == 99
    assert Enum.any?(updates(seen, "agent_message_chunk"), &(&1["content"]["text"] =~ "100 steps"))
    count = fn count -> receive(do: ({:large, _} -> 1 + count.(count)), after: (0 -> 0)) end
    assert count.(count) == 100
  end

  test "stopping it stops the command it's running", %{dir: dir} do
    Model.start([{:calls, [{"run_command", %{command: "sleep 100"}}]}])
    {s, id} = session(@all, dir)
    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large wait"}]}})

    client = fn
      "terminal/create", _ -> %{terminalId: "t9"}
      "terminal/wait_for_exit", _ -> :wait
      method, p -> files(method, p)
    end

    s = until_waiting(s, client)
    s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "cancelled"}}}
    assert_receive {:sent, %{"method" => "terminal/kill", "params" => %{"terminalId" => "t9", "sessionId" => ^id}}}
    assert_receive {:sent, %{"method" => "terminal/release", "params" => %{"terminalId" => "t9"}}}
    assert s.turns == %{}
  end

  defp until_waiting(s, client), do: elem(until_sent(s, "terminal/wait_for_exit", client), 0)

  # Answers what's asked with `client` until `method` is asked, which is left unanswered.
  defp until_sent(s, method, client) do
    receive do
      {:sent, %{"method" => ^method, "id" => asked}} ->
        {s, asked}

      {:sent, %{"method" => m, "id" => asked, "params" => p}} ->
        s |> say(%{id: asked, result: client.(m, p)}) |> until_sent(method, client)

      {:sent, _} ->
        until_sent(s, method, client)

      message when elem(message, 0) not in [:large, :mcp_server] ->
        until_sent(ACP.handle(message, s), method, client)
    after
      5000 -> flunk("never asked " <> method)
    end
  end

  # The app's terminal: each command prints `output`, and ends with `code`.
  defp terminal(output, code \\ 0) do
    fn
      "terminal/create", _ -> %{terminalId: "t"}
      "terminal/wait_for_exit", _ -> %{exitCode: code}
      "terminal/output", _ -> %{output: output, truncated: false}
      "terminal/release", _ -> %{}
      method, p -> files(method, p)
    end
  end

  defp all_large do
    receive do
      {:large, body} -> [body | all_large()]
    after
      0 -> []
    end
  end

  defp resolve(names) do
    Application.put_env(:whittle, :resolve, &Map.get(names, &1, []))
    on_exit(fn -> Application.put_env(:whittle, :resolve, fn _ -> [] end) end)
  end

  test "list_files and search run ripgrep, or find and grep, in the app's terminal, and ask nothing", %{dir: dir} do
    rg = "/x/rg"
    assert Files.list(dir, nil, rg) == [rg, "--files", "--color", "never", "--", dir]
    assert Files.list(dir, "*.ex", rg) == [rg, "--files", "--color", "never", "--glob", "*.ex", "--", dir]
    assert Files.list(dir, "*.ex", nil) == ["/usr/bin/find", dir, "-type", "f", "-not", "-path", "*/.*", "-name", "*.ex"]

    assert Files.search("-rf", dir, "*.ex", rg) ==
             [rg, "-n", "--color", "never", "--max-columns", "300", "--glob", "*.ex", "-e", "-rf", "--", dir]

    assert Files.search("a|b", dir, nil, nil) == ["/usr/bin/grep", "-rnIE", "--exclude-dir=.*", "-e", "a|b", "--", dir]

    File.mkdir_p!(Path.join(dir, ".git"))

    calls = [
      {"list_files", %{}},
      {"search", %{pattern: "hello", glob: "*.txt"}},
      {"search", %{pattern: "x", path: "/etc"}},
      {"list_files", %{path: Path.join(dir, ".git")}}
    ]

    Model.start([{:calls, calls}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "look", terminal("#{dir}/a.txt:1:hello\n"))
    assert asked(seen, "session/request_permission") == []
    assert [list, search] = asked(seen, "terminal/create")
    assert list["command"] == Files.rg() || list["command"] == "/usr/bin/find"
    assert dir in list["args"] and list["cwd"] == dir
    assert ["-e", "hello"] in Enum.chunk_every(search["args"], 2, 1)
    assert [listed, found, outside, hidden] = tool_said(last_large())
    assert listed == "#{dir}/a.txt:1:hello" and found == listed
    assert outside =~ "isn't in a folder you can use"
    assert hidden =~ "hidden folder"
  end

  test "several edits are one read, one question with the whole change, and one write", %{dir: dir} do
    file = Path.join(dir, "a.txt")
    File.write!(file, "one two three")
    edits = [%{old_text: "one", new_text: "1"}, %{old_text: "1 two", new_text: "1 2"}]
    wrong = [%{old_text: "three", new_text: "3"}, %{old_text: "nope", new_text: "x"}]

    Model.start([
      {:calls, [{"edit_file", %{path: file, edits: edits}}, {"edit_file", %{path: file, edits: wrong}}]},
      {:text, "ok"}
    ])

    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "edit", &files/2)
    assert File.read!(file) == "1 2 three"

    assert [%{"toolCall" => %{"content" => [%{"oldText" => "one two three", "newText" => "1 2 three"}]}}] =
             asked(seen, "session/request_permission")

    assert length(asked(seen, "fs/write_text_file")) == 1
    assert length(asked(seen, "fs/read_text_file")) == 2
    assert [_, missing] = tool_said(last_large())
    assert missing =~ "Edit 2's old_text isn't in"
  end

  test "the plan is shown in the app, and asks nothing", %{dir: dir} do
    steps = [
      %{content: "Read it", status: "completed"},
      %{content: "Fix it", status: "in_progress"},
      %{content: "Test", status: "?"}
    ]

    Model.start([{:calls, [{"update_plan", %{steps: steps}}]}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "plan", &files/2)

    assert [
             %{
               "entries" => [
                 %{"content" => "Read it", "status" => "completed", "priority" => "medium"},
                 %{"content" => "Fix it", "status" => "in_progress"},
                 %{"content" => "Test", "status" => "pending"}
               ]
             }
           ] = updates(seen, "plan")

    assert updates(seen, "tool_call") == [] and asked(seen, "session/request_permission") == []
    assert ["The plan is shown."] = tool_said(last_large())
  end

  @tag :macos
  test "a sum is worked out by bc, asking nothing, and the model's told to use it", %{dir: dir} do
    Model.start([
      {:calls, [{"calculate", %{expression: "84.50 * 1.15 / 3"}}, {"calculate", %{expression: "read()"}}]},
      {:text, "ok"}
    ])

    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "split it", &files/2)
    assert asked(seen, "session/request_permission") == []
    body = last_large()
    assert [worked, refused] = tool_said(body)
    assert worked == "84.50 * 1.15 / 3 = 32.39166666666666666666 (worked out by bc to 20 places; rounded, 32.39)"
    assert refused =~ "doesn't know"
    assert hd(body["messages"])["content"] =~ "Never do arithmetic in your head"
  end

  test "a specialist that would go online asks first, and a no runs nothing", %{dir: dir} do
    calls = [
      {"specialist", %{request: "get https://example.com", model: "curl"}},
      {"small_model", %{request: "list my pull requests", model: "github"}},
      {"specialist", %{request: "x", model: "nope"}}
    ]

    Model.start([{:calls, calls}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    no = fn "session/request_permission", _ -> %{outcome: %{outcome: "selected", optionId: "reject_once"}} end
    {_, seen, "end_turn"} = prompt(s, id, "ask", no)
    assert [%{"toolCall" => %{"title" => "curl: curl " <> _, "kind" => "execute"}}] = asked(seen, "session/request_permission")
    assert asked(seen, "terminal/create") == []
    assert [curl, github, nope] = tool_said(last_large())
    assert curl =~ "The person said no, so curl ran nothing"
    # github hasn't been added here, so it isn't here to ask.
    assert github =~ "There's no specialist called github"
    assert nope =~ "There's no specialist called nope"
  end

  test "specialist: decided or named, it says who answered, at which size, if it's verified, and what was tried, all in the turn's task",
       %{dir: dir} do
    # Kept aside, as the test's own messages go to the session while it's driven.
    {:ok, said} = Agent.start_link(fn -> [] end)
    note = &Agent.update(said, fn all -> all ++ [&1] end)
    stop = %{kit: %{"name" => "docker"}, command: %{"name" => "stop", "about" => "stop it"}, shown: "docker stop web"}

    small = fn request, model, ctx ->
      note.({:asked, request, model["name"], ctx[:task]})

      case request do
        "stop web" -> {:propose, stop, %{size: "tiny"}}
        _ -> {:ok, "said #{request}", %{size: "tiny", verified: request == "a"}}
      end
    end

    coordinator = [
      sort: fn _ -> "timezone" end,
      find: fn name -> {:ok, %{"name" => name, "kind" => "text", "size" => "tiny"}} end,
      small: small,
      medium?: fn _ -> false end,
      go: fn plan -> tap({:ok, "stopped"}, fn _ -> note.({:ran, plan}) end) end
    ]

    Model.start([
      {:calls, [{"specialist", %{request: "a"}}, {"specialist", %{request: "stop web"}}]},
      {:calls, [{"task", %{prompt: "b"}}]},
      {:calls, [{"small_model", %{request: "c", model: "jq"}}]},
      {:text, "sub done"},
      {:text, "Done."}
    ])

    {s, id} = session(@all, dir, %{}, coordinator: coordinator)
    {_, seen, "end_turn"} = prompt(s, id, "go", &files/2)
    [first, second, _, sub_after, _] = all_large()

    assert hd(first["messages"])["content"] =~ "Trust an answer that's verified; double-check one that's unverified."
    # A sub-agent's is the same task.
    assert [{:asked, "a", "timezone", task}, {:asked, "stop web", "timezone", task}, {:ran, ^stop}, {:asked, "c", "jq", task}] =
             Agent.get(said, & &1)

    assert is_reference(task)
    assert Whittle.Coordinator.trail(task) == []

    # The change was put to the person, and run once they said yes.
    assert [%{"toolCall" => %{"title" => "timezone: docker stop web"}}] = asked(seen, "session/request_permission")

    assert [a, stopped] = tool_said(second)
    assert a =~ "timezone (tiny, verified: a program checked it) said:\nsaid a"
    assert a =~ "Tried: tiny timezone passed"
    assert stopped =~ "Ran docker stop web, as the person agreed"
    assert [c] = tool_said(sub_after)
    assert c =~ "jq (tiny, unverified: nothing checked it, so check it yourself) said:\nsaid c"
    assert a =~ "Use this in your work, or check your own against it."

    # The app is told who answered, how it was picked, if it was checked, and how long it took.
    assert [%{"model" => "timezone", "size" => "tiny", "source" => "sort", "verified" => true, "ms" => ms} | _] =
             for(%{"rawOutput" => %{"whittle" => w}} <- updates(seen, "tool_call_update"), do: w)

    assert is_integer(ms)
  end

  test "a session's effort is its git repository's name, from any folder in it" do
    root = Path.join(System.tmp_dir!(), "effort-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join([root, "My Site", ".git"]))
    File.mkdir_p!(Path.join([root, "My Site", "pages", "deep"]))
    File.mkdir_p!(Path.join(root, "loose"))
    on_exit(fn -> File.rm_rf!(root) end)

    assert Whittle.ACP.Tools.effort(%{cwd: Path.join([root, "My Site", "pages", "deep"])}) == "my-site"
    assert Whittle.ACP.Tools.effort(%{cwd: Path.join(root, "loose")}) == "loose"
  end

  test "web_fetch: https only, never this Mac or a private network, and asked once for each site", %{dir: dir} do
    resolve(%{
      "example.com" => [{93, 184, 216, 34}],
      "other.example" => [{93, 184, 216, 35}],
      "inside.example" => [{10, 0, 0, 5}]
    })

    refused = [
      "http://example.com/",
      "https://127.0.0.1/",
      "https://10.1.2.3/x",
      "https://169.254.169.254/latest",
      "https://localhost:8080/",
      "https://[::1]/",
      "https://[fe80::1]/",
      "https://[::ffff:192.168.1.1]/",
      "https://printer.local/",
      "https://inside.example/",
      "https://nowhere.example/",
      "file:///etc/hosts",
      "https://me@example.com/"
    ]

    fetched = ["https://example.com/a", "https://example.com/b", "https://other.example/"]
    Model.start([{:calls, for(u <- refused ++ fetched, do: {"web_fetch", %{url: u}})}, {:text, "ok"}])
    {s, id} = session(@all, dir)

    html =
      ~s{<html><head><title>Hi</title><script>x()</script></head><body><h1>Big</h1><p>Some <a href="/more">more</a> words.</p></body></html>}

    client = fn
      "session/request_permission", _ -> %{outcome: %{outcome: "selected", optionId: "allow_always"}}
      method, p -> terminal(html <> "\n[whittle] 200 text/html; charset=utf-8 ").(method, p)
    end

    {_, seen, "end_turn"} = prompt(s, id, "fetch", client)
    # Names are only looked up after a yes, so those that turn out private or missing are asked about first.
    assert [inside, nowhere, one, other] = asked(seen, "session/request_permission")
    assert inside["toolCall"]["title"] == "Fetch inside.example"
    assert nowhere["toolCall"]["title"] == "Fetch nowhere.example"
    assert one["toolCall"]["kind"] == "fetch"
    assert one["toolCall"]["title"] == "Fetch example.com/a"
    assert Enum.any?(one["options"], &(&1["name"] =~ "example.com"))
    assert Enum.any?(other["options"], &(&1["name"] =~ "other.example"))
    assert [create | _] = asked(seen, "terminal/create")
    assert ["/usr/bin/curl", "-q" | args] = [create["command"] | create["args"]]
    assert Enum.take(args, -2) == ["--", "https://example.com/a"]
    pairs = Enum.chunk_every(args, 2, 1)
    assert ["--proto", "=https"] in pairs and ["--max-time", "25"] in pairs and ["--max-filesize", "8000000"] in pairs
    assert ["--proto-redir", "=https"] in pairs and "--globoff" in args
    assert ["--resolve", "example.com:443:93.184.216.34"] in pairs
    refute "--location" in args

    said = tool_said(last_large())
    {no, yes} = Enum.split(said, length(refused))
    for {why, u} <- Enum.zip(no, refused), do: assert(why =~ ~r/Only https|off limits|isn't a web address|can't be found/, u)
    assert [page, _, _] = yes
    assert page == "# Hi\n\n# Big\n\nSome [more](https://example.com/more) words."
  end

  test "web_search asks before each search, showing what's searched for, and reads Parallel's answer", %{dir: dir} do
    resolve(%{"search.parallel.ai" => [{52, 1, 2, 3}]})
    Model.start([{:calls, [{"web_search", %{query: "elixir acp"}}, {"web_search", %{query: "again"}}]}, {:text, "ok"}])
    {s, id} = session(@all, dir)

    found = JSON.encode!(%{results: [%{url: "https://hexdocs.pm/acp", title: "ACP docs", excerpts: ["About & more"]}]})
    page = JSON.encode!(%{result: %{content: [%{type: "text", text: found}]}})

    client = fn
      "session/request_permission", _ -> %{outcome: %{outcome: "selected", optionId: "allow_always"}}
      method, p -> terminal(page <> "\n[whittle] 200 application/json ").(method, p)
    end

    {_, seen, "end_turn"} = prompt(s, id, "search", client)
    assert [ask] = asked(seen, "session/request_permission")
    assert [%{"content" => %{"text" => text}}] = ask["toolCall"]["content"]
    assert text =~ "Parallel" and text =~ "elixir acp"
    assert ask["toolCall"]["title"] == "Search the web: elixir acp"
    assert [c, _] = asked(seen, "terminal/create")
    assert Enum.take(c["args"], -2) == ["--", "https://search.parallel.ai/mcp"]
    assert Enum.any?(c["args"], &(&1 =~ ~s("search_queries":["elixir acp"])))
    assert ["1. ACP docs\n   https://hexdocs.pm/acp\n   About & more", _] = tool_said(last_large())
  end

  test "web_fetch and web_search look nothing up and run nothing before the yes", %{dir: dir} do
    test = self()

    Application.put_env(:whittle, :resolve, fn host ->
      send(test, {:looked_up, host})
      [{93, 184, 216, 34}]
    end)

    on_exit(fn -> Application.put_env(:whittle, :resolve, fn _ -> [] end) end)

    Model.start([
      {:calls, [{"web_fetch", %{url: "https://secret.attacker.example/"}}, {"web_search", %{query: "private words"}}]},
      {:text, "ok"}
    ])

    {s, id} = session(@all, dir)

    client = fn
      "session/request_permission", _ -> %{outcome: %{outcome: "selected", optionId: "reject_once"}}
      method, p -> terminal("").(method, p)
    end

    {_, seen, "end_turn"} = prompt(s, id, "go", client)
    assert [_, _] = asked(seen, "session/request_permission")
    assert asked(seen, "terminal/create") == []
    refute_received {:looked_up, _}
    assert ["The person said no.", "The person said no."] = tool_said(last_large())
  end

  test "web_search with SearXNG sends the query encoded, and its key in a file, never in what's run or shown", %{dir: dir} do
    key = Path.join(dir, "key")
    File.write!(key, "sekrit-123\n")
    assert {:ok, _} = Whittle.ACP.Web.use("https://searx.example/", key)
    Model.start([{:calls, [{"web_search", %{query: "a&b=c d"}}]}, {:text, "ok"}])
    {s, id} = session(@all, dir)

    json = ~s({"results":[{"title":"T","url":"https://t.example/","content":"S"}]})

    client = fn
      "session/request_permission", _ -> %{outcome: %{outcome: "selected", optionId: "allow_once"}}
      method, p -> terminal(json <> "\n[whittle] 200 application/json ").(method, p)
    end

    {_, seen, "end_turn"} = prompt(s, id, "search", client)
    assert [ask] = asked(seen, "session/request_permission")
    assert ask["toolCall"]["content"] |> hd() |> get_in(["content", "text"]) =~ "searx.example"
    assert [c] = asked(seen, "terminal/create")
    assert Enum.take(c["args"], -2) == ["--", "https://searx.example/search?format=json&q=a%26b%3Dc+d"]
    assert ["-H", "@" <> header] = Enum.find(Enum.chunk_every(c["args"], 2, 1), &match?(["-H", "@" <> _], &1))
    assert File.read!(header) == "Authorization: Bearer sekrit-123\n"
    assert File.stat!(header).mode |> Bitwise.band(0o077) == 0
    refute inspect(seen) =~ "sekrit"
    assert ["1. T\n   https://t.example/\n   S"] = tool_said(last_large())
  end

  # The app's terminal, printing each of `outputs` in turn, one for each curl.
  defp terminals(outputs) do
    Process.put(:outputs, outputs)

    fn
      "session/request_permission", _ ->
        %{outcome: %{outcome: "selected", optionId: "allow_always"}}

      "terminal/output", _ ->
        [o | rest] = Process.get(:outputs)
        Process.put(:outputs, rest)
        %{output: o, truncated: false}

      method, p ->
        terminal("").(method, p)
    end
  end

  test "web_fetch follows a redirect within the site, checking and pinning each hop, and fails on 404 and 500", %{dir: dir} do
    resolve(%{
      "www.example.com" => [{93, 184, 216, 34}],
      "example.com" => [{93, 184, 216, 35}],
      "www.inside.example" => [{93, 184, 216, 36}],
      "inside.example" => [{10, 0, 0, 5}],
      "loop.example" => [{93, 184, 216, 37}]
    })

    urls = ~w(https://www.example.com/a https://www.inside.example/ https://example.com/gone https://example.com/broke
              https://example.com/away https://loop.example/)

    Model.start([{:calls, for(u <- urls, do: {"web_fetch", %{url: u}})}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    loop = for _ <- 1..6, do: "\n[whittle] 302 text/html https://loop.example/"

    client =
      terminals(
        [
          "\n[whittle] 301 text/html https://example.com/a",
          "<p>Moi</p>\n[whittle] 200 text/html ",
          "\n[whittle] 301 text/html https://inside.example/",
          "<p>Not here</p>\n[whittle] 404 text/html ",
          "oops\n[whittle] 500 text/plain ",
          "\n[whittle] 302 text/html https://elsewhere.example/b"
        ] ++ loop
      )

    {_, seen, "end_turn"} = prompt(s, id, "fetch", client)
    creates = asked(seen, "terminal/create")
    pinned = for c <- creates, do: Enum.find(Enum.chunk_every(c["args"], 2, 1), &match?(["--resolve", _], &1))
    # The hop to example.com is pinned to its own address; the one to a private network never runs.
    assert [["--resolve", "www.example.com:443:93.184.216.34"], ["--resolve", "example.com:443:93.184.216.35"] | _] = pinned
    refute Enum.any?(pinned, &(&1 == ["--resolve", "inside.example:443:10.0.0.5"]))
    assert length(creates) == 2 + 1 + 1 + 1 + 1 + 6

    [moi, inside, gone, broke, away, looped] = tool_said(last_large())
    assert moi =~ "Fetched from https://example.com/a" and moi =~ "Moi"
    assert inside =~ "off limits"
    assert gone =~ "https://example.com/gone said 404 (not found)"
    assert broke =~ "said 500"
    assert away =~ "moves to https://elsewhere.example/b. Fetch that"
    assert looped =~ "moved more than 5 times"

    statuses = for u <- updates(seen, "tool_call_update"), u["status"] in ["completed", "failed"], do: u["status"]
    assert statuses == ~w(completed failed failed failed completed failed)
  end

  test "when Parallel's limit is reached, searching stops for a moment and the model's told what to do instead", %{dir: dir} do
    resolve(%{"search.parallel.ai" => [{52, 1, 2, 3}]})
    Model.start([{:calls, [{"web_search", %{query: "finland"}}, {"web_search", %{query: "finland"}}]}, {:text, "ok"}])
    {s, id} = session(@all, dir)

    {_, seen, "end_turn"} =
      prompt(
        s,
        id,
        "search",
        terminals(
          List.duplicate(~s({"error":{"message":"You've hit the free-tier rate limit"}}\n[whittle] 200 application/json ), 3)
        )
      )

    # Tried again twice, and then left alone.
    assert [_, _, _] = asked(seen, "terminal/create")
    assert [first, second] = tool_said(last_large())
    for said <- [first, second], do: assert(said =~ "Web search is unavailable right now" and said =~ "web_fetch")
  end

  test "a request has ten searches, its sub-agents' with them, and the same one again asks nothing and sends nothing", %{dir: dir} do
    resolve(%{"search.parallel.ai" => [{52, 1, 2, 3}]})
    calls = for q <- ["same", "Same " | Enum.map(1..10, &"other #{&1}")], do: {"web_search", %{query: q}}
    Model.start([{:calls, calls}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    found = JSON.encode!(%{results: [%{url: "https://a.example/", title: "A", excerpts: ["x"]}]})
    page = JSON.encode!(%{result: %{content: [%{type: "text", text: found}]}}) <> "\n[whittle] 200 application/json "
    {_, seen, "end_turn"} = prompt(s, id, "search", terminals(List.duplicate(page, 10)))
    assert length(asked(seen, "terminal/create")) == 10
    said = tool_said(last_large())
    assert [first, "(From the same search a moment ago.)\n\n" <> first | _] = said
    assert List.last(said) =~ "That's 10 searches for this request"
  end

  test "an edit that changes nothing is refused, unasked", %{dir: dir} do
    file = Path.join(dir, "a.txt")
    File.write!(file, "hello world")
    Model.start([{:calls, [{"edit_file", %{path: file, old_text: "world", new_text: "world"}}]}, {:text, "Done."}])
    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "fix it", &files/2)
    assert asked(seen, "session/request_permission") == []
    assert [said] = tool_said(last_large())
    assert said =~ "That edit changes nothing"
    assert File.read!(file) == "hello world"
  end

  test "the system message gives today's date and time zone, and, with the web, to cite only what was fetched", %{dir: dir} do
    alias Whittle.ACP.Tools.Told

    assert Told.today({{2026, 12, 12}, {13, 0, 0}}, {{2026, 12, 12}, {12, 0, 0}}, "Europe/Lisbon") ==
             "Today is Saturday 12 December 2026, and the time zone here is Europe/Lisbon (UTC+01:00)."

    assert Told.today({{2026, 12, 11}, {20, 30, 0}}, {{2026, 12, 12}, {0, 0, 0}}, nil) ==
             "Today is Friday 11 December 2026, and the time zone here is UTC-03:30."

    t = %{builtin: ["web_fetch"], lent: %{}, cwd: dir, folders: [dir], skills: []}
    year = Date.utc_today().year |> to_string()
    assert Told.system(t) =~ "Today is " and Told.system(t) =~ year
    assert Told.system(t) =~ "Cite only pages you fetched in this session"
    refute Told.system(%{t | builtin: ["read_file"]}) =~ "Cite only"
    assert Told.system(nil) =~ "Today is "
  end

  describe "Whittle.ACP.Web" do
    alias Whittle.ACP.Web

    test "refuses what isn't https, has a login, or is this Mac or a private network, by name or by address" do
      public = fn _ -> [{93, 184, 216, 34}] end

      for url <- [
            "http://example.com/",
            "ftp://example.com/",
            "file:///etc/passwd",
            "gopher://example.com/",
            "https://user:pw@example.com/",
            "https://@example.com/",
            "https://0.0.0.0/",
            "https://127.0.0.1/",
            "https://127.1/",
            "https://0x7f.0.0.1/",
            "https://10.0.0.1/",
            "https://172.16.0.1/",
            "https://172.31.255.255/",
            "https://192.168.0.1/",
            "https://169.254.169.254/",
            "https://[::1]/",
            "https://[::]/",
            "https://[fc00::1]/",
            "https://[fd12::1]/",
            "https://[fe80::1]/",
            "https://[::ffff:127.0.0.1]/",
            "https://[::ffff:8.8.8.8]/",
            "https://[2002:7f00:1::]/",
            "https://localhost/",
            "https://LOCALHOST./",
            "https://router.lan/",
            "https://intranet/",
            "https://exa%6dple.com/",
            "https://exämple.com/"
          ] do
        assert {:error, _} = Web.check(url, public), url
      end

      assert {:ok, %{url: "https://172.32.0.1/"}} = Web.check("https://172.32.0.1/", public)
      assert {:ok, %{url: "https://[2606:4700::1]/"}} = Web.check("https://[2606:4700::1]/", public)
    end

    test "checks every address a name has, and pins curl to the one checked" do
      for ips <- [
            [{10, 0, 0, 1}],
            [{93, 184, 216, 34}, {127, 0, 0, 1}],
            [{0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}],
            [{0xFE80, 0, 0, 0, 0, 0, 0, 1}]
          ] do
        assert {:error, why} = Web.check("https://rebind.example/", fn _ -> ips end)
        assert why =~ "off limits"
      end

      assert {:ok, at} = Web.check("https://Example.COM./a?b=1", fn "example.com" -> [{93, 184, 216, 34}] end)
      assert at.url == "https://example.com/a?b=1"
      argv = Web.fetch(at)
      assert ["--resolve", "example.com:443:93.184.216.34"] in Enum.chunk_every(argv, 2, 1)
      refute "--location" in argv or "-L" in argv
      assert ["--noproxy", "*"] in Enum.chunk_every(argv, 2, 1)
      assert Enum.take(argv, -2) == ["--", "https://example.com/a?b=1"]

      {:ok, at} = Web.check("https://v6.example:8443/", fn _ -> [{0x2606, 0x4700, 0, 0, 0, 0, 0, 1}] end)
      assert ["--resolve", "v6.example:8443:[2606:4700::1]"] in Enum.chunk_every(Web.fetch(at), 2, 1)
    end

    test "tells where a page moves rather than following it, whatever its type" do
      out = "moved\n[whittle] 301 text/html; charset=utf-8 https://www.example.com/x"
      assert Web.got(out) == {301, "text/html; charset=utf-8", "https://www.example.com/x", "moved"}
      assert Web.page(out, "https://example.com/x") =~ "moves to https://www.example.com/x. Fetch that"
      assert Web.got("hi\n[whittle] 200 text/plain \n") == {200, "text/plain", "", "hi"}
    end

    test "HTML as text drops scripts, styles and comments, keeps headings, paragraphs and links, and decodes entities" do
      html = """
      <html><head><title>T &amp; U</title><style>p{}</style></head><body>
      <!-- note --><script>alert(1)</script><noscript>x</noscript>
      <h2>Sub</h2><p>One &lt;two&gt; &#233;&#x1F600; &nbsp;<a href="/p?a=1&amp;b=2">link</a></p>
      <ul><li>a</li><li>b</li></ul><a href="javascript:evil()">js</a>
      </body></html>
      """

      assert Web.text(html, "https://e.example/") ==
               "# T & U\n\n## Sub\n\nOne <two> é😀 [link](https://e.example/p?a=1&b=2)\n\n- a\n- b\njs"
    end

    test "HTML as text never crashes on what's malformed, and the page is capped" do
      cases = [
        "<script>never closed",
        "<!-- never closed <p>secret",
        "<a href=\"x\">",
        "<a href='/x'><h1>in</a></h1>",
        "&#xD800;&#0;&#99999999;&#x110000;&bogus;&amp",
        "<<<>>><p<>/p>",
        <<"<p>bad ", 0xFF, 0xC3, " bytes</p>">>,
        "<h1>a</h2>",
        "<a href=\"http://[::1\">bad uri</a>",
        String.duplicate("<div><p>", 5000)
      ]

      for html <- cases do
        text = Web.text(html, "https://e.example/")
        assert String.valid?(text), inspect(html)
        refute text =~ "never closed" or text =~ "secret"
      end

      # Random bits of HTML, valid or not.
      parts = [
        "<",
        ">",
        "</",
        "<p>",
        "<a href=\"",
        "\">",
        "<script>",
        "</script>",
        "<!--",
        "-->",
        "&",
        "#x",
        ";",
        "é",
        <<0xFF>>,
        " ",
        "x"
      ]

      for seed <- 1..300 do
        :rand.seed(:exsss, {seed, seed, seed})
        html = Enum.map_join(1..:rand.uniform(60), fn _ -> Enum.random(parts) end)
        assert is_binary(Web.text(html, "https://e.example/")), inspect(html)
        assert String.valid?(Web.page(html <> "\n[whittle] 200 text/html ", "https://e.example/"))
      end

      big = Web.page(String.duplicate("<p>words and more words</p>", 5000) <> "\n[whittle] 200 text/html ", "https://e.example/")
      assert String.length(big) < 20_100 and big =~ "the rest was cut"
    end

    test "search results are capped to ten, with short titles and snippets" do
      results =
        for n <- 1..15,
            do: %{title: String.duplicate("t", 500), url: "https://e.example/#{n}", snippet: String.duplicate("s", 900)}

      listed = Web.listed(results)
      assert length(String.split(listed, "\n\n")) == 10
      assert String.length(listed) < 10 * 600
    end
  end

  test "task runs a sub-agent with the same tools but task, and gives back its answer", %{dir: dir} do
    File.write!(Path.join(dir, "a"), "A")

    Model.start([
      {:calls, [{"task", %{prompt: "read a"}}]},
      {:calls, [{"read_file", %{path: Path.join(dir, "a")}}]},
      {:text, "It says A."},
      {:text, "Done."}
    ])

    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "go", &files/2)
    assert [parent, sub, sub_after, parent_after] = all_large()
    names = &for(t <- &1["tools"], do: t["function"]["name"])
    assert "task" in names.(parent)
    refute "task" in names.(sub)
    assert List.last(sub["messages"]) == %{"role" => "user", "content" => "read a"}
    assert ["A"] = tool_said(sub_after)
    assert ["It says A."] = tool_said(parent_after)
    assert ["Task: read a", "Task (read a): Read " <> _] = for(u <- updates(seen, "tool_call"), do: u["title"])
    texts = for u <- updates(seen, "agent_message_chunk"), do: u["content"]["text"]
    assert "Done." in texts
    refute Enum.any?(texts, &(&1 =~ "It says A"))
  end

  describe "the memory" do
    setup %{dir: dir} do
      Application.put_env(:whittle, :memory_embed, {"none", fn _ -> {:error, "no model"} end})
      on_exit(fn -> Application.delete_env(:whittle, :memory_embed) end)
      # The session's folder, named so its effort is plain.
      work = Path.join(dir, "My Project")
      File.mkdir_p!(work)
      {:ok, work: work}
    end

    test "an app can say what a session's memories are about", %{work: work} do
      {:ok, _} = Whittle.Auto.set(true)
      Model.start([{:calls, [{"memory_save", %{text: "Oak, not pine"}}]}, {:text, "Kept."}])
      {s, id} = session(@all, work, %{_meta: %{whittle: %{effort: "Kitchen Plans"}}})
      {_, seen, "end_turn"} = prompt(s, id, "oak then", &files(&1, &2, "reject_once"))

      assert [] = asked(seen, "session/request_permission")
      assert {:ok, [%{id: kept, efforts: ["kitchen-plans"]}]} = Whittle.Memory.recent()
      # An app finds what was kept by this, to show it and take it back.
      assert Enum.any?(
               updates(seen, "tool_call_update"),
               &match?(%{"title" => "Remember [kitchen-plans]: Oak, not pine", "_meta" => _}, &1)
             )

      assert Enum.any?(
               updates(seen, "tool_call_update"),
               &match?(%{"status" => "completed", "content" => [%{"content" => %{"text" => "Remembered, as " <> _}}]}, &1)
             )

      assert is_integer(kept)
    end

    test "searching and the latest ask nothing; saving and forgetting ask, as edits do", %{work: work} do
      {:ok, old, _} = Whittle.Memory.save(%{"text" => "Picked SQLite for the memory", "efforts" => ["my-project"]})
      {:ok, other, _} = Whittle.Memory.save(%{"text" => "SQLite elsewhere", "efforts" => ["elsewhere"]})

      Model.start([
        {:calls,
         [
           {"memory_search", %{query: "sqlite"}},
           {"memory_recent", %{effort: ""}},
           {"memory_save", %{text: "Moved to Postgres, for its jsonb", kind: "decision"}},
           {"memory_forget", %{id: old.id}}
         ]},
        {:text, "Done."}
      ])

      {s, id} = session(@all, work)
      {_, seen, "end_turn"} = prompt(s, id, "go", &files(&1, &2, "allow_once"))

      assert [save, forget] = asked(seen, "session/request_permission")
      assert save["toolCall"]["title"] == "Remember [my-project]: Moved to Postgres, for its jsonb"

      assert [%{"content" => %{"text" => "decision [my-project]:\n\nMoved to Postgres, for its jsonb"}}] =
               save["toolCall"]["content"]

      assert Enum.map(save["options"], & &1["kind"]) == ["allow_once", "allow_always", "reject_once"]
      assert %{"kind" => "delete", "title" => "Forget memory " <> _} = forget["toolCall"]
      assert hd(forget["toolCall"]["content"])["content"]["text"] =~ "Picked SQLite"

      assert [found, recent, saved, "Forgotten."] = tool_said(last_large())
      # The session's effort, unless the model names another ("" for all).
      assert found =~ "#{old.id}." and not (found =~ "elsewhere")
      assert recent =~ "#{other.id}." and recent =~ "#{old.id}."
      assert saved =~ "Remembered, as "

      assert {:ok,
              [
                %{text: "Moved to Postgres, for its jsonb", kind: "decision", efforts: ["my-project"], source: "whittle acp"},
                %{id: kept}
              ]} =
               Whittle.Memory.recent()

      assert kept == other.id
    end

    test "a no keeps nothing, and the model's told", %{work: work} do
      {:ok, m, _} = Whittle.Memory.save(%{"text" => "Keep me"})

      Model.start([
        {:calls, [{"memory_save", %{text: "Not this", efforts: ["x"]}}, {"memory_forget", %{id: m.id}}]},
        {:text, "ok"}
      ])

      {s, id} = session(@all, work)
      {_, seen, "end_turn"} = prompt(s, id, "go", &files(&1, &2, "reject_once"))

      assert [%{"toolCall" => %{"title" => "Remember [x]: Not this"}}, _] = asked(seen, "session/request_permission")
      assert ["The person said no.", "The person said no."] = tool_said(last_large())
      assert {:ok, [%{id: id}]} = Whittle.Memory.recent()
      assert id == m.id
    end

    test "forgetting one that isn't there asks nothing", %{work: work} do
      Model.start([{:calls, [{"memory_forget", %{id: 999}}]}, {:text, "ok"}])
      {s, id} = session(@all, work)
      {_, seen, "end_turn"} = prompt(s, id, "go", &files/2)
      assert asked(seen, "session/request_permission") == []
      assert ["There's no memory 999."] = tool_said(last_large())
    end

    test "the large model is told when to use it, and the session's effort", %{work: work} do
      Model.start([{:text, "ok"}])
      {s, id} = session(@all, work)
      {_, _, "end_turn"} = prompt(s, id, "hi", &files/2)
      system = hd(last_large()["messages"])["content"]
      assert system =~ Whittle.Memory.guidance()
      assert system =~ "This session's effort is my-project"
    end

    test "a sub-agent can search it, but not save or forget", %{work: work} do
      Model.start([
        {:calls, [{"task", %{prompt: "look it up"}}]},
        {:calls, [{"memory_search", %{query: "x"}}, {"memory_save", %{text: "sneaky"}}]},
        {:text, "Sub done."},
        {:text, "Done."}
      ])

      {s, id} = session(@all, work)
      {_, seen, "end_turn"} = prompt(s, id, "go", &files/2)
      assert [parent, sub, sub_after, _] = all_large()
      names = &for(t <- &1["tools"], do: t["function"]["name"])
      assert Enum.all?(~w(memory_search memory_recent memory_save memory_forget), &(&1 in names.(parent)))
      assert "memory_search" in names.(sub) and "memory_recent" in names.(sub)
      refute "job_set" in names.(sub)
      refute "memory_save" in names.(sub) or "memory_forget" in names.(sub)
      assert hd(sub["messages"])["content"] =~ "You can't change it"
      assert [found, "There's no tool called memory_save."] = tool_said(sub_after)
      assert found =~ "Nothing found."
      assert asked(seen, "session/request_permission") == []
      assert {:ok, []} = Whittle.Memory.recent()
    end
  end

  test "the session's folder name is its effort, as a tag" do
    assert ACP.Tools.effort(%{cwd: "/Users/me/Code/Whittle"}) == "whittle"
    assert ACP.Tools.effort(%{cwd: "/x/My Project (v2)"}) == "my-project-v2"
    assert ACP.Tools.effort(%{cwd: "/x/.hidden"}) == "hidden"
    assert ACP.Tools.effort(%{cwd: "/"}) == nil
    assert ACP.Tools.effort(%{cwd: nil}) == nil
    assert ACP.Tools.effort(%{cwd: "/x/large", topic: "Kitchen Plans"}) == "kitchen-plans"
    assert ACP.Tools.effort(%{cwd: "/x/large", topic: ""}) == nil
    assert ACP.Tools.effort(%{cwd: "/x/large", topic: nil}) == "large"
  end

  test "a sub-agent stops after 15 steps", %{dir: dir} do
    File.write!(Path.join(dir, "a"), "A")
    Model.start([{:calls, [{"task", %{prompt: "loop"}}]}, {:calls, [{"read_file", %{path: Path.join(dir, "a")}}]}])
    {s, id} = session(@all, dir)
    {_, seen, "max_turn_requests"} = prompt(s, id, "go", &files/2)
    assert [_ | asked] = all_large()
    # The sub-agent's 15, then the parent's own, reading, until it's stopped too.
    assert Enum.any?(Enum.flat_map(asked, &tool_said/1), &(&1 =~ "[The task was stopped after 15 steps.]"))
    assert length(asked(seen, "fs/read_text_file")) == 14 + 98
  end

  test "a sub-agent asks as the session does, and what's always allowed holds both ways", %{dir: dir} do
    Model.start([
      {:calls, [{"run_command", %{command: "echo 1"}}]},
      {:calls, [{"task", %{prompt: "go"}}]},
      {:calls, [{"run_command", %{command: "echo 2"}}, {"write_file", %{path: Path.join(dir, "x"), content: "x"}}]},
      {:text, "Sub done."},
      {:calls, [{"write_file", %{path: Path.join(dir, "y"), content: "y"}}]},
      {:text, "Done."}
    ])

    {s, id} = session(@all, dir)

    client = fn
      "session/request_permission", _ -> %{outcome: %{outcome: "selected", optionId: "allow_always"}}
      method, p -> terminal("out").(method, p)
    end

    {_, seen, "end_turn"} = prompt(s, id, "go", client)

    assert ["Run echo 1", "Task (go): Write " <> _] =
             for(p <- asked(seen, "session/request_permission"), do: p["toolCall"]["title"])

    assert File.read!(Path.join(dir, "x")) == "x"
    assert File.read!(Path.join(dir, "y")) == "y"
    assert ["Sub done.", _] = tool_said(last_large()) |> Enum.drop(1)
  end

  test "a task that fails is the tool's error, and the turn carries on", %{dir: dir} do
    Model.start([{:calls, [{"task", %{prompt: "x", model: "nope"}}]}, {:text, "Carried on."}])
    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "go", &files/2)
    assert [said] = tool_said(last_large())
    assert said =~ "The task failed: " and said =~ "nope"
    assert [%{"status" => "failed"}] = updates(seen, "tool_call_update")
    assert Enum.any?(updates(seen, "agent_message_chunk"), &(&1["content"]["text"] == "Carried on."))
  end

  test "stopping a sub-agent stops its command, and the turn", %{dir: dir} do
    Model.start([{:calls, [{"task", %{prompt: "wait"}}]}, {:calls, [{"run_command", %{command: "sleep 100"}}]}])
    {s, id} = session(@all, dir)
    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large wait"}]}})

    client = fn
      "terminal/create", _ -> %{terminalId: "t7"}
      method, p -> files(method, p)
    end

    s = until_waiting(s, client)
    s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "cancelled"}}}
    assert_receive {:sent, %{"method" => "terminal/kill", "params" => %{"terminalId" => "t7"}}}
    assert_receive {:sent, %{"method" => "terminal/release", "params" => %{"terminalId" => "t7"}}}
    assert s.turns == %{}
  end

  test "question asks in a form if the app has forms, with choices, or in the chat", %{dir: dir} do
    ask = &[{:calls, [{"question", &1}]}, {:text, "ok"}]
    choose = %{question: "Which one?", options: ["A", "B"]}
    forms = Map.put(@all, :elicitation, %{form: %{}})

    run = fn steps, caps, client ->
      Model.start(steps)
      {s, id} = session(caps, dir)
      {_, seen, "end_turn"} = prompt(s, id, "ask", client)
      stop_supervised!(:model)
      {seen, id, tool_said(last_large())}
    end

    elicit =
      &fn
        "elicitation/create", _ -> &1
        m, p -> files(m, p)
      end

    {seen, id, said} = run.(ask.(choose), forms, elicit.(%{action: "accept", content: %{answer: "B"}}))

    assert [
             %{
               "mode" => "form",
               "message" => "Which one?",
               "sessionId" => ^id,
               "toolCallId" => "tool-" <> _,
               "requestedSchema" => schema
             }
           ] =
             asked(seen, "elicitation/create")

    assert %{"properties" => %{"answer" => %{"oneOf" => [%{"const" => "A"}, %{"const" => "B"}]}}, "required" => ["answer"]} =
             schema

    assert said == ["They answered: B"]

    {seen, _, said} = run.(ask.(%{question: "Name?"}), forms, elicit.(%{action: "accept", content: %{answer: "Rex"}}))
    assert [%{"requestedSchema" => %{"properties" => %{"answer" => answer}}}] = asked(seen, "elicitation/create")
    assert answer == %{"type" => "string", "title" => "Answer"}
    assert said == ["They answered: Rex"]

    {_, _, [said]} = run.(ask.(choose), forms, elicit.(%{action: "decline"}))
    assert said =~ "chose not to answer"
    {_, _, [said]} = run.(ask.(choose), forms, elicit.(%{action: "cancel"}))
    assert said =~ "closed the question"

    # Elicitation without forms isn't forms: the choices are asked as a permission.
    chosen =
      &fn
        "session/request_permission", p -> %{outcome: %{outcome: "selected", optionId: &1.(p["options"])}}
        m, p -> files(m, p)
      end

    options = ["A", "B", "a/b \"c\""]

    {seen, _, said} =
      run.(ask.(%{choose | options: options}), Map.put(@all, :elicitation, %{}), chosen.(&Enum.at(&1, 2)["optionId"]))

    assert [] = asked(seen, "elicitation/create")
    assert [%{"options" => opts}] = asked(seen, "session/request_permission")
    assert for(o <- opts, do: o["name"]) == options
    ids = for o <- opts, do: o["optionId"]
    assert Enum.uniq(ids) == ids and Enum.all?(ids, &(&1 =~ ~r/\A[a-z0-9-]+\z/))
    assert said == ["They chose: a/b \"c\""]

    {_, _, [said]} = run.(ask.(choose), @all, chosen.(fn _ -> "answer-99" end))
    assert said =~ "didn't choose"

    # With neither, the model asks in its answer, and the turn goes on.
    {seen, _, [said]} = run.(ask.(%{question: "What's its name?"}), @all, &files/2)
    assert said =~ "Ask it in your answer"
    assert asked(seen, "session/request_permission") == []
    assert Enum.any?(updates(seen, "agent_message_chunk"), &(&1["content"]["text"] == "ok"))
  end

  test "stopping it while a question waits ends the turn cleanly", %{dir: dir} do
    Model.start([{:calls, [{"question", %{question: "Which?"}}]}, {:text, "never"}])
    {s, id} = session(Map.put(@all, :elicitation, %{form: %{}}), dir)
    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large ask"}]}})
    {s, asked} = until_sent(s, "elicitation/create", &files/2)
    s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "cancelled"}}}
    assert s.turns == %{}
    s = say(s, %{id: asked, result: %{action: "accept", content: %{answer: "late"}}})
    assert s.turns == %{}
    refute_receive {:sent, %{"id" => 2}}, 100
  end

  test "skills in the session's folders and at home are listed, and read through the app, in their folders only", %{dir: dir} do
    skill = Path.join(dir, ".claude/skills/demo")
    File.mkdir_p!(skill)
    File.write!(Path.join(skill, "SKILL.md"), "---\nname: demo\ndescription: >\n  Shows how\n  it's done.\n---\n# Demo\nDo it.")
    File.write!(Path.join(skill, "more.md"), "More.")
    File.write!(Path.join(dir, "secret"), "no")
    File.ln_s!(Path.join(dir, "secret"), Path.join(skill, "link.md"))
    home = Application.get_env(:whittle, :home)
    File.mkdir_p!(home)
    File.write!(Path.join(home, "private"), "no")
    mine = Path.join(home, ".agents/skills/mine")
    File.mkdir_p!(mine)
    File.write!(Path.join(mine, "SKILL.md"), "---\nname: mine\ndescription: \"Mine.\"\n---\nBody")
    # The same name at home: the project's wins.
    theirs = Path.join(home, ".claude/skills/demo")
    File.mkdir_p!(theirs)
    File.write!(Path.join(theirs, "SKILL.md"), "---\nname: demo\ndescription: From home.\n---\nHome body")
    on_exit(fn -> Enum.each([mine, theirs, Path.join(home, "private")], &File.rm_rf!/1) end)

    calls = [
      {"skill", %{name: "demo"}},
      {"skill", %{name: "demo", file: "more.md"}},
      {"skill", %{name: "demo", file: "../../../secret"}},
      {"skill", %{name: "demo", file: Path.join(skill, "more.md")}},
      {"skill", %{name: "demo", file: "link.md"}},
      {"skill", %{name: "mine", file: "../../../private"}},
      {"skill", %{name: "dmeo"}},
      {"skill", %{name: "nope"}},
      {"read_file", %{path: Path.join(skill, "SKILL.md")}}
    ]

    Model.start([{:calls, calls}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    {_, seen, "end_turn"} = prompt(s, id, "use it", &files/2)
    body = last_large()
    system = hd(body["messages"])["content"]
    assert system =~ "- demo: Shows how it's done."
    assert system =~ "- mine: Mine."
    refute system =~ "From home."
    assert [demo, "More.", up, full, link, up_home, close, nope, hidden] = tool_said(body)
    assert demo == "This skill's folder is #{skill}\n\n# Demo\nDo it."
    assert up =~ "can't go up" and up_home =~ "can't go up"
    assert full =~ "not a full path"
    assert link =~ "isn't in a folder you can use"
    assert close =~ "no skill called dmeo" and close =~ "Did you mean: demo"
    assert nope =~ "no skill called nope" and nope =~ "demo" and nope =~ "mine"
    assert hidden =~ "hidden folder"
    read = for p <- asked(seen, "fs/read_text_file"), do: p["path"]
    assert read == [Path.join(skill, "SKILL.md"), Path.join(skill, "more.md")]
    assert asked(seen, "session/request_permission") == []
  end

  test "a skill is given whole, and one too long for that says how to read the rest", %{dir: dir} do
    write = fn name, body ->
      folder = Path.join(dir, ".claude/skills/#{name}")
      File.mkdir_p!(folder)
      File.write!(Path.join(folder, "SKILL.md"), "---\nname: #{name}\ndescription: #{name}.\n---\n" <> body)
      folder
    end

    line = "A line of what to do, one after another.\n"
    long = "# Long\n" <> String.duplicate(line, 700) <> "Last step."
    folder = write.("long", long)
    write.("longer", "# Longer\n" <> String.duplicate(line, 800) <> "Last step.")

    Model.start([{:calls, [{"skill", %{name: "long"}}, {"skill", %{name: "longer"}}]}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    {_, _, "end_turn"} = prompt(s, id, "use them", &files/2)
    assert [whole, start] = tool_said(last_large())
    assert whole == "This skill's folder is #{folder}\n\n" <> long
    assert start =~ "not shown in full" and start =~ "expand"
    refute start =~ "Last step."
  end

  test "a tool's name written twice is that tool, and any other odd name is no tool", %{dir: dir} do
    path = %{path: Path.join(dir, "a.txt")}
    File.write!(path.path, "hello")
    Model.start([{:calls, [{"read_file.read_file", path}, {"nope.nope", path}, {"other.read_file", path}]}, {:text, "ok"}])
    {s, id} = session(@all, dir)
    {_, _, "end_turn"} = prompt(s, id, "read it", &files/2)
    assert [read, "There's no tool called nope.nope.", "There's no tool called other.read_file."] = tool_said(last_large())
    assert read =~ "hello"
  end

  test "skills are found through the app: listed in its terminal, read through fs, at home and in the project", %{dir: dir} do
    home = Application.get_env(:whittle, :home)

    write = fn at, front ->
      File.mkdir_p!(at)
      File.write!(Path.join(at, "SKILL.md"), "---\n#{front}\n---\nBody")
    end

    write.(Path.join(dir, ".claude/skills/demo"), "name: demo\ndescription: Here.")
    write.(Path.join(dir, ".pi/agent/skills/zed"), "description: Named by its folder.")
    write.(Path.join(dir, ".agents/skills/b"), "name: b\ndescription: B.")
    write.(Path.join(dir, ".agents/skills/a"), "name: a\ndescription: A.")
    # Not a skill: too deep, and not SKILL.md.
    write.(Path.join(dir, ".agents/skills/a/deeper/x"), "name: deep")
    File.write!(Path.join(dir, ".agents/skills/a/OTHER.md"), "no")
    write.(Path.join(home, ".agents/skills/mine"), "name: mine\ndescription: \"Mine.\"")
    write.(Path.join(home, ".claude/skills/demo"), "name: demo\ndescription: From home.")
    on_exit(fn -> Enum.each([".agents", ".claude"], &File.rm_rf!(Path.join(home, &1))) end)

    {s, id} = opened(@all, dir, %{})
    assert s.sessions[id].skills == :finding
    s = found(s, id, fn m, p -> tap(app(m, p), fn _ -> Process.put(:app, [{m, p} | Process.get(:app, [])]) end) end)

    # Whether Claude Code has any plugins is asked first, and with none, nothing more of them.
    assert [%{"command" => program, "args" => args, "cwd" => ^dir}, %{"command" => "/usr/bin/plutil", "args" => asked}] =
             for({"terminal/create", p} <- Process.get(:app), do: p)

    assert List.last(asked) == Path.join(home, ".claude/plugins/installed_plugins.json")
    assert program in [Files.rg(), "/usr/bin/find"]
    for root <- [dir, home], place <- Whittle.Skills.places(), do: assert(Path.join(root, place) in args)

    read = for {"fs/read_text_file", p} <- Enum.reverse(Process.get(:app)), do: Path.relative_to(p["path"], dir)
    home_read = Path.join(home, ".claude/skills/demo/SKILL.md")

    assert read ==
             ~w(.agents/skills/a/SKILL.md .agents/skills/b/SKILL.md .claude/skills/demo/SKILL.md .pi/agent/skills/zed/SKILL.md) ++
               [Path.join(home, ".agents/skills/mine/SKILL.md"), home_read]

    assert for({m, _} <- Process.get(:app), m not in ["fs/read_text_file"] and not String.starts_with?(m, "terminal/"), do: m) ==
             []

    assert Enum.map(s.sessions[id].skills, &{&1.name, &1.description, &1.dir}) == [
             {"a", "A.", Path.join(dir, ".agents/skills/a")},
             {"b", "B.", Path.join(dir, ".agents/skills/b")},
             {"demo", "Here.", Path.join(dir, ".claude/skills/demo")},
             {"zed", "Named by its folder.", Path.join(dir, ".pi/agent/skills/zed")},
             {"mine", "Mine.", Path.join(home, ".agents/skills/mine")}
           ]

    # Its listing, as ripgrep or find would give it, whatever order it comes in.
    rg = Whittle.ACP.SkillFinder.list(["/p/.agents/skills"], "/x/rg")
    assert ["/x/rg", "--files" | _] = rg
    assert List.last(rg) == "/p/.agents/skills" and "--follow" in rg
    assert ["/usr/bin/find", "-L", "/p/.agents/skills" | _] = Whittle.ACP.SkillFinder.list(["/p/.agents/skills"], nil)

    # find and ripgrep, as the app would run them, list the same ones.
    for finder <- Enum.uniq([nil, Files.rg()]) do
      [program | args] = Whittle.ACP.SkillFinder.list(Whittle.ACP.SkillFinder.dirs([dir]), finder)
      {out, _} = System.cmd(program, args, stderr_to_stdout: true)
      assert length(Whittle.ACP.SkillFinder.ordered([dir], out)) == 4
    end

    listed =
      "rg:/h/.pi/agent/skills: No such file\n/h/.claude/skills/x/SKILL.md\n/p/.claude/skills/b/SKILL.md\n/p/.claude/skills/a/SKILL.md\n"

    assert Whittle.ACP.SkillFinder.ordered(["/p", "/h"], listed) ==
             ~w(/p/.claude/skills/a/SKILL.md /p/.claude/skills/b/SKILL.md /h/.claude/skills/x/SKILL.md)

    # Whatever it asked of the app is answered, and forgotten once it's done.
    assert_receive {:EXIT, finder, :normal}
    s = ACP.handle({:EXIT, finder, :normal}, s)
    assert s.asked == %{} and s.finding == %{}

    Model.start([{:calls, [{"skill", %{name: "mine"}}]}, {:text, "ok"}])
    {s, _, "end_turn"} = prompt(s, id, "use it", &files/2)
    assert ["This skill's folder is " <> body] = tool_said(last_large())
    assert body =~ ~r{/skills/mine\n\nBody\z}
    assert s.asked == %{}
  end

  # plutil, which reads its settings, is macOS's.
  @tag :macos
  test "the skills of Claude Code's plugins are found, when the plugin is on, and nothing else in its settings is read", %{
    dir: dir
  } do
    home = Application.get_env(:whittle, :home)
    claude = Path.join(home, ".claude")
    on_exit(fn -> File.rm_rf!(claude) end)

    plugin = fn name ->
      at = Path.join(claude, "plugins/cache/shop/#{name}/1.0.0")
      File.mkdir_p!(Path.join(at, "skills/bake"))

      File.write!(
        Path.join(at, "skills/bake/SKILL.md"),
        "---\nname: bake\ndescription: Bakes with #{name}.\n---\nBody of #{name}"
      )

      at
    end

    installed = %{
      "oven@shop" => [%{"scope" => "user", "installPath" => plugin.("oven")}],
      "off@shop" => [%{"scope" => "user", "installPath" => plugin.("off")}],
      "unsaid@shop" => [%{"scope" => "user", "installPath" => plugin.("unsaid")}],
      "here@shop" => [%{"scope" => "project", "projectPath" => dir, "installPath" => plugin.("here")}],
      "there@shop" => [%{"scope" => "project", "projectPath" => "/elsewhere", "installPath" => plugin.("there")}],
      "outside@shop" => [%{"scope" => "user", "installPath" => Path.join(dir, "outside")}]
    }

    File.write!(Path.join(claude, "plugins/installed_plugins.json"), JSON.encode!(%{version: 2, plugins: installed}))
    on = Map.new(~w(oven off there outside), &{"#{&1}@shop", true})
    File.write!(Path.join(claude, "settings.json"), JSON.encode!(%{env: %{KEY: "demo-not-a-key"}, enabledPlugins: on}))
    File.mkdir_p!(Path.join(dir, ".claude"))
    # The project's settings win over the home folder's.
    File.write!(
      Path.join(dir, ".claude/settings.json"),
      JSON.encode!(%{enabledPlugins: %{"off@shop" => false, "here@shop" => true}})
    )

    {s, id} = opened(@all, dir, %{})
    told = self()

    s =
      found(s, id, fn m, p ->
        said = app(m, p)
        send(told, {:told, m, p, said})
        said
      end)

    assert Enum.map(s.sessions[id].skills, &{&1.name, &1.description}) == [
             {"here:bake", "Bakes with here."},
             {"oven:bake", "Bakes with oven."}
           ]

    refute inspect(all_told([]), limit: :infinity, printable_limit: :infinity) =~ "demo-not-a-key"

    Model.start([{:calls, [{"skill", %{name: "oven:bake"}}]}, {:text, "ok"}])
    {_, _, "end_turn"} = prompt(s, id, "use it", &files/2)
    assert ["This skill's folder is " <> body] = tool_said(last_large())
    assert body =~ ~r{/skills/bake\n\nBody of oven\z}
  end

  describe "the person's own MCP servers, with too many tools to offer each" do
    setup do
      server = start_supervised!({Bandit, plug: {Server, self()}, port: 0, ip: :loopback, startup_log: false}, id: :mcp)
      {:ok, {_, port}} = ThousandIsland.listener_info(server)
      Application.put_env(:whittle, :few_tools, 0)
      Application.put_env(:whittle, :login_keychain, fn _ -> {"", 44} end)
      :ok = Whittle.MCPServers.add("loud", %{"url" => "http://127.0.0.1:#{port}/mcp"})
      :ok = Whittle.MCPServers.add("gone", %{"url" => "http://127.0.0.1:9/mcp"})

      on_exit(fn ->
        # Removed while the made-up Keychain is there, as it signs them out.
        for name <- ["loud", "gone"], do: Whittle.MCPServers.remove(name)
        for k <- [:few_tools, :login_keychain, :advice_chat], do: Application.delete_env(:whittle, k)
      end)

      :ok
    end

    test "are named to the model, and used through two tools, each still asked about by itself", %{dir: dir} do
      call = {"mcp_call", %{server: "loud", tool: "shout", arguments: %{words: "hey"}}}

      Model.start([
        {:calls, [{"mcp_tools", %{server: "loud"}}, {"mcp_call", %{server: "loud", tool: "whisper", arguments: %{}}}]},
        {:calls,
         [call, {"mcp_call", %{server: "loud", tool: "shout", arguments: ~s({"words": "yo"})}}, {"mcp_tools", %{server: "x"}}]},
        {:text, "ok"}
      ])

      {s, id} = session(@all, dir)
      {_, seen, "end_turn"} = prompt(s, id, "shout hey", &files/2)
      body = last_large()
      names = for %{"function" => f} <- body["tools"], do: f["name"]
      assert "mcp_tools" in names and "mcp_call" in names and "loud__shout" not in names

      system = hd(body["messages"])["content"]
      assert system =~ "- loud: Tools: shout"
      assert system =~ "can't be used now: gone: gone didn't answer."

      assert [listed, wrong, "HEY", "YO", odd] = tool_said(body)
      assert listed =~ "shout: Says it loudly" and listed =~ ~s("words")
      assert wrong =~ "no tool called whisper" and wrong =~ "shout"
      assert odd =~ "Say which server"

      assert [%{"toolCall" => %{"title" => "loud: shout", "_meta" => %{"whittle" => %{"tool" => "loud__shout"}}}} | _] =
               asked(seen, "session/request_permission")
    end

    test "are left out of a session whose app doesn't want them", %{dir: dir} do
      Model.start([{:text, "ok"}])
      {s, id} = session(@all, dir, %{_meta: %{whittle: %{servers: false}}})
      {_, _, "end_turn"} = prompt(s, id, "shout hey", &files/2)
      body = last_large()
      refute "mcp_tools" in for(%{"function" => f} <- body["tools"], do: f["name"])
      refute hd(body["messages"])["content"] =~ "loud"
      refute_received {:mcp_server, _, _}
    end

    test "the one that suits what's asked has its tools listed first, once in a chat", %{dir: dir} do
      {:ok, _} = Whittle.Orchestrator.set(true)

      Application.put_env(:whittle, :advice_chat, fn messages, [], _ ->
        assert List.last(messages)["content"] =~ "- loud: Tools: shout"
        {:ok, %{text: ~s({"server": "loud"}), calls: []}}
      end)

      Model.start([{:text, "ok"}])
      {s, id} = session(@all, dir)
      {s, seen, "end_turn"} = prompt(s, id, "say hey loudly", &files/2)
      assert [listed] = tool_said(last_large())
      assert listed =~ "shout: Says it loudly"
      assert Enum.any?(updates(seen, "tool_call"), &(&1["title"] == "What loud can do"))

      {_, _, "end_turn"} = prompt(s, id, "and again", &files/2)
      assert [_] = tool_said(last_large())
    end
  end

  test "what one of the person's MCP servers is for goes to the large model, before any specialist is asked" do
    {:ok, _} = Whittle.Orchestrator.set(true)
    me = self()

    Application.put_env(:whittle, :orchestrator_chat, fn _, _, _ ->
      send(me, :looked_into)
      {:error, "no"}
    end)

    on_exit(fn -> for k <- [:advice_chat, :orchestrator_chat], do: Application.delete_env(:whittle, k) end)
    loud = %{name: "loud", about: nil, tools: [%{"name" => "shout"}]}
    question = "what's assigned to me at the boatyard"
    given = %{own: ["loud", "gone"], mcp: %{}, pending: ["loud", "gone"], broken: []}
    large = fn big, _ -> send(me, {:large, big}) end

    asked = fn chosen, given ->
      Application.put_env(:whittle, :advice_chat, fn messages, [], _ ->
        assert List.last(messages)["content"] =~ "- loud: Tools: shout"
        {:ok, %{text: JSON.encode!(%{server: chosen}), calls: []}}
      end)

      big = %{message: question, model: nil, system: nil, wanted: question, tools: given}

      work = %{
        prompt: [%{"type" => "text", "text" => question}],
        pending: nil,
        cwd: "/tmp",
        task: make_ref(),
        escalate: {large, big}
      }

      Whittle.ACP.Answer.give(work, me)
      assert_received {:large, big}
      big
    end

    # One's still starting, and one can't be reached.
    send(me, {:mcp, "gone", {:error, "gone didn't answer."}})
    send(me, {:mcp, "loud", {:ok, loud}})
    big = asked.("loud", given)
    refute_received :looked_into
    assert %{server: "loud", system: nil, tools: %{mcp: %{"loud" => ^loud}, pending: [], broken: [{"gone", _}]}} = big

    # With none that suits it, it's looked into as before, and none is chosen again.
    big = asked.(nil, big.tools)
    assert_received :looked_into
    assert %{server: nil} = big
    assert big.system =~ "couldn't answer this"
  end

  test "of an MCP server with a great many tools, the model is given their names, and any of them in full" do
    alias Whittle.ACP.Servers

    tools =
      for n <- 1..40,
          do: %{
            "name" => "t#{n}",
            "description" => "Does #{n}. " <> String.duplicate("More of it. ", 60),
            "inputSchema" => %{"type" => "object"}
          }

    server = %{name: "big", about: "It's big. Very.", tools: tools}
    assert Servers.many?(%{"big" => server})
    refute Servers.many?(%{"big" => %{server | tools: Enum.take(tools, 2)}})
    assert {:ok, said} = Servers.tools(server, [])
    assert said =~ "- t40: Does 40.\n" and said =~ "That's all 40, without their arguments."
    assert {:ok, said} = Servers.tools(server, ["t7"])
    assert said =~ "arguments: {" and not (said =~ "t8")
    assert Servers.told(%{"big" => server}) =~ "- big: It's big. Tools: t1, t2"
  end

  describe "with the orchestrator on, the skill that suits what's asked" do
    setup %{dir: dir} do
      {:ok, _} = Whittle.Orchestrator.set(true)
      {:ok, asked} = Agent.start_link(fn -> [] end)

      Application.put_env(:whittle, :advice_chat, fn messages, [], _ ->
        case List.last(messages)["content"] do
          "Skill: " <> _ ->
            {:ok, %{text: ~s({"fits": true}), calls: []}}

          said ->
            Agent.update(asked, &(&1 ++ [said]))
            {:ok, %{text: Application.get_env(:whittle, :advice_said), calls: []}}
        end
      end)

      on_exit(fn -> for k <- [:advice_chat, :advice_said], do: Application.delete_env(:whittle, k) end)

      for {name, about} <- [{"bread", "Baking bread: dough and ovens."}, {"boats", "Building wooden boats."}] do
        at = Path.join(dir, ".claude/skills/#{name}")
        File.mkdir_p!(at)
        File.write!(Path.join(at, "SKILL.md"), "---\nname: #{name}\ndescription: #{about}\n---\nAll about #{name}.")
      end

      {:ok, asked: fn -> Agent.get_and_update(asked, &{&1, []}) end}
    end

    test "is read before the large model starts, and once in a chat", %{dir: dir, asked: asked} do
      Application.put_env(:whittle, :advice_said, ~s({"skill": "bread"}))
      Model.start([{:text, "Done."}])
      {s, id} = session(@all, dir)
      {s, seen, "end_turn"} = prompt(s, id, "bake bread dough in the ovens", &files/2)

      assert [said] = asked.()
      assert said =~ "- bread: Baking bread" and said =~ "Request: bake bread dough in the ovens"
      first = last_large()
      assert tool_said(first) == ["This skill's folder is #{dir}/.claude/skills/bread\n\nAll about bread."]
      assert Enum.any?(updates(seen, "tool_call"), &(&1["title"] == "Skill bread"))
      # The closest is listed first.
      assert hd(first["messages"])["content"] =~ ~r/skill tool.*\n- bread: .*\n- boats: /

      {_, seen, "end_turn"} = prompt(s, id, "now bake more bread", &files/2)
      assert [_] = asked.()
      refute Enum.any?(updates(seen, "tool_call"), &(&1["title"] == "Skill bread"))
      assert tool_said(last_large()) == tool_said(first)
    end

    test "is none when the medium model says so, names another, or an app asked not to", %{dir: dir, asked: asked} do
      Model.start([{:text, "Done."}])

      for said <- [~s({"skill": null}), ~s({"skill": "cakes"}), "bread, I think"] do
        Application.put_env(:whittle, :advice_said, said)
        {s, id} = session(@all, dir)
        {_, _, "end_turn"} = prompt(s, id, "bake bread", &files/2)
        assert [_] = asked.()
        assert tool_said(last_large()) == []
      end

      Application.put_env(:whittle, :advice_said, ~s({"skill": "bread"}))
      {s, id} = session(@all, dir, %{_meta: %{whittle: %{skills: false}}})
      {_, _, "end_turn"} = prompt(s, id, "bake bread", &files/2)
      assert asked.() == []

      {:ok, _} = Whittle.Orchestrator.set(false)
      {s, id} = session(@all, dir)
      {_, _, "end_turn"} = prompt(s, id, "bake bread", &files/2)
      assert asked.() == []
    end

    test "is the one named after a /, whatever would be chosen, and with the orchestrator off too", %{dir: dir, asked: asked} do
      {:ok, _} = Whittle.Orchestrator.set(false)
      Application.put_env(:whittle, :advice_said, ~s({"skill": "bread"}))
      Model.start([{:text, "Done."}])

      typed = fn s, id, text ->
        s
        |> say(%{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}})
        |> drive(&app/2, 2, [])
      end

      # Asked before its skills are found, it waits for them.
      {s, id} = opened(@all, dir, %{})
      {s, seen, "end_turn"} = typed.(s, id, "/boats bake bread")
      assert Enum.any?(updates(seen, "tool_call"), &(&1["title"] == "Skill boats"))
      body = last_large()
      assert tool_said(body) == ["This skill's folder is #{dir}/.claude/skills/boats\n\nAll about boats."]
      assert Enum.any?(body["messages"], &(&1["role"] == "user" and &1["content"] == "bake bread"))
      # Found, they're listed with what else can follow a /, each saying what it is.
      assert [%{"availableCommands" => listed}] = updates(seen, "available_commands_update")

      assert %{"description" => "Building wooden boats.", "_meta" => %{"whittle" => %{"kind" => "skill"}}} =
               Enum.find(listed, &(&1["name"] == "boats"))

      assert %{"_meta" => %{"whittle" => %{"kind" => "large"}}} = Enum.find(listed, &(&1["name"] == "large"))

      # Named again, it's read again.
      {s, seen, "end_turn"} = typed.(s, id, "/Boats")
      assert Enum.any?(updates(seen, "tool_call"), &(&1["title"] == "Skill boats"))
      assert Enum.any?(last_large()["messages"], &(&1["content"] == "Use the Boats skill."))

      {_, seen, "end_turn"} = typed.(s, id, "/boat build one")
      said = for %{"content" => %{"text" => t}} <- updates(seen, "agent_message_chunk"), into: "", do: t
      assert said == "There's no command or skill called /boat. Did you mean: /boats?"
      # A small model isn't one, and is never listed.
      refute Enum.any?(listed, &(&1["name"] == "timezone"))
      assert asked.() == []
    end
  end

  defp all_told(so_far) do
    receive do
      {:told, _, _, _} = m -> all_told([m | so_far])
    after
      0 -> so_far
    end
  end

  test "an app that lends only its terminal has skills too, found and read through it", %{dir: dir} do
    for {name, about} <- [{"a", "A."}, {"b", "B.\nmore: ==> x <=="}, {"c", "Ünïcode."}] do
      at = Path.join(dir, ".claude/skills/#{name}")
      File.mkdir_p!(at)
      File.write!(Path.join(at, "SKILL.md"), "---\nname: #{name}\ndescription: #{about}\n---\nBody of #{name}")
    end

    {s, id} = opened(%{terminal: true}, dir, %{})

    s =
      found(s, id, fn "terminal/" <> _ = m, p ->
        if m == "terminal/create", do: Process.put(:ran, [p["command"] | Process.get(:ran, [])])
        app(m, p)
      end)

    assert Enum.map(s.sessions[id].skills, &{&1.name, &1.description}) == [{"a", "A."}, {"b", "B."}, {"c", "Ünïcode."}]
    # However many there are, one command reads them.
    assert Enum.count(Process.get(:ran), &(&1 == "/usr/bin/head")) == 1

    Model.start([{:calls, [{"skill", %{name: "b"}}]}, {:text, "ok"}])
    {_, _, "end_turn"} = prompt(s, id, "use it", &app/2)
    assert tool_said(last_large()) == ["This skill's folder is #{dir}/.claude/skills/b\n\nBody of b"]
  end

  test "without the app's terminal there are no skills, and nothing's asked", %{dir: dir} do
    write = Path.join(dir, ".claude/skills/demo")
    File.mkdir_p!(write)
    File.write!(Path.join(write, "SKILL.md"), "---\nname: demo\n---\nBody")

    for caps <- [%{fs: %{readTextFile: true}}, %{}] do
      {s, id} = opened(caps, dir, %{})
      assert s.sessions[id].skills == [] and s.finding == %{}
      refute_receive {:call, _, _, _, _}, 50
    end
  end

  test "what's asked of the app is forgotten when the one asking dies", %{dir: dir} do
    # A turn, while it waits for a command.
    Model.start([{:calls, [{"run_command", %{command: "sleep 100"}}]}])
    {s, id} = session(@all, dir)
    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large wait"}]}})

    s =
      until_waiting(s, fn
        "terminal/create", _ -> %{terminalId: "t9"}
        m, p -> files(m, p)
      end)

    assert map_size(s.asked) == 1
    [pid] = Map.keys(s.turns)
    Process.exit(pid, :kill)
    s = ACP.handle(receive(do: ({:EXIT, ^pid, _} = m -> m)), s)
    assert s.asked == %{} and s.turns == %{}

    # Finding skills, while the app's listing them.
    {s, id} = opened(@all, dir, %{})
    s = ACP.handle(receive(do: ({:call, _, _, _, _} = m -> m)), s)
    assert_receive {:sent, %{"method" => "terminal/create"}}
    assert map_size(s.asked) == 1
    [finder] = Map.keys(s.finding)
    Process.exit(finder, :kill)
    s = ACP.handle(receive(do: ({:EXIT, ^finder, _} = m -> m)), s)
    assert s.asked == %{} and s.finding == %{} and s.sessions[id].skills == []
  end

  test "closing a session forgets what it asked of the app, and stops finding its skills", %{dir: dir} do
    Model.start([{:calls, [{"run_command", %{command: "sleep 100"}}]}])
    {s, id} = session(@all, dir)
    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large wait"}]}})
    {s, asked} = until_sent(s, "session/request_permission", &files/2)
    assert Map.keys(s.asked) == [asked]
    s = say(s, %{id: 3, method: "session/close", params: %{sessionId: id}})
    assert_receive {:sent, %{"method" => "$/cancel_request", "params" => %{"requestId" => ^asked}}}
    assert_receive {:sent, %{"id" => 3, "result" => %{}}}
    assert s.asked == %{} and s.turns == %{}

    {s, id} = opened(@all, dir, %{})
    s = ACP.handle(receive(do: ({:call, _, _, _, _} = m -> m)), s)
    assert_receive {:sent, %{"method" => "terminal/create", "id" => listing}}
    s = say(s, %{id: 4, method: "session/close", params: %{sessionId: id}})
    assert_receive {:sent, %{"method" => "$/cancel_request", "params" => %{"requestId" => ^listing}}}
    assert s.asked == %{} and s.finding == %{} and s.sessions == %{}
  end

  test "cancelling cancels what the turn still waits for from the app, and its late reply is dropped", %{dir: dir} do
    Model.start([{:calls, [{"run_command", %{command: "sleep 100"}}]}])
    {s, id} = session(@all, dir)
    s = say(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large wait"}]}})

    {s, waiting} =
      until_sent(s, "terminal/wait_for_exit", fn
        "terminal/create", _ -> %{terminalId: "t9"}
        m, p -> files(m, p)
      end)

    s = say(s, %{method: "session/cancel", params: %{sessionId: id}})
    assert_receive {:sent, %{"method" => "$/cancel_request", "params" => %{"requestId" => ^waiting}} = cancel}
    refute is_map_key(cancel, "id")
    assert_receive {:sent, %{"id" => 2, "result" => %{"stopReason" => "cancelled"}}}
    assert s.asked == %{}
    s = say(s, %{id: waiting, error: %{code: -32800, message: "Cancelled"}})
    assert s.asked == %{} and s.turns == %{}
    refute_receive {:sent, %{"id" => 2}}, 50
  end

  test "however many skills there are, the system message stays short", %{dir: dir} do
    skills = for n <- 1..2000, do: %{name: "skill-#{n}", description: String.duplicate("long words ", 100), dir: dir}
    system = Whittle.ACP.Tools.Told.system(%{builtin: ["skill"], lent: %{}, cwd: dir, folders: [dir], skills: skills})
    assert byte_size(system) < 10_000
    assert system =~ "- skill-1: long words"
    assert system =~ ~r/- and \d+ more, not listed\z/
  end

  test "a session's large model is picked from those there are, or one for a prompt with /large:NAME", %{dir: dir} do
    Model.start([{:text, "ok"}])
    {:ok, _} = Teacher.add("other", "openai", at: Teacher.engine("big")["at"], model: "other-model")
    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: @all}})
    s = say(s, %{id: 1, method: "session/new", params: %{cwd: dir, mcpServers: []}})
    assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id, "configOptions" => [picker, effort]}}}

    assert %{"id" => "model", "type" => "select", "category" => "model", "currentValue" => "big"} = picker
    assert [%{"value" => "big", "name" => "big"}, %{"value" => "other"}] = picker["options"]
    # And how much it thinks first: its default, unless one's picked.
    assert %{"id" => "effort", "category" => "thought_level", "currentValue" => "default"} = effort
    assert Enum.map(effort["options"], & &1["value"]) == ~w(default none low medium high xhigh)

    s = say(s, %{id: 2, method: "session/set_config_option", params: %{sessionId: id, configId: "model", value: "other"}})
    assert_receive {:sent, %{"id" => 2, "result" => %{"configOptions" => [%{"currentValue" => "other"}, _]}}}
    s = say(s, %{id: 3, method: "session/set_config_option", params: %{sessionId: id, configId: "model", value: "nope"}})
    assert_receive {:sent, %{"id" => 3, "error" => _}}

    {s, _, "end_turn"} = prompt(s, id, "hi", &app/2, 4)
    assert last_large()["model"] == "other-model"

    s = say(s, %{id: 5, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large:big hi"}]}})
    {s, _, "end_turn"} = drive(s, &app/2, 5, [])
    assert %{"model" => "big", "messages" => messages} = last_large()
    assert List.last(messages)["content"] == "hi"

    s = say(s, %{id: 6, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: "/large:nope hi"}]}})
    assert_receive {:sent, %{"id" => 6, "error" => %{"code" => -32602, "message" => "There's no large model called nope" <> _}}}
    assert s.turns == %{}
    refute_receive {:large, _}, 50

    # Opened again, it's the one picked.
    say(s, %{id: 7, method: "session/load", params: %{sessionId: id, cwd: dir, mcpServers: []}})
    assert_receive {:sent, %{"id" => 7, "result" => %{"configOptions" => [%{"id" => "model", "currentValue" => "other"}, _]}}}
  end

  test "with no large model, no model is offered to pick", %{dir: dir} do
    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: %{}}})
    s = say(s, %{id: 1, method: "session/new", params: %{cwd: dir, mcpServers: []}})
    assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id, "configOptions" => []}}}
    say(s, %{id: 2, method: "session/set_config_option", params: %{sessionId: id, configId: "model", value: "big"}})
    assert_receive {:sent, %{"id" => 2, "error" => %{"code" => -32602}}}
  end

  test "with large models but no default, the first is shown chosen", %{dir: dir} do
    {:ok, _} = Teacher.add("zed", "openai", at: "http://127.0.0.1:9/v1", model: "zed")
    {:ok, _} = Teacher.add("alpha", "openai", at: "http://127.0.0.1:9/v1", model: "alpha")
    Whittle.Engine.store(Map.delete(Whittle.Engine.stored(), "default"))
    assert Teacher.default() == nil
    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: %{}}})
    say(s, %{id: 1, method: "session/new", params: %{cwd: dir, mcpServers: []}})
    assert_receive {:sent, %{"id" => 1, "result" => %{"configOptions" => [%{"currentValue" => current}, _]}}}
    assert current == "alpha"
  end

  test "sessions are kept, listed by folder, and opened again", %{dir: dir} do
    File.write!(Path.join(dir, "a"), "A")
    Model.start([{:calls, [{"read_file", %{path: Path.join(dir, "a")}}]}, {:text, "It says A."}])
    {s, id} = session(@all, dir)
    {_, _, "end_turn"} = prompt(s, id, "read a", &files/2)
    last_large()
    file = Path.join([Whittle.Models.home(), "acp", "sessions", id <> ".json"])
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600

    # The app opens it again, another time.
    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: @all}})
    s = say(s, %{id: 1, method: "session/list", params: %{cwd: dir}})

    assert_receive {:sent,
                    %{
                      "id" => 1,
                      "result" => %{"sessions" => [%{"sessionId" => ^id, "cwd" => ^dir, "title" => "read a"} = listed]}
                    }}

    assert is_binary(listed["updatedAt"])
    # One an app keeps itself isn't listed, however it's named, but opens for whoever has its id.
    was = file |> File.read!() |> JSON.decode!()

    for more <- [%{"listed" => false}, %{"title" => "You are Whittle Assistant, on someone's Mac. Answer plainly"}] do
      File.write!(file, JSON.encode!(Map.merge(was, more)))
      say(s, %{id: 9, method: "session/list", params: %{cwd: dir}})
      assert_receive {:sent, %{"id" => 9, "result" => %{"sessions" => []}}}
    end

    File.write!(file, JSON.encode!(was))
    s = say(s, %{id: 2, method: "session/list", params: %{cwd: "/elsewhere"}})
    assert_receive {:sent, %{"id" => 2, "result" => %{"sessions" => []}}}

    s = say(s, %{id: 3, method: "session/load", params: %{sessionId: id, cwd: dir, mcpServers: []}})
    {s, replayed} = loaded(s, 3, [])

    assert [
             %{"sessionUpdate" => "user_message_chunk", "content" => %{"text" => "read a"}},
             %{"sessionUpdate" => "tool_call", "title" => "Read " <> _, "status" => "completed"},
             %{"sessionUpdate" => "tool_call_update", "content" => [%{"content" => %{"text" => "A"}}]},
             %{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => "It says A."}}
             | _
           ] = replayed

    stop_supervised!(:model)
    Model.start([{:text, "Still A."}])
    {s, _, "end_turn"} = prompt(s, id, "and now?", &app/2, 4)
    body = last_large()
    assert %{"role" => "user", "content" => "read a"} in body["messages"]
    assert ["A"] = tool_said(body)

    say(s, %{id: 5, method: "session/load", params: %{sessionId: "../../x", cwd: dir, mcpServers: []}})
    assert_receive {:sent, %{"id" => 5, "error" => %{"message" => "There's no session called that."}}}
  end

  test "what a kept session holds: no MCP headers, a title that stays, at most 2,000 messages", %{dir: dir} do
    Model.start([{:text, "ok"}])

    server = %{
      type: "http",
      name: "x",
      url: "http://127.0.0.1:9/mcp",
      headers: [%{name: "authorization", value: "Bearer sekrit-123"}]
    }

    {s, id} = session(@all, dir, %{mcpServers: [server]})
    {s, _, "end_turn"} = prompt(s, id, "first thing", &app/2)
    {_, _, "end_turn"} = prompt(s, id, "second thing", &app/2, 3)
    file = Path.join([Whittle.Models.home(), "acp", "sessions", id <> ".json"])
    text = File.read!(file)
    refute text =~ "sekrit"
    assert %{"title" => "first thing", "turns" => [_, _]} = JSON.decode!(text)
    assert Bitwise.band(File.stat!(Path.dirname(file)).mode, 0o777) == 0o700

    # Older turns go; the title stays.
    turns = for n <- 1..1500, do: [%{role: "user", content: "q#{n}"}, %{role: "assistant", content: "a#{n}"}]
    Whittle.ACP.Sessions.save(id, %{cwd: dir, folders: [dir], title: nil, model: nil, history: turns})
    kept = JSON.decode!(File.read!(file))
    assert length(List.flatten(kept["turns"])) == 2_000
    assert kept["title"] == "q1"
    assert hd(hd(kept["turns"]))["content"] == "q501"
  end

  test "files that aren't a kept session, Pi's among them, are left alone", %{dir: dir} do
    home = Whittle.Models.home()
    sessions = Path.join([home, "acp", "sessions"])
    File.mkdir_p!(sessions)

    pi = [
      %{id: "whittle-0452e397dccb8dcc", cwd: dir, file: "/x/pi/sessions/a.jsonl", title: "old", updatedAt: "2026-12-11T22:36:18Z"}
    ]

    File.write!(Path.join([home, "acp", "sessions.json"]), JSON.encode!(pi))
    File.write!(Path.join(sessions, "whittle-00000000000000aa.json"), "[1, 2]")

    File.write!(
      Path.join(sessions, "whittle-00000000000000bb.json"),
      JSON.encode!(%{id: "whittle-00000000000000cc", cwd: dir, turns: []})
    )

    File.write!(Path.join(sessions, "whittle-nothex.json"), JSON.encode!(%{id: "whittle-nothex", cwd: dir, turns: []}))

    odd = %{
      id: "whittle-00000000000000dd",
      cwd: dir,
      title: 5,
      folders: [7, dir],
      turns: [["hi", %{role: "user", content: "hello"}], 3]
    }

    File.write!(Path.join(sessions, "whittle-00000000000000dd.json"), JSON.encode!(odd))

    s = say(acp(), %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: %{}}})
    s = say(s, %{id: 1, method: "session/list", params: %{}})
    assert_receive {:sent, %{"id" => 1, "result" => %{"sessions" => [listed]}}}
    assert %{"sessionId" => "whittle-00000000000000dd", "title" => nil, "additionalDirectories" => []} = listed

    for {bad, n} <-
          Enum.with_index(["whittle-0452e397dccb8dcc", "whittle-00000000000000aa", "whittle-00000000000000bb", "../sessions"], 2) do
      say(s, %{id: n, method: "session/load", params: %{sessionId: bad, cwd: dir, mcpServers: []}})
      assert_receive {:sent, %{"id" => ^n, "error" => %{"code" => -32602}}}
    end

    s = say(s, %{id: 9, method: "session/load", params: %{sessionId: "whittle-00000000000000dd", cwd: dir, mcpServers: []}})
    assert {_, [%{"sessionUpdate" => "user_message_chunk", "content" => %{"text" => "hello"}} | _]} = loaded(s, 9, [])
  end

  # Packed, Whittle can't see the session's folder: each path in it is :enoent to it.
  defp unseen(dir), do: fn p -> if String.starts_with?(p, dir), do: {:error, :enoent}, else: File.lstat(p) end

  defp outside_with_link(dir) do
    outside = Folders.real(Path.join(System.tmp_dir!(), "acp outside #{System.unique_integer([:positive])}"))
    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)
    File.mkdir_p!(Path.join(dir, "sub"))
    File.mkdir_p!(Path.join(dir, ".git"))
    File.write!(Path.join(dir, "sub/a.txt"), "A")
    File.ln_s!(outside, Path.join(dir, "out"))
    outside
  end

  test "a path Whittle can't see is found through the app's terminal, so a link out is refused", %{dir: dir} do
    outside = outside_with_link(dir)
    test = self()

    run = fn [program | args] = argv ->
      send(test, {:ran, argv})
      {out, code} = System.cmd(program, args, stderr_to_stdout: true)
      {:ok, %{"exitCode" => code}, out, []}
    end

    Process.delete(:whittle_known)
    opts = [stat: unseen(dir), whole: false, resolve: Folders.through(%{caps: %{"terminal" => true}, main: test}, run)]
    a = Path.join(dir, "sub/a.txt")

    assert {:ok, ^a} = Folders.check(a, [dir], opts)
    assert_received {:ran, ["/bin/realpath", "-q", "--" | _]}
    assert_received {:known, _, %{^a => {^a, false}, ^dir => {^dir, true}}}

    assert {:error, why} = Folders.check(Path.join(dir, "out/x"), [dir], opts)
    assert why =~ "isn't in a folder you can use"
    assert {:error, _} = Folders.check(Path.join(dir, "sub/../out"), [dir], opts)
    refute match?({:ok, _}, Folders.check(Path.join(dir, "out"), [dir], opts))
    assert {:ok, _} = Folders.check(outside, [dir, outside], opts)

    # A file still to be written, and a hidden folder though it's the last part.
    assert {:ok, new} = Folders.check(Path.join(dir, "sub/new.txt"), [dir], opts)
    assert new == Path.join(dir, "sub/new.txt")
    assert {:error, up} = Folders.check(Path.join(dir, "sub/nope/../../out"), [dir], opts)
    assert up =~ "goes up with .."
    assert {:error, hidden} = Folders.check(Path.join(dir, ".git/config"), [dir], opts)
    assert hidden =~ "hidden folder"

    # What's found is kept: asked again, nothing runs.
    flush_ran()
    assert {:ok, ^a} = Folders.check(a, [dir], opts)
    refute_received {:ran, _}

    # The app's terminal failing refuses, never allows.
    broken = Keyword.put(opts, :resolve, Folders.through(%{caps: %{"terminal" => true}}, fn _ -> {:error, "no"} end))
    Process.delete(:whittle_known)
    assert {:error, _} = Folders.check(a, [dir], broken)
  end

  test "with no terminal, a path Whittle can't see is only checked as it's written", %{dir: dir} do
    outside_with_link(dir)
    opts = [stat: unseen(dir), whole: false, resolve: Folders.through(%{caps: %{"fs" => %{}}})]
    a = Path.join(dir, "sub/a.txt")

    assert {:ok, ^a} = Folders.check(a, [dir], opts)
    assert {:ok, _} = Folders.check(Path.join(dir, "sub/./new.txt"), [dir], opts)
    assert {:error, up} = Folders.check(Path.join(dir, "sub/../a.txt"), [dir], opts)
    assert up =~ ".."
    assert {:error, hidden} = Folders.check(Path.join(dir, ".git/config"), [dir], opts)
    assert hidden =~ "hidden folder"
    assert {:error, _} = Folders.check(Path.join(dir <> "-other", "a"), [dir], opts)
    assert {:error, _} = Folders.check("sub/a.txt", [dir], opts)
    assert {:error, "~/Library" <> _} = Folders.check(Path.join(System.user_home!(), "Library/x"), [System.user_home!()], opts)
  end

  test "seeing every path, one that isn't there is a file to write, and nothing's asked of the app", %{dir: dir} do
    outside_with_link(dir)
    resolve = fn _ -> flunk("the app was asked") end
    assert {:ok, _} = Folders.check(Path.join(dir, "sub/new.txt"), [dir], resolve: resolve, whole: true)
    assert {:error, _} = Folders.check(Path.join(dir, "out/x"), [dir], resolve: resolve, whole: true)
  end

  describe "files through the app's terminal, when it lends no fs" do
    # As yaah asks: no fs, but a terminal.
    @terminal_only %{fs: %{readTextFile: false, writeTextFile: false}, terminal: true}
    @tricky "-n 'single' \"double\" $HOME ${PATH} `whoami` $(id) \\n %s %% \\\\ é ✓\n\ttab\r\nlast\n"

    test "it's offered the file tools, and told this is macOS", %{dir: dir} do
      Model.start([{:text, "ok"}])
      {s, id} = session(@terminal_only, dir)
      {_, _, "end_turn"} = prompt(s, id, "hi", &app/2)
      body = last_large()
      names = for t <- body["tools"], do: t["function"]["name"]
      assert ["read_file", "write_file", "edit_file"] -- names == []
      system = hd(body["messages"])["content"]
      assert system =~ "macOS" and system =~ "sed -i ''" and system =~ "edit_file or write_file"
    end

    test "a read goes ahead and gives the file exactly, or some of its lines", %{dir: dir} do
      file = Path.join(dir, "a.txt")
      File.write!(file, @tricky <> "\e[31mred\e[0m\n")
      calls = [{"read_file", %{path: file}}, {"read_file", %{path: file, line: 2, limit: 2}}]
      Model.start([{:calls, calls}, {:text, "ok"}])
      {s, id} = session(@terminal_only, dir)
      {_, seen, "end_turn"} = prompt(s, id, "look", &app/2)

      assert asked(seen, "session/request_permission") == [] and asked(seen, "fs/read_text_file") == []
      assert [r, _] = asked(seen, "terminal/create")
      assert r["args"] == tl(Files.read_argv(file)) and r["command"] == "/bin/sh" and r["env"] == []
      assert [whole, some] = tool_said(last_large())
      assert whole == @tricky <> "\e[31mred\e[0m\n"
      assert some == "\ttab\r\nlast\n"
    end

    test "a write asks with the diff, and writes exactly what's given, as arguments", %{dir: dir} do
      file = Path.join(dir, "a.txt")
      new = Path.join(dir, "sub/new.txt")
      File.write!(file, "old\n")
      # Over 64 KB, with characters of several bytes, so it goes in pieces.
      big = String.duplicate("é✓a", 20_000)
      calls = [{"write_file", %{path: file, content: @tricky}}, {"write_file", %{path: new, content: big}}]
      Model.start([{:calls, calls}, {:text, "ok"}])
      {s, id} = session(@terminal_only, dir)
      {_, seen, "end_turn"} = prompt(s, id, "write", &app/2)

      assert File.read!(file) == @tricky
      assert File.read!(new) == big
      assert asked(seen, "fs/write_text_file") == []

      assert [%{"toolCall" => %{"content" => [%{"type" => "diff", "oldText" => "old\n", "newText" => @tricky}]}}, _] =
               asked(seen, "session/request_permission")

      writes = for %{"args" => ["-c", "f=$1" <> _ | _]} = c <- asked(seen, "terminal/create"), do: c["args"]
      assert [["-c", script, "sh", ^file, @tricky], ["-c", script, "sh", ^new | pieces]] = writes
      refute script =~ "tricky" or script =~ "whoami"
      assert length(pieces) > 1 and Enum.join(pieces) == big and Enum.all?(pieces, &String.valid?/1)
      assert ["Done: Write " <> _, "Done: Write " <> _] = tool_said(last_large())
    end

    test "an edit reads through the terminal, asks with the diff, and writes", %{dir: dir} do
      file = Path.join(dir, "a.txt")
      File.write!(file, "hello world\n")
      Model.start([{:calls, [{"edit_file", %{path: file, old_text: "world", new_text: "$(rm -rf /) `x` 'y'"}}]}, {:text, "ok"}])
      {s, id} = session(@terminal_only, dir)
      {_, seen, "end_turn"} = prompt(s, id, "edit", &app/2)

      assert File.read!(file) == "hello $(rm -rf /) `x` 'y'\n"

      assert [%{"toolCall" => %{"content" => [%{"oldText" => "hello world\n", "newText" => "hello $(rm -rf /) `x` 'y'\n"}]}}] =
               asked(seen, "session/request_permission")
    end

    test "refused paths, too much and binary files are refused, and nothing's written", %{dir: dir} do
      work = Path.join(dir, "work")
      File.mkdir_p!(Path.join(work, ".git"))
      File.write!(Path.join(work, "bin"), <<0, 1, 2, 255>>)
      File.write!(Path.join(work, "huge"), String.duplicate("a", 600 * 1024))

      calls = [
        {"read_file", %{path: "/etc/hosts"}},
        {"write_file", %{path: Path.join(work, ".git/config"), content: "x"}},
        {"write_file", %{path: Path.join(work, "../escape.txt"), content: "x"}},
        {"write_file", %{path: Path.join(work, "big.txt"), content: String.duplicate("a", 513 * 1024)}},
        {"write_file", %{path: Path.join(work, "nul.txt"), content: "a\u0000b"}},
        {"read_file", %{path: Path.join(work, "bin")}},
        {"read_file", %{path: Path.join(work, "huge")}},
        {"read_file", %{path: Path.join(work, "missing")}}
      ]

      Model.start([{:calls, calls}, {:text, "ok"}])
      {s, id} = session(@terminal_only, work)
      {_, seen, "end_turn"} = prompt(s, id, "try", &app/2)

      assert asked(seen, "session/request_permission") == []
      refute Enum.any?(asked(seen, "terminal/create"), &match?(["-c", "f=$1" <> _ | _], &1["args"]))
      refute File.exists?(Path.join(dir, "escape.txt")) or File.exists?(Path.join(work, "big.txt"))
      assert [hosts, git, escape, big, nul, bin, huge, missing] = tool_said(last_large())
      assert hosts =~ "isn't in a folder you can use"
      assert git =~ "hidden folder"
      assert escape =~ "isn't in a folder you can use"
      assert big =~ "513 KB" and big =~ "512 KB"
      assert nul =~ "NUL"
      assert bin =~ "binary"
      assert huge =~ "over 512 KB"
      assert missing =~ "No file at"
    end

    test "with fs, files go through it, not the terminal", %{dir: dir} do
      file = Path.join(dir, "a.txt")
      File.write!(file, "a")
      Model.start([{:calls, [{"read_file", %{path: file}}, {"write_file", %{path: file, content: "b"}}]}, {:text, "ok"}])
      {s, id} = session(@all, dir)
      {_, seen, "end_turn"} = prompt(s, id, "go", &app/2)
      assert [%{"path" => ^file} | _] = asked(seen, "fs/read_text_file")
      assert [_] = asked(seen, "fs/write_text_file")
      assert asked(seen, "terminal/create") == []
      assert File.read!(file) == "b"
    end
  end

  defp flush_ran do
    receive do
      {:ran, _} -> flush_ran()
    after
      0 -> :ok
    end
  end

  defp loaded(s, n, seen) do
    receive do
      {:sent, %{"id" => ^n, "result" => %{"configOptions" => _}}} -> {s, Enum.reverse(seen)}
      {:sent, %{"method" => "session/update", "params" => %{"update" => u}}} -> loaded(s, n, [u | seen])
      {:sent, _} -> loaded(s, n, seen)
    after
      2000 -> flunk("never loaded")
    end
  end

  test "a chat sent straight to a large model is noted as its session, with its tools by name", %{dir: dir} do
    Whittle.Stats.flush()
    Application.put_env(:whittle, :stats, true)
    :persistent_term.erase({Whittle.Stats, :quiet})

    on_exit(fn ->
      Whittle.Stats.flush()
      Application.put_env(:whittle, :stats, false)
    end)

    path = Path.join(dir, "notes.txt")
    File.write!(path, "the plans")
    Model.start([{:calls, [{"read_file", %{path: path}}, {"made_up", %{}}]}, {:text, "Done."}])
    {s, id} = session(@all, dir)
    {_, _, "end_turn"} = prompt(s, id, "read my notes", &app/2)
    Whittle.Stats.flush()

    assert %{asked: 1, calls: 2, tools: 2, requests: [r]} = Whittle.Stats.Query.session(id)
    assert %{outcome: "large", model: "big", text: "read my notes"} = r

    assert [{"big", _}, {"read_file", "completed"}, {"unknown", "failed"}, {"big", _}] =
             for(x <- r.rows, do: {x.label, x.outcome})

    refute inspect(r.rows) =~ "notes.txt" or inspect(r.rows) =~ "the plans"
  end
end
