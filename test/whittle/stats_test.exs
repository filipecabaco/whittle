defmodule Whittle.StatsTest do
  # It turns noting on for the whole of Whittle, so it runs alone.
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Exqlite.Sqlite3
  alias Whittle.{CLI, Coordinator, Orchestrator, Stats, TestEnv}
  alias Whittle.Coordinator.Result
  alias Whittle.Stats.{Query, Report, Store, Writer}

  setup do
    home = TestEnv.home("stats", models: ["timezone"])
    Stats.flush()
    Application.put_env(:whittle, :stats, true)
    # Any command but those that answer quiets the Whittle it runs in; tests run many.
    :persistent_term.erase({Stats, :quiet})

    on_exit(fn ->
      Stats.flush()
      Application.put_env(:whittle, :stats, false)
    end)

    %{home: home, db: Stats.file(home)}
  end

  defp rows(file, sql, args \\ []), do: Store.open(file, &Store.all(&1, sql, args))

  defp count(file, table), do: hd(hd(rows(file, "select count(*) from #{table}")))

  # A finished request, as an entry would note it.
  defp noted(text, outcome, more \\ []) do
    Stats.request(Keyword.get(more, :via, :run), text, [outcome: fn _ -> Map.new([outcome: outcome] ++ more) end], fn -> :ok end)
  end

  ## The file

  test "it's made only for you, with every table, and opened again as it is", %{db: file} do
    assert rows(file, "pragma user_version") == [[Store.latest()]]
    assert File.stat!(file).mode |> Bitwise.band(0o777) == 0o600

    tables = for [t] <- rows(file, "select name from sqlite_master where type = 'table' order by name"), do: t
    assert tables == ~w(engines feedback meta requests steps trainings)

    # Again, it's left as it is.
    assert rows(file, "pragma user_version") == [[Store.latest()]]
    assert rows(file, "pragma journal_mode") == [["delete"]]
  end

  test "a file from before any tables is brought up to date", %{db: file} do
    File.mkdir_p!(Path.dirname(file))
    {:ok, db} = Sqlite3.open(file)
    :ok = Sqlite3.execute(db, "create table other (x integer)")
    Sqlite3.close(db)

    assert count(file, "requests") == 0
    assert rows(file, "pragma user_version") == [[Store.latest()]]
    assert rows(file, "select count(*) from other") == [[0]]
  end

  ## Requests

  test "coordinator answers are noted with their steps, and keys are hidden", %{db: file} do
    jq = %{"name" => "jq", "kind" => "text", "size" => "tiny", "harness" => %{"check" => ["json"]}}

    ctx = [
      entry: :acp,
      sort: fn _ -> "jq" end,
      claim: fn _ -> nil end,
      words: fn _ -> nil end,
      learned: [],
      find: fn _ -> {:ok, jq} end,
      small: fn _, _, _ -> {:wrong, "not json", %{size: "tiny"}} end,
      medium: fn _, _, _ -> {:ok, "[1]", %{size: "medium", verified: true}} end
    ]

    asked = "names over 30, deploy with ghp_abcdefghijklmnopqrstuvwxyz0123"
    assert {:ok, %Result{by: "jq", size: "medium"}} = Coordinator.answer(asked, ctx)
    Stats.flush()

    assert [[id, "acp", "jq", "medium", "sort", "answered", 1, text]] =
             rows(file, "select id, via, model, size, source, outcome, verified, text from requests")

    refute text =~ "ghp_"
    assert text =~ "names over 30"

    assert rows(file, "select n, kind, model, size, outcome, checked, error from steps where request_id = ?", [id]) == [
             [1, "try", "jq", "tiny", "wrong", 0, "not json"],
             [2, "try", "jq", "medium", "passed", 1, nil]
           ]
  end

  test "nothing's noted when a request ends with no small model, or when it's a step of another", %{db: file} do
    ctx = [
      entry: :mcp,
      sort: fn _ -> nil end,
      claim: fn _ -> nil end,
      words: fn _ -> nil end,
      learned: []
    ]

    assert {:escalate, [], _} = Coordinator.answer("write me a poem", ctx)
    assert {:escalate, [], _} = Coordinator.answer("write me another", [stats: false] ++ ctx)
    Stats.flush()
    assert rows(file, "select via, model, outcome from requests") == [["mcp", nil, "missed"]]
  end

  test "what the orchestrator does is one request, its specialists its steps", %{db: file} do
    chat = fn
      [_, _], _, _ -> {:ok, %{text: "", calls: [%{name: "timezone", arguments: %{"request" => "time in Helsinki"}}]}}
      _, _, _ -> {:ok, %{text: "It's 13:30.", calls: []}}
    end

    answer = fn _, ctx ->
      # Each specialist is asked as a step, not noted as a request of its own.
      assert ctx[:stats] == false
      {:ok, %Result{text: "It's 13:30 in Helsinki.", by: "timezone", size: "none", verified: true}}
    end

    specialists = [
      %{
        tool: "timezone",
        model: "timezone",
        spec: %{name: "timezone", description: "time", inputSchema: %{type: "object", properties: %{request: %{type: "string"}}}}
      }
    ]

    o = Orchestrator.run("what time is it in Helsinki", entry: :run, chat: chat, answer: answer, specialists: specialists)
    assert o.kind == :answer
    Stats.flush()

    assert [[id, "run", "orchestrator", "medium", outcome]] = rows(file, "select id, via, model, size, outcome from requests")
    assert outcome in ["answered", "composed"]

    assert [["specialist", "timezone", "passed", 1] | _] =
             rows(file, "select kind, model, outcome, checked from steps where request_id = ? order by n", [id])
  end

  test "an entry's request holds what was decided and what answered it, once", %{db: file} do
    jq = %{"name" => "jq", "kind" => "text", "size" => "tiny", "harness" => %{"check" => ["json"]}}

    ctx = [
      sort: fn _ -> "jq" end,
      claim: fn _ -> nil end,
      words: fn _ -> nil end,
      learned: [],
      find: fn _ -> {:ok, jq} end,
      small: fn _, _, _ -> {:ok, "[1]", %{size: "tiny", verified: true}} end
    ]

    Stats.request(:acp, "names over 30", [], fn ->
      d = Coordinator.decide("names over 30", ctx)
      {:ok, _} = Coordinator.answer("names over 30", [entry: :acp, decision: d] ++ ctx)
      # Once it's answered, another answer in the same process is a request of its own.
      {:ok, _} = Coordinator.answer("more names", [entry: :acp] ++ ctx)
    end)

    Stats.flush()

    assert rows(file, "select via, text, model, source, outcome from requests order by id") == [
             ["acp", "more names", "jq", "sort", "answered"],
             ["acp", "names over 30", "jq", "sort", "answered"]
           ]
  end

  test "a chat handed over to Whittle notes only what was asked", %{db: file} do
    handoff =
      "You're taking over this chat from Claude (personal). The conversation so far:\n\nUser: what's the weather in lisbon?\n\nAgent: Sunny."

    prompt = [%{"type" => "text", "text" => handoff}, %{"type" => "text", "text" => "what time is it in sf?"}]
    Whittle.ACP.Answer.give(%{prompt: prompt, pending: nil, cwd: "/tmp", task: make_ref()}, self())
    Stats.flush()

    assert rows(file, "select via, text, model, outcome from requests") == [
             ["acp", "what time is it in sf?", "timezone", "answered"]
           ]
  end

  test "the entry says what happened when nothing else did", %{db: file} do
    Stats.request(:acp, "write a poem", [], fn ->
      Stats.saw(:decision, %Coordinator.Decision{model: nil, needs: "large", source: :none})
      Stats.saw(:handed, why: "No small model takes it.")
    end)

    Stats.request(:run, "what's this", [], fn -> {:error, "No small model is right for this."} end)
    Stats.request(:run, "x", [model: "timezone"], fn -> {:error, "it broke"} end)
    Stats.request(:run, "y", [model: "timezone"], fn -> {:ok, "fine"} end)
    # A /v1 request nothing was decided of was only passed on.
    Stats.request(:v1, "agent traffic", [only_seen: true, outcome: fn _ -> %{outcome: "handed", force: true} end], fn -> :pass end)

    assert_raise RuntimeError, fn -> Stats.request(:mcp, "z", [], fn -> raise "boom" end) end
    Stats.flush()

    assert rows(file, "select via, text, model, outcome from requests order by id") == [
             ["acp", "write a poem", nil, "handed"],
             ["run", "what's this", nil, "missed"],
             ["run", "x", "timezone", "failed"],
             ["run", "y", "timezone", "answered"],
             ["mcp", "z", nil, "failed"]
           ]
  end

  test "whittle run notes how the model was chosen: named only with --model", %{db: file} do
    TestEnv.models(["jq"])
    data = Path.join(System.tmp_dir!(), "stats source #{System.unique_integer([:positive])}.json")
    File.write!(data, ~s([{"name": "Ana", "age": 30}]))
    on_exit(fn -> File.rm(data) end)

    capture_io(:stderr, fn ->
      assert {:ok, _} = CLI.command(["run", "what time is it in Helsinki"])
      assert {:ok, _} = CLI.command(["run", "--model", "timezone", "what time is it in Lisbon"])
      CLI.command(["run", "how many", "--file", data])
    end)

    Stats.flush()

    assert rows(file, "select model, source from requests order by id") == [
             ["timezone", "rule"],
             ["timezone", "named"],
             ["jq", "rule"]
           ]
  end

  test "a failing file never breaks whittle run, and what couldn't be written is counted", %{db: file} do
    # A folder where the file should be: it can't be opened.
    File.mkdir_p!(Path.join(file, "in the way"))
    before = Stats.dropped()

    assert {:ok, said} = CLI.command(["run", "what time is it in Helsinki"])
    assert said =~ "Helsinki"
    Stats.flush()
    assert Stats.dropped() == before + 1

    # And whittle run notes it, once it can.
    File.chmod!(file, 0o700)
    File.rm_rf!(file)
    assert {:ok, _} = CLI.command(["run", "what time is it in Helsinki"])
    Stats.flush()
    assert [["run", "timezone", "answered", ms]] = rows(file, "select via, model, outcome, ms from requests")
    assert is_integer(ms)
  end

  test "writes never wait on the file", %{db: file} do
    Store.open(file, fn _ -> :ok end)
    # Another Whittle holds it for writing.
    {:ok, db} = Sqlite3.open(file)
    :ok = Sqlite3.execute(db, "begin immediate")

    {us, _} = :timer.tc(fn -> for i <- 1..50, do: noted("request #{i}", "answered", model: "timezone") end)
    assert us < 200_000

    :ok = Sqlite3.execute(db, "commit")
    Sqlite3.close(db)
    Stats.flush()
    assert count(file, "requests") == 50
  end

  ## Several at once

  test "several processes write at once, and nothing's lost", %{db: file} do
    Store.open(file, fn _ -> :ok end)

    1..12
    |> Task.async_stream(
      fn n ->
        items = for i <- 1..10, do: {:request, %{via: "run", text: "#{n}-#{i}", outcome: "answered", steps: [%{kind: "try"}]}}
        Store.write(file, items, 90)
      end,
      max_concurrency: 12,
      timeout: 30_000
    )
    |> Stream.run()

    assert count(file, "requests") == 120
    assert count(file, "steps") == 120
  end

  test "several Whittles, each its own program, write at once", %{home: home, db: file} do
    elixir = System.find_executable("elixir")
    if elixir == nil, do: flunk("elixir isn't on the PATH")
    Store.open(file, fn _ -> :ok end)
    paths = for app <- [:whittle, :exqlite, :elixir_make], dir = :code.lib_dir(app), is_list(dir), do: Path.join(dir, "ebin")

    script = """
    Application.put_env(:whittle, :stats, true)
    for i <- 1..40, do: Whittle.Stats.request(:mcp, "other \#{i}", [model: "timezone"], fn -> {:ok, "x"} end)
    Whittle.Stats.engine(:start, model: "m", kind: "mlx", port: 9000, load_ms: 10)
    :ok = Whittle.Stats.flush(20_000)
    IO.puts(Whittle.Stats.dropped())
    """

    env = [{"WHITTLE_HOME", home}]

    tasks =
      for _ <- 1..3,
          do:
            Task.async(fn ->
              System.cmd(elixir, Enum.flat_map(paths, &["-pa", &1]) ++ ["-e", script], env: env, stderr_to_stdout: true)
            end)

    # And this one, meanwhile.
    for i <- 1..40, do: noted("here #{i}", "answered", model: "timezone")
    Stats.flush()

    for t <- tasks, do: assert({"0\n", 0} = Task.await(t, 60_000))
    assert count(file, "requests") == 160
    assert rows(file, "select count(*) from requests where via = 'mcp'") == [[120]]
  end

  ## Settings

  test "off keeps nothing, and on starts again", %{db: file} do
    assert Stats.on?()
    assert {:ok, said} = CLI.command(["stats", "off"])
    assert said =~ "keeps nothing more"
    noted("hidden", "answered", model: "timezone")
    Stats.engine(:start, model: "m", kind: "mlx", port: 8091)
    Stats.flush()
    assert count(file, "requests") == 0
    assert count(file, "engines") == 0
    assert {:error, _} = Stats.feedback(nil, true)

    assert {:ok, _} = CLI.command(["stats", "on"])
    noted("seen", "answered", model: "timezone")
    Stats.flush()
    assert rows(file, "select text from requests") == [["seen"]]
  end

  test "what's older than it keeps is dropped, and forget wipes it all", %{db: file} do
    old = System.os_time(:second) - 100 * 86_400
    recent = System.os_time(:second) - 10 * 86_400

    Store.write(
      file,
      [
        {:request, %{at: old, via: "run", text: "old", outcome: "answered", steps: [%{kind: "try"}]}},
        {:request, %{at: recent, via: "run", text: "recent", outcome: "answered"}},
        {:engine, %{at: old, event: "start", model: "m"}},
        {:training, %{at: old, what: "decider"}}
      ],
      365
    )

    assert count(file, "requests") == 2
    assert {:ok, _} = Stats.keep(30)
    assert Stats.settings().days == 30
    assert {:error, _} = Stats.keep("forever")

    # The next write drops what's older than 30 days, with its steps.
    noted("new", "answered")
    Stats.flush()
    assert rows(file, "select text from requests order by id") == [["recent"], ["new"]]
    assert count(file, "steps") == 0
    assert count(file, "engines") == 0
    assert count(file, "trainings") == 0

    assert {:ok, _} = CLI.command(["stats", "forget"])
    assert count(file, "requests") == 0
  end

  ## What was kept before

  test "asked.jsonl and missed.jsonl are imported once, and kept", %{home: home, db: file} do
    now = System.os_time(:second)

    asked = [
      %{at: now - 60, model: "jq", size: "tiny", ok: true, why: nil, request: "names over 30"},
      %{at: now - 30, model: "jq", size: "tiny", ok: false, why: "not json", request: "token sk-abcdefghijklmnopqrstuvwx please"}
    ]

    File.write!(Path.join(home, "asked.jsonl"), Enum.map(asked, &[JSON.encode!(&1), "\n"]))
    today = Date.to_iso8601(Date.utc_today())
    File.write!(Path.join(home, "missed.jsonl"), JSON.encode!(%{id: 1, request: "write a poem", count: 3, last: today}) <> "\n")

    assert rows(file, "select via, model, outcome, verified from requests order by id") == [
             ["imported", "jq", "answered", 1],
             ["imported", "jq", "failed", 0],
             ["imported", nil, "missed", nil],
             ["imported", nil, "missed", nil],
             ["imported", nil, "missed", nil]
           ]

    refute Enum.any?(rows(file, "select text from requests"), fn [t] -> t =~ "sk-abc" end)
    assert rows(file, "select error from steps where error is not null") == [["not json"]]

    # Not again, and the files stay.
    assert count(file, "requests") == 5
    assert File.exists?(Path.join(home, "asked.jsonl"))
    assert File.exists?(Path.join(home, "missed.jsonl"))
    assert [[_]] = rows(file, "select value from meta where key = 'imported'")
  end

  ## Feedback

  test "a ref that's all digits is found as a ref, not as a request number", %{db: file} do
    noted("time in oslo", "answered", model: "timezone")
    Stats.flush()
    [[id]] = rows(file, "select id from requests where text = 'time in oslo'")
    rows(file, "update requests set ref = '45565219' where id = ?", [id])

    assert {:ok, _} = Stats.feedback_json(%{"request" => "45565219", "good" => true})
    assert [[^id, 1]] = rows(file, "select request_id, good from feedback")
  end

  test "good and bad note the last request from this terminal, or one by number or ref", %{db: file} do
    TestEnv.put(%{"TERM_SESSION_ID" => "this window"})
    noted("time in tokyo", "answered", model: "timezone")
    Stats.flush()
    TestEnv.put(%{"TERM_SESSION_ID" => "another window"})
    noted("time in lima", "answered", model: "timezone")
    Stats.flush()

    TestEnv.put(%{"TERM_SESSION_ID" => "this window"})
    assert {:ok, said} = CLI.command(["good", "right", "zone"])
    assert said =~ "time in tokyo"

    [[lima, ref]] = rows(file, "select id, ref from requests where text = 'time in lima'")
    assert {:ok, _} = CLI.command(["bad", "#{lima}", "wrong", "city"])
    assert {:ok, _} = Stats.feedback_json(%{"request" => ref, "good" => false})
    assert {:error, _} = CLI.command(["good", "999"])

    assert rows(file, "select r.text, f.good, f.note from feedback f join requests r on r.id = f.request_id order by f.id") == [
             ["time in tokyo", 1, "right zone"],
             ["time in lima", 0, "wrong city"],
             ["time in lima", 0, nil]
           ]

    # What an editor sends, for the last this Whittle noted.
    noted("time in oslo", "answered", model: "timezone")
    assert {:ok, said} = Stats.feedback_json(%{"good" => true, "note" => "key sk-abcdefghijklmnopqrstuvwx"}, last: :here)
    assert said =~ "time in oslo"
    refute Enum.any?(rows(file, "select note from feedback"), fn [n] -> n && n =~ "sk-abc" end)
    assert Writer.last() != nil
  end

  ## What the screens read

  defp seed(file) do
    now = System.os_time(:second)

    Store.write(
      file,
      [
        {:request,
         %{
           at: now - 10,
           via: "run",
           text: "time in tokyo",
           model: "timezone",
           size: "tiny",
           outcome: "answered",
           verified: true,
           ms: 100,
           steps: [%{kind: "try", model: "timezone", size: "tiny", outcome: "passed", checked: true}]
         }},
        {:request,
         %{
           at: now - 20,
           via: "acp",
           text: "time in lima",
           model: "timezone",
           size: "tiny",
           outcome: "answered",
           verified: true,
           ms: 300
         }},
        {:request,
         %{
           at: now - 30,
           via: "mcp",
           text: "time in rome",
           model: "timezone",
           size: "medium",
           outcome: "failed",
           ms: 900,
           why: "not a zone"
         }},
        {:request,
         %{
           at: now - 40,
           via: "run",
           text: "tokyo and battery",
           model: "orchestrator",
           size: "medium",
           outcome: "composed",
           verified: true,
           ms: 2000
         }},
        {:request, %{at: now - 50, via: "v1", text: "write a poem", outcome: "missed", ms: 5}},
        {:request, %{at: now - 60, via: "v1", text: "write a song", outcome: "missed", ms: 5}},
        {:request, %{at: now - 70, via: "acp", text: "refactor this", model: "jq", outcome: "handed", ms: 50}},
        {:request, %{at: now - 30 * 86_400, via: "run", text: "long ago", model: "timezone", outcome: "answered", ms: 1}},
        {:engine, %{at: now - 600, event: "start", model: "qwen", kind: "mlx", port: 8092, load_ms: 4000}},
        {:engine, %{at: now - 500, event: "reuse", model: "qwen", kind: "mlx", port: 8092}},
        {:engine, %{at: now - 400, event: "start", model: "llama", kind: "llama.cpp", port: 8091, load_ms: 900}},
        {:engine, %{at: now - 300, event: "stop", model: "llama", kind: "llama.cpp", port: 8091, reason: "whittle engine stop"}},
        {:training,
         %{at: now - 900, what: "orchestrator", steps: 300, minutes: 64.0, peak_gb: 12.5, scores: %{"trained" => 0.9}, kept: true}},
        {:training, %{at: now - 800, what: "tiny timezone", kept: false, error: "Teaching it stopped: out of memory"}}
      ],
      90
    )
  end

  test "handing on isn't the orchestrator doing badly, nor passing on what no small model takes", %{db: file} do
    note = &{:request, %{at: System.os_time(:second) - 10, via: "run", text: "a", model: &1, outcome: &2, ms: 1}}
    ok = fn model -> Enum.find(Query.models(file: file), &(&1.model == model)).success_rate end

    Store.write(file, [note.("orchestrator", "handed"), note.(nil, "handed"), note.("jq", "handed"), note.("jq", "answered")], 90)
    assert {ok.("orchestrator"), ok.("none"), ok.("jq")} == {nil, nil, 0.5}

    Store.write(file, [note.("orchestrator", "composed"), note.("orchestrator", "failed")], 90)
    assert ok.("orchestrator") == 0.5
  end

  test "per model: how many, how each came out, and how long", %{db: file} do
    seed(file)
    [[tokyo]] = rows(file, "select id from requests where text = 'time in tokyo'")
    {:ok, _} = Stats.feedback(tokyo, true, "spot on")

    [tz | _] = models = Query.models(file: file)
    assert tz.model == "timezone"
    assert %{requests: 3, answered: 2, failed: 1, success_rate: 0.667, median_ms: 300, p90_ms: 900, good: 1, bad: 0} = tz
    assert %{requests: 1, composed: 1, composed_rate: 1.0} = Enum.find(models, &(&1.model == "orchestrator"))
    assert %{requests: 2, missed: 2, handed_rate: 1.0} = Enum.find(models, &(&1.model == "none"))

    # Further back, and for one model.
    assert [%{model: "timezone", requests: 4}] = Query.models(file: file, days: 60, model: "timezone")
  end

  test "small against large, the busiest hours, and percentiles", %{db: file} do
    seed(file)
    assert %{small: 3, large: 3, failed: 1, small_share: 0.5, by_size: %{"tiny" => 2, "medium" => 1}} = Query.sizes(file: file)
    assert [%{hour: hour, requests: n} | _] = Query.hours(file: file)
    assert hour in 0..23 and n >= 1
    assert Enum.sum_by(Query.hours(file: file), & &1.requests) == 7
    assert Query.percentile([5, 1, 3, 2, 4], 0.5) == 3
    assert Query.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9) == 9
    assert Query.percentile([], 0.5) == nil
  end

  test "recent requests, newest first, each with its steps", %{db: file} do
    seed(file)
    assert [first, second | _] = Query.recent(file: file, limit: 3)

    assert %{
             text: "time in tokyo",
             via: "run",
             verified: true,
             steps: [%{n: 1, model: "timezone", outcome: "passed", checked: true}]
           } = first

    assert %{text: "time in lima", steps: []} = second
    assert length(Query.recent(file: file, limit: 3)) == 3
  end

  test "missed and failed, by the model that might take them", %{db: file} do
    seed(file)
    suggest = fn text -> if text =~ "poem", do: "poet" end

    assert Query.retro(file: file, suggest: suggest) ==
             [
               %{model: "none", missed: 1, failed: 0, examples: ["write a song"]},
               %{model: "poet", missed: 1, failed: 0, examples: ["write a poem"]},
               %{model: "timezone", missed: 0, failed: 1, examples: ["time in rome"]}
             ]
             |> Enum.sort_by(&{-(&1.missed + &1.failed), &1.model})
  end

  test "model servers loaded now and lately, and each teaching", %{db: file} do
    seed(file)

    assert %{loaded: [%{model: "qwen", port: 8092, since: since}], recent: [%{event: "stop"} | _]} =
             Query.engines(file: file, kept: [8092])

    assert since < System.os_time(:second) - 550
    # One no Whittle keeps any more stopped on its own.
    assert %{loaded: []} = Query.engines(file: file, kept: [])

    assert [
             %{what: "tiny timezone", kept: false, error: "Teaching" <> _},
             %{what: "orchestrator", steps: 300, peak_gb: 12.5, scores: %{"trained" => 0.9}, kept: true}
           ] =
             Query.trainings(file: file)
  end

  test "whittle stats says it all, as text or JSON", %{db: file} do
    seed(file)
    s = Query.summary(file: file, kept: [8092], suggest: fn _ -> nil end)
    assert %{total: 7, outcomes: %{"answered" => 2, "missed" => 2}, recording: true, kept_days: 90} = s

    said = Report.said(s)
    assert said =~ "7 requests"
    assert said =~ "timezone"
    assert said =~ "Busiest hours"
    assert said =~ "loaded now: qwen (mlx, port 8092)"
    assert said =~ "orchestrator: 300 steps, 64.0 min, 12.5 GB, kept"
    assert said =~ "whittle good"

    assert {:ok, json} = CLI.command(["stats", "--json", "--days", "60", "timezone"])
    assert %{"total" => 4, "model" => "timezone", "days" => 60} = JSON.decode!(json)
    assert {:ok, text} = CLI.command(["stats"])
    assert text =~ "Whittle, the last 7 days"
    assert {:error, _} = CLI.command(["stats", "--nope"])
  end

  test "with nothing kept, it says so, and whittle check has a line for it", %{db: file} do
    refute File.exists?(file)
    assert {:ok, check} = CLI.command(["check"])
    assert check =~ "Stats (whittle stats): On: nothing kept yet"
    assert Report.said(Query.summary(kept: [])) =~ "Nothing yet"
    assert {:ok, check} = CLI.command(["check"])
    assert check =~ "0 requests"
  end

  test "servers and teaching are noted, and a server used again only now and then", %{db: file} do
    Stats.engine(:start, model: "qwen", kind: "mlx", port: 8092, load_ms: 1234)
    for _ <- 1..5, do: Stats.engine(:reuse, model: "qwen", kind: "mlx", port: 8092)
    Stats.engine(:stop, model: "qwen", kind: "mlx", port: 8092, reason: "whittle engine stop")
    Stats.training("decider", minutes: 6.5, scores: %{"alone" => 0.9}, kept: true)
    Stats.flush()

    assert rows(file, "select event, load_ms, reason from engines order by id") == [
             ["start", 1234, nil],
             ["reuse", nil, nil],
             ["stop", nil, "whittle engine stop"]
           ]

    assert rows(file, "select what, minutes, scores, kept from trainings") == [["decider", 6.5, ~s({"alone":0.9}), 1]]
  end

  test "an MCP agent's request is noted once, with who asked", %{db: file} do
    init = %{jsonrpc: "2.0", id: 0, method: "initialize", params: %{clientInfo: %{name: "claude-code"}}}
    Whittle.MCP.handle(JSON.encode!(init))
    call = %{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: "timezone", arguments: %{request: "time in Tokyo"}}}
    r = Whittle.MCP.handle(JSON.encode!(call), fn {_, "timezone", _} -> {:ok, "It's 00:58 in Tokyo."} end).result
    assert r.isError == false
    Stats.flush()
    assert rows(file, "select via, client, model, outcome from requests") == [["mcp", "claude-code", "timezone", "answered"]]
  after
    :persistent_term.erase({Stats, :client})
  end

  test "help says how" do
    help = capture_io(fn -> CLI.main(["help", "all"]) end)
    assert help =~ "whittle stats [MODEL]"
    assert help =~ "whittle good [ID] [NOTE]"
  end
end
