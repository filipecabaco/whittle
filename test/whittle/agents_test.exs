defmodule Whittle.AgentsTest do
  use ExUnit.Case
  alias Whittle.ACP.{Answer, Together, Tools}
  alias Whittle.Orchestrator
  alias Whittle.Orchestrator.Split

  setup do
    Whittle.TestEnv.home("agents", models: [])
    :ok
  end

  defp says(text), do: fn _, _, _ -> {:ok, %{text: text, calls: []}} end

  describe "splitting" do
    defp look(job, more \\ %{}), do: Map.merge(%{job: job, does: "look", after: false}, more)
    defp listed(jobs), do: JSON.encode!(%{jobs: jobs})

    test "takes 2 to 4 different jobs that only look, and nothing else" do
      two = [look("a"), look("b")]
      assert Split.jobs(listed(two)) == ["a", "b"]
      assert Split.jobs("```json\n#{listed(two)}\n```") == ["a", "b"]
      assert Split.jobs(listed([look("a", %{does: "read"}), look("b")])) == ["a", "b"]
      # What's made of what they find is the large model's.
      assert Split.jobs(listed(two ++ [look("which is best", %{does: "decide", after: true})])) == ["a", "b"]
      assert Split.jobs(listed(two ++ [look("a table of them", %{does: "write", after: true})])) == ["a", "b"]

      for bad <- [
            [],
            [look("one")],
            [look("same"), look("Same ")],
            for(i <- 1..5, do: look("job #{i}")),
            [look("a"), %{job: 2, does: "look", after: false}],
            [look("a"), look(" ")],
            [look("a"), look("b"), look("fix it", %{does: "change", after: true})],
            [look("a"), look("b"), look("a poem", %{does: "write"})],
            [look("a"), look("b"), look("more on a", %{after: true})],
            [look("a"), look("b"), %{job: "c", does: "look"}],
            ["a", "b"]
          ],
          do: assert(Split.jobs(listed(bad)) == [])

      for bad <- ["Sure! a and b", ~s({"jobs": "a, b"}), ~s([1]), nil], do: assert(Split.jobs(bad) == [])
    end

    test "only what the specialists left is split, and nothing when one would change something" do
      test = self()

      chat = fn [_, %{"content" => c}], [], _ ->
        send(test, {:asked, c})
        {:ok, %{text: listed([look("a"), look("b")]), calls: []}}
      end

      request = "what time is it in Lima, and look up the price of tea in China"
      fact = %{request: "what time is it in Lima", kind: :specialist}
      assert Split.of(request, [fact], chat: chat) == ["a", "b"]
      assert_receive {:asked, left}
      assert left =~ "tea" and not (left =~ "Lima")

      assert Split.of(request, [%{fact | kind: :proposal}], chat: chat) == []
      refute_receive {:asked, _}, 10
      assert Split.of("x and y", [], chat: fn _, _, _ -> {:error, "no"} end) == []
    end

    test "it's off until it's turned on, and leaves the other settings" do
      refute Split.on?()
      Orchestrator.set(true)
      {:ok, said} = Split.set(true)
      assert said =~ "split between agents"
      assert Split.on?() and Orchestrator.on?()
      Orchestrator.set(false)
      assert Split.said() =~ "whittle orchestrator on"
    end

    test "scoring says which were wrong" do
      cases = [%{request: "two", jobs: 2}, %{request: "whole", jobs: 0}]
      {:ok, said} = Split.score(cases: cases, chat: says(listed([look("a"), look("b")])))
      assert said =~ "right number of jobs: 1 of 1" and said =~ "should be: 0 of 1" and said =~ "wanted 0, got 2: whole"
      assert length(Split.cases()) > 20
    end

    test "the orchestrator splits only what it hands on, where there are agents" do
      hand = fn _, _, _ -> {:ok, %{text: "", calls: [%{name: "hand_to_large", arguments: %{"task" => "it"}}]}} end
      ctx = [chat: hand, specialists: [], large: [], effort: false, identified: false]
      assert %{kind: :hand, jobs: []} = Orchestrator.run("a and b", ctx)
      o = Orchestrator.run("a and b", [agents: fn "a and b", [] -> ["a", "b"] end] ++ ctx)
      assert %{kind: :hand, jobs: ["a", "b"]} = o
      assert Orchestrator.steps(o) =~ "split it between 2 agents"
      # Splitting that breaks leaves it whole.
      assert %{kind: :hand, jobs: []} = Orchestrator.run("a and b", [agents: fn _, _ -> raise "no" end] ++ ctx)
    end
  end

  # The large model: an agent does as its job says, and the last answer is written from what they found.
  defmodule Model do
    import Plug.Conn

    def start(act) do
      server =
        ExUnit.Callbacks.start_supervised!(
          {Bandit, plug: {__MODULE__, {self(), act}}, port: 0, ip: :loopback, startup_log: false}
        )

      {:ok, {_, port}} = ThousandIsland.listener_info(server)
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "big")
    end

    def init(o), do: o
    def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

    def call(conn, {test, act}) do
      {:ok, body, conn} = read_body(conn)
      asked = JSON.decode!(body)
      send(test, {:large, asked})

      delta =
        case act.(asked["messages"]) do
          {:call, name, args} ->
            %{tool_calls: [%{index: 0, id: "c", type: "function", function: %{name: name, arguments: JSON.encode!(args)}}]}

          text ->
            %{content: text}
        end

      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
      {:ok, conn} = chunk(conn, "data: #{JSON.encode!(%{choices: [%{delta: delta}]})}\n\ndata: [DONE]\n\n")
      conn
    end
  end

  defp given,
    do: %{
      caps: %{"terminal" => true},
      cwd: "/tmp",
      folders: [],
      roots: [],
      known: %{},
      mcp: %{},
      pending: [],
      allowed: MapSet.new(),
      skills: []
    }

  defp call(i, prompt), do: %{id: "agent-#{i}", name: "task", arguments: JSON.encode!(%{prompt: prompt})}

  # Runs `fun` as a turn, with the test as the app: `answer` is given each thing asked of it.
  defp turn(fun, answer) do
    test = self()
    pid = spawn_link(fn -> send(test, {:over, fun.(test)}) end)
    app(pid, answer, [])
  end

  defp app(pid, answer, seen) do
    receive do
      {:over, got} ->
        {got, Enum.reverse(seen)}

      {:call, ^pid, ref, method, params} = m ->
        send(pid, {:client, ref, {:ok, answer.(method, params)}})
        app(pid, answer, [m | seen])

      {tag, ^pid, _} = m when tag in [:update, :allow, :known, :kept, :stop_reason] ->
        app(pid, answer, [m | seen])
    after
      5000 -> flunk("the turn got stuck")
    end
  end

  defp last(messages), do: List.last(messages)

  # Each agent wants to run a command, then says how it went.
  defp runs(messages) do
    case last(messages) do
      %{"role" => "user", "content" => job} -> {:call, "run_command", %{command: "echo #{job}"}}
      %{"role" => "tool", "content" => said} -> "found #{said}"
    end
  end

  defp terminal(yes) do
    fn
      "session/request_permission", _ -> %{"outcome" => %{"outcome" => "selected", "optionId" => yes}}
      "terminal/create", p -> %{"terminalId" => List.last(p.args)}
      "terminal/wait_for_exit", _ -> %{"exitCode" => 0}
      "terminal/output", p -> %{"output" => p.terminalId, "truncated" => false}
      "terminal/release", _ -> %{}
    end
  end

  defp together(calls, at_once, answer) do
    turn(fn main -> Together.run(calls, Tools.new(given(), main), at_once) end, answer)
  end

  defp questions(seen), do: for({:call, _, _, "session/request_permission", p} <- seen, do: p)

  describe "together" do
    test "each job has its own answer, in order, and each asks the person" do
      Model.start(&runs/1)
      {{said, _}, seen} = together([call(1, "a"), call(2, "b"), call(3, "c")], 3, terminal("allow_once"))
      assert ["found echo a" <> _, "found echo b" <> _, "found echo c" <> _] = said
      assert length(questions(seen)) == 3
      # What the app is asked has nothing of Whittle's own in it.
      assert Enum.all?(questions(seen), &(Map.keys(&1) |> Enum.sort() == [:options, :toolCall]))
    end

    test "the person is asked one thing at a time, and always for one is always for all" do
      Model.start(&runs/1)
      {{said, t}, seen} = together([call(1, "a"), call(2, "b"), call(3, "c")], 3, terminal("allow_always"))
      assert length(said) == 3
      assert [_] = questions(seen)
      assert MapSet.member?(t.allowed, "run_command")
      # The turn's own tools are as they were.
      assert "write_file" in t.builtin
    end

    test "a long report is given in full, not as a ref" do
      long = String.duplicate("one fact after another. ", 500)
      Model.start(fn _ -> long end)
      {{said, _}, _} = together([call(1, "a"), call(2, "b")], 2, terminal("allow_once"))
      assert said == [long, long]
    end

    test "a no stops only what it was said to" do
      Model.start(&runs/1)
      {{said, _}, _} = together([call(1, "a"), call(2, "b")], 2, terminal("reject_once"))
      assert Enum.all?(said, &(&1 =~ "The person said no"))
    end

    test "an agent can't write, plan, ask a question or hand a job on" do
      Model.start(fn _ -> "ok" end)
      together([call(1, "a"), call(2, "b")], 2, terminal("allow_once"))
      assert_receive {:large, %{"tools" => tools}}
      names = for t <- tools, do: t["function"]["name"]
      assert "read_file" in names and "web_search" in names
      for no <- ~w(write_file edit_file update_plan question task memory_save), do: refute(no in names)
    end

    test "no more run at once than it's told" do
      now = :counters.new(2, [])

      Model.start(fn _ ->
        :counters.add(now, 1, 1)
        if :counters.get(now, 1) > :counters.get(now, 2), do: :counters.put(now, 2, :counters.get(now, 1))
        Process.sleep(60)
        :counters.sub(now, 1, 1)
        "ok"
      end)

      calls = for i <- 1..4, do: call(i, "job #{i}")
      together(calls, 1, terminal("allow_once"))
      assert :counters.get(now, 2) == 1
      together(calls, 4, terminal("allow_once"))
      assert :counters.get(now, 2) > 1
    end

    test "stopping the turn stops the agents" do
      test = self()

      Model.start(fn _ ->
        send(test, :working)
        Process.sleep(300)
        {:call, "run_command", %{command: "x"}}
      end)

      pid = spawn(fn -> Together.run([call(1, "a"), call(2, "b")], Tools.new(given(), test), 2) end)
      assert_receive :working, 2000
      {:links, links} = Process.info(pid, :links)
      agents = Enum.filter(links, &is_pid/1)
      assert length(agents) == 2
      refs = Enum.map(agents, &Process.monitor/1)
      Process.exit(pid, :kill)
      for ref <- refs, do: assert_receive({:DOWN, ^ref, _, _, _}, 1000)
    end
  end

  describe "uniting" do
    defp work(more), do: Map.merge(%{message: "compare a and b", tools: given(), history: []}, more)

    test "the large model writes one answer from what each found" do
      Model.start(fn messages ->
        if last(messages)["role"] == "tool", do: "Both.", else: "found " <> hd(String.split(last(messages)["content"], "\n"))
      end)

      {_, seen} = turn(fn main -> Answer.large(work(%{jobs: ["look at a", "look at b"]}), main) end, terminal("allow_once"))
      asked = for _ <- 1..3, do: assert_receive({:large, _}) |> elem(1)

      assert %{"messages" => [system, user, %{"tool_calls" => [_, _]}, one, two]} =
               Enum.find(asked, &(length(&1["messages"]) == 5))

      # It's only so for this turn, so it comes with what was asked, and what's above the chat stays the same.
      refute system["content"] =~ "split between agents"
      assert user["content"] =~ ~r/\AThe request was split between agents.*\n\ncompare a and b\z/s
      assert {one["content"], two["content"]} == {"found look at a", "found look at b"}
      assert ["Both."] = for({:update, _, %{sessionUpdate: "agent_message_chunk", content: c}} <- seen, do: c.text)
      titles = for {:update, _, %{sessionUpdate: "tool_call", title: t}} <- seen, do: t
      assert Enum.sort(titles) == ["Task: look at a", "Task: look at b"]
    end

    test "each agent's own calls are noted under it" do
      Whittle.Stats.flush()
      Application.put_env(:whittle, :stats, true)
      :persistent_term.erase({Whittle.Stats, :quiet})

      on_exit(fn ->
        Whittle.Stats.flush()
        Application.put_env(:whittle, :stats, false)
      end)

      Model.start(fn messages -> if length(messages) > 3, do: "Both.", else: runs(messages) end)

      turn(
        fn main ->
          Whittle.Stats.session_here("split")

          Whittle.Stats.request(:acp, "compare a and b", fn ->
            Whittle.Stats.saw(:handed, why: "two jobs")
            Answer.large(work(%{jobs: ["a", "b"]}), main)
          end)
        end,
        terminal("allow_once")
      )

      Whittle.Stats.flush()
      assert %{agents: 2, tools: 2, requests: [%{rows: rows}]} = Whittle.Stats.Query.session("split")

      assert ["agents", "agent 1", "agent 2", _] = for(%{depth: d, label: l} <- rows, d < 2, do: l)
      assert [_, _] = for(%{depth: 2, kind: "tool", label: "run_command", outcome: "completed"} = r <- rows, do: r)
      refute inspect(rows) =~ "echo"
    end

    test "from the message to the answer: handed on, split, looked up and put together" do
      Model.start(fn messages ->
        if last(messages)["role"] == "tool", do: "Both.", else: "found " <> hd(String.split(last(messages)["content"], "\n"))
      end)

      hand = fn _, _, _ -> {:ok, %{text: "", calls: [%{name: "hand_to_large", arguments: %{"task" => "it"}}]}} end
      orchestrator = [chat: hand, specialists: [], large: [], effort: false, identified: false]

      asked = fn more ->
        Orchestrator.set(true)
        big = Map.merge(%{message: "compare a and b", system: nil, tools: given(), history: [], model: nil}, more)

        work = %{
          prompt: [%{"type" => "text", "text" => "compare a and b"}],
          pending: nil,
          task: make_ref(),
          decision: %Whittle.Coordinator.Decision{},
          coordinator: [orchestrator: orchestrator],
          escalate: {&Answer.large/2, big}
        }

        turn(fn main -> Answer.give(work, main) end, terminal("allow_once")) |> elem(1)
      end

      titles = fn seen -> for {:update, _, %{sessionUpdate: "tool_call", title: t}} <- seen, do: t end
      said = fn seen -> for({:update, _, %{sessionUpdate: "agent_message_chunk", content: c}} <- seen, do: c.text) end

      # The medium model's answer is given in place of its server's.
      Application.put_env(:whittle, :split_chat, says(listed([look("look at a"), look("look at b")])))
      on_exit(fn -> Application.delete_env(:whittle, :split_chat) end)

      # Off, so it's as it was.
      refute "Orchestrator: split it between 2 agents" in titles.(asked.(%{}))
      Split.set(true)
      seen = asked.(%{})
      assert "Orchestrator: split it between 2 agents" in titles.(seen) and "Task: look at a" in titles.(seen)
      assert said.(seen) == ["Both."]
      # Not partway through a chat, one handed over, with a file, nor without tools.
      for more <- [
            %{history: [%{role: "user", content: "hi"}]},
            %{earlier: "Said before: hi"},
            %{tools: nil},
            %{message: "compare a and b\n\nAttached a.txt"}
          ],
          do: refute("Orchestrator: split it between 2 agents" in titles.(asked.(more)))
    end

    # Two large models: "big", which writes, and "quick", which answers several at once.
    defp two do
      test = self()

      for name <- ["big", "quick"] do
        plug = fn conn, _ ->
          if conn.path_info == ["v1", "models"] do
            Plug.Conn.send_resp(conn, 200, ~s({"data":[]}))
          else
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            asked = JSON.decode!(body)
            send(test, {name, asked})
            said = if last(asked["messages"])["role"] == "tool", do: "Both.", else: "found it"
            chunk = JSON.encode!(%{choices: [%{delta: %{content: said}}]})

            conn
            |> Plug.Conn.put_resp_content_type("text/event-stream")
            |> Plug.Conn.send_resp(200, "data: #{chunk}\n\ndata: [DONE]\n\n")
          end
        end

        server = start_supervised!({Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false}, id: name)
        {:ok, {_, port}} = ThousandIsland.listener_info(server)
        {:ok, _} = Whittle.Teacher.add(name, "openai", at: "http://127.0.0.1:#{port}/v1", model: name)
      end

      Application.put_env(:whittle, :at_once, %{"quick" => 4})
      on_exit(fn -> Application.delete_env(:whittle, :at_once) end)
    end

    test "another model's agents look things up when that answers several at once, and the first still writes" do
      two()
      assert Whittle.Teacher.helper("big") == "quick"
      # One that answers several at once itself needs none.
      assert Whittle.Teacher.helper("quick") == nil

      jobs = %{jobs: ["look at a", "look at b"], model: "big"}
      turn(fn main -> Answer.large(work(Map.put(jobs, :helped, true)), main) end, terminal("allow_once"))
      assert_receive {"quick", _}
      assert_receive {"quick", _}
      assert_receive {"big", %{"messages" => messages}}
      assert Enum.count(messages, &(&1["role"] == "tool" and &1["content"] == "found it")) == 2
      refute_receive {_, _}, 20

      # A model someone named does it all.
      turn(fn main -> Answer.large(work(jobs), main) end, terminal("allow_once"))
      for _ <- 1..3, do: assert_receive({"big", _})
      refute_receive {"quick", _}, 20
    end

    test "when the other model can't be readied, the first one's agents do it" do
      two()
      :ok = stop_supervised("quick")
      work = work(%{jobs: ["look at a", "look at b"], model: "big", helped: true})
      {_, seen} = turn(fn main -> Answer.large(work, main) end, terminal("allow_once"))
      for _ <- 1..3, do: assert_receive({"big", _})
      assert ["Both."] = for({:update, _, %{sessionUpdate: "agent_message_chunk", content: c}} <- seen, do: c.text)
    end

    test "with no tools, or not split, one large model does it all" do
      Model.start(fn _ -> "Done." end)
      turn(fn main -> Answer.large(work(%{jobs: ["a", "b"], tools: nil}), main) end, terminal("allow_once"))
      assert_receive {:large, %{"messages" => [_, _]}}
      refute_receive {:large, _}, 50
      turn(fn main -> Answer.large(work(%{}), main) end, terminal("allow_once"))
      assert_receive {:large, %{"messages" => [system, _]}}
      refute system["content"] =~ "split between agents"
    end
  end
end
