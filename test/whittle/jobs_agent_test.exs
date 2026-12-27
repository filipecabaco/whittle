defmodule Whittle.JobsAgentTest do
  use ExUnit.Case
  alias Whittle.{ACP, Jobs, Teacher}
  alias Whittle.Jobs.{Agent, Command, Runs}

  setup do
    home = Whittle.TestEnv.home("jobs agent")
    Whittle.TestEnv.put(%{"WHITTLE_AGENTS" => Path.join(home, "agents")})
    dir = Path.join(System.tmp_dir!(), "job folder #{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: ACP.Folders.real(dir)}
  end

  defp big do
    {:ok, _} = Teacher.add("big", "openai", at: "http://127.0.0.1:9/v1", model: "big")
    :ok
  end

  # A large model that makes these calls, sends the test what each gave, and says `answer`.
  defp model(calls, answer \\ "Done.") do
    test = self()

    fn work, main ->
      tools = ACP.Tools.new(Map.merge(work.tools, %{model: nil, task: nil}), main)
      send(test, {:offered, tools.builtin})

      for {name, args} <- calls do
        {said, _} = ACP.Tools.run(%{id: "1", name: name, arguments: JSON.encode!(args)}, tools)
        send(test, {:said, name, said})
      end

      send(main, {:kept, self(), [%{role: "assistant", content: answer}]})
    end
  end

  defp launchd(program, args) do
    send(self(), {Path.basename(program), args})
    if program == "/usr/bin/id", do: {"501\n", 0}, else: {"", 0}
  end

  describe "with nobody there" do
    setup do: big()

    @tag :macos
    test "it reads its folder, and what would change something is refused and noted", %{dir: dir} do
      File.write!(Path.join(dir, "a.txt"), "oak")

      done =
        Agent.run(
          %{"what" => "look", "folder" => dir},
          model([
            {"read_file", %{path: Path.join(dir, "a.txt")}},
            {"run_command", %{command: "cat a.txt | tr a-z A-Z"}},
            {"write_file", %{path: Path.join(dir, "b.txt"), content: "x"}},
            {"edit_file", %{path: Path.join(dir, "a.txt"), old_text: "oak", new_text: "elm"}},
            {"run_command", %{command: "rm a.txt"}},
            {"memory_save", %{text: "x"}},
            {"web_search", %{query: "x"}}
          ])
        )

      assert %{ok: true, said: "Done.", by: "big"} = done
      assert_received {:said, "read_file", "oak"}
      assert_received {:said, "run_command", "OAK" <> _}
      assert_received {:said, "write_file", "Refused: a scheduled job only looks." <> _}
      assert_received {:said, "web_search", "There's no tool" <> _}
      assert File.ls!(dir) == ["a.txt"]
      assert File.read!(Path.join(dir, "a.txt")) == "oak"
      assert [write, edit, rm, save] = done.refused
      assert write["what"] =~ "Write"
      assert edit["what"] =~ "Edit"
      assert rm["what"] == "Run rm a.txt"
      assert save["what"] =~ "Remember"
    end

    # None of these is a command that Whittle would ask about: the sandbox is what stops them.
    @tag :macos
    test "a command can't write, go online, read elsewhere or reach other programs", %{dir: dir} do
      outside = dir <> " outside"
      File.mkdir_p!(outside)
      on_exit(fn -> File.rm_rf!(outside) end)
      File.write!(Path.join(outside, "secret"), "hidden words")
      File.write!(Path.join(dir, "s.sh"), "/bin/launchctl list; /usr/bin/open -h; kill -0 #{System.pid()} && echo reached")

      {:ok, listener} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
      {:ok, port} = :inet.port(listener)

      Agent.run(
        %{"what" => "look", "folder" => dir},
        model([
          {"run_command", %{command: "touch made"}},
          {"run_command", %{command: "cat '#{outside}/secret'"}},
          {"run_command", %{command: "/usr/bin/nc -z -w 1 127.0.0.1 #{port} && echo connected"}},
          {"run_command", %{command: "sh s.sh"}},
          {"run_command", %{command: ~s(echo "$HOME $WHITTLE_HOME")}}
        ])
      )

      said = for _ <- 1..5, do: assert_received({:said, _, _}) |> elem(2)
      assert [touch, cat, nc, script, env] = said
      assert touch =~ "not permitted"
      assert cat =~ "not permitted" and not (cat =~ "hidden")
      refute nc =~ "connected"
      refute script =~ "reached"
      assert script |> String.split("not permitted") |> length() >= 4
      assert env =~ "whittle-job-"
      refute env =~ System.user_home!()
      assert Enum.sort(File.ls!(dir)) == ["s.sh"]
    end

    test "one that goes online has no files, commands, memories or accounts" do
      assert %{ok: true} =
               Agent.run(%{"what" => "look"}, model([{"run_command", %{command: "ls"}}, {"read_file", %{path: "/etc/hosts"}}]))

      assert_received {:offered, offered}
      assert Enum.sort(offered) == ~w(calculate expand task update_plan web_fetch web_search)
      assert_received {:said, "run_command", "There's no tool" <> _}
      assert_received {:said, "read_file", "There's no tool" <> _}
    end

    test "it's given what it said last time, and told when that's not all of it" do
      :ok = big()
      job = %{"id" => "abc123", "kind" => "ask", "what" => "what's new in sqlite"}
      test = self()

      large = fn work, main ->
        send(test, {:asked, work.message})
        send(main, {:kept, self(), [%{role: "assistant", content: "3.52 is out."}]})
      end

      assert %{ok: true} = Agent.run(job, large)
      assert_received {:asked, "what's new in sqlite"}

      Runs.finish(Runs.start(job), %{ok: true, said: "3.51 is out."})
      Runs.finish(Runs.start(job), %{ok: false, said: "It broke."})
      Runs.start(job)
      Agent.run(job, large)
      assert_received {:asked, asked}
      assert asked =~ "what's new in sqlite\n\nFor comparison"
      assert asked =~ "3.51 is out."
      refute asked =~ "It broke."

      Runs.finish(Runs.start(job), %{ok: true, said: String.duplicate("a", 6_010)})
      Agent.run(job, large)
      assert_received {:asked, asked}
      assert asked =~ "[10 more characters of it aren't shown here]"
    end

    test "an answer that stopped, broke or took too long isn't one" do
      stopped = fn _, main ->
        send(main, {:kept, self(), [%{role: "assistant", content: "Half"}]})

        send(
          main,
          {:update, self(),
           %{sessionUpdate: "agent_message_chunk", content: %{type: "text", text: "Half. Stopped at its limit."}}}
        )

        send(main, {:stop_reason, self(), "max_tokens"})
      end

      assert %{ok: false, said: "Half. Stopped at its limit."} = Agent.run(%{"what" => "x"}, stopped)

      assert %{ok: false, said: "It was stopped after" <> _} =
               Agent.run(%{"what" => "x"}, fn _, _ -> Process.sleep(:infinity) end, 50)

      assert %{ok: false, said: "Something went wrong" <> _} = Agent.run(%{"what" => "x"}, fn _, _ -> exit(:shutdown) end)
      assert %{ok: false, said: "The large model gave no answer."} = Agent.run(%{"what" => "x"}, fn _, _ -> :ok end)
    end

    test "the folder is a project's own, never the home folder or where keys are", %{dir: dir} do
      assert {:ok, ^dir} = Agent.place(dir)

      for no <- ["/", System.user_home!(), Path.expand("~/Library"), dir <> "/none", "docs"],
          do: assert({:error, _} = Agent.place(no))
    end
  end

  test "what no small model looks up is for the large one, if there is one", %{dir: dir} do
    ask = &Jobs.draft(&1, fn a, b -> launchd(a, b) end)
    at = %{"when" => "every day at 9"}
    assert {:error, "That needs a large model" <> _} = ask.(Map.put(at, "what", "tell a joke"))
    assert {:ok, %{"kind" => "look"}, _} = ask.(Map.put(at, "what", "what time is it in tokyo"))
    big()
    assert {:ok, %{"kind" => "ask"} = job, shown} = ask.(Map.put(at, "what", "tell a joke"))
    refute is_map_key(job, "folder")
    assert shown =~ "It can look online, but not read your files or change anything."

    assert {:ok, %{"kind" => "ask", "folder" => ^dir}, shown} =
             ask.(Map.merge(at, %{"what" => "say what changed", "folder" => dir}))

    assert shown =~ "It can read #{dir}, but not go online or change anything."
    assert {:ok, %{"kind" => "remind"}, _} = ask.(Map.merge(at, %{"what" => "stretch", "kind" => "remind"}))

    for no <- ["", "every blue moon", "every day at 9 or 10"],
        do: assert({:error, _} = ask.(%{"when" => no, "what" => "tell a joke"}))
  end

  test "a job is paused, set going again, changed and cancelled" do
    run = &launchd/2
    {:ok, job, _} = Jobs.draft(%{"when" => "every day at 9", "what" => "stretch", "kind" => "remind"})
    {:ok, %{"id" => id}} = Jobs.set(job, run)
    plist = Path.join(System.get_env("WHITTLE_AGENTS"), "whittle.job.#{id}.plist")
    assert File.exists?(plist)
    assert [%{"next" => "20" <> _, "latest" => nil, "does" => "Remind you: stretch" <> _}] = Jobs.list()

    assert {:ok, "Paused" <> _} = Jobs.pause(id, run)
    refute File.exists?(plist)
    assert [%{"next" => nil, "paused" => true}] = Jobs.list()
    assert {:error, _} = Jobs.pause(id, run)
    assert {:ok, "Going again" <> _} = Jobs.resume(id, run)
    assert File.exists?(plist)

    assert {:ok, new, shown} = Jobs.redraft(id, %{"when" => "every friday at 16:00"})
    assert shown =~ "stretch" and shown =~ "every friday at 16:00"
    assert Jobs.get(id)["when"]["says"] =~ "every day"

    # One the Mac won't have leaves the old one as it was.
    no = fn
      "/usr/bin/id", _ -> {"501", 0}
      _, ["bootout" | _] -> {"", 0}
      _, _ -> {"no", 5}
    end

    assert {:error, _} = Jobs.replace(new, no)
    assert Jobs.get(id)["when"]["says"] =~ "every day"
    assert {:ok, _} = Jobs.replace(new, run)
    assert Jobs.get(id)["when"]["says"] =~ "every friday"
    assert File.read!(plist) =~ "<key>Weekday</key><integer>5</integer>"
    assert {:ok, "Cancelled" <> _} = Jobs.cancel(id, run)
    assert Jobs.all() == []
    assert {:error, "There's no job" <> _} = Jobs.cancel(id, run)
  end

  test "one that was for a time that has passed isn't set going again" do
    {:ok, job, _} = Jobs.draft(%{"when" => "in 20 minutes", "what" => "stretch", "kind" => "remind"})
    {:ok, %{"id" => id}} = Jobs.set(job, &launchd/2)
    Jobs.pause(id, &launchd/2)
    later = NaiveDateTime.add(NaiveDateTime.local_now(), 1, :hour)
    assert {:error, "That time has passed."} = Jobs.resume(id, &launchd/2, later)
    assert Jobs.get(id)["paused"]
  end

  test "each run is kept whole, and the notification says when there's more" do
    long = Enum.map_join(1..80, " ", &"word#{&1}")
    job = %{"id" => "ab12", "kind" => "ask", "what" => "count", "when" => %{}}
    large = fn _ -> %{ok: true, said: long, refused: [%{"what" => "Run rm x", "why" => "no"}], by: "big"} end
    run = Jobs.now(job, large: large)
    assert %{"state" => "done", "said" => ^long, "ms" => _} = run
    # Whoever did it by hand has the answer.
    refute_received {"osascript", _}
    assert {"count", text} = Jobs.notice(run)
    assert String.length(text) <= 220
    assert text =~ "(1 refused) All of it: whittle jobs show ab12"
    assert Runs.get("ab12") == run
    assert Runs.get(run["id"]) == run
    assert {:ok, shown} = Command.run(["show", "ab12"], nil)
    assert shown =~ long and shown =~ "Run rm x"
    assert Runs.get("../auto") == nil

    assert %{"state" => "failed", "said" => "Something went wrong: oh"} = Jobs.now(job, large: fn _ -> raise "oh" end)
    assert [%{"state" => "failed"}, %{"state" => "done"}] = Runs.all("ab12")
  end

  test "runs that start at the same moment are each kept, in order" do
    job = %{"id" => "ab12", "kind" => "remind", "what" => "x", "when" => %{}}
    for n <- 1..20, do: Runs.finish(Runs.start(job), %{ok: true, said: "#{n}"})
    assert Enum.map(Runs.all("ab12"), & &1["said"]) == Enum.map(20..1//-1, &to_string/1)
  end

  test "the latest 50 runs are kept, and one cut off says so" do
    job = %{"id" => "ab12", "kind" => "remind", "what" => "x", "when" => %{}}

    for _ <- 1..52 do
      Process.sleep(2)
      Runs.finish(Runs.start(job), %{ok: true, said: "x"})
    end

    assert length(Runs.all("ab12")) == 50
    dir = Path.join(Whittle.Models.home(), "jobs")
    run = Runs.start(job)
    file = Path.join(dir, run["id"] <> ".json")
    assert %{"state" => "running"} = Runs.get(run["id"])
    assert Bitwise.band(File.stat!(file).mode, 0o077) == 0
    Whittle.Models.write_json(file, %{run | "pid" => "999999"})
    assert %{"state" => "failed", "said" => "It stopped before" <> _} = Runs.get(run["id"])
  end

  test "an app that listens shows the notification, not Whittle" do
    {:ok, job, _} = Jobs.draft(%{"when" => "every day at 9", "what" => "stretch", "kind" => "remind"})
    {:ok, %{"id" => job}} = Jobs.set(job, &launchd/2)
    test = self()
    Jobs.run(job, &launchd/2)
    assert_received {"osascript", _}
    refute Runs.heard?()
    app = spawn_link(fn -> Runs.watch(&send(test, {:heard, &1}), 20) end)
    Process.sleep(100)
    assert Runs.heard?()
    Jobs.run(job, &launchd/2)
    %{"id" => id} = Runs.get(job)
    refute_received {"osascript", _}
    assert_receive {:heard, %{"id" => ^id, "said" => "stretch", "timed" => true} = run}, 1000
    refute_receive {:heard, _}, 100
    assert %{"notice" => %{"title" => "Reminder", "text" => "stretch"}} = Command.noticed(run)
    Process.unlink(app)
    Process.exit(app, :kill)
  end

  test "listening ends when the app does" do
    assert ExUnit.CaptureIO.capture_io("", fn -> assert {:ok, ""} = Command.run(["watch"], nil) end) == ""
  end

  # launchd is never asked here: nobody says yes.
  test "another agent can list jobs, but not set one without the person" do
    call = fn name, args ->
      %{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}}
      |> JSON.encode!()
      |> Whittle.MCP.handle(fn _ -> flunk("No model is asked.") end)
      |> Map.fetch!(:result)
    end

    args = %{when: "every day at 9", what: "stretch", kind: "remind"}
    assert %{isError: true, content: [%{text: "The person didn't agree" <> _}]} = call.("job_set", args)

    assert %{isError: true, content: [%{text: "That's 1501 characters" <> _}]} =
             call.("job_set", %{args | what: String.duplicate("a", 1501)})

    assert %{content: [%{text: "Nothing is scheduled" <> _}]} = call.("jobs", %{})
    assert Jobs.all() == []

    # Nor the large model in an app, which is asked with all it does.
    test = self()

    app =
      spawn_link(fn ->
        receive do
          {:call, pid, ref, "session/request_permission", p} ->
            send(test, {:asked, p})
            send(pid, {:client, ref, {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => "reject_once"}}}})
        end
      end)

    given = %{
      caps: %{"terminal" => true},
      cwd: "/tmp",
      folders: ["/tmp"],
      roots: [],
      allowed: MapSet.new(),
      auto: false,
      mcp: %{},
      pending: []
    }

    tools = ACP.Tools.new(given, app)
    call = %{id: "1", name: "job_set", arguments: JSON.encode!(args)}
    assert {"The person said no.", _} = ACP.Tools.run(call, tools)
    assert_received {:asked, %{toolCall: %{content: [%{content: %{text: "Remind you: stretch\nAgain and again" <> _}}]}}}
    assert Jobs.all() == []
  end

  test "a job is only set once it's agreed to" do
    add = ["add", "every day at 9", "stretch", "--remind"]
    assert {:error, said} = Command.run(add, nil)
    assert said =~ "Nothing is set yet"
    assert {:ok, "Nothing was set."} = Command.run(add, fn _ -> false end)
    assert {:ok, json} = Command.run(add ++ ["--json"], nil)
    assert %{"agreed" => false, "job" => %{"kind" => "remind"}} = JSON.decode!(json)
    assert Jobs.all() == []
    assert {:error, _} = Command.run(add ++ ["--ask"], nil)
    assert {:error, "whittle jobs doesn't take --wat" <> _} = Command.run(["--wat"], nil)
    assert {:ok, "[]"} = Command.run(["--json"], nil)
  end
end
