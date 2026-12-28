defmodule Whittle.ChainTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{Chain, CLI, Desk, Kit, MCP, Models, Share}

  setup do
    Whittle.TestEnv.home("chain", models: ~w(curl jq schedule plain repo-stats))
    :ok
  end

  test "a chain is listed as one, and has an MCP tool only if each step could answer there" do
    assert Whittle.Decide.said() =~ ~r/repo-stats +chain +Stars/
    # Its first step always fetches, which only the person can have done.
    names = Enum.map(MCP.model_tools(), & &1.tool)
    refute "repo-stats" in names or "curl" in names
    assert "plain" in names and "schedule" in names
  end

  @repo ~s({"full_name":"filipecabaco/whittle","stargazers_count":12,"forks_count":3,"open_issues_count":4,"pushed_at":"2026-12-01T10:00:00Z","owner":{"login":"filipecabaco"},"description":"x"})

  defp chain(more \\ %{}) do
    Map.merge(
      %{
        "name" => "mine",
        "kind" => "chain",
        "about" => "x",
        "steps" => [
          %{"model" => "curl", "request" => "get https://a.example.com/{repo}"},
          %{"model" => "jq", "request" => "name"}
        ]
      },
      more
    )
  end

  defp check(m), do: m |> JSON.encode!() |> Share.check()

  defp added(m) do
    {:ok, m} = check(m)
    {:ok, _} = Share.add(m)
    {:ok, m} = Models.get(m["name"])
    m
  end

  # The web is made up here, and says what was asked of it; jq is real.
  defp web(body) do
    test = self()

    fn plan ->
      Kit.go(plan, fn
        "/usr/bin/jq", args ->
          System.cmd("/usr/bin/jq", args, stderr_to_stdout: true)

        "/usr/bin/curl", args ->
          send(test, {:curl, List.last(args)})
          {body, 0}
      end)
    end
  end

  test "a chain only names models, a few, and never itself or what Whittle doesn't know" do
    assert {:ok, %{"steps" => [_, _]}} = check(chain())
    step = %{"model" => "jq", "request" => "x"}

    for {m, said} <- [
          {chain(%{"steps" => [step]}), "has 1 steps, and a chain has 2 to 6"},
          {chain(%{"steps" => List.duplicate(step, 7)}), "has 7 steps"},
          {chain(%{"steps" => [step, Map.put(step, "run", ["curl", "https://a.example.com"])]}), "has a step that isn't"},
          {chain(%{"steps" => [step, %{"model" => "Bad Name", "request" => "x"}]}), "has a step that isn't"},
          {chain(%{"commands" => [%{"name" => "go", "about" => "x", "run" => ["curl", "https://a.example.com"]}]}),
           "only names models"},
          {chain(%{"steps" => [step, %{"model" => "mine", "request" => "x"}]}), "names itself"},
          {chain(%{"steps" => [step, %{"model" => "jq", "request" => "{file}"}]}), "uses {file}"},
          {chain(%{"steps" => [%{"model" => "jq", "request" => "{data}"}, step]}), "uses {data} in its first step"},
          {Map.delete(chain(), "steps"), "is a chain with no steps"}
        ] do
      assert {:error, why} = check(m)
      assert why =~ said, said
    end

    # Adding one shows what it asks of each model.
    assert Share.summary(chain()) =~ "1. curl: get https://a.example.com/{repo}\n    2. jq: name"
  end

  test "each step is about what the one before gave, and the tests it comes with pass" do
    {:ok, m} = Models.get("repo-stats")
    tests = "test/fixtures/models/repo-stats/tests.json" |> File.read!() |> JSON.decode!()

    for [request, want] <- tests do
      assert {:ok, out} = Chain.run(m, request, nil, %{go: web(@repo)}), request
      assert_received {:curl, "https://api.github.com/repos/" <> repo}
      assert request =~ repo

      for said <- JSON.decode!(want)["has"],
          do: assert(out =~ said or (said =~ "/" and out =~ "filipecabaco/whittle"), "#{request}: #{said} in #{out}")

      refute out =~ "description"
    end

    # The last step as it came, for another program.
    assert {:ok, raw} = Chain.run(m, "repo stats for a/b", nil, %{go: web(@repo), raw: true})
    assert %{"stargazers_count" => 12} = JSON.decode!(raw)

    assert {:error, "Step 1 of repo-stats, curl: Say which repository, as owner/name."} =
             Chain.run(m, "repo stats", nil, %{go: web(@repo)})
  end

  test "a step that changes something asks first, as it would alone" do
    m =
      added(
        chain(%{
          "steps" => [
            %{"model" => "jq", "request" => "name"},
            %{"model" => "schedule", "request" => "remind me at 5pm to call {data}"}
          ]
        })
      )

    go = fn plan ->
      send(self(), {:went, Kit.shown(plan)})
      {:ok, "Done."}
    end

    asked = fn shown ->
      send(self(), {:asked, shown})
      false
    end

    assert {:declined, %{step: 2, model: "schedule"}} = Chain.run(m, "x", ~s({"name": "Ada"}), %{go: go, agree: asked})
    assert_received {:asked, shown}
    assert shown =~ "call Ada"
    refute_received {:went, _}

    assert {:ok, _} = Chain.run(m, "x", ~s({"name": "Ada"}), %{go: go, agree: fn _ -> true end})
    assert_received {:went, _}
  end

  test "a chain needs what it names, added, and never another chain; and passes on only so much" do
    m =
      added(
        chain(%{
          "steps" => [%{"model" => "curl", "request" => "get https://a.example.com/x"}, %{"model" => "nope", "request" => "x"}]
        })
      )

    assert Chain.missing(m) == ["nope"]
    assert {:error, "mine uses nope, which isn't added. To add it: whittle add nope"} = Chain.run(m, "x")
    refute Chain.ready?(m)
    refute "mine" in Enum.flat_map(Whittle.Decide.all(), fn g -> Enum.map(g.models, & &1.name) end)

    inner = added(chain(%{"name" => "inner"}))

    outer =
      added(
        chain(%{"name" => "outer", "steps" => [%{"model" => "inner", "request" => "x"}, %{"model" => "jq", "request" => "x"}]})
      )

    assert {:error, "outer names inner, which is a chain itself, and a chain can't."} = Chain.run(outer, "x")

    big = String.duplicate("a", 200_001)

    assert {:error, "Step 1 of inner, curl: It gave more than a chain passes on" <> _} =
             Chain.run(inner, "a/b", nil, %{go: fn _ -> {:ok, big} end})
  end

  test "an agent's small_model looks at each step as it would alone, and passes data on" do
    assert {:error, why} = Desk.look("repo stats for a/b", "repo-stats")
    assert why =~ "Only the person can have that fetched"

    m =
      added(
        chain(%{
          "name" => "pick-twice",
          "steps" => [%{"model" => "jq", "request" => "the users"}, %{"model" => "jq", "request" => "how many"}]
        })
      )

    assert {:ok, "2"} = Desk.look("x", m["name"], ~s({"users": [1, 2]}))

    assert {:ok, "2", "pick-twice"} = MCP.small("x", "pick-twice", ~s({"users": [1, 2]}))
  end

  test "whittle run picks it like any model, or by name" do
    assert {:error, "Step 1 of repo-stats, curl: Say which repository, as owner/name."} =
             CLI.command(["run", "repo stats", "--model", "repo-stats"])

    assert CLI.Answer.run_model("repo stats for filipecabaco/whittle", sort: fn _ -> nil end) == "repo-stats"
  end

  test "adding a chain shows its steps, and offers what it uses, asking first" do
    Whittle.TestEnv.home("chain add", models: [])

    out = capture_io("y\nn\n", fn -> CLI.main(["add", "test/fixtures/models/repo-stats/"]) end)
    assert out =~ "1. curl: get https://api.github.com/repos/{repo}"
    assert out =~ "It uses curl, jq, which aren't added."
    assert out =~ "It won't run until they're added: whittle add curl jq"
    assert {:ok, _} = Models.get("repo-stats")
  end

  @tag :macos
  test "--raw gives what jq gave, to pipe on, and --file finds a file through a link" do
    dir = Path.join(System.tmp_dir!(), "whittle-raw-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "real"))
    File.ln_s!(Path.join(dir, "real"), Path.join(dir, "link"))
    on_exit(fn -> File.rm_rf!(dir) end)
    File.write!(Path.join([dir, "real", "x.json"]), ~s({"users": ["Ada", "Bo"]}))

    linked = Path.join([dir, "link", "x.json"])
    assert CLI.Given.real(linked) == CLI.Given.real(Path.join([dir, "real", "x.json"]))
    refute CLI.Given.real(linked) =~ "/link/"
    if match?({:unix, :darwin}, :os.type()), do: assert(CLI.Given.real("/tmp/x.json") == "/private/tmp/x.json")

    run = fn argv -> capture_io(:stderr, fn -> send(self(), {:out, capture_io(fn -> CLI.main(argv) end)}) end) end
    run.(["run", "the users", "--file", linked])
    assert_received {:out, "Ada\nBo\n"}
    run.(["run", "the users", "--file", linked, "--raw"])
    assert_received {:out, ~s(["Ada","Bo"]\n)}
  end
end
