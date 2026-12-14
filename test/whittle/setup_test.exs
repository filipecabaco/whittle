defmodule Whittle.SetupTest do
  use ExUnit.Case
  alias Whittle.{Engine, Models, Preflight, Setup, Share}

  setup do: {:ok, home: Whittle.TestEnv.home("setup", models: [])}

  # Does what uv would, without going anywhere, and says what it was asked.
  defp uv(home, fail \\ nil) do
    me = self()

    fn args ->
      send(me, {:uv, args})

      cond do
        fail && hd(args) == fail ->
          {"no network", 1}

        args == ["get"] ->
          File.mkdir_p!(Path.join(home, "bin"))
          File.write!(Path.join(home, "bin/uv"), "")
          {"", 0}

        hd(args) == "sync" ->
          File.mkdir_p!(Path.join(home, "worker/.venv/bin"))
          File.write!(Path.join(home, "worker/.venv/bin/python"), "")
          {"", 0}

        true ->
          {"", 0}
      end
    end
  end

  defp asked(answers) do
    me = self()

    fn question ->
      send(me, {:asked, question})
      Enum.find_value(answers, false, fn {about, yes} -> question =~ about && yes end)
    end
  end

  defp said(lines), do: fn line -> send(lines, {:said, line}) end

  defp ran do
    receive do
      {:uv, ["sync" | _]} -> [:mlx | ran()]
      {:uv, ["get"]} -> [:uv | ran()]
      {:uv, ["run" | args]} -> [List.last(args) | ran()]
    after
      0 -> []
    end
  end

  defp questions do
    receive do
      {:asked, q} -> [q | questions()]
    after
      0 -> []
    end
  end

  test "with nobody there, nothing is asked, and only MLX, which was asked for, is installed", %{home: home} do
    assert {:ok, tries} = Setup.start(run: uv(home), find: fn _ -> "/somewhere/uv" end, say: said(self()))
    assert ran() == [:mlx]
    assert Setup.mlx?()
    # No model's been added, so there's nothing to try that one would take.
    refute tries =~ ~s(whittle run "what time is it in tokyo")
    assert Models.all() == []

    assert tries =~
             "Not set up yet. When you want it:\n  whittle setup tiny\n  whittle setup medium\n  whittle setup memory\n  whittle setup --models"

    assert tries =~ "whittle check"
    refute tries =~ "turn this into json"
    assert_received {:said, "What runs the models:\n" <> shown}
    assert shown =~ "Not yet  MLX: Not installed, about 400 MB"
    refute shown =~ "Next:"
  end

  test "uv is only got when someone says so, and nothing else can be done without it", %{home: home} do
    assert {:ok, tries} = Setup.start(run: uv(home), find: fn _ -> nil end, ask: asked([]), say: said(self()))
    assert ran() == []
    assert [q] = questions()
    assert q =~ "uv isn't here" and q =~ "about 20 MB" and q =~ Path.join(home, "bin")
    assert tries =~ "whittle setup --uv"
    refute tries =~ "whittle setup tiny"
    refute Setup.mlx?()
  end

  test "each download is asked about first, saying how big it is and what it's for", %{home: home} do
    assert {:ok, tries} =
             Setup.start(
               run: uv(home),
               find: fn _ -> nil end,
               ask: asked([{"uv isn't here", true}, {"medium", true}, {"starter set", true}]),
               say: said(self())
             )

    assert ran() == [:uv, :mlx, Models.base(%{"size" => "medium"})]
    assert [uv, tiny, medium, memory, models, decider] = questions()
    assert memory =~ "embedding model for memory (about 350 MB)" and memory =~ "Qwen3-Embedding" and memory =~ "[y/N]"
    assert decider =~ "Laya, about 0.8 GB, and PyTorch" and decider =~ "[y/N]"
    refute Whittle.Decider.wanted?()
    assert models =~ "starter set" and models =~ "to-json" and models =~ "[y/N]"
    assert uv =~ "[y/N]"
    assert tiny =~ "tiny model (about 1.7 GB)" and tiny =~ "pick a command"
    assert medium =~ "medium model (about 3 GB)" and medium =~ "to-json"
    assert Setup.uv(fn _ -> nil end) == Path.join(home, "bin/uv")
    assert Setup.downloaded?("medium")
    refute Setup.downloaded?("tiny")
    refute Setup.downloaded?("memory")
    assert tries =~ "whittle setup memory"
    assert tries =~ "turn this into json"
    assert tries =~ "whittle setup tiny"
    refute tries =~ "whittle setup medium"
  end

  test "--yes does it all without asking, and what's done isn't done again", %{home: home} do
    never = fn q -> flunk("asked: #{q}") end
    assert {:ok, tries} = Setup.start(run: uv(home), find: fn _ -> nil end, ask: never, yes: true, say: said(self()))
    assert ran() == [:uv, :mlx, Models.base(%{"size" => "tiny"}), Models.base(%{"size" => "medium"}), Whittle.Memory.model()]
    assert Setup.downloaded?("memory")
    refute tries =~ "Not set up yet"
    assert tries =~ ~s(whittle run "what time is it in tokyo")
    assert Enum.sort(Enum.map(Models.all(), & &1["name"])) == Setup.starter()
    # The decider is optional, so --yes leaves it, and says how to have it.
    refute Whittle.Decider.wanted?()
    assert tries =~ "whittle setup decider"

    # Only the decider, which is optional and isn't set up, is asked about again.
    decider = fn q -> if q =~ "Set up the decider?", do: false, else: never.(q) end
    assert {:ok, _} = Setup.start(run: uv(home), find: fn _ -> nil end, ask: decider, say: said(self()))
    assert ran() == []
  end

  # uv sync takes away what it isn't asked for, so once the decider's wanted, every sync asks for it.
  test "the decider is set up only when asked for, and every uv command keeps it after", %{home: home} do
    assert {:ok, _} = Setup.start(run: uv(home), find: fn _ -> "/x/uv" end, decider: true, say: said(self()))
    assert_received {:uv, ["sync", "--quiet", "--project", _, "--extra", "decide"]}

    assert_received {:uv,
                     [
                       "run",
                       "--quiet",
                       "--project",
                       _,
                       "--extra",
                       "decide",
                       "hf",
                       "download",
                       "--quiet",
                       "convaiinnovations/laya" | rest
                     ]}

    assert ["--revision", _, "--include", "model.safetensors", "--include", "rl_agent_config.json" | _] = rest
    refute Enum.any?(rest, &(&1 =~ ~r/multilingual|typed-decisions/))
    assert List.last(rest) == Path.join(home, "decider/base")
    assert Whittle.Decider.downloaded?()

    assert {:ok, _} = Setup.mlx(uv(home))
    assert_received {:uv, ["sync", "--quiet", "--project", _, "--extra", "decide"]}
    assert {:ok, _} = Setup.download("tiny", uv(home))
    assert_received {:uv, ["run", "--quiet", "--project", _, "--extra", "decide", "hf", "download", "--quiet", _]}
  end

  test "a decider that couldn't be installed isn't asked for by the next sync", %{home: home} do
    assert {:error, "Couldn't set up the decider: no network"} = Setup.decider(uv(home, "sync"))
    refute Whittle.Decider.wanted?()
    assert {:ok, _} = Setup.mlx(uv(home))
    assert_received {:uv, ["sync", "--quiet", "--project", _]}
  end

  test "with no models, check says so, and setup offers the starter set from the index, shown as any added one is" do
    shown = Preflight.shown(Preflight.parts(find: fn _ -> "/x/uv" end))
    assert shown =~ "Not yet  Models: None added. Whittle has none of its own\n           Next: whittle setup"

    assert {:ok, _} =
             Setup.start(run: uv(home()), find: fn _ -> "/x/uv" end, ask: asked([{"starter set", true}]), say: said(self()))

    assert_received {:said, "docker: Docker containers and OrbStack on this Mac\n" <> _}
    assert_received {:said, "Added 18 of the starter set."}
    assert Setup.missing() == []
    assert "docker" in Enum.map(Whittle.Kit.all(), & &1["name"])
    assert Preflight.shown(Preflight.parts(find: fn _ -> "/x/uv" end)) =~ "Ready    Models: 18 added"
  end

  test "someone upgrading, who had the models Whittle came with, is offered them again" do
    Whittle.TestEnv.models("git")
    assert Preflight.shown(Preflight.parts(find: fn _ -> "/x/uv" end)) =~ "Ready    Models: 1 added, 18 of the starter set not"
    assert {:ok, tries} = Setup.start(run: uv(home()), find: fn _ -> "/x/uv" end, ask: asked([]), say: said(self()))
    assert [q] = Enum.filter(questions(), &(&1 =~ "Add the starter set"))
    assert q =~ "bluetooth, curl, docker"
    assert tries =~ "whittle setup --models"
  end

  test "at a terminal, the starter set is the answer Enter gives, and it can be changed by typing names" do
    choose = fn answers ->
      me = self()
      left = :counters.new(1, [])

      fn question ->
        send(me, {:chose, question})
        :counters.add(left, 1, 1)
        Enum.at(answers, :counters.get(left, 1) - 1)
      end
    end

    # Only the starter set is chosen; the rest is still yes or no.
    no = fn q -> if q =~ "Add the starter set", do: flunk("asked: #{q}"), else: false end
    start = &Setup.start(run: uv(home()), find: fn _ -> "/x/uv" end, ask: no, say: said(self()), choose: &1)

    assert {:ok, _} = start.(choose.(["timezone jq, nope!\n", "timezone, jq\n"]))
    assert_received {:chose, q}
    assert q =~ "The starter set it recommends, from the shared index:\n  bluetooth, curl, docker" and q =~ "[Y/n/names]"
    assert_received {:said, "nope! isn't a model's name." <> _}
    assert_received {:said, "Added 2 of the 2 chosen."}
    assert Enum.sort(Enum.map(Models.all(), & &1["name"])) == ["jq", "timezone"]

    # Enter takes what's left of it.
    assert {:ok, _} = start.(choose.(["\n"]))
    assert_received {:said, "Added 16 of the starter set."}
    assert Setup.missing() == []
  end

  test "n, or nobody there to answer, adds none, and says how to later" do
    for answer <- ["n\n", :eof, nil] do
      assert {:ok, tries} =
               Setup.start(run: uv(home()), find: fn _ -> "/x/uv" end, say: said(self()), choose: fn _ -> answer end)

      assert tries =~ "whittle setup --models"
      assert Models.all() == []
    end
  end

  test "what's typed is the starter set, nothing, or names" do
    names = ~w(jq timezone)
    assert Setup.chosen("\n", names) == {:ok, names}
    assert Setup.chosen("Y\n", names) == {:ok, names}
    assert Setup.chosen("no\n", names) == {:ok, []}
    assert Setup.chosen("plain,  triage plain\n", names) == {:ok, ["plain", "triage"]}
    assert Setup.chosen("Plain\n", names) == {:ok, ["plain"]}
    assert {:error, "jq! isn't a model's name. Type names such as jq timezone."} = Setup.chosen("jq!\n", names)
    assert Setup.chosen(:eof, names) == {:ok, []}
  end

  test "the starter set recommended is the index's, if it names one, of those it lists" do
    index = fn starter ->
      list = JSON.encode!(%{"format" => 1, "models" => [], "starter" => starter})
      fn _ -> {:ok, list} end
    end

    assert Setup.recommended() == Setup.starter()
    assert Setup.recommended(fn _ -> {:error, "offline"} end) == Setup.starter()
    # It lists none of them, so it's Whittle's own.
    assert Setup.recommended(index.(["jq"])) == Setup.starter()

    get = Whittle.TestEnv.index()
    {:ok, text} = get.(Whittle.Index.url())
    named = text |> JSON.decode!() |> Map.put("starter", ["jq", "timezone", "not-listed"]) |> JSON.encode!()
    assert Setup.recommended(fn url -> if url == Whittle.Index.url(), do: {:ok, named}, else: get.(url) end) == ["jq", "timezone"]
    assert Whittle.Index.starter(named) == ["jq", "timezone", "not-listed"]
    assert Whittle.Index.starter(JSON.encode!(%{"starter" => ["Bad Name"]})) == nil
    assert Whittle.Index.starter(text) == nil
  end

  # A lab runs code on this Mac, so --yes never agrees to one: only someone who's there can.
  test "a starter model with a lab is asked about on its own, and --yes never adds it" do
    lab = fn
      "namer" -> Share.fetch("test/fixtures/models/elixir/")
      name -> Share.fetch(name)
    end

    never = fn q -> if q =~ "lab", do: false, else: flunk("asked: #{q}") end

    assert {:ok, _} =
             Setup.start(run: uv(home()), find: fn _ -> "/x/uv" end, yes: true, ask: never, fetch: lab, say: said(self()))

    assert_received {:said, "Not added: elixir has a lab" <> _}
    refute "elixir" in Enum.map(Models.all(), & &1["name"])
    assert Setup.missing() == ["namer"]

    labbed = fn q -> q =~ "elixir has a lab, which runs code on this Mac. Add it, and let its lab run?" end

    assert {:ok, _} =
             Setup.start(run: uv(home()), find: fn _ -> "/x/uv" end, yes: true, ask: labbed, fetch: lab, say: said(self()))

    assert "elixir" in Enum.map(Models.all(), & &1["name"])
  end

  defp home, do: Models.home()

  test "a flag says yes or no to one, whatever --yes says", %{home: home} do
    assert {:ok, _} =
             Setup.start(run: uv(home), find: fn _ -> "/x/uv" end, yes: true, medium: false, memory: false, say: said(self()))

    assert ran() == [:mlx, Models.base(%{"size" => "tiny"})]
  end

  test "the memory's embedding model downloads as a size does, and check says meaning search is ready", %{home: home} do
    assert {:ok, _} = Setup.mlx(uv(home))
    _ = ran()
    assert {:ok, "Memory's meaning search is ready."} = Setup.download("memory", uv(home))
    assert ran() == [Whittle.Memory.model()]
    assert Setup.downloaded?("memory")
    refute Setup.downloaded?("medium")

    assert Preflight.shown(Preflight.parts(find: fn _ -> "/x/uv" end)) =~
             "Ready    Memory's meaning search: Searched by meaning and words"
  end

  test "what goes wrong is said, and stops it", %{home: home} do
    assert {:error, "Couldn't install MLX: no network"} =
             Setup.start(run: uv(home, "sync"), find: fn _ -> "/x/uv" end, yes: true, say: said(self()))

    assert ran() == [:mlx]
    assert {:error, "Install MLX first. Run: whittle setup"} = Setup.download("medium", uv(home))
  end

  test "whittle check says what to run next for each that isn't ready", %{home: home} do
    parts = Preflight.parts(find: fn _ -> nil end)

    assert Enum.map(parts, & &1.id) -- [:serving] == [
             :uv,
             :mlx,
             :tiny,
             :medium,
             :models,
             :large,
             :loaded,
             :serve_specialists,
             :orchestrator,
             :decider,
             :memory,
             :stats,
             :mcp_web
           ]

    shown = Preflight.shown(parts)
    assert shown =~ "Web pages for MCP agents: Off. Turn it on with: whittle mcp web on"
    assert shown =~ "Small models first in whittle serve: On"
    assert shown =~ "Not yet  uv: Not found, about 20 MB\n           Next: whittle setup"
    assert shown =~ "Not yet  Medium model: Not downloaded, about 3 GB\n           Next: whittle setup medium"
    assert shown =~ "Next: whittle large add NAME mlx MODEL"

    assert shown =~
             "Not yet  Memory's meaning search: Words only. The embedding model isn't downloaded, about 350 MB\n           Next: whittle setup memory"

    # Another engine needs nothing downloaded.
    Engine.put("medium", "openai", at: "http://localhost:11434/v1", model: "qwen3.5:4b")
    assert {:ok, _} = Setup.mlx(uv(home))
    shown = Preflight.shown(Preflight.parts(find: fn _ -> "/x/uv" end))
    assert shown =~ "Ready    Medium model: Runs on openai"
    assert shown =~ "Ready    MLX: Installed"
    refute shown =~ "Installed\n           Next:"
  end

  # It downloads no large model: it only offers one that's already downloaded.
  test "a large model already downloaded is offered, and only added when someone says so", %{home: home} do
    alias Whittle.Teacher
    Whittle.TestEnv.put(%{"HF_HOME" => Path.join(home, "hf")})
    opts = [run: uv(home), find: fn _ -> "/x/uv" end, say: said(self())]

    # Not downloaded: not asked.
    assert {:ok, _} = Setup.start([ask: asked([])] ++ opts)
    refute Enum.any?(questions(), &(&1 =~ "large model"))

    File.mkdir_p!(Path.join(home, "hf/hub/models--mlx-community--Qwen3.5-9B-MLX-4bit/snapshots"))
    assert {:ok, tries} = Setup.start([ask: asked([])] ++ opts)
    assert [q] = Enum.filter(questions(), &(&1 =~ "large model"))
    assert q =~ "mlx-community/Qwen3.5-9B-MLX-4bit is already downloaded" and q =~ "[y/N]"
    assert Teacher.all() == %{}
    assert tries =~ "  whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit"

    assert {:ok, _} = Setup.start([ask: asked([{"already downloaded", true}])] ++ opts)
    assert Teacher.default() == "qwen"
    assert %{"kind" => "mlx", "model" => "mlx-community/Qwen3.5-9B-MLX-4bit", "port" => 8093} = Teacher.engine()
    refute Enum.any?(ran(), &(is_binary(&1) and &1 =~ "Qwen3.5-9B"))

    # There's one now, so it isn't asked again, and check says so.
    _ = questions()
    assert {:ok, _} = Setup.start([ask: asked([])] ++ opts)
    refute Enum.any?(questions(), &(&1 =~ "large model"))
    assert Preflight.shown(Preflight.parts(find: fn _ -> "/x/uv" end)) =~ "Ready    Large models: qwen (mlx, the default)"
  end

  defmodule Releases do
    import Plug.Conn
    def init(opts), do: opts

    def call(%{path_info: [file]} = conn, files) do
      case files[file] do
        nil -> send_resp(conn, 404, "")
        body -> send_resp(conn, 200, body)
      end
    end
  end

  # uv.sh is Whittle's own, so the packed binary may run it, and the uv it gets.
  test "uv is got from its release, only if it matches its SHA-256", %{home: home} do
    tar = Path.join(home, "uv.tar.gz")
    File.mkdir_p!(home)
    :ok = :erl_tar.create(~c"#{tar}", [{~c"uv-aarch64-apple-darwin/uv", "#!/bin/sh\necho uv 9.9\n"}], [:compressed])
    body = File.read!(tar)
    name = "uv-aarch64-apple-darwin.tar.gz"
    sum = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)

    for {sha, ok} <- [{"#{String.duplicate("0", 64)}  #{name}\n", false}, {"#{sum}  #{name}\n", true}] do
      files = %{name => body, "#{name}.sha256" => sha}
      server = start_supervised!({Bandit, plug: {Releases, files}, port: 0, ip: :loopback, startup_log: false}, id: :releases)
      {:ok, {_, port}} = ThousandIsland.listener_info(server)
      Whittle.TestEnv.put(%{"WHITTLE_UV_URL" => "http://127.0.0.1:#{port}"})

      if ok do
        assert {:ok, "uv is in " <> _} = Setup.get_uv()
        assert File.read!(Path.join(home, "bin/uv")) =~ "uv 9.9"
      else
        assert {:error, "Couldn't get uv: uv's SHA-256 didn't match" <> _} = Setup.get_uv()
        refute File.exists?(Path.join(home, "bin/uv"))
      end

      stop_supervised!(:releases)
    end
  end
end
