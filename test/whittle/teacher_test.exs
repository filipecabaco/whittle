defmodule Whittle.TeacherTest do
  use ExUnit.Case
  alias Whittle.{Engine, Engine.Lease, Engine.Served, Models, Preflight, Teacher}

  setup do: {:ok, dir: Whittle.TestEnv.home("teacher")}

  defmodule Server do
    import Plug.Conn
    def init(opts), do: opts

    def call(%{path_info: ["v1", "models"]} = conn, _),
      do: send_resp(conn |> put_resp_content_type("application/json"), 200, ~s({"data":[{"id":"big"}]}))

    def call(conn, _) do
      {:ok, body, conn} = read_body(conn)
      %{"model" => "big", "messages" => [%{"content" => said}]} = JSON.decode!(body)

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, JSON.encode!(%{choices: [%{message: %{content: "got #{said}"}}]}))
    end
  end

  defp serve(plug, id) do
    server = start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false}, id: id)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}/v1"
  end

  test "a large model you run is asked its model's name" do
    assert {:error, "This needs a large model" <> said} = Teacher.ready()
    assert said =~ "whittle large add NAME mlx MODEL"
    assert {:ok, said} = Teacher.add("mine", "openai", at: serve(Server, :server))
    assert said =~ "It's the default."
    assert :ok = Teacher.ready()
    assert Teacher.ask([%{role: "user", content: "hi"}]) == "got hi"
    stop_supervised!(:server)
    assert {:error, "The large model isn't ready. Nothing answers at" <> _} = Teacher.ready()
  end

  test "there can be several: added, listed, made the default and removed" do
    assert Teacher.said() =~ "None yet"
    assert {:ok, said} = Teacher.add("qwen", "mlx", model: "mlx-community/Qwen3.5-9B-MLX-4bit")
    assert said =~ "mlx with mlx-community/Qwen3.5-9B-MLX-4bit, at http://127.0.0.1:8093/v1. It's the default."
    assert {:ok, said} = Teacher.add("big", "llama.cpp", model: "org/big-GGUF:Q4_K_M")
    assert said =~ "at http://127.0.0.1:8094/v1"
    refute said =~ "default"
    assert {:ok, _} = Teacher.add("there", "splash", model: "org/m", port: 9100)
    assert {:ok, _} = Teacher.add("ollama", "openai", at: "http://localhost:11434/v1", model: "qwen3.5:27b")

    assert Teacher.default() == "qwen"
    assert %{"kind" => "llama.cpp", "port" => 8094, "name" => "big"} = Teacher.engine("big")
    assert Teacher.engine()["name"] == "qwen"
    assert Teacher.engine("nope") == nil
    assert Teacher.said() =~ "qwen: mlx with mlx-community/Qwen3.5-9B-MLX-4bit, at http://127.0.0.1:8093/v1 (default)"
    assert Teacher.said() =~ ~r/there: splash with org\/m, at http:\/\/127.0.0.1:9100\/v1$/

    assert {:ok, "big is the default large model."} = Teacher.make_default("big")
    assert Teacher.default() == "big"
    assert {:error, "There's no large model called nope" <> _} = Teacher.make_default("nope")
    assert {:ok, "Removed big. ollama is the default now."} = Teacher.remove("big")
    assert {:ok, "Removed qwen."} = Teacher.remove("qwen")
    assert Map.keys(Teacher.all()) == ["ollama", "there"]
    assert {:error, _} = Teacher.remove("qwen")

    assert {:error, "Give it a short name" <> _} = Teacher.add("../x", "mlx", model: "m")
    assert {:error, "Say which engine" <> _} = Teacher.add("x", "nope", model: "m")
    assert {:error, "Say which model" <> _} = Teacher.add("x", "mlx")
    assert {:error, "Give an address on this Mac" <> _} = Teacher.add("x", "openai", at: "https://example.com/v1")
    # The small sizes are kept beside them.
    assert {:ok, _} = Engine.put("tiny", "openai", at: "http://localhost:1/v1")
    assert Map.keys(Engine.all()) == ["tiny"]
    assert Map.keys(Teacher.all()) == ["ollama", "there"]
    assert {:error, "Say which size" <> _} = Engine.put("large", "openai", at: "http://localhost:1/v1")
  end

  @tag :macos
  test "Whittle starts mlx_lm.server from its own Python, offline and sandboxed, with no key" do
    {:ok, _} = Teacher.add("qwen", "mlx", model: "mlx-community/Qwen3.5-9B-MLX-4bit")
    engine = Teacher.engine("qwen")
    python = Path.join(Models.home(), "worker/.venv/bin/python")

    assert Engine.start(engine) ==
             [
               python,
               "-m",
               "mlx_lm.server",
               "--model",
               "mlx-community/Qwen3.5-9B-MLX-4bit",
               "--host",
               "127.0.0.1",
               "--port",
               "8093"
             ]

    assert Engine.env(engine) == []
    assert Engine.auth(engine) == []
    serve = File.read!(Path.join(Models.priv(), "engine/serve.sh"))
    assert serve =~ "(deny network*)"
    assert serve =~ "HF_HUB_OFFLINE=1"
    # Tests start /usr/bin/false in its place.
    # On a free port, as whoever runs this may have a model of their own at 8093.
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    {:ok, _} = Teacher.add("qwen", "mlx", model: "mlx-community/Qwen3.5-9B-MLX-4bit", port: port)
    assert {:error, "The large model isn't ready. The model server stopped" <> _} = Teacher.ready("qwen")
  end

  @tag :macos
  test "an mlx server is only used if Whittle started it, or something it started" do
    # Something else listening at its port: this test's own process.
    server = start_supervised!({Bandit, plug: Server, port: 0, ip: :loopback, startup_log: false}, id: :theirs)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Teacher.add("qwen", "mlx", model: "m", port: port)
    engine = Teacher.engine("qwen")
    me = String.to_integer(System.pid())

    assert Engine.listening(port) == [me]
    assert Engine.own(engine, nil) == :theirs
    assert Engine.own(engine, me + 100_000) == :theirs
    assert Engine.own(engine, me) == :ours
    # Started by what Whittle started.
    {parent, _} = System.cmd("/bin/ps", ["-o", "ppid=", "-p", System.pid()])
    assert Engine.own(engine, parent |> String.trim() |> String.to_integer()) == :ours
    assert {:error, "The large model isn't ready. Something else is already at" <> _} = Teacher.ready("qwen")

    stop_supervised!(:theirs)
    assert Engine.own(engine, me) == :not_yet
  end

  @tag :macos
  test "only one large model Whittle starts runs at a time, and a server you run is never stopped" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: b)
    {:ok, _} = Teacher.add("yours", "openai", at: serve(Server, :yours))

    assert :ok = Teacher.ready("one")
    assert Served.running() == ["http://127.0.0.1:#{a}/v1"]
    assert :ok = Teacher.ready("yours")
    assert :ok = Teacher.ready("two")
    assert Served.running() == ["http://127.0.0.1:#{b}/v1"]
    assert Engine.listening(a) == []
    assert Engine.listening(b) != []
    assert :ok = Teacher.ready("yours")
    assert :ok = Teacher.ready("two")
    assert Teacher.said() =~ "two: mlx with m, at http://127.0.0.1:#{b}/v1 (running)"
  end

  # Stands in for mlx_lm.server: an HTTP server, started as serve.sh would be.
  defp fake_mlx do
    script = Path.join(Models.home(), "serve.sh")
    File.mkdir_p!(Models.home())
    File.write!(script, "#!/bin/sh\nexec /usr/bin/python3 -m http.server \"$1\" --bind 127.0.0.1\n")
    File.chmod!(script, 0o755)
    Application.put_env(:whittle, :serve_sh, script)
    on_exit(fn -> Application.put_env(:whittle, :serve_sh, "/usr/bin/false") end)
  end

  # Free ports, with whatever a test leaves kept at them stopped after it.
  defp ports do
    ports = for _ <- 1..2, do: free_port()

    on_exit(fn ->
      Enum.each(ports, &Engine.halt/1)
      if pid = Process.whereis(Served), do: GenServer.stop(pid)
    end)

    ports
  end

  # Another Whittle of yours: it keeps one as Served does, but isn't this one.
  defp another_whittle(port, idle \\ 3600) do
    File.mkdir_p!(Path.dirname(Engine.log(port)))

    {:ok, keeper} =
      Whittle.Host.keep(Engine.serve_sh(), ["#{port}", Engine.python(), "-m", "mlx_lm.server"], idle, Engine.log(port))

    keeper
  end

  @tag :macos
  test "a server outlives the Whittle that started it, and the next one uses it as it is" do
    fake_mlx()
    [a, _] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)

    assert :ok = Teacher.ready("one")
    [server] = Engine.listening(a)
    # As if that Whittle ended: nothing of it is left but the server.
    GenServer.stop(Served)
    assert Served.running() == ["http://127.0.0.1:#{a}/v1"]
    assert :ok = Teacher.ready("one")
    assert Engine.listening(a) == [server]
    assert [%{port: ^a, idle: 3600, left: left}] = Engine.kept()
    assert left > 3500

    assert [%{detail: "one (stays 60 more unused minutes). Stop them with: whittle engine stop"}] =
             for(%{id: :loaded} = p <- Preflight.parts(), do: p)

    assert Engine.halt_all() == [a]
    assert Engine.listening(a) == [] and Engine.kept() == []
    assert [%{detail: "None. " <> _}] = for(%{id: :loaded} = p <- Preflight.parts(), do: p)
  end

  @tag :macos
  test "one whose settings changed is started again when it's next wanted, once nobody else uses it" do
    fake_mlx()
    [a, _] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    assert :ok = Teacher.ready("one")
    [before] = Engine.listening(a)

    {:ok, _} = Teacher.add("one", "mlx", model: "other", port: a)
    me = self()

    other =
      spawn_link(fn ->
        Lease.hold(Teacher.engine("one"), "a test", fn ->
          send(me, :held)
          receive(do: (:done -> :ok))
        end)

        send(me, :let_go)
        receive(do: (:end -> :ok))
      end)

    assert_receive :held, 2000
    assert :ok = Teacher.ready("one")
    assert Engine.listening(a) == [before]

    send(other, :done)
    assert_receive :let_go, 2000

    # Whoever asks may hold it, as a chat's turn does.
    Lease.hold(Teacher.engine("one"), "a test", fn -> assert :ok = Teacher.ready("one") end)
    [again] = Engine.listening(a)
    assert again != before
    assert :ok = Teacher.ready("one")
    assert Engine.listening(a) == [again]
    send(other, :end)
  end

  @tag :macos
  test "an agent can stop the large models, and only those Whittle started that are loaded" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: free_port())
    assert :ok = Teacher.ready("one")
    # Another kept server, not a large model: a small model's, say.
    another_whittle(b)
    assert eventually(fn -> Engine.listening(b) != [] end)

    call = %{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: "stop_large_models", arguments: %{}}}
    r = call |> JSON.encode!() |> Whittle.MCP.handle()
    assert hd(r.result.content).text =~ "Stopped one (port #{a})."
    assert r.result.structuredContent == %{stopped: [%{name: "one", port: a}]}
    assert eventually(fn -> Engine.listening(a) == [] end)
    assert Engine.listening(b) != []

    r = call |> JSON.encode!() |> Whittle.MCP.handle()
    assert hd(r.result.content).text == "No large model Whittle started is loaded."
  end

  @tag :macos
  test "a server stops itself once it's been unused for its idle time, whatever Whittle is running" do
    fake_mlx()
    [a, _] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    another_whittle(a, 3)
    assert eventually(fn -> Engine.own(Teacher.engine("one")) == :ours end)

    # Each use keeps it a while longer: here, a request it logs.
    for _ <- 1..3 do
      Process.sleep(1500)
      assert Engine.answers?("http://127.0.0.1:#{a}/v1")
    end

    assert Engine.listening(a) != []
    assert eventually(fn -> Engine.kept() == [] end, 100)
    assert Engine.listening(a) == []
    assert File.read!(Engine.log(a)) =~ "whittle: unused for 3 seconds, so stopped"
  end

  @tag :macos
  test "another large model isn't started while the one loaded is answering, past a while" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: b)
    Application.put_env(:whittle, :busy_wait, 1500)
    on_exit(fn -> Application.delete_env(:whittle, :busy_wait) end)

    assert :ok = Teacher.ready("one")
    # Someone's request, still being answered.
    {:ok, asking} = :gen_tcp.connect({127, 0, 0, 1}, a, [:binary, active: false])
    assert eventually(fn -> Engine.busy?(a) end)
    {why, told} = told(fn -> Teacher.ready("two") end)
    assert {:error, "The large model isn't ready. one is still answering another request" <> rest} = why
    assert rest =~ "So two wasn't started."
    # And said once while it waited.
    assert ["two is on hold. one is still answering another request, and only one large model runs at a time. " <> more] = told
    assert more =~ "waits up to 1 minute" and more =~ "whittle engine stop"
    assert Engine.listening(a) != [] and Engine.listening(b) == []

    # Once it's answered, it makes way.
    :gen_tcp.close(asking)
    assert eventually(fn -> not Engine.busy?(a) end)
    assert :ok = Teacher.ready("two")
    assert Engine.listening(a) == []
    assert Served.running() == ["http://127.0.0.1:#{b}/v1"]
  end

  # What a call gives, and what it said was on hold.
  defp told(fun) do
    me = self()
    given = Whittle.Progress.with(Whittle.Progress.held_only(&send(me, {:on_hold, &1})), fun)
    {given, on_hold()}
  end

  defp on_hold do
    receive do
      {:on_hold, text} -> [text | on_hold()]
    after
      0 -> []
    end
  end

  @tag :macos
  test "one on hold starts by itself once the other is let go, and holds up nobody who wants the other" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: b)
    assert :ok = Teacher.ready("one")
    lease = Lease.take(a, "an ACP turn", spawn(fn -> Process.sleep(:infinity) end))
    waiting = Task.async(fn -> told(fn -> Teacher.ready("two") end) end)
    Process.sleep(1500)
    {took, :ok} = :timer.tc(fn -> Teacher.ready("one") end)
    assert took < 5_000_000
    assert Engine.launched(b) == []

    Lease.give_back(lease)
    assert {:ok, ["two is on hold. one is in use by an ACP turn" <> _]} = Task.await(waiting, 60_000)
    assert Served.running() == ["http://127.0.0.1:#{b}/v1"]
  end

  @tag :macos
  @tag :tmp_dir
  test "one with more in its files than this Mac has free is on hold too, until there's room", %{tmp_dir: tmp} do
    fake_mlx()
    [a, _] = ports()
    file = Path.join(tmp, "m-00001-of-00002.gguf")
    File.write!(file, "one")
    File.write!(Path.join(tmp, "m-00002-of-00002.gguf"), "two!")
    server = Path.join(tmp, "llama-server")
    File.write!(server, "")
    {:ok, _} = Teacher.add("one", "llama.cpp", model: "o/m", file: file, runtime: server, port: a)
    assert Engine.weighs(Teacher.engine("one")) == 7
    assert Engine.weighs(%{"model" => "somewhere/else"}) == 0
    assert Engine.wants(Teacher.engine("one")) == 7

    # One bigger than a Mac ever has free, such as Qwen4 on 48 GB, isn't kept waiting for good.
    big = Path.join(tmp, "big.gguf")
    File.open!(big, [:write], fn f -> :file.position(f, Engine.memory()) && :file.truncate(f) end)
    assert Engine.weighs(%{"file" => big}) == Engine.memory()
    assert Engine.wants(%{"file" => big}) == div(Engine.memory(), 2)
    File.rm!(big)

    Application.put_env(:whittle, :busy_wait, 5_500)
    Application.put_env(:whittle, :memory_free, fn -> 6 end)
    on_exit(fn -> for k <- [:busy_wait, :memory_free], do: Application.delete_env(:whittle, k) end)

    assert {{:error, "The large model isn't ready. It needs " <> why}, ["one is on hold. It needs " <> held]} =
             told(fn -> Teacher.ready("one") end)

    assert why =~ "So one wasn't started. To make room, close something"
    assert held =~ "It starts as soon as there's room"
    assert Engine.launched(a) == []

    Application.put_env(:whittle, :memory_free, fn -> 7 end)
    # It stands in for a server but not for llama.cpp's, so it's only seen to start.
    asking = spawn(fn -> Teacher.ready("one") end)
    assert eventually(fn -> Engine.launched(a) != [] end)
    Process.exit(asking, :kill)
    Process.exit(Process.whereis(Served), :kill)
  end

  test "a hold is a file, gone once let go or once its holder ends, and one of a gone process or out of time counts for nothing" do
    port = free_port()
    dir = Path.join(Models.home(), "servers")
    assert Lease.hold(nil, "nothing", fn -> :ran end) == :ran

    lease = Lease.take(port, "an ACP turn")
    assert [%{"what" => "an ACP turn"} = held] = Lease.held(port)
    assert Lease.mine?(held, self())
    Lease.give_back(lease)
    assert Lease.held(port) == [] and Path.wildcard(Path.join(dir, "#{port}-*")) == []

    holder = spawn(fn -> receive do: (:go -> :ok) end)
    Lease.take(port, "a /v1 request", holder)
    assert [held] = Lease.held(port)
    refute Lease.mine?(held, self())
    send(holder, :go)
    assert eventually(fn -> Path.wildcard(Path.join(dir, "#{port}-*")) == [] end)

    # Another Whittle that's gone, and one out of time, are cleared away.
    now = System.os_time(:second)

    File.write!(
      Path.join(dir, "#{port}-99999999-1.lease"),
      JSON.encode!(%{pid: 99_999_999, holder: "x", what: "y", until: now + 600})
    )

    File.write!(
      Path.join(dir, "#{port}-#{System.pid()}-2.lease"),
      JSON.encode!(%{pid: String.to_integer(System.pid()), until: now - 1})
    )

    assert Lease.held(port) == []
    assert Path.wildcard(Path.join(dir, "#{port}-*")) == []

    # None lasts longer than a server stays loaded unused.
    {:ok, _} = Engine.idle(1)
    lease = Lease.take(port, "an ACP turn")
    assert [%{"until" => until}] = Lease.held(port)
    assert until <= System.os_time(:second) + 60
    Lease.give_back(lease)
  end

  @tag :macos
  test "a large model that's held isn't stopped for another: it's waited for, then said, and at once if the asker holds it" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: b)
    Application.put_env(:whittle, :busy_wait, 1500)
    on_exit(fn -> Application.delete_env(:whittle, :busy_wait) end)

    assert :ok = Teacher.ready("one")
    me = self()

    waits = fn ->
      send(me, :held)
      receive do: (:done -> :ok)
    end

    turn = spawn(fn -> Lease.hold(Teacher.engine("one"), "an ACP turn", waits) end)
    assert_receive :held, 5_000

    # Held between its steps, with no connection open: another waits, then says why.
    refute Engine.busy?(a)
    assert {:error, "The large model isn't ready. one is in use by an ACP turn, and only one" <> _} = Teacher.ready("two")
    assert Engine.listening(a) != [] and Engine.launched(b) == []

    # A sub-agent of the turn naming another would wait on itself, so it's told at once.
    {took, said} = :timer.tc(fn -> Lease.hold(Teacher.engine("one"), "an ACP turn", fn -> Teacher.ready("two") end) end)
    assert {:error, "The large model isn't ready. one is in use by this same turn" <> rest} = said
    assert rest =~ "Leave the model out to use one."
    assert took < 1_000_000

    # Once let go, it makes way, and a hold of a Whittle that's gone doesn't count.
    send(turn, :done)
    assert eventually(fn -> Lease.held(a) == [] end)
    until = System.os_time(:second) + 600
    File.write!(Path.join([Models.home(), "servers", "#{a}-99999999-1.lease"]), JSON.encode!(%{pid: 99_999_999, until: until}))
    assert :ok = Teacher.ready("two")
    assert Engine.listening(a) == []
    assert Served.running() == ["http://127.0.0.1:#{b}/v1"]
  end

  @tag :macos
  test "one another Whittle of yours started is used, shown running, and stopped for another, or when removed" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: b)

    another_whittle(a)
    assert eventually(fn -> Engine.listening(a) != [] and Engine.own(Teacher.engine("one")) == :ours end)
    assert Engine.launched(a) != [] and Engine.launched(b) == []
    assert Teacher.said() =~ "one: mlx with m, at http://127.0.0.1:#{a}/v1 (default, running)"
    refute Teacher.said() =~ "two: mlx with m, at http://127.0.0.1:#{b}/v1 ("
    assert [%{detail: "one (mlx, the default, running), two (mlx)"}] = for(%{id: :large} = p <- Preflight.parts(), do: p)
    assert :ok = Teacher.ready("one")

    # Starting another stops it, wherever it was started.
    assert :ok = Teacher.ready("two")
    assert Engine.listening(a) == [] and Engine.launched(a) == []
    assert Served.running() == ["http://127.0.0.1:#{b}/v1"]

    assert {:ok, "Removed two."} = Teacher.remove("two")
    assert Served.running() == []
    assert Engine.listening(b) == []
    assert {:ok, "Removed one. There's no large model now. Add one with: whittle large add" <> _} = Teacher.remove("one")
    assert Teacher.default() == nil
  end

  @tag :macos
  test "two asks at once for different large models load one, then the other, and leave one running" do
    fake_mlx()
    [a, b] = ports()
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: a)
    {:ok, _} = Teacher.add("two", "mlx", model: "m", port: b)

    [x, y] = Task.await_many([Task.async(fn -> Teacher.ready("one") end), Task.async(fn -> Teacher.ready("two") end)], 60_000)
    assert x == :ok and y == :ok
    assert [url] = Served.running()
    port = if url =~ ":#{a}/", do: a, else: b
    gone = if port == a, do: b, else: a
    assert Engine.listening(gone) == []
    assert Engine.listening(port) != []
  end

  @tag :macos
  test "a server that fails to start leaves nothing behind, and says why" do
    {:ok, _} = Teacher.add("one", "mlx", model: "m", port: hd(ports()))
    engine = Teacher.engine("one")
    script = Path.join(Models.home(), "serve.sh")
    File.write!(script, "#!/bin/sh\necho 'no such model' >&2\nexit 1\n")
    File.chmod!(script, 0o755)
    Application.put_env(:whittle, :serve_sh, script)
    on_exit(fn -> Application.put_env(:whittle, :serve_sh, "/usr/bin/false") end)

    assert {:error, "The model server stopped: no such model"} = Served.ready(engine)
    assert Engine.launched(engine["port"]) == []

    File.write!(script, "#!/bin/sh\nexit 127\n")
    assert {:error, "http://127.0.0.1:" <> said} = Served.ready(engine)
    assert said =~ "needs a program that isn't installed. Run: whittle setup"
  end

  test "names are short and lowercase, and ports never clash" do
    assert {:error, "Give it a short name" <> _} = Teacher.add("Qwen", "mlx", model: "m")
    assert {:error, "Give it a short name" <> _} = Teacher.add(String.duplicate("a", 33), "mlx", model: "m")

    assert {:error, "--at and --key-from are for a server you run" <> _} =
             Teacher.add("q", "mlx", model: "m", at: "http://localhost:1/v1")

    # A size someone moved to 8093 isn't given to a large model.
    assert {:ok, _} = Engine.put("tiny", "llama.cpp", model: "org/m", port: 8093)
    assert {:ok, said} = Teacher.add("q", "mlx", model: "m")
    assert said =~ ":8094/v1"
    assert {:error, "Port 8094 is taken" <> _} = Teacher.add("r", "llama.cpp", model: "m", port: 8094)
    assert {:error, "Port 8094 is taken" <> _} = Engine.put("medium", "splash", model: "m", port: 8094)
    # Nor one where a server you run is.
    assert {:ok, _} = Teacher.add("o", "openai", at: "http://localhost:8095/v1")
    assert {:ok, said} = Teacher.add("r", "mlx", model: "m")
    assert said =~ ":8096/v1"
    assert {:error, "Port 8095 is taken" <> _} = Teacher.add("s", "mlx", model: "m", port: 8095)
    # Servers you run may share one.
    assert {:ok, _} = Teacher.add("p", "openai", at: "http://localhost:8095/v1", model: "other")
    # Adding one again keeps its own port.
    assert {:ok, said} = Teacher.add("q", "mlx", model: "m2", port: 8094)
    assert said =~ "m2, at http://127.0.0.1:8094/v1"
  end

  defp free_port do
    {:ok, s} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(s)
    :gen_tcp.close(s)
    port
  end

  defp eventually(fun, n \\ 50) do
    cond do
      fun.() -> true
      n == 0 -> false
      true -> Process.sleep(100) && eventually(fun, n - 1)
    end
  end

  test "the one large model there was, or where whittle teacher said it was, is read once, as the default", %{dir: dir} do
    Models.write_json(Path.join(dir, "teacher.json"), %{url: "http://localhost:8080/v1"})
    assert %{"kind" => "openai", "at" => "http://localhost:8080/v1", "name" => "large"} = Teacher.engine()
    assert Teacher.default() == "large"
    refute File.exists?(Path.join(dir, "teacher.json"))

    # The single large engine of before.
    Models.write_json(Path.join(dir, "engines.json"), %{
      tiny: %{kind: "openai", at: "http://localhost:1/v1"},
      large: %{kind: "llama.cpp", model: "org/big", port: 8093}
    })

    Models.write_json(Path.join(dir, "teacher.json"), %{url: "http://localhost:8080/v1"})
    assert %{"large" => %{"kind" => "llama.cpp", "model" => "org/big"}} = Teacher.all()
    assert Teacher.default() == "large"
    assert Map.keys(Engine.all()) == ["tiny"]
    refute File.exists?(Path.join(dir, "teacher.json"))
    assert %{"default" => "large", "large" => %{"large" => _}} = stored = Models.read_json(Path.join(dir, "engines.json"), %{})
    # Once only.
    assert Map.keys(Teacher.all()) == ["large"]
    assert Models.read_json(Path.join(dir, "engines.json"), %{}) == stored
  end

  test "notices another large model" do
    assert Preflight.large("  102400 /sbin/launchd\n 400000 /usr/bin/llama-server\n 900000 /Applications/Some App.app/Some App\n") ==
             nil

    assert Preflight.large(" 102400 /sbin/launchd\n 4194304 /opt/homebrew/bin/llama-server\n") == "llama-server"
    assert Preflight.large("20971520 /x/anything\n") == "anything"
  end

  test "a model that needs a larger one asks it" do
    alias Whittle.{Harness, Writer}
    m = %{"name" => "r", "kind" => "writer", "size" => "large", "instructions" => "x"}
    assert Models.base(m) == Models.larger()
    assert {:error, "This needs a large model" <> _} = Writer.write(nil, m, "hi")

    Teacher.add("echo", "openai", at: serve(Server.Echo, :echo))

    assert {:ok, text} =
             Harness.asking(nil, %{model: Models.larger(), instructions: "be brief", examples: [["a", "b"]]}).("hi", nil)

    assert text == "system:be brief|user:a|assistant:b|user:hi"
    stop_supervised!(:echo)
    assert {:error, "The large model isn't ready" <> _} = Writer.write(nil, m, "hi")
  end

  test "it answers as it writes" do
    Teacher.add("big", "openai", at: serve(Server.Stream, :stream), model: "big")
    me = self()
    assert {:ok, %{text: "Hello", calls: []}} = Teacher.stream([%{role: "user", content: "hi"}], &send(me, &1))
    assert_received {:thought, "hmm"}
    assert_received {:thought, "so"}
    assert_received {:text, "Hel"}
    assert_received {:text, "lo"}
  end

  # Turns an image away, as splash does when it's serving without vision.
  defmodule Server.Blind do
    import Plug.Conn
    def init(opts), do: opts
    def call(%{path_info: ["v1", "models"]} = conn, opts), do: Whittle.TeacherTest.Server.call(conn, opts)

    def call(conn, _),
      do:
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(400, ~s({"error":{"message":"image input is not supported"}}))
  end

  test "why a server turned a request away is said, with tools or without" do
    Teacher.add("big", "openai", at: serve(Server.Blind, :blind), model: "big")
    said = {:error, "the model server said 400: image input is not supported"}
    tool = %{type: "function", function: %{name: "t", parameters: %{type: "object"}}}
    assert Teacher.stream([%{role: "user", content: "hi"}], & &1) == said
    assert Teacher.stream([%{role: "user", content: "hi"}], & &1, [tool]) == said
  end

  defmodule Server.Echo do
    import Plug.Conn
    def init(opts), do: opts
    def call(%{path_info: ["v1", "models"]} = conn, opts), do: Whittle.TeacherTest.Server.call(conn, opts)

    def call(conn, _) do
      {:ok, body, conn} = read_body(conn)
      said = Enum.map_join(JSON.decode!(body)["messages"], "|", &"#{&1["role"]}:#{&1["content"]}")

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, JSON.encode!(%{choices: [%{message: %{content: said}}]}))
    end
  end

  # Sends its answer in parts, as a server does when asked to stream, split anywhere.
  defmodule Server.Stream do
    import Plug.Conn
    def init(opts), do: opts
    def call(%{path_info: ["v1", "models"]} = conn, opts), do: Whittle.TeacherTest.Server.call(conn, opts)

    def call(conn, _) do
      {:ok, body, conn} = read_body(conn)
      # Told to write enough, and not to think first: mlx_lm.server stops at 512 tokens otherwise.
      %{"stream" => true, "model" => "big", "max_tokens" => most, "chat_template_kwargs" => %{"enable_thinking" => false}} =
        JSON.decode!(body)

      true = most > 512
      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
      part = &"data: #{JSON.encode!(%{choices: [%{delta: &1}]})}\n\n"
      # Most servers say thoughts as reasoning_content, mlx_lm.server as reasoning.
      all =
        part.(%{reasoning_content: "hmm"}) <>
          part.(%{reasoning: "so"}) <> part.(%{content: "Hel"}) <> part.(%{content: "lo"}) <> "data: [DONE]\n\n"

      {a, b} = String.split_at(all, 30)
      {:ok, conn} = chunk(conn, a)
      {:ok, conn} = chunk(conn, b)
      conn
    end
  end
end
