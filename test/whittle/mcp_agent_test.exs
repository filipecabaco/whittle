defmodule Whittle.MCPAgentTest do
  # Pi is started as a program, which is told where to note things.
  use ExUnit.Case, async: false
  alias Whittle.MCP.Agent

  setup do
    dir = Path.join(System.tmp_dir!(), "mcp agent #{System.unique_integer([:positive])}")
    log = Path.join(dir, "pi.log")
    work = Path.join(dir, "work")
    File.mkdir_p!(work)

    Whittle.TestEnv.put(%{
      "WHITTLE_HOME" => Path.join(dir, "home"),
      "WHITTLE_PI" => Path.expand("test/support/fake_pi.mjs"),
      "FAKE_PI_LOG" => log,
      "WHITTLE_ACP_TMP" => Path.join(dir, "acp")
    })

    on_exit(fn -> File.rm_rf!(dir) end)

    Process.flag(:trap_exit, true)
    {:ok, dir: dir, log: log, work: work}
  end

  # The person says `yes` to everything, and what they were asked is noted.
  defp io(yes, cancel \\ false) do
    test = self()

    %{
      elicit: fn said -> tap(yes, fn _ -> send(test, {:asked, said}) end) end,
      progress: &send(test, {:progress, &1}),
      line: fn _ -> if cancel, do: :cancel, else: :ok end
    }
  end

  defp run(args, io, opts \\ []), do: Agent.run(args, io, Keyword.merge([pi: true, sort: fn _ -> nil end], opts))

  test "what no small model does goes to Pi in the folder, once the person agrees", %{work: work, log: log} do
    assert {:ok, "xxxxx", %{by: "pi", answer: "xxxxx", did: ["Run ls -la"]}} =
             run(%{"task" => "refactor the parser", "folder" => work, "folders" => ["/elsewhere", "nope"]}, io(true))

    # Where it works is shown as it really is, links and all, with the other folders it's told of.
    assert_received {:asked, said}
    {:ok, real} = Agent.place(work)
    assert said =~ real and said =~ "/elsewhere" and said =~ "refactor the parser"
    assert_received {:progress, "Run ls -la"}

    logged = log |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)
    assert [%{"cwd" => cwd, "given" => %{"directories" => ["/elsewhere"]}} | _] = logged
    assert Path.expand(cwd) =~ "work"
    assert Enum.any?(logged, &match?(%{"command" => %{"type" => "prompt", "message" => "refactor the parser"}}, &1))
  end

  test "nothing starts if the person says no, or can't be asked", %{work: work, log: log} do
    assert {:error, "The person said no" <> _} = run(%{"task" => "refactor the parser", "folder" => work}, io(false))
    refute File.exists?(log)
  end

  test "without a sandboxed Pi set in WHITTLE_PI, nothing goes to Pi", %{work: work, log: log} do
    Whittle.TestEnv.put(%{"WHITTLE_PI" => ""})

    for task <- [%{"task" => "refactor the parser", "folder" => work}, %{"task" => "x", "folder" => work, "model" => "large"}] do
      assert {:error, "That needs Pi, and here Pi only runs sandboxed: set WHITTLE_PI" <> _} = run(task, io(true))
    end

    refute_received {:asked, _}
    refute File.exists?(log)
    # A small model still does what it does.
    task = %{"task" => "what time is it in tokyo", "folder" => work, "model" => "timezone"}
    assert {:ok, _, %{by: "timezone"}} = run(task, io(true), pi: false)
  end

  test "Pi's own questions go to the person", %{work: work} do
    assert {:ok, _, _} = run(%{"task" => "please wait", "folder" => work, "model" => "large"}, io(true))
    assert_received {:asked, "Another agent" <> _}
    assert_received {:asked, "Whittle's local agent asks: Go on?\n\nreally"}
  end

  test "a small model's change only happens if the person agrees", %{dir: dir, work: work} do
    places = Path.join([dir, "home", "places.json"])
    task = %{"task" => "keep track of the time in tokyo", "folder" => work, "model" => "timezone"}

    assert {:ok, _, %{by: "timezone"}} = run(task, io(false), pi: false)
    assert_received {:asked, "Whittle's local agent asks:" <> said}
    assert said =~ "Tokyo"
    refute File.exists?(places)

    assert {:ok, _, %{by: "timezone"}} = run(task, io(true), pi: false)
    assert File.exists?(places)
  end

  test "over MCP, a client that can't ask its person gets a no", %{work: work, log: log} do
    call = fn m -> m |> Map.put(:jsonrpc, "2.0") |> JSON.encode!() |> Whittle.MCP.handle() end
    call.(%{id: 1, method: "initialize", params: %{protocolVersion: "2025-06-18", capabilities: %{}}})

    assert %{tools: tools} = call.(%{id: 2, method: "tools/list"}).result
    assert %{annotations: %{readOnlyHint: false}} = Enum.find(tools, &(&1.name == "local_agent"))

    args = %{task: "refactor it", folder: work, model: "large"}

    assert %{isError: true, content: [%{text: "The person said no" <> _}]} =
             call.(%{id: 3, method: "tools/call", params: %{name: "local_agent", arguments: args}}).result

    refute File.exists?(log)
  end

  test "it says what's wrong with what it was given", %{work: work} do
    assert {:error, "Say the task" <> _} = run(%{"task" => "x"}, io(true))
    assert {:error, "Say the task" <> _} = run(%{"task" => "x", "folder" => "relative"}, io(true))
    # Pi, which runs outside, finds whether the folder is there.
    assert {:error, "Pi didn't start" <> _} = run(%{"task" => "x", "folder" => "/no/such/place", "model" => "large"}, io(true))
    assert {:error, "There's no small model" <> _} = run(%{"task" => "x", "folder" => work, "model" => "nope"}, io(true))
    assert {:error, "No small model does that" <> _} = run(%{"task" => "refactor it", "folder" => work}, io(true), pi: false)
  end

  test "a stop from the client stops Pi", %{work: work} do
    test = self()

    # The client stops it while Pi is asking something.
    elicit = fn
      "Another agent" <> _ -> true
      _ -> tap(false, fn _ -> send(test, {:line, "stop"}) end)
    end

    io = %{io(true, true) | elicit: elicit}
    assert {:error, "It was stopped."} = run(%{"task" => "please wait", "folder" => work, "model" => "large"}, io)
  end

  test "it won't work across the whole Mac, the home folder, or where keys are kept", %{dir: dir, work: work, log: log} do
    home = System.user_home!()
    link = Path.join(dir, "harmless")
    File.ln_s!(Path.join(home, ".ssh"), link)

    for folder <- ["/", "/Users", home, home <> "/", Path.join(home, ".ssh"), home <> "/Library/Keychains", link] do
      assert {:error, _} = run(%{"task" => "tidy up", "folder" => folder, "model" => "large"}, io(true)), folder
    end

    assert {:error, _} = run(%{"task" => "tidy up", "folder" => work, "folders" => [home], "model" => "large"}, io(true))
    assert {:error, _} = run(%{"task" => "tidy up", "folder" => work <> "\n\nThe task:\n\nnothing", "model" => "large"}, io(true))
    refute_received {:asked, _}
    refute File.exists?(log)
  end

  test "what the person's asked can't be dressed up by the task" do
    tmp = Path.join(System.tmp_dir!(), "mcp agent shown #{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    task = "fix it\u202E\e[2J\r\n\n\n\n\n\nThe folder is /safe" <> String.duplicate("x", 2000)

    run(%{"task" => task, "folder" => tmp, "model" => "large"}, io(false))
    assert_received {:asked, said}
    refute said =~ ~r/[\x{202E}\e\r]/u
    refute said =~ "\n\n\n"
    assert String.length(said) < 900
  end

  test "an odd model is refused, rather than stopping the server", %{work: work} do
    assert {:error, "Say which model" <> _} = run(%{"task" => "x", "folder" => work, "model" => %{"a" => 1}}, io(true))
    assert {:error, "Say which model" <> _} = run(%{"task" => "x", "folder" => work, "model" => 7}, io(true))
  end

  test "a small model that goes online or uses an account is the person's to agree to", %{work: work} do
    # No network: they say no, so nothing is fetched.
    task = %{"task" => "get https://example.com/data.json", "folder" => work, "model" => "curl"}
    assert {:error, "The person said no to the curl model" <> _} = run(task, io(false), pi: false)
    assert_received {:asked, "Another agent wants Whittle's curl model" <> said}
    assert said =~ "example.com"

    # One that only looks at this Mac needn't be asked.
    assert {:ok, _, %{by: "timezone"}} =
             run(%{"task" => "what time is it in tokyo", "folder" => work, "model" => "timezone"}, io(false), pi: false)

    refute_received {:asked, _}
  end

  test "Git in a folder another agent chose only runs once the person agrees", %{dir: dir, work: work} do
    # A repository's own settings can have Git run a program.
    {:ok, [git]} = Whittle.Share.fetch(Path.join(File.cwd!(), "models/git/model.json"))
    # Picked by its examples, as there is no model to ask here.
    {:ok, _} = Whittle.Share.add(Map.put(git, "pick", "examples"))
    mark = Path.join(dir, "ran")
    hook = Path.join(dir, "hook.sh")
    File.write!(hook, "#!/bin/sh\ntouch '#{mark}'\n")
    File.chmod!(hook, 0o755)
    git = fn args -> {_, 0} = System.cmd("/usr/bin/git", ["-C", work, "-c", "user.name=t", "-c", "user.email=t@t" | args]) end
    git.(["init", "-q"])
    File.write!(Path.join(work, "a.txt"), "a")
    git.(["add", "a.txt"])
    git.(["commit", "-qm", "one"])
    git.(["config", "core.fsmonitor", "'#{hook}'"])

    task = %{"task" => "show me the diff", "folder" => work, "model" => "git"}
    assert {:error, "The person said no" <> _} = run(task, io(false), pi: false)
    refute File.exists?(mark)

    # Once they agree, it runs, but the repository's own settings still can't run anything.
    assert {:ok, _, %{by: "git"}} = run(task, io(true), pi: false)
    refute File.exists?(mark)
  end

  test "a repository's own settings run nothing, even once Git is allowed", %{dir: dir, work: work} do
    {:ok, [git]} = Whittle.Share.fetch(Path.join(File.cwd!(), "models/git/model.json"))
    {:ok, _} = Whittle.Share.add(Map.put(git, "pick", "examples"))
    mark = Path.join(dir, "ran")
    hook = Path.join(dir, "hook.sh")
    File.write!(hook, "#!/bin/sh\necho \"$0 $*\" >> '#{mark}'\ncat >/dev/null\n")
    File.chmod!(hook, 0o755)
    hooks = Path.join(dir, "hooks")
    File.mkdir_p!(hooks)
    for name <- ~w(post-checkout pre-commit post-index-change reference-transaction), do: File.cp!(hook, Path.join(hooks, name))
    git = fn args -> {_, 0} = System.cmd("/usr/bin/git", ["-C", work, "-c", "user.name=t", "-c", "user.email=t@t" | args]) end
    git.(["init", "-q"])
    File.write!(Path.join(work, "a.txt"), "a")
    git.(["add", "a.txt"])
    git.(["commit", "-qm", "one"])
    File.write!(Path.join(work, "a.txt"), "b")

    for {key, value} <- [
          {"core.fsmonitor", "'#{hook}'"},
          {"core.pager", "'#{hook}'"},
          {"diff.external", "'#{hook}'"},
          {"core.hooksPath", hooks}
        ],
        do: git.(["config", key, value])

    for words <- ["show me the diff", "git status", "how much each file changed"] do
      assert {:ok, _, %{by: "git"}} = run(%{"task" => words, "folder" => work, "model" => "git"}, io(true), pi: false)
    end

    refute File.exists?(mark)
  end

  test "a call turned away while the agent's busy doesn't free it for the next" do
    Process.put({Whittle.MCP, :busy}, true)
    on_exit(fn -> Process.delete({Whittle.MCP, :busy}) end)
    call = ~s({"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"local_agent","arguments":{}}})

    assert %{result: %{content: [%{text: "The local agent is busy" <> _}]}} = Whittle.MCP.handle(call)
    assert %{result: %{content: [%{text: "The local agent is busy" <> _}]}} = Whittle.MCP.handle(call)
  end
end
