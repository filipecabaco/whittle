defmodule Whittle.MCPServersTest do
  # It keeps mcp-servers.json in WHITTLE_HOME.
  use ExUnit.Case
  alias Whittle.{CLI, MCPServers}
  alias Whittle.ACP.MCPClient

  # A server that's a program: it answers each line it's sent, and pings once.
  @server ~S"""
  #!/bin/sh
  echo $$ > "$1"
  while IFS= read -r line; do
    id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
    case "$line" in
      *'"initialize"'*) echo "starting" ; echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"protocolVersion\":\"2025-06-18\"}}" ;;
      *'"tools/list"'*) echo '{"jsonrpc":"2.0","id":"p","method":"ping"}'; echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"tools\":[{\"name\":\"shout\"}]}}" ;;
      *'"tools/call"'*) echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"HEY\"}]}}" ;;
    esac
  done
  """

  setup do
    dir = Whittle.TestEnv.home("mcp servers", models: [])
    File.mkdir_p!(dir)
    program = Path.join(dir, "fake server")
    File.write!(program, @server)
    File.chmod!(program, 0o755)
    {:ok, program: program, pid_file: Path.join(dir, "pid")}
  end

  test "a program is added only as it was shown, and its tools are called", %{program: program, pid_file: pid_file} do
    add = ["servers", "add", "fake", "--json", "--", program, pid_file]
    {:ok, json} = CLI.command(add)
    assert %{"name" => "fake", "command" => [^program, ^pid_file], "agree" => agree, "shown" => shown} = JSON.decode!(json)
    assert shown =~ "'"
    assert MCPServers.all() == %{}

    assert {:error, _} = CLI.command(["servers", "add", "fake", "--agree", "nope", "--", program, pid_file])
    assert {:error, _} = CLI.command(["servers", "add", "fake", "--agree", agree, "--", program, "other"])
    assert {:ok, "Added fake."} = CLI.command(["servers", "add", "fake", "--agree", agree, "--", program, pid_file])
    assert {:error, _} = CLI.command(add)

    given = MCPServers.given("fake", MCPServers.all()["fake"])
    assert {:ok, %{tools: [%{"name" => "shout"}]} = server} = MCPClient.connect(given)
    assert {:ok, "HEY", []} = MCPClient.call(server, "shout", %{})

    os_pid = read(pid_file)
    MCPClient.close(server)
    assert gone?(os_pid)

    assert {:ok, "Removed fake."} = CLI.command(["servers", "remove", "fake"])
    assert MCPServers.all() == %{}
  end

  test "a program stops when whoever was connecting to it is stopped", %{program: program, pid_file: pid_file} do
    test = self()

    starter =
      spawn(fn ->
        {:ok, pid} = Whittle.ACP.MCPStdio.start([program, pid_file], nil)
        send(test, {:started, pid})
        Process.sleep(:infinity)
      end)

    assert_receive {:started, pid}
    os_pid = read(pid_file)
    ref = Process.monitor(pid)
    Process.exit(starter, :kill)
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert gone?(os_pid)
  end

  test "a web address is https, without a key in it" do
    assert {:ok, %{"url" => "https://example.com/mcp"}} = MCPServers.preview("a", ["https://example.com/mcp"])
    assert {:ok, _} = MCPServers.preview("a", ["http://localhost:9/mcp"])
    assert {:error, _} = MCPServers.preview("a", ["http://example.com/mcp"])
    assert {:error, _} = MCPServers.preview("a", ["https://me:pw@example.com/mcp"])
    assert {:error, _} = MCPServers.preview("Bad Name", ["https://example.com/mcp"])
    assert {:error, _} = MCPServers.preview("a", ["no-such-program-here"])
  end

  test "a program is given a saved token in its environment, and it's hidden in what it says", %{program: program} do
    value = "made-up-Value+0123456789"

    Application.put_env(:whittle, :secrets_keychain, fn
      {:get, "FAKE_TOKEN"} ->
        with(nil <- Process.get(:kept), do: :error, else: (v -> {:ok, v}))

      {:put, "FAKE_TOKEN", v} ->
        Process.put(:kept, v)
        :ok
    end)

    on_exit(fn -> Application.delete_env(:whittle, :secrets_keychain) end)

    File.write!(
      program,
      File.read!(program) |> String.replace(~s("HEY"), ~s("$FAKE_TOKEN")) |> String.replace(~S(\"HEY\"), ~S(\"$FAKE_TOKEN\"))
    )

    server = %{"command" => [program, Path.join(Path.dirname(program), "pid")], "path" => "/usr/bin:/bin"}
    :ok = MCPServers.add("fake", server)

    :ok =
      Whittle.Secrets.save(%{
        name: "FAKE_TOKEN",
        value: value,
        sites: [],
        programs: [],
        servers: [["fake", MCPServers.bound("fake", server)]],
        header: nil
      })

    :ok = MCPServers.use_secret("fake", "FAKE_TOKEN")

    assert {:ok, connected} = MCPClient.connect(MCPServers.given("fake", MCPServers.all()["fake"]))
    assert {:ok, "[FAKE_TOKEN, hidden by Whittle]", []} = MCPClient.call(connected, "shout", %{})
    MCPClient.close(connected)

    # Another program under that name isn't given it.
    changed = %{MCPServers.all()["fake"] | "command" => [program, "other"]}
    assert {:error, why} = MCPClient.connect(MCPServers.given("fake", changed))
    assert why =~ "isn't for it as it is now" and not (why =~ value)
  end

  test "Claude Code's servers are offered, with what may be a key only named" do
    home = Path.join(System.tmp_dir!(), "claude home #{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    had = Application.get_env(:whittle, :home)
    Application.put_env(:whittle, :home, home)

    on_exit(fn ->
      if had, do: Application.put_env(:whittle, :home, had), else: Application.delete_env(:whittle, :home)
      File.rm_rf!(home)
    end)

    servers = %{
      "My Files" => %{command: "/bin/echo", args: ["hi"], env: %{API_KEY: "not-to-be-shown", LEVEL: "3", ODD: "not-to-be-shown"}},
      "web" => %{type: "http", url: "https://example.com/mcp", headers: %{Authorization: "Bearer not-to-be-shown"}},
      "old" => %{type: "sse", url: "https://example.com/sse"},
      "filled" => %{command: "/bin/echo", args: ["${HOME}"]},
      "whittle" => %{command: "whittle", args: ["mcp"]}
    }

    File.write!(Path.join(home, ".claude.json"), JSON.encode!(%{mcpServers: servers, other: "not-to-be-shown"}))
    {:ok, json} = CLI.command(["servers", "import", "--json"])
    refute json =~ "not-to-be-shown"
    assert [files, filled, old, web] = JSON.decode!(json)
    assert %{"name" => "filled", "why" => "Claude Code fills in" <> _} = filled
    assert %{"name" => "old", "why" => "It's of a kind" <> _} = old
    assert %{"name" => "web", "needs" => ["Authorization"], "url" => "https://example.com/mcp"} = web

    assert %{
             "name" => "my-files",
             "needs" => ["API_KEY", "ODD"],
             "shown" => "/usr/bin/env LEVEL=3 /bin/echo hi",
             "agree" => agree
           } = files

    assert {:error, _} = CLI.command(["servers", "import", "my-files", "--agree", "nope"])
    assert {:error, _} = CLI.command(["servers", "import"])
    assert MCPServers.all() == %{}
    assert {:ok, said} = CLI.command(["servers", "import", "my-files", "--agree", agree])
    assert said =~ "Added my-files." and said =~ "whittle secret add API_KEY --server my-files"
    assert %{"my-files" => %{"command" => ["/usr/bin/env" | _]}} = MCPServers.all()

    {:ok, said} = CLI.command(["servers"])
    assert said =~ "In Claude Code, and not here: web."

    # One that can't be read isn't taken for one with no servers, and what's in it isn't said.
    File.write!(Path.join(home, ".claude.json"), "not-to-be-shown {")
    assert {:error, "Claude Code's servers couldn't be read from " <> _ = why} = CLI.command(["servers", "import", "--json"])
    refute why =~ "not-to-be-shown"
    assert {:ok, "my-files" <> said} = CLI.command(["servers"])
    assert said =~ "couldn't be read"
    File.rm!(Path.join(home, ".claude.json"))
    assert {:ok, "[]" <> _} = CLI.command(["servers", "import", "--json"])
  end

  test "outside a terminal, nothing is added without agreeing" do
    assert {:error, why} = CLI.command(["servers", "add", "web", "https://example.com/mcp"])
    assert why =~ "terminal"
    assert MCPServers.all() == %{}
  end

  # Its process id, once it has started.
  defp read(file, tries \\ 100) do
    case File.read(file) do
      {:ok, text} when text != "" ->
        String.trim(text)

      _ when tries > 0 ->
        Process.sleep(50)
        read(file, tries - 1)
    end
  end

  defp gone?(os_pid, tries \\ 100) do
    case System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true) do
      {_, 0} when tries > 0 ->
        Process.sleep(50)
        gone?(os_pid, tries - 1)

      {_, status} ->
        status != 0
    end
  end
end
