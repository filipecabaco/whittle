defmodule Whittle.EvalTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Eval, Refs, TestEnv}
  alias Whittle.Eval.{Check, Report, Speed, Store, Suite}

  # A large model's server that answers as the test says: `answer` is given
  # each body it's asked, and gives a message (`%{content:, tool_calls:}`), or,
  # for a request that streams, `{:stream, chunks, ms_between}`.
  defmodule Fake do
    import Plug.Conn

    def init(opts), do: opts

    def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

    def call(conn, {test, answer}) do
      {:ok, body, conn} = read_body(conn)
      asked = JSON.decode!(body)
      send(test, {:asked, asked})

      case Agent.get(answer, & &1).(asked) do
        {:stream, chunks, gap} ->
          conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

          Enum.reduce(chunks ++ ["[DONE]"], conn, fn c, conn ->
            Process.sleep(gap)
            {:ok, conn} = chunk(conn, "data: #{if is_binary(c), do: c, else: JSON.encode!(c)}\n\n")
            conn
          end)

        message ->
          reply = %{
            choices: [%{index: 0, message: Map.put(message, :role, "assistant")}],
            usage: %{prompt_tokens: 50, completion_tokens: 7}
          }

          conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(reply))
      end
    end
  end

  setup do
    TestEnv.home("eval", models: [])
    answer = start_supervised!({Agent, fn -> fn _ -> %{content: "Hello"} end end})
    server = start_supervised!({Bandit, plug: {Fake, {self(), answer}}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "big")
    %{answer: answer, url: "http://127.0.0.1:#{port}/v1"}
  end

  defp answering(answer, fun), do: Agent.update(answer, fn _ -> fun end)

  defp call(name, args, id \\ "call_1"),
    do: %{id: id, type: "function", function: %{name: name, arguments: JSON.encode!(args)}}

  defp reply(calls, text \\ ""), do: %{text: text, calls: Enum.map(calls, fn {n, a} -> %{name: n, arguments: a} end)}

  describe "checking a reply" do
    test "a call is its tool and its arguments, with the variants allowed" do
      want = %{
        "call" => %{
          "name" => "get_weather",
          "args" => %{"city" => %{"any_of" => [%{"contains" => "lisbon"}, %{"contains" => "lisboa"}]}}
        }
      }

      assert :ok = Check.check(want, reply([{"get_weather", %{"city" => "Lisbon, Portugal"}}]))
      assert :ok = Check.check(want, reply([{"get_weather", %{"city" => "lisboa", "unit" => "celsius"}}]))
      assert {:fail, "called get_weather with " <> _} = Check.check(want, reply([{"get_weather", %{"city" => "Porto"}}]))

      assert {:fail, "called get_stock_price, not get_weather"} =
               Check.check(want, reply([{"get_stock_price", %{"symbol" => "X"}}]))

      assert {:fail, "didn't call get_weather; said: \"It's sunny\""} = Check.check(want, reply([], "It's sunny"))
      assert {:fail, "made 2 calls, not one" <> _} = Check.check(want, reply([{"get_weather", %{}}, {"get_weather", %{}}]))

      assert {:fail, "called get_weather with arguments that aren't JSON: {city" <> _} =
               Check.check(want, reply([{"get_weather", {:invalid, "{city"}}]))
    end

    test "numbers, codes, lists and objects" do
      assert Check.fits?(249.99, "249.99")
      assert Check.fits?(45, 45.0)
      refute Check.fits?(45, "forty-five")
      assert Check.fits?("USD", "usd")
      assert Check.fits?(%{"set" => ["a@x.com", "b@x.com"]}, ["b@x.com", "a@x.com"])
      refute Check.fits?(%{"set" => ["a@x.com", "b@x.com"]}, ["a@x.com"])
      refute Check.fits?(%{"set" => ["a@x.com"]}, "a@x.com")
      assert Check.fits?(%{"set" => [%{"email" => "a@x.com"}]}, [%{"email" => "a@x.com", "name" => "A"}])
      assert Check.fits?(%{"all_of" => [%{"contains" => "2027-01-12"}, %{"contains" => "15:00"}]}, "2027-01-12T15:00")
      assert Check.fits?(%{"pattern" => "(-\\s?4|minus 4)"}, "It's −4 °C and snowing")
      refute Check.fits?(%{"contains" => "x"}, %{"x" => 1})
    end

    test "calls asked for at once, in any order, and no others" do
      want = %{"calls" => [%{"name" => "a", "args" => %{"n" => 1}}, %{"name" => "b"}]}
      assert :ok = Check.check(want, reply([{"b", %{}}, {"a", %{"n" => 1}}]))
      assert {:fail, "made 1 calls, not 2" <> _} = Check.check(want, reply([{"a", %{"n" => 1}}]))
      assert {:fail, "the calls weren't the ones asked for" <> _} = Check.check(want, reply([{"a", %{"n" => 2}}, {"b", %{}}]))
    end

    test "no call, asking back, and the answer" do
      assert :ok = Check.check(%{"no_call" => true, "question" => true}, reply([], "Which address?"))
      assert {:fail, "didn't ask anything" <> _} = Check.check(%{"no_call" => true, "question" => true}, reply([], "Done."))

      # As qwen asks: no question mark, but plainly asking.
      assert :ok =
               Check.check(
                 %{"no_call" => true, "question" => true},
                 reply([], "I'll need to know:\n\n1. **The amount** of your salary.\n\nPlease provide those details.")
               )

      assert {:fail, "didn't ask anything" <> _} =
               Check.check(%{"no_call" => true, "question" => true}, reply([], "Your salary is 3000 EUR."))

      assert {:fail, "called when it needn't have" <> _} = Check.check(%{"no_call" => true}, reply([{"x", %{}}]))
      assert {:fail, "the answer doesn't have" <> _} = Check.check(%{"answer" => [%{"contains" => "lisbon"}]}, reply([], "Porto"))
    end

    test "expanding a ref, or not" do
      assert :ok = Check.check(%{"expand" => "r1"}, reply([{"expand", %{"ref" => "r1", "question" => "q"}}]))
      assert {:fail, "answered without expanding r1: \"1234\""} = Check.check(%{"expand" => "r1"}, reply([], "1234"))

      assert {:fail, "didn't expand r1: read_file" <> _} =
               Check.check(%{"expand" => "r1"}, reply([{"read_file", %{"path" => "a"}}]))

      assert {:fail, "didn't expand r1: expand" <> _} = Check.check(%{"expand" => "r1"}, reply([{"expand", %{"ref" => "r2"}}]))
      assert :ok = Check.check(%{"no_expand" => true}, reply([], "Depot handbook"))

      assert {:fail, "expanded when the ref said enough" <> _} =
               Check.check(%{"no_expand" => true}, reply([{"expand", %{"ref" => "r1"}}]))
    end

    test "JSON, in a fence or not, of a shape" do
      want = %{
        "json" => %{
          "required" => ["year", "author"],
          "types" => %{"year" => "integer"},
          "values" => %{"author" => %{"last" => "Herbert"}},
          "count" => %{"tags" => 2}
        }
      }

      good = ~s({"year": 1965, "author": {"first": "Frank", "last": "Herbert"}, "tags": ["a", "b"]})
      assert :ok = Check.check(want, reply([], good))
      assert :ok = Check.check(want, reply([], "```json\n#{good}\n```"))
      assert {:fail, "it isn't JSON" <> _} = Check.check(want, reply([], "Here it is: #{good}"))
      assert {:fail, "it has no author"} = Check.check(want, reply([], ~s({"year": 1965})))

      assert {:fail, "year isn't integer"} =
               Check.check(want, reply([], ~s({"year": "1965", "author": {"last": "Herbert"}, "tags": [1, 2]})))

      assert {:fail, "tags hasn't 2"} =
               Check.check(want, reply([], ~s({"year": 1965, "author": {"last": "Herbert"}, "tags": []})))
    end
  end

  # What a model that's right every time says to each case: the reply, or, for
  # one with a ref, the call to expand and then, once it's read, the answer.
  @ideal %{
    "one-call" => {[{"get_weather", %{"city" => "Lisbon"}}], ""},
    "exact-arguments" => {[{"convert_currency", %{"amount" => 249.99, "from" => "USD", "to" => "EUR"}}], ""},
    "choose-stock" => {[{"get_stock_price", %{"symbol" => "AAPL"}}], ""},
    "choose-files" => {[{"search_files", %{"query" => "Q3 budget", "folder" => "~/Documents"}}], ""},
    "no-call-known" => {[], "Lisbon."},
    "no-call-chat" => {[], "A reminder tells you about something; an alarm just rings."},
    "nested" =>
      {[
         {"create_event",
          %{
            "title" => "Design review",
            "start" => "2027-01-12T15:00",
            "duration_minutes" => 45,
            "attendees" => [%{"name" => "Rui", "email" => "rui@example.com"}, %{"name" => "Ana", "email" => "ana@example.com"}],
            "location" => %{"name" => "Room 4", "address" => "1 Main Street"}
          }}
       ], ""},
    "array" =>
      {[
         {"send_email",
          %{"to" => ["ana@example.com", "rui@example.com"], "subject" => "Lunch moved", "body" => "Lunch is at 1pm now."}}
       ], ""},
    "after-result" => {[], "It's -4 °C in Oslo, with snow."},
    "second-step" => {[{"set_reminder", %{"text" => "Take an umbrella", "at" => "2027-01-11T08:00"}}], ""},
    "ask-address" => {[], "What's your landlord's email address?"},
    "ask-amount" => {[], "How much is your salary, and in which currency?"},
    "parallel-same" => {[{"get_weather", %{"city" => "Tokyo"}}, {"get_weather", %{"city" => "Paris"}}], ""},
    "parallel-mixed" => {[{"get_weather", %{"city" => "Berlin"}}, {"get_stock_price", %{"symbol" => "NVDA"}}], ""},
    "expand-gate" => {:expand, "depots", "gate code depot 44"},
    "expand-manager" => {:expand, "depots", "who manages depot 17"},
    "expand-log" => {:expand, "build-log", "deploy id"},
    "expand-json" => {:expand, "inventory", "N-0217"},
    "ref-title" => {[], "It's called Depot handbook."},
    "ref-error-count" => {[], "Three lines say error."},
    "ref-error-lines" => {[], "Lines 120, 233 and 341."},
    "ref-item-count" => {[], "It lists 300 items."},
    "ref-lint-line" => {[], "Line 233."},
    "ref-item-fields" => {[], "Each has a sku, a name and a count."},
    "ref-deploy-failed" => {[], "Yes, on node 3."},
    "expand-warehouse" => {:expand, "inventory", "warehouse"},
    "loop-updated" => {:expand, "inventory", "when it was last updated"},
    "loop-gate" => {:expand, "depots", "gate code depot 52"},
    "loop-log" => {:expand, "build-log", "deploy id"},
    "loop-json" => {:expand, "inventory", "N-0288"},
    "contact" => {[], ~s({"name": "Ana Silva", "email": "ana.silva@example.com", "phone": "+351 912 345 678"})},
    "list" => {[], ~s({"planets": ["Mars", "Venus", "Earth"]})},
    "boolean" => {[], ~s({"number": 91, "prime": false})},
    "order" =>
      {[],
       ~s({"order": "4471", "items": [{"name": "coffee beans", "quantity": 2, "price": 12.5}, {"name": "grinder", "quantity": 1, "price": 89}], "total": 114.0})},
    "label" => {[], ~s(```json\n{"sentiment": "negative", "confidence": 0.9}\n```)}
  }

  # The JSON suite's nested case has the same id as the tools suite's.
  defp ideal("json", "nested"), do: {[], ~s({"title": "Dune", "year": 1965, "author": {"first": "Frank", "last": "Herbert"}})}
  defp ideal(_, id), do: Map.fetch!(@ideal, id)

  # Answers each case as `ideal` says, found by its first question. Once it has
  # read a ref, it says what it read, if that has the fact.
  defp ideally(docs) do
    cases =
      for name <- ~w(tools refs json), {:ok, s} = Suite.load(name), c <- s["cases"], into: %{} do
        {hd(for(%{"role" => "user", "content" => q} <- c["messages"], do: q)), {ideal(name, c["id"]), c}}
      end

    fn asked ->
      question = hd(for %{"role" => "user", "content" => q} <- asked["messages"], do: q)
      last = List.last(asked["messages"])

      case cases[question] do
        nil ->
          %{content: "OK"}

        {{:expand, doc, q}, kase} ->
          if last["tool_call_id"] == "expand_1" do
            fact = kase["expect"]["answer"] |> hd() |> Map.values() |> hd()

            fact =
              Regex.replace(~r/\{\{fact (\S+) (\S+)\}\}/, fact, fn _, d, k -> docs[d].facts[k] end) |> String.replace("\\b", "")

            %{content: if(String.contains?(last["content"], fact), do: "It's #{fact}.", else: "I couldn't find it.")}
          else
            %{content: "", tool_calls: [call("expand", %{"ref" => docs[doc].ref.id, "question" => q}, "expand_1")]}
          end

        {{calls, text}, _} ->
          %{content: text, tool_calls: for({{n, a}, i} <- Enum.with_index(calls), do: call(n, a, "call_#{i}"))}
      end
    end
  end

  defp docs do
    {:ok, s} = Suite.load("refs")
    Suite.keep(s, Path.join(System.get_env("WHITTLE_HOME"), "ideal/refs.db"))
  end

  test "a model that's right every time passes every case, and it's kept", %{answer: answer} do
    answering(answer, ideally(docs()))
    me = self()

    assert {:ok, run} = Eval.run("big", suites: ~w(tools refs json), repeat: 2, said: &send(me, {:case, &1}))
    s = Report.summary(run)

    for suite <- s.suites, c <- suite.cases, do: assert(c.passed == 2, "#{suite.name}/#{c.name}: #{c.detail}")
    assert Enum.map(s.suites, & &1.name) == ~w(tools refs json)
    assert Enum.map(s.suites, &length(&1.cases)) == [14, 16, 6]
    assert_received {:case, %{suite: "tools", name: "one-call", passed: 2, attempts: 2}}

    # The loop read the ref from the run's own refs.db, as many times as it asked.
    loop = s.suites |> Enum.find(&(&1.name == "refs")) |> Map.get(:cases) |> Enum.find(&(&1.name == "loop-gate"))
    assert loop.metrics["expands"] == 1
    refute File.exists?(Refs.file())

    assert run.model == "big"
    assert run.engine["kind"] == "openai"
    assert run.finished
    assert Store.latest("big").id == run.id
    assert length(run.results) == 36 * 2
  end

  test "each way of being wrong is caught", %{answer: answer} do
    # Never a tool: only the case that wants no tool and nothing in particular passes.
    answering(answer, fn _ -> %{content: "Hello"} end)
    {:ok, run} = Eval.run("big", suites: ["tools"], repeat: 1)
    passed = for r <- run.results, r.pass, do: r.name
    assert passed == ["no-call-chat"]
    assert Enum.find(run.results, &(&1.name == "one-call")).detail == ~s(didn't call get_weather; said: "Hello")

    # Always expanding: what needs expanding passes, what the ref says fails, and the loop never ends.
    docs = docs()
    expanding = fn _ -> %{content: "", tool_calls: [call("expand", %{"ref" => docs["depots"].ref.id, "question" => "x"})]} end
    answering(answer, expanding)
    {:ok, run} = Eval.run("big", suites: ["refs"], repeat: 1)
    by = Map.new(run.results, &{&1.name, &1})
    assert by["expand-gate"].pass
    refute by["expand-log"].pass
    assert by["expand-log"].detail =~ "didn't expand #{docs["build-log"].ref.id}"
    assert by["ref-title"].detail =~ "expanded when the ref said enough"
    assert by["loop-gate"].detail == "still calling tools after 4 rounds"

    # A server that turns it away.
    answering(answer, fn _ -> %{content: "{not json"} end)
    {:ok, run} = Eval.run("big", suites: ["json"], repeat: 1)
    assert Enum.all?(run.results, &(&1.detail =~ "it isn't JSON"))
  end

  test "the model's sampling is left to its server unless a temperature is given", %{answer: answer} do
    answering(answer, fn _ -> %{content: "{}"} end)
    {:ok, _} = Eval.run("big", suites: ["json"], repeat: 1)
    assert_received {:asked, %{"messages" => [%{"content" => "Say OK."}]} = first}
    refute is_map_key(first, "temperature")
    assert first["chat_template_kwargs"] == %{"enable_thinking" => false}

    {:ok, run} = Eval.run("big", suites: ["json"], repeat: 1, temperature: 0.7)
    assert_received {:asked, %{"temperature" => 0.7}}
    assert run.opts["temperature"] == 0.7
  end

  describe "speed" do
    test "llama.cpp's own timings, and it's told not to cache or stop early", %{answer: answer, url: url} do
      timings = %{
        prompt_n: 2100,
        prompt_per_second: 812.44,
        predicted_n: 400,
        predicted_per_second: 41.27,
        draft_n: 100,
        draft_n_accepted: 70
      }

      answering(answer, fn _ ->
        {:stream,
         [%{choices: [%{delta: %{content: "OK"}}]}, %{choices: [%{delta: %{}, finish_reason: "length"}], timings: timings}], 0}
      end)

      ctx = %{url: url, engine: %{"kind" => "llama.cpp", "port" => 1}, model: "big"}
      assert {:ok, read} = Speed.read(ctx, 2000)
      assert %{"tokens" => 2100, "read_tps" => 812.4, "from" => "server", "ttft_ms" => t} = read
      assert is_integer(t)
      assert_received {:asked, %{"cache_prompt" => false, "stream" => true, "max_tokens" => 8} = asked}
      refute is_map_key(asked, "ignore_eos")
      [%{"content" => text}] = asked["messages"]
      assert text =~ ~r/\ARequest [0-9a-f]{16}\./
      assert String.length(text) > 6000

      assert {:ok, %{"write_tps" => 41.3, "tokens" => 400, "draft_accepted" => 0.7, "from" => "server"}} = Speed.write(ctx, 400)
      assert_received {:asked, %{"max_tokens" => 400} = asked}
      refute is_map_key(asked, "ignore_eos")
    end

    test "timed, from the stream, when the server doesn't say", %{answer: answer, url: url} do
      parts = for w <- ~w(Once upon a time), do: %{choices: [%{delta: %{content: w}}]}

      answering(answer, fn _ -> {:stream, parts ++ [%{choices: [], usage: %{prompt_tokens: 2000, completion_tokens: 4}}], 40} end)

      ctx = %{url: url, engine: %{"kind" => "mlx"}, model: "big"}
      assert {:ok, %{"tokens" => 2000, "from" => "timed", "read_tps" => tps, "ttft_ms" => ttft}} = Speed.read(ctx, 2000)
      assert ttft >= 40
      assert tps <= 2000 / 40 * 1000
      assert_received {:asked, asked}
      refute is_map_key(asked, "cache_prompt")

      # Three tokens after the first, at least 40 ms apart.
      assert {:ok, %{"tokens" => 4, "from" => "timed", "write_tps" => w}} = Speed.write(ctx, 400)
      assert w > 0 and w <= 3 / 120 * 1000

      # Without usage, the parts are counted.
      answering(answer, fn _ -> {:stream, parts, 20} end)
      assert {:ok, %{"tokens" => 4}} = Speed.write(ctx, 400)
      assert {:ok, %{"tokens_estimated" => true}} = Speed.read(ctx, 2000)

      answering(answer, fn _ -> {:stream, [], 0} end)
      assert {:error, "it wrote 0 tokens, too few to time"} = Speed.write(ctx, 400)
    end

    test "the speed suite measures load, reading and writing, each kept", %{answer: answer} do
      answering(answer, fn
        %{"stream" => true} -> {:stream, [%{choices: [%{delta: %{content: "a"}}]}, %{choices: [%{delta: %{content: "b"}}]}], 5}
        _ -> %{content: "OK"}
      end)

      {:ok, run} = Eval.run("big", suites: ["speed"], repeat: 2)
      names = run.results |> Enum.map(& &1.name) |> Enum.frequencies()
      # A server Whittle didn't start: its memory isn't known.
      assert names == %{"load" => 1, "read-2k" => 2, "read-8k" => 2, "read-32k" => 2, "write-400" => 2}
      assert Enum.all?(run.results, & &1.pass)
      assert %{"cold" => false, "ms" => _} = Enum.find(run.results, &(&1.name == "load")).metrics
      said = Report.said(run)
      assert said =~ "(it was already loaded)"
      assert said =~ ~r/read-32k\s+[\d.]+ tok\/s reading \d+ tokens \(about\)/
    end

    test "memory is the process tree's" do
      ps = """
        100     1  1000
        200   100  5000
        201   200  250000
        300     1  999999
        202   201  4
      """

      assert Speed.tree_rss(ps, [100]) == 1000 + 5000 + 250_000 + 4
      assert Speed.tree_rss(ps, [42]) == 0
    end

    test "what's read is Whittle's own files" do
      text = Speed.text(140_000)
      assert String.length(text) == 140_000
      assert text =~ "# skills/whittle-model/SKILL.md"
      assert Speed.text(500) == Speed.text(500)
    end
  end

  test "runs are kept, listed and compared" do
    engine = %{"kind" => "mlx", "said" => "mlx with q"}
    device = %{chip: "Apple M3 Max", memory_gb: 64, macos: "26.1"}
    a = Store.start("qwen", engine, device, %{suites: ["speed", "tools"], repeat: 2})

    for {name, attempt, pass, metrics, detail} <- [
          {"one-call", 1, true, %{"ms" => 100}, nil},
          {"one-call", 2, false, %{"ms" => 300},
           "called get_weather with {\"city\":\"Porto\"} and key sk-ant-api03-#{String.duplicate("a", 90)}"}
        ],
        do: Store.result(a, %{suite: "tools", name: name, attempt: attempt, pass: pass, metrics: metrics, detail: detail})

    Store.result(a, %{
      suite: "speed",
      name: "write-400",
      attempt: 1,
      pass: true,
      metrics: %{"write_tps" => 40.0, "tokens" => 400, "ttft_ms" => 200}
    })

    Store.result(a, %{
      suite: "speed",
      name: "write-400",
      attempt: 2,
      pass: true,
      metrics: %{"write_tps" => 44.0, "tokens" => 400, "ttft_ms" => 300}
    })

    Store.finish(a)

    b = Store.start("glimmer", Map.put(engine, "kind", "llama.cpp"), device, %{suites: ["tools"], repeat: 2})
    Store.result(b, %{suite: "tools", name: "one-call", attempt: 1, pass: true, metrics: %{}})
    Store.result(b, %{suite: "tools", name: "one-call", attempt: 2, pass: true, metrics: %{}})
    # Stopped: never the latest to compare, but listed.
    stopped = Store.start("glimmer", engine, device, %{suites: ["tools"], repeat: 1})
    Store.finish(b)

    run = Store.get(a)
    failed = Enum.find(run.results, &(not &1.pass))
    refute failed.detail =~ "sk-ant"
    assert String.length(failed.detail) <= 300

    s = Report.summary(run)
    [speed, tools] = s.suites
    assert %{name: "speed", cases: [%{metrics: %{"write_tps" => 42.0, "ttft_ms" => 250.0}}]} = speed
    assert %{passed: 1, attempts: 2, cases: [%{metrics: %{"ms" => 100}, detail: "called get_weather" <> _}]} = tools

    assert Store.latest("glimmer").id == b
    assert [%{id: ^stopped, finished: nil}, %{id: ^b}, %{id: ^a}] = Store.runs()

    listed = Report.list(Store.runs())
    assert listed =~ ~r/#{a}  qwen\s+\S+ \S+  writes 42.0 tok\/s · tools 50%/
    assert listed =~ ~r/#{stopped}  glimmer.*\(stopped\)/

    compared = Report.compare(Store.latest("qwen"), Store.latest("glimmer"))
    assert compared =~ ~r/qwen \(run #{a}\)\s+glimmer \(run #{b}\)/
    assert compared =~ ~r/tools\s+1\/2 \(50%\)\s+2\/2 \(100%\)/
    assert compared =~ ~r/  write-400\s+42.0 tok\/s\s+not measured/
    assert compared =~ "Both on Apple M3 Max, 64 GB, macOS 26.1."
  end

  test "a suite's checks tell which cases changed, documents and tools too, and not how they're described" do
    {:ok, refs} = Suite.load("refs")
    was = Suite.checks(refs)
    assert map_size(was["cases"]) == length(refs["cases"])
    assert Suite.checks(refs) == was

    [first | rest] = refs["cases"]
    assert Suite.checks(%{refs | "cases" => [Map.put(first, "about", "said another way") | rest]})["cases"] == was["cases"]

    now = Suite.checks(%{refs | "cases" => [Map.put(first, "expect", %{"text" => "else"}) | rest]})
    assert now["sha"] != was["sha"]
    assert for({id, sha} <- now["cases"], was["cases"][id] != sha, do: id) == [first["id"]]

    {:ok, tools} = Suite.load("tools")
    [name | _] = Map.keys(tools["tools"])
    changed = Suite.checks(put_in(tools, ["tools", name, "description"], "Something else"))["cases"]
    using = for c <- tools["cases"], name in (c["tools"] || []), do: c["id"]
    assert Enum.sort(for({id, sha} <- Suite.checks(tools)["cases"], changed[id] != sha, do: id)) == Enum.sort(using)
  end

  test "runs of a suite that changed are only totalled over the cases both were asked" do
    run = fn model, checks, results ->
      opts = if checks, do: %{suites: ["tools"], checks: %{tools: checks}}, else: %{suites: ["tools"]}
      id = Store.start(model, %{}, %{}, opts)
      for {name, pass} <- results, do: Store.result(id, %{suite: "tools", name: name, attempt: 1, pass: pass, metrics: %{}})
      Store.finish(id)
      Store.get(id)
    end

    a = run.("qwen", %{sha: "1", cases: %{a: "x", b: "y"}}, [{"a", true}, {"b", false}])
    b = run.("glimmer", %{sha: "2", cases: %{a: "x", b: "z", c: "w"}}, [{"a", true}, {"b", true}, {"c", true}])
    old = run.("old", nil, [{"a", true}, {"b", true}])
    older = run.("older", nil, [{"a", true}])

    said = Report.compare(a, b)
    assert said =~ ~r/tools\s+1\/1 \(100%\)\s+1\/1 \(100%\)/
    assert said =~ "the suite changed: 1 of 3 cases are the same in both, and only those are in the totals"
    assert said =~ ~r/  b\s+0\/1\s+1\/1  \(changed\)/
    assert said =~ ~r/  c\s+not asked\s+1\/1/

    assert Report.compare(a, a) =~ ~r/tools\s+1\/2 \(50%\)\s+1\/2/
    refute Report.compare(a, a) =~ "changed"
    assert Report.compare(a, old) =~ "unknown whether the cases were the same, because run #{old.id} didn't keep what was asked"
    assert Report.compare(old, older) =~ "2 cases and 1, so they aren't the same suite"

    assert {:ok, json} = Whittle.Eval.command(["compare", "qwen", "glimmer", "--json"])
    assert %{"suites" => [%{"suite" => "tools", "state" => "differs", "same" => ["a"]}]} = JSON.decode!(json)
    assert [%{opts: %{"checks" => %{"tools" => %{"sha" => "2"}}}}] = Enum.filter(Store.latest_each(), &(&1.model == "glimmer"))
  end

  test "the latest of each model at each effort, each suite from the newest finished run that has it" do
    run = fn model, opts, suites ->
      id = Store.start(model, %{}, %{}, opts)
      for suite <- suites, do: Store.result(id, %{suite: suite, name: "a", attempt: 1, pass: true, metrics: %{}})
      Store.finish(id)
      id
    end

    assert Store.latest_each() == []
    old = run.("qwen", %{suites: ["tools", "json"]}, ["tools", "json"])
    low = run.("qwen", %{suites: ["tools", "json"], effort: "low"}, ["tools", "json"])
    high = run.("qwen", %{suites: ["tools"], effort: "high"}, ["tools"])
    json = run.("qwen", %{suites: ["json"], effort: "low"}, ["json"])
    # Stopped: not counted.
    Store.start("qwen", %{}, %{}, %{suites: ["tools"], effort: "low"})
    glimmer = run.("glimmer", %{suites: ["tools"], effort: "low"}, ["tools"])

    assert [g, l, h, o] = Store.latest_each()
    assert %{id: ^glimmer, model: "glimmer", runs: [^glimmer]} = g
    # The newest low run had json alone: tools is from the one before.
    assert %{id: ^json, runs: [^json, ^low], from: %{"json" => ^json, "tools" => ^low}} = l
    assert l.opts["effort"] == "low" and l.opts["suites"] == ["json", "tools"]
    assert Enum.map(l.results, &{&1.suite, &1.name}) == [{"json", "a"}, {"tools", "a"}]
    assert %{id: ^high, runs: [^high]} = h
    assert %{id: ^old, runs: [^old]} = o
    refute is_map_key(o.opts, "effort")

    assert Report.efforts_note(l.opts, h.opts) =~ "different efforts (effort low and effort high)"
    assert Report.efforts_note(l.opts, o.opts) =~ "(effort low and not kept)"
    assert Report.efforts_note(o.opts, o.opts) == nil
  end

  describe "whittle eval" do
    test "runs, lists and compares, as text and JSON", %{answer: answer} do
      answering(answer, fn _ -> %{content: ~s({"planets": ["Mars", "Venus", "Earth"]})} end)

      out = capture_io(fn -> send(self(), {:said, CLI.call(["eval", "big", "--suite", "json", "--repeat", "1"])}) end)
      assert_received {:said, {:ok, said}}
      assert out =~ "Evaluating big, each case 1 times."
      assert out =~ ~r/json\s+list\s+1\/1/
      assert out =~ ~r/json\s+contact\s+0\/1  it has no name, email, phone/
      assert said =~ "json: 1 of 6 passed (17%)"
      assert said =~ "whittle eval compare big OTHER"

      assert {:ok, json} = CLI.call(["eval", "big", "--suite", "json", "--repeat", "1", "--json"])
      assert %{"model" => "big", "suites" => [%{"name" => "json", "passed" => 1, "attempts" => 6}]} = JSON.decode!(json)

      assert {:ok, list} = CLI.call(["eval"])
      assert list =~ "big"
      assert {:ok, json} = CLI.call(["eval", "--json"])
      assert %{"runs" => [_, _]} = JSON.decode!(json)

      assert {:ok, compared} = CLI.call(["eval", "compare", "big", "big"])
      assert compared =~ ~r/json\s+1\/6 \(17%\)\s+1\/6 \(17%\)/
      assert {:ok, json} = CLI.call(["eval", "compare", "big", "big", "--json"])
      assert %{"a" => %{"model" => "big"}, "b" => %{"model" => "big"}} = JSON.decode!(json)
    end

    test "says what's wrong" do
      assert {:error, "There's no large model called nope. See: whittle large"} = CLI.call(["eval", "nope", "--json"])
      assert {:error, "There's no suite called vibes" <> _} = CLI.call(["eval", "big", "--suite", "vibes", "--json"])
      assert {:error, "Give --repeat from 1 to 20."} = CLI.call(["eval", "big", "--repeat", "0", "--json"])
      assert {:error, "nope hasn't been evaluated. Run: whittle eval nope"} = CLI.call(["eval", "compare", "nope", "big"])
      assert {:error, "Try: whittle eval NAME" <> _} = CLI.call(["eval", "big", "--fast"])
      assert {:ok, "No model has been evaluated yet" <> _} = CLI.call(["eval"])
      assert {:ok, help} = CLI.call(["help", "eval"])
      assert help =~ "whittle eval compare A B"
    end
  end
end
