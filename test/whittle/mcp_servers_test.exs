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
    assert {:ok, "HEY"} = MCPClient.call(server, "shout", %{})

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
