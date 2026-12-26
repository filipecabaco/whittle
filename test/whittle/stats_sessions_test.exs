defmodule Whittle.StatsSessionsTest do
  # It turns noting on for the whole of Whittle, so it runs alone.
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Stats, TestEnv}
  alias Whittle.Stats.{Query, Report, Store, Timeline}

  setup do
    Process.flag(:trap_exit, true)
    home = TestEnv.home("sessions", models: [])
    Stats.flush()
    Application.put_env(:whittle, :stats, true)
    :persistent_term.erase({Stats, :quiet})

    on_exit(fn ->
      Stats.flush()
      Application.put_env(:whittle, :stats, false)
    end)

    %{db: Stats.file(home)}
  end

  defp model(tokens \\ %{}) do
    usage = %{
      "prompt_tokens" => tokens[:in],
      "completion_tokens" => tokens[:out],
      "prompt_tokens_details" => %{"cached_tokens" => tokens[:had]}
    }

    Stats.large("big", [effort: "low"], fn first ->
      Process.sleep(10)
      first.()
      Process.sleep(10)
      {:ok, %{text: "secret words", usage: usage, timings: nil}}
    end)
  end

  defp tool(name, fun \\ fn -> :ok end), do: Stats.inside("tool", fn _ -> [tool: name, outcome: "completed"] end, fun)
  defp agent(fun), do: Stats.inside("agent", fn _ -> [tool: "task", outcome: "completed"] end, fun)

  test "agents in their own processes are drawn under the request, side by side, with their calls" do
    Stats.session_here("chat-1")

    Stats.request(:acp, "compare a and b", fn ->
      Stats.saw(:handed, why: "two jobs")

      Stats.inside("agents", fn _ -> [model: "big"] end, fn ->
        branch = Stats.branch()

        [fn -> model(%{in: 100, out: 5, had: 0}) end, fn -> tool("web_fetch", fn -> Process.sleep(120) end) end]
        |> Enum.map(&Task.async(fn -> Stats.within(branch, fn -> agent(&1) end) end))
        |> Task.await_many()
        |> Enum.each(fn {_, steps} -> Stats.join(steps) end)
      end)

      model(%{in: 300, out: 20, had: 0})
    end)

    Stats.flush()
    assert %{requests: [r], calls: 2, tools: 1, agents: 2, tokens_in: 400, tokens_out: 25} = Query.session("chat-1")
    assert r.placed

    assert [
             %{label: "agents", depth: 0, calls: 1, tools: 1, n: all},
             %{label: "agent 1", depth: 1, parent: all, last: false, start_ms: at1, ms: ms1},
             %{label: "big", depth: 2, effort: "low", tokens_in: 100, tokens_out: 5, wait_ms: wait},
             %{label: "agent 2", depth: 1, parent: all, last: true, start_ms: at2},
             %{label: "web_fetch", depth: 2, outcome: "completed"},
             %{label: "big", depth: 0, start_ms: answered}
           ] = r.rows

    # At the same time, not one after the other, and the answer after both.
    assert at2 < at1 + ms1
    assert answered >= at2 + 120
    assert wait >= 9
  end

  test "a session is a chat, or one terminal's requests with no long gap, and any request in it finds it", %{db: file} do
    now = System.os_time(:second)
    row = &Map.merge(%{via: :run, text: "x", outcome: "answered", ms: 10}, &1)

    Store.write(
      file,
      [
        {:request, row.(%{at: now - 9_000, terminal: "t", text: "long ago"})},
        {:request, row.(%{at: now - 600, terminal: "t", text: "first"})},
        {:request, row.(%{at: now - 500, terminal: "t", text: "second"})},
        {:request, row.(%{at: now - 400, via: :acp, session: "chat", ref: "aaaaaaaa"})},
        {:request, row.(%{at: now - 390, via: :acp, session: "chat", within: "aaaaaaaa", text: "asked by its tool"})},
        {:request, row.(%{at: now - 300, via: :mcp})},
        {:request, row.(%{at: now - 200, via: :imported})}
      ],
      90
    )

    assert [%{via: "mcp"}, %{id: "chat", asked: 1}, %{title: "first", asked: 2}, %{title: "long ago", asked: 1}] =
             Query.sessions()

    assert %{requests: [%{text: "first"}, %{text: "second"}]} = Query.session("#3")
    assert %{id: "chat"} = Query.session("aaaaaaaa")
    assert %{via: "mcp"} = Query.session(nil)
    assert Query.session("nope") == nil
  end

  test "a long title ends at a word, and says there's more", %{db: file} do
    Store.write(
      file,
      [
        {:request,
         %{at: System.os_time(:second) - 9, via: :run, text: String.duplicate("twelve chars ", 20), outcome: "answered", ms: 1}}
      ],
      90
    )

    assert [%{title: title}] = Query.sessions()
    assert title =~ ~r/ (twelve|chars)…\z/u
    assert String.length(title) <= 121
  end

  test "the same request asked again on its own, as a widget does, is listed once, and pushes nothing off", %{db: file} do
    now = System.os_time(:second)
    row = &{:request, Map.merge(%{via: :run, text: "open PRs", outcome: "answered", ms: 10}, &1)}

    Store.write(
      file,
      [
        row.(%{at: now - 900, via: :acp, session: "chat", text: "hi"}),
        row.(%{at: now - 800, text: ""}),
        row.(%{at: now - 799, text: ""})
      ] ++
        for(i <- 1..60, do: row.(%{at: now - 700 + i, ms: i})) ++
        [row.(%{at: now - 100, text: "battery"}), row.(%{at: now - 90, terminal: "t"})],
      90
    )

    assert [
             %{title: "open PRs", times: 1},
             %{title: "battery", times: 1},
             %{title: "open PRs", times: 60, asked: 1, ms: 60} = widget,
             %{title: "", times: 1},
             %{title: "", times: 1},
             %{id: "chat", times: 1}
           ] = Query.sessions()

    assert Report.sessions([widget]) =~ "asked 60 times"
    assert %{requests: [%{ms: 60}]} = Query.session(widget.id)
  end

  test "a session is called what the person typed, not what an app sent before it, which the model still gets" do
    test = self()
    text = &%{type: "text", text: &1}
    file = %{type: "resource", resource: %{uri: "note.txt", text: "Buy milk"}}
    large = fn work, _ -> tap(:ok, fn _ -> send(test, {:asked, work.message}) end) end

    for {blocks, title} <- [
          {[text.("You are an app. The chat so far: hi"), text.("/large why is the sky blue?")], "why is the sky blue?"},
          {[text.("You are an app."), text.("/large"), file], "Attached: note.txt"},
          {[text.("/large:big hello")], "hello"}
        ] do
      s = Whittle.ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, fn _, _ -> :ok end, large: large)
      say = fn s, m -> Whittle.ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s) end
      s = say.(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      s = say.(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
      assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}
      say.(s, %{id: 2, method: "session/prompt", params: %{sessionId: id, prompt: blocks}})
      assert_receive {:asked, message}, 2_000
      if length(blocks) > 1, do: assert(message =~ "You are an app.")
      assert_receive {:EXIT, _, _}, 2_000
      Stats.flush()
      assert %{title: ^title} = Query.session(id)
    end
  end

  test "what went straight to a large model is in its session, and not counted with what was decided" do
    Stats.session_here("chat-2")

    Stats.request(:acp, "hello", [model: "big", source: :named], fn ->
      Stats.saw(:large, size: "large")
      model()
      # A specialist its tool asks is a request of its own, but not one in the session.
      tool("specialist", fn -> Stats.request(:acp, "time in Oslo", [model: "timezone"], fn -> {:ok, "13:30"} end) end)
    end)

    Stats.flush()

    assert %{total: 1, models: [%{model: "timezone"}], recent: [%{text: "time in Oslo"}]} =
             Query.summary(suggest: fn _ -> nil end)

    assert %{asked: 1, requests: [%{outcome: "large", model: "big", text: "hello", rows: rows}]} = Query.session("chat-2")
    assert ["big", "specialist"] = Enum.map(rows, & &1.label)
  end

  test "time inside a tool isn't counted twice, and waiting for the person is apart" do
    Stats.request(:acp, "do it", [model: "big"], fn ->
      tool("run_command", fn ->
        Stats.span("you", fn _ -> [] end, fn -> Process.sleep(120) end)
        Process.sleep(60)
      end)
    end)

    Stats.flush()
    by = Map.new(Query.stages(), &{&1.stage, &1.ms})
    assert by["waiting for you"] in 115..200
    assert by["tools"] in 55..150
  end

  test "a tool that raises is still noted, and what comes after isn't inside it" do
    Stats.session_here("chat-3")

    Stats.request(:acp, "x", [model: "big"], fn ->
      assert_raise RuntimeError, fn -> tool("bad", fn -> raise "no" end) end
      tool("good")
    end)

    Stats.flush()
    assert %{requests: [%{rows: [%{label: "bad", depth: 0}, %{label: "good", depth: 0}]}]} = Query.session("chat-3")
  end

  test "requests from before starts were kept are drawn in order, and say so", %{db: file} do
    steps = [
      %{kind: "decide", ms: 900},
      %{kind: "large_wait", model: "big", ms: 100},
      %{kind: "large_answer", model: "big", ms: 400}
    ]

    Store.write(file, [{:request, %{via: :acp, text: "old", outcome: "handed", ms: 1_500, steps: steps}}], 90)

    assert %{requests: [%{placed: false, rest_ms: 100, rows: [%{start_ms: 0}, %{start_ms: 900, ms: 500, wait_ms: 100}]}]} =
             s = Query.session(nil)

    assert Report.session(s) =~ "When each step started wasn't kept then"
  end

  describe "what stands out" do
    defp step(kind, at, ms, more \\ %{}) do
      Map.merge(
        %{n: nil, kind: kind, model: "big", size: "large", outcome: nil, error: nil, parent: nil, tool: nil, effort: nil}
        |> Map.merge(%{
          start_ms: at,
          ms: ms,
          tokens_in: nil,
          tokens_out: nil,
          tokens_cached: nil
        }),
        more
      )
    end

    defp hints(ms, steps) do
      steps = steps |> Enum.with_index(1) |> Enum.map(fn {s, n} -> %{s | n: n} end)
      r = Map.put(Timeline.of(%{ms: ms, steps: steps}), :ms, ms)
      for h <- Timeline.hints(r), do: {h.what, h.says}
    end

    test "time before the large model, and loading it" do
      assert [{"before_large", said}] = hints(10_000, [step("think", 0, 4_000), step("large", 4_000, 6_000)])
      assert said == "4.0 s (40%) went before the large model was asked."

      assert [{"loading", "big had to load first: 5.0 s."}] =
               hints(60_000, [step("load", 0, 5_000), step("large", 5_000, 55_000)])

      assert hints(300, [step("large", 100, 200)]) == []
    end

    test "only what was read before counts as read again, not what a tool gave back" do
      first = step("large", 0, 100, %{tokens_in: 9_000, tokens_cached: 0})
      # All of the first was still there, and 6,000 are new.
      assert hints(200, [first, step("large", 100, 100, %{tokens_in: 15_000, tokens_cached: 9_000})]) == []
      assert [{"read_again", said}] = hints(200, [first, step("large", 100, 100, %{tokens_in: 9_500, tokens_cached: 1_000})])
      assert said =~ "8,000 tokens were read a second time"
      # A server that doesn't say isn't guessed at.
      assert hints(200, [first, step("large", 100, 100, %{tokens_in: 9_500})]) == []
    end

    test "a tool called over and over" do
      assert [{"repeated", "read_file was called 5 times" <> _}] =
               hints(500, for(i <- 0..4, do: step("tool", i * 100, 90, %{tool: "read_file"})))
    end
  end

  test "a bar shows where a row is, however short, and never runs over" do
    row = &Map.merge(%{kind: "large", wait_ms: nil}, &1)
    text = fn r, w -> r |> Timeline.bar(1_000, w) |> Enum.map_join(&elem(&1, 0)) end
    assert text.(row.(%{start_ms: 500, ms: 500, wait_ms: 200}), 10) == "     ░░███"
    assert text.(row.(%{start_ms: 1_000, ms: 0}), 10) == "         █"
    assert text.(row.(%{start_ms: 0, ms: 9_999}), 10) == "██████████"
  end

  test "whittle stats sessions and session say it, as text or JSON" do
    assert {:ok, "No sessions yet." <> _} = CLI.command(["stats", "sessions"])
    Stats.session_here("chat-4")
    Stats.request(:acp, "hello", [model: "big"], fn -> model(%{in: 12_345, out: 6, had: 0}) end)
    Stats.flush()

    assert {:ok, said} = CLI.command(["stats", "sessions"])
    assert said =~ ~s(1 request, 1 model call  "hello")
    assert {:ok, said} = CLI.command(["stats", "session"])
    assert said =~ "12,345 in, 6 out, effort low"
    assert {:ok, json} = CLI.command(["stats", "session", "chat-4", "--json"])
    assert %{"requests" => [%{"rows" => [%{"start_ms" => _, "tokens_in" => 12_345}], "hints" => []}]} = JSON.decode!(json)
    refute json =~ "secret words"
    assert {:error, "There's no session like that." <> _} = CLI.command(["stats", "session", "99"])
  end
end
