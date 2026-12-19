defmodule Whittle.EvalAddedTest do
  @moduledoc "Suites someone else wrote: whittle eval add, remove, search, make --brief and --draft, and eval_check over MCP."
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Index, MCP, TestEnv}
  alias Whittle.Eval.{Added, Check, Make, Suite}

  @fixture Path.expand("../fixtures/evals/weather.json", __DIR__)

  # A large model's server: each question is answered by `answer`, and said to the test.
  defmodule Fake do
    import Plug.Conn

    def init(opts), do: opts

    def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

    def call(conn, {test, answer}) do
      {:ok, body, conn} = read_body(conn)
      asked = JSON.decode!(body)
      send(test, {:asked, asked})
      message = Agent.get(answer, & &1).(asked)
      reply = %{choices: [%{index: 0, message: Map.put(message, :role, "assistant")}], usage: %{completion_tokens: 7}}
      conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(reply))
    end
  end

  @right %{
    "Is it raining in Oslo?" => %{
      content: "",
      tool_calls: [%{id: "c1", type: "function", function: %{name: "get_weather", arguments: ~s({"city": "Oslo"})}}]
    },
    "Thanks, that's all." => %{content: "You're welcome."},
    "Which city is Portugal's capital?" => %{content: "Lisbon."},
    "Is 2028 a leap year? Answer as {\"leap\": true or false}." => %{content: ~s({"leap": true})}
  }

  setup do
    TestEnv.home("eval added", models: [])
    answer = start_supervised!({Agent, fn -> &right/1 end})
    server = start_supervised!({Bandit, plug: {Fake, {self(), answer}}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/v1"
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: url, model: "big-30B")
    dir = Path.join(System.tmp_dir!(), "eval added files #{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{answer: answer, url: url, dir: dir}
  end

  defp right(asked) do
    said = asked["messages"] |> Enum.filter(&(&1["role"] == "user")) |> List.last() |> Map.get("content")
    @right[said] || %{content: "I don't know."}
  end

  defp suite, do: JSON.decode!(File.read!(@fixture))

  defp write(dir, name, suite) do
    file = Path.join(dir, "#{name}.json")
    File.write!(file, if(is_binary(suite), do: suite, else: JSON.encode!(suite)))
    file
  end

  defp with_case(suite, kase), do: Map.update!(suite, "cases", &(&1 ++ [kase]))

  defp kase(id, question, expect, extra \\ %{}),
    do:
      Map.merge(
        %{"id" => id, "about" => id, "messages" => [%{"role" => "user", "content" => question}], "expect" => expect},
        extra
      )

  defp made, do: Make.made_file() |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)

  # What `fun` gives, with what it prints kept too, and `input` typed in.
  defp typed(input, fun) do
    me = self()
    out = capture_io([input: input], fn -> send(me, {:result, fun.()}) end)
    assert_received {:result, result}
    {result, out}
  end

  describe "the brief" do
    test "says the format from the checker's own rules, what's refused and why, and an example" do
      assert {:ok, brief} = CLI.call(~w(eval make --brief))
      assert brief == Added.brief()

      for {rule, _} <- Check.rules(), rule not in ~w(expand no_expand), do: assert(brief =~ ~s("#{rule}"))
      for {m, _} <- Check.matchers(), do: assert(brief =~ ~s({"#{m}": ...}))
      refute brief =~ "<!--"
      assert brief =~ "whittle eval make --draft NAME.json --json"
      assert brief =~ "whittle eval add NAME.json"
      for check <- ~w(format tools leaks secrets solvable trivial), do: assert(brief =~ "**#{check}**")
      assert brief =~ "{{ref NAME}}" and brief =~ "The checks refuse `documents`"
      # The example is one of Whittle's own suites' cases, as it is.
      assert brief =~ ~s("id":"one-call")
    end
  end

  describe "the checks that need no model" do
    test "a good suite passes, named as its file or as it says" do
      text = File.read!(@fixture)
      assert %{problems: [], name: "weather", suite: %{"cases" => [_, _, _, _]}} = Added.checks(text, "weather")
      assert %{problems: [], name: "dates"} = Added.checks(JSON.encode!(Map.put(suite(), "name", "dates")), "weather")
    end

    test "each problem says its case and which check found it" do
      broken =
        suite()
        |> with_case(kase("cap", "Is the capital Lisbon or Porto?", %{"answer" => [%{"contains" => "Lisbon"}]}))
        |> with_case(kase("snow", "Snow in Riga?", %{"call" => %{"name" => "get_snow", "args" => %{}}}))
        |> with_case(kase("odd", "Hi", %{"says" => "hello"}))
        |> Map.put("documents", %{})

      found = Added.checks(JSON.encode!(broken), "weather").problems
      assert %{case: "cap", check: "leaks"} = Enum.find(found, &(&1.case == "cap"))

      assert %{case: "snow", check: "tools", why: "Case snow expects a call to get_snow" <> _} =
               Enum.find(found, &(&1.case == "snow"))

      assert %{case: "odd", check: "format"} = Enum.find(found, &(&1.case == "odd"))
      assert %{case: nil, check: "format", why: ~s("documents" is only for Whittle's own refs suite) <> _} = hd(found)

      assert [%{check: "format", why: "It isn't a JSON object" <> _} | _] = Added.checks("not json", "x").problems
      assert [%{check: "name", why: "tools is one of Whittle's own" <> _}] = Added.checks(File.read!(@fixture), "tools").problems
      assert [%{check: "name"}] = Added.checks(File.read!(@fixture), "Not A Name").problems

      keyed = suite() |> Map.put("system", "Use sk-ant-api03-" <> String.duplicate("a", 90)) |> JSON.encode!()
      assert [%{check: "secrets"}] = Added.checks(keyed, "weather").problems
    end
  end

  describe "whittle eval make --draft" do
    test "runs every check, the reference too, says what to fix, and adds nothing", %{answer: answer, dir: dir} do
      # The reference can't do the leap year.
      Agent.update(answer, fn _ ->
        fn asked -> if right(asked)[:content] =~ "leap", do: %{content: "maybe"}, else: right(asked) end
      end)

      file = write(dir, "weather", suite())

      assert {:ok, json} = CLI.call(["eval", "make", "--draft", file, "--json"])
      r = JSON.decode!(json)
      assert %{"ok" => false, "name" => "weather", "cases" => 4, "dropped" => ["leap"], "reference" => "big"} = r
      assert [%{"case" => "leap", "check" => "solvable", "why" => "big couldn't do it: " <> _}] = r["problems"]
      assert r["skipped"] == nil
      assert_received {:asked, _}

      refute "weather" in Suite.yours()
      assert [%{"by" => "agent", "kept" => false, "kept_by_person" => false, "name" => "weather"} = line] = made()
      assert line["reference"]["name"] == "big"
      assert %{"dropped" => [%{"id" => "leap"}]} = line["checks"]

      # Said for a person.
      assert {:error, said} = quiet(fn -> CLI.call(["eval", "make", "--draft", file]) end)
      assert said =~ "leap, solvable: big couldn't do it"
    end

    test "a case every large model passes tells little", %{url: url, dir: dir} do
      {:ok, _} = Whittle.Teacher.add("small", "openai", at: url, model: "small-4B")
      file = write(dir, "weather", suite())

      assert {:ok, said} = quiet(fn -> CLI.call(["eval", "make", "--draft", file, "--reference", "big"]) end)
      assert said =~ "weather: 4 cases. It passes Whittle's checks."
      assert said =~ "small passed rain-oslo, no-weather, capital, leap too, so those tell you little."
      assert said =~ "To add it: whittle eval add #{file}"
    end

    test "with problems the checks that need no model find, no model is asked", %{dir: dir} do
      leaky = with_case(suite(), kase("cap", "Is the capital Lisbon or Porto?", %{"answer" => [%{"contains" => "Lisbon"}]}))
      file = write(dir, "weather", leaky)

      assert {:ok, json} = CLI.call(["eval", "make", "--draft", file, "--json"])

      assert %{
               "ok" => false,
               "problems" => [%{"case" => "cap", "check" => "leaks"}],
               "skipped" => %{"checks" => ["solvable", "trivial"]}
             } =
               JSON.decode!(json)

      refute_received {:asked, _}
      assert {:ok, json} = CLI.call(["eval", "make", "--draft", Path.join(dir, "nope.json"), "--json"])
      assert %{"ok" => false, "problems" => [%{"check" => "file"}]} = JSON.decode!(json)
      assert {:error, "Try: whittle eval make" <> _} = CLI.call(["eval", "make", "--draft", file, "--yes"])
    end
  end

  describe "whittle eval add" do
    test "a file: checked, shown, asked, kept, listed and logged", %{dir: dir} do
      file = write(dir, "weather", suite())

      # No.
      {result, out} = typed("n\n", fn -> CLI.call(["eval", "add", file]) end)
      assert result == {:ok, "Not added."}
      assert out =~ "weather: Reading the weather, and dates."
      assert out =~ "4 cases, from a file. They check: call, no_call, answer, json. Tools offered: get_weather."
      assert out =~ "weren't checked, as they need one"
      assert out =~ "Add it to #{Path.join(Suite.user_dir(), "weather.json")}? [y/N]"
      refute "weather" in Suite.yours()

      # Yes.
      {result, _} = typed("y\n", fn -> CLI.call(["eval", "add", file]) end)
      assert {:ok, "Added. Run it with: whittle eval LARGE --suite weather"} = result
      assert {:ok, %{"from" => "yours", "cases" => [_, _, _, _], "added" => %{"by" => "file"}}} = Suite.load("weather")

      # Again, it says it replaces it.
      {_, out} = typed("n\n", fn -> CLI.call(["eval", "add", file]) end)
      assert out =~ "It replaces the one there."

      assert {:ok, listed} = CLI.call(~w(eval suites))
      assert listed =~ ~r/weather\s+4 cases  yours, added from a file/
      assert listed =~ ~r/tools\s+14 cases  Whittle's/
      assert {:ok, json} = CLI.call(~w(eval suites --json))
      assert %{"origin" => "file", "from" => "yours"} = Enum.find(JSON.decode!(json)["suites"], &(&1["name"] == "weather"))
      assert %{"origin" => "whittle"} = Enum.find(JSON.decode!(json)["suites"], &(&1["name"] == "tools"))

      assert [%{"kept" => false}, %{"kept" => true, "kept_by_person" => true, "by" => "file"} = kept, %{"kept" => false}] = made()
      assert kept["subject"] == %{"kind" => "file", "name" => "weather", "hash" => Index.sha256(File.read!(file))}
      assert kept["suite"]["cases"] == suite()["cases"]
    end

    test "--yes adds without asking; one that fails the checks, or is called as Whittle's own, isn't", %{dir: dir} do
      assert {:ok, "Added." <> _} = quiet(fn -> CLI.call(["eval", "add", write(dir, "weather", suite()), "--yes"]) end)
      assert [%{"kept" => true, "kept_by_person" => false}] = made()

      assert {:error, why} = CLI.call(["eval", "add", write(dir, "json", suite()), "--yes"])
      assert why =~ "json doesn't pass Whittle's checks, so it wasn't added:\n- json is one of Whittle's own suites"

      leaky = with_case(suite(), kase("cap", "Is the capital Lisbon or Porto?", %{"answer" => [%{"contains" => "Lisbon"}]}))
      assert {:error, why} = CLI.call(["eval", "add", write(dir, "leaky", leaky), "--yes"])
      assert why =~ "- cap, Case cap: the user's own words have"
      refute "leaky" in Suite.yours()
      assert {:error, "There's no file called " <> _} = CLI.call(["eval", "add", Path.join(dir, "nope.json")])
      assert {:error, "Say which" <> _} = CLI.call(~w(eval add))
    end

    test "a shared one, from the index, checked against its pin", %{dir: _} do
      assert {:ok, found} = CLI.call(~w(eval search weather))
      assert found =~ ~r/weather\s+Reading the weather, and dates.  \(4 cases, by filipecabaco\)/
      assert found =~ "To add one: whittle eval add NAME"
      assert {:ok, "None found."} = CLI.call(~w(eval search nothing-like-it))

      {result, out} = typed("y\n", fn -> CLI.call(~w(eval add weather)) end)
      assert {:ok, "Added." <> _} = result
      assert out =~ "4 cases, shared in the index."
      assert {:ok, %{"added" => %{"by" => "index", "sha256" => sha}}} = Suite.load("weather")
      assert sha == Index.sha256(File.read!(@fixture))
      assert [%{"by" => "index", "kept" => true}] = made()
      assert {:ok, listed} = CLI.call(~w(eval suites))
      assert listed =~ "yours, added from the shared index"

      assert {:error, "There's no shared suite called nope" <> _} = CLI.call(~w(eval add nope))

      # What's downloaded isn't what was listed.
      get = Application.get_env(:whittle, :index_get)
      Application.put_env(:whittle, :index_get, fn url -> if url =~ "/evals/", do: {:ok, "{}"}, else: get.(url) end)
      on_exit(fn -> Application.put_env(:whittle, :index_get, get) end)
      assert {:error, "weather isn't what was listed, so it wasn't added."} = CLI.call(~w(eval add weather --yes))
    end
  end

  test "a shared suite's listing that isn't right, or could lead elsewhere, is left out" do
    text = File.read!(@fixture)
    e = Index.eval_entry(text, "weather", "someone/whittle-models", String.duplicate("a", 40), "someone")
    assert Index.eval_valid?(e)

    for bad <- [
          %{e | "path" => "evals/../models/x.json"},
          %{e | "path" => "evals/other.json"},
          %{e | "name" => "Weather"},
          %{e | "repo" => "someone/../x"},
          %{e | "cases" => 0},
          Map.put(e, "url", "https://example.com/x.json")
        ] do
      refute Index.eval_valid?(bad), inspect(bad)
    end

    list = JSON.encode!(%{"models" => [], "evals" => [e, %{e | "sha256" => "nope"}]})
    assert Index.eval_entries(list) == [e]
    assert Index.eval_entries(JSON.encode!(%{"models" => []})) == []
  end

  describe "whittle eval remove" do
    test "asks first, and leaves Whittle's own", %{dir: dir} do
      quiet(fn -> CLI.call(["eval", "add", write(dir, "weather", suite()), "--yes"]) end)

      {result, out} = typed("n\n", fn -> CLI.call(~w(eval remove weather)) end)
      assert result == {:ok, "Not removed."}
      assert out =~ "Remove weather"
      assert "weather" in Suite.yours()

      {result, _} = typed("y\n", fn -> CLI.call(~w(eval remove weather)) end)
      assert result == {:ok, "Removed weather."}
      refute "weather" in Suite.yours()

      assert {:error, "tools is one of Whittle's own suites, and stays."} = CLI.call(~w(eval remove tools --yes))
      assert {:error, "You have no suite called weather" <> _} = CLI.call(~w(eval remove weather --yes))
    end
  end

  describe "over MCP" do
    defp mcp(name, arguments) do
      %{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}}
      |> JSON.encode!()
      |> MCP.handle(fn _ -> flunk("It wasn't to be asked.") end)
      |> Map.fetch!(:result)
    end

    test "eval_brief and eval_check are offered, and nothing that adds one" do
      tools = (%{jsonrpc: "2.0", id: 1, method: "tools/list"} |> JSON.encode!() |> MCP.handle()).result.tools
      names = Enum.map(tools, & &1.name)
      assert "eval_brief" in names and "eval_check" in names
      refute Enum.any?(names, &(&1 =~ ~r/eval_(add|install|save)/))
      check = Enum.find(tools, &(&1.name == "eval_check"))
      assert check.inputSchema.required == ["suite"]
      assert check.inputSchema.properties.with_models.type == "boolean"

      assert %{isError: false, content: [%{text: brief}]} = mcp("eval_brief", %{})
      assert brief == Added.brief()
    end

    test "eval_check runs the checks that need no model, and the rest only if asked" do
      leaky = with_case(suite(), kase("cap", "Is the capital Lisbon or Porto?", %{"answer" => [%{"contains" => "Lisbon"}]}))
      r = mcp("eval_check", %{suite: JSON.encode!(leaky), name: "weather"})
      assert %{isError: false, structuredContent: %{ok: false, problems: [%{case: "cap", check: "leaks"}]}} = r
      assert hd(r.content).text =~ "cap, leaks: Case cap: the user's own words have"

      r = mcp("eval_check", %{suite: suite(), name: "weather"})
      assert %{ok: true, cases: 4, skipped: %{checks: ["solvable", "trivial"]}} = r.structuredContent
      assert hd(r.content).text =~ "Ask for them with with_models"
      refute_received {:asked, _}
      assert [%{"by" => "agent", "kept" => false}, %{"by" => "agent"}] = made()

      r = mcp("eval_check", %{suite: suite(), name: "weather", with_models: true})
      assert %{ok: true, reference: "big", skipped: nil} = r.structuredContent
      assert_received {:asked, _}

      assert %{isError: true} = mcp("eval_check", %{})
    end
  end

  defp quiet(fun) do
    me = self()
    capture_io(fn -> send(me, {:result, fun.()}) end)
    assert_received {:result, result}
    result
  end
end
