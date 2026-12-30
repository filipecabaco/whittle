defmodule Whittle.HostTest do
  # Where programs' errors go is one setting for all of Whittle.
  use ExUnit.Case, async: false
  alias Whittle.{Host, Models}

  test "a program in priv is passed on by where it is in there, any other as it is" do
    assert Host.in_priv(Path.join(Models.priv(), "engine/serve.sh")) == "priv:engine/serve.sh"
    assert Host.in_priv("/usr/bin/sandbox-exec") == "/usr/bin/sandbox-exec"
    assert Host.in_priv("llama-server") == "llama-server"
  end

  # Packed, the path inside Whittle isn't the Mac's, so until_closed.sh finds it beside itself.
  test "until_closed.sh runs a priv: program from beside itself" do
    port = Host.open(Path.join(Models.priv(), "engine/serve.sh"), ["x", "/bin/echo"])
    assert_receive {^port, {:exit_status, 64}}, 5_000
  end

  # An MCP server ends when its input does. This one waits with kqueue, as Node
  # does, which on a Mac never sees a fifo close.
  @tag :macos
  @tag :tmp_dir
  test "a program given our input sees it close, and ends by itself", %{tmp_dir: dir} do
    ended = Path.join(dir, "ended")

    wait = """
    import os, select, sys
    q = select.kqueue()
    q.control([select.kevent(0, select.KQ_FILTER_READ, select.KQ_EV_ADD)], 0)
    os.write(1, b"ready")
    while True:
        q.control(None, 1)
        if not os.read(0, 4096): break
    open(sys.argv[1], "w").write("by itself")
    """

    port = Host.open("/usr/bin/python3", ["-c", wait, ended], input: :pipe)
    assert_receive {^port, {:data, "ready"}}, 10_000
    Host.close(port)
    assert eventually(fn -> File.read(ended) == {:ok, "by itself"} end)
  end

  test "a program that goes on after its input closes is stopped" do
    port = Host.open("/bin/sh", ["-c", "echo $$; exec sleep 60"], input: :pipe)
    assert_receive {^port, {:data, pid}}, 5_000
    pid = String.trim(pid)
    assert running?(pid)
    Host.close(port)
    assert eventually(fn -> not running?(pid) end)
  end

  test "a program given our input gets all of it, and how it ends is passed on" do
    port = Host.open("/bin/sh", ["-c", "read -r line; echo \"got $line\"; exit 7"], input: :pipe)
    Port.command(port, "hello\n")
    assert_receive {^port, {:data, "got hello\n"}}, 5_000
    assert_receive {^port, {:exit_status, 7}}, 5_000
  end

  @tag :tmp_dir
  test "what a program says on stderr goes to the file set for it, unless it's read with the rest", %{tmp_dir: dir} do
    on_exit(fn -> Host.errors_to(nil) end)
    log = Path.join(dir, "errors.log")
    Host.errors_to(log)
    assert Bitwise.band(File.stat!(log).mode, 0o777) == 0o600

    say = ["-c", "echo out; echo wrong >&2; echo \"set: $WHITTLE_ERRORS\""]
    port = Host.open("/bin/sh", say, input: :pipe)
    assert {%{"exitCode" => 0}, "out\nset: \n", false} = Host.collect(port, 1000)
    assert File.read!(log) == "wrong\n"

    port = Host.open("/bin/sh", say, port: [:stderr_to_stdout])
    assert {%{"exitCode" => 0}, "out\nwrong\nset: \n", false} = Host.collect(port, 1000)
    assert File.read!(log) == "wrong\n"
  end

  @tag :tmp_dir
  test "nothing is left when a program ends before its input does", %{tmp_dir: dir} do
    env = [{~c"TMPDIR", String.to_charlist(dir)}]
    ports = for _ <- 1..10, do: Host.open("/bin/sh", ["-c", "exit 0"], input: :pipe, env: env)
    for port <- ports, do: assert_receive({^port, {:exit_status, 0}}, 5_000)

    assert eventually(fn ->
             {all, 0} = System.cmd("/bin/ps", ["-axww", "-o", "command="])
             not String.contains?(all, dir)
           end)

    assert File.ls!(dir) == []
  end

  defp running?(pid), do: match?({_, 0}, System.cmd("/bin/ps", ["-p", pid]))

  defp eventually(check, tries \\ 100) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && eventually(check, tries - 1)
    end
  end
end
