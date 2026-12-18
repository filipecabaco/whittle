defmodule Whittle.Worker.KeptTest do
  use ExUnit.Case, async: false
  # sandbox-exec, keep.sh and Unix sockets as the Mac has them.
  @moduletag :macos
  alias Whittle.{TestEnv, Worker.Kept}

  # Stands in for worker.py --keep: answers each request at its socket, with its pid,
  # after a progress event, until it's told to quit.
  @fake ~S"""
  import json, os, socket, sys
  path = sys.argv[2]
  os.umask(0o077)
  s = socket.socket(socket.AF_UNIX); s.bind(path); s.listen(4)
  while True:
      conn, _ = s.accept()
      for line in conn.makefile("r"):
          r = json.loads(line)
          if r["op"] == "quit":
              conn.sendall((json.dumps({"id": r["id"], "ok": True}) + "\n").encode())
              os.unlink(path); sys.exit(0)
          if r["op"] == "online":
              try:
                  socket.create_connection(("1.1.1.1", 80), timeout=2); said = "online"
              except OSError:
                  said = "offline"
          else:
              said = r["inputs"][0]
          conn.sendall((json.dumps({"id": r["id"], "event": "progress"}) + "\n").encode())
          conn.sendall((json.dumps({"id": r["id"], "ok": True, "said": said, "pid": os.getpid()}) + "\n").encode())
      conn.close()
  """

  setup do
    TestEnv.home("kept worker", models: [])
    # Short, as a Unix socket's path must be.
    dir = Path.join("/tmp", "wk#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf!(dir) end)
    script = Path.join(dir, "fake.py")
    File.write!(script, @fake)
    %{sock: Path.join(dir, "w.sock"), script: script, python: System.find_executable("python3")}
  end

  defp ask(c, op, text, events \\ nil) do
    on_event = fn e -> if events, do: send(events, {:event, e}) end
    Kept.call(c.sock, c.python, c.script, %{op: op, id: System.unique_integer([:positive]), inputs: [text]}, on_event)
  end

  test "it's started when first asked, kept for the next, sandboxed offline, and stopped on request", c do
    assert {:ok, %{"said" => "one", "pid" => pid}} = ask(c, "generate", "one", self())
    assert_received {:event, %{"event" => "progress"}}
    assert {:ok, %{"said" => "two", "pid" => ^pid}} = ask(c, "generate", "two")
    assert %{mode: mode} = File.lstat!(c.sock)
    assert Bitwise.band(mode, 0o077) == 0
    assert {:ok, %{"said" => "offline"}} = ask(c, "online", "")

    assert Kept.stop(c.sock)
    refute File.exists?(c.sock)
    refute Kept.stop(c.sock)
  end

  test "something at its path that isn't a socket isn't used", c do
    File.write!(c.sock, "")
    assert :unavailable = ask(c, "generate", "one")
  end

  test "a program that can't start says so, for the caller to run it another way", c do
    assert :unavailable = Kept.call(c.sock, "/nonexistent/python", c.script, %{op: "generate", id: 1}, fn _ -> :ok end)
  end
end
