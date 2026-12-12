defmodule Whittle.DeciderTest do
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Decide, Decider, Decider.Data, Engine, Models}

  # Laya, as laya-serve answers: only with its key, and turning away an empty decision.
  defmodule Laya do
    @behaviour Plug
    import Plug.Conn
    def init(test), do: test

    def call(conn, test) do
      {:ok, body, conn} = read_body(conn)
      key = get_req_header(conn, "authorization")

      cond do
        key != ["Bearer " <> :persistent_term.get({__MODULE__, :key})] ->
          send_resp(conn, 401, "")

        conn.path_info == ["v1", "route"] ->
          send_resp(conn, 400, "")

        conn.path_info == ["v1", "systemone"] ->
          asked = JSON.decode!(body)
          send(test, {:laya, asked})
          answer(conn, asked["state"])
      end
    end

    defp answer(conn, state) do
      {choice, confidence} =
        cond do
          state =~ "boom" -> {:error, 0}
          state =~ "odd" -> {"nope", 0.9}
          state =~ "keyboard" -> {"bluetooth", 0.95}
          state =~ "unsure" -> {"curl", 0.1}
          true -> {"none", 0.8}
        end

      if choice == :error,
        do: send_resp(conn, 500, ~s({"detail":"inference failed"})),
        else:
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            200,
            JSON.encode!(%{answers: %{helper: %{type: "choice", choice: choice, confidence: 0.5, answer_confidence: confidence}}})
          )
    end
  end

  setup do
    home = Whittle.TestEnv.home("decider")
    # Set up, as whittle setup decider leaves it, but with nothing downloaded or installed.
    File.mkdir_p!(Path.dirname(Engine.laya_serve()))
    File.write!(Engine.laya_serve(), "")
    Decider.downloaded()
    {:ok, home: home}
  end

  defp fake_laya(key \\ nil) do
    :persistent_term.put({Laya, :key}, key || Engine.key(%{"kind" => "laya"}))
    {:ok, server} = Bandit.start_link(plug: {Laya, self()}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    port
  end

  # A Laya taught here, at `port`, in use: as a passing teach leaves it.
  defp in_use(port, record \\ %{}) do
    File.mkdir_p!(Decider.model_dir())
    File.write!(Path.join(Decider.model_dir(), "rl_agent_config.json"), "{}")

    record =
      Map.merge(%{"date" => "2026-12-12", "fingerprint" => Decider.fingerprint(), "cutoff" => 0.5, "passed" => true}, record)

    Models.write_json(Path.join(Decider.model_dir(), "whittle.json"), record)
    Models.write_json(Path.join(Decider.dir(), "settings.json"), %{"use" => "laya", "port" => port})
  end

  describe "what it's taught from" do
    test "each offered model's requests and examples, none's own, and typos, with a quarter held out the same each time" do
      items = Data.items()
      offered = Decide.offered()
      names = Enum.map(offered, &elem(&1, 0))
      assert Enum.all?(items, &(&1.label in names))

      {name, _, [example | _]} = Enum.find(offered, fn {n, _, _} -> n != "none" end)
      assert %{label: ^name} = Enum.find(items, &(&1.text == example))

      # An example whose command is none is for none.
      {:ok, timezone} = Models.find("timezone")
      assert ["set an alarm", "none"] in timezone["examples"]
      assert %{label: "none"} = Enum.find(items, &(&1.text == "set an alarm"))
      assert %{label: "none"} = Enum.find(items, &(&1.text == "Who wrote Don Quixote?"))
      assert items == Data.items()

      # Taught with retro, so it's what it handles.
      Models.add_requests("timezone", ["hour in reykjavik please"])
      assert %{label: "timezone"} = Enum.find(Data.items(), &(&1.text == "hour in reykjavik please"))

      # Typos, the same each time, on the same side as what they're made from.
      assert Data.typos("what time is it in tokyo", 2) == Data.typos("what time is it in tokyo", 2)
      assert [_ | _] = typos = Data.typos("what time is it in tokyo", 2)
      assert Enum.all?(typos, &(String.jaro_distance(&1, "what time is it in tokyo") > 0.9))
      eval = Enum.find(items, &(&1.text == example)).eval
      assert Enum.all?(Data.typos(example, 2), fn t -> Enum.all?(items, &(&1.text != t or &1.eval == eval)) end)

      held = Enum.count(items, & &1.eval) / length(items)
      assert held > 0.1 and held < 0.4
    end

    test "a request said to be for two is left out" do
      Models.add_requests("timezone", ["set an alarm"])
      refute Enum.any?(Data.items(), &(&1.text == "set an alarm"))
    end

    test "rows are written as laya-train reads them", %{home: home} do
      items = Data.items()
      counts = Data.write(Path.join(home, "data"), items, Data.question())
      assert counts.train + counts.eval == length(items)

      [row | _] =
        home |> Path.join("data/train.jsonl") |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)

      assert %{
               "state" => _,
               "questions" => %{"helper" => %{"type" => "choice", "criteria" => criteria}},
               "expected" => %{"helper" => _}
             } = row

      assert Map.keys(criteria) |> Enum.sort() == Decide.offered() |> Enum.map(&elem(&1, 0)) |> Enum.sort()
      assert Bitwise.band(File.stat!(Path.join(home, "data/eval.jsonl")).mode, 0o777) == 0o600
    end
  end

  describe "deciding" do
    test "off, it's left to the medium model's sort" do
      assert Decider.decide("anything") == :off
      assert Decide.pick("zz keyboard thing", sort: fn _ -> "curl" end, claim: fn _ -> nil end).model == "curl"
    end

    test "Laya in use takes the sort's place, and only says a helper when it's sure enough" do
      in_use(fake_laya())
      never = fn r -> flunk("#{r} went to the medium model") end
      assert Decide.pick("zz keyboard thing", sort: never, claim: fn _ -> nil end).model == "bluetooth"
      assert_received {:laya, %{"model" => "whittle", "state" => "zz keyboard thing", "questions" => %{"helper" => q}}}
      assert q["criteria"]["none"] =~ "anything else"

      assert Decider.decide("unsure what this is") == {:ok, nil}
      assert Decider.decide("tell me more") == {:ok, nil}
      assert Decide.pick("tell me more", sort: never, claim: fn _ -> nil end).model == nil
    end

    test "when it can't say, the medium model does, and why is noted for retro" do
      in_use(fake_laya())
      assert Decide.pick("boom goes it", sort: fn _ -> "curl" end, claim: fn _ -> nil end).model == "curl"
      assert Decider.decide("odd one") == :off
      assert [%{"why" => "it said 500"}, %{"why" => "it chose something that wasn't offered"}] = Decider.troubles()
      assert Decider.retro() =~ "couldn't answer 2 times"
      refute Enum.any?(Decider.troubles(), &Map.has_key?(&1, "request"))
    end

    test "a Laya at its port that isn't Whittle's is sent nothing" do
      in_use(fake_laya("someone else's key"))
      assert Decider.decide("zz keyboard thing") == :off
      refute_received {:laya, _}
      assert [%{"why" => "Something else is already at" <> _}] = Decider.troubles()
    end

    test "a SystemOne server of your own is used as it is, with its key from a file", %{home: home} do
      port = fake_laya("theirs")
      file = Path.join(home, "their-key")
      File.write!(file, "theirs\n")

      assert {:error, "Give an address on this Mac" <> _} = Decider.use_systemone("https://clef.example.com", key_from: file)
      assert {:error, "There's no file" <> _} = Decider.use_systemone("http://127.0.0.1:#{port}", key_from: file <> "x")
      assert {:ok, _} = Decider.use_systemone("http://127.0.0.1:#{port}", key_from: file)
      assert Decider.using() == "systemone"
      assert {true, "The server at http://127.0.0.1:" <> _, nil} = Decider.state()

      # Trusted as it is: even an answer it isn't sure of.
      assert Decider.decide("unsure what this is") == {:ok, "curl"}
      assert_received {:laya, asked}
      refute Map.has_key?(asked, "model")

      assert {:ok, _} = Decider.off()
      assert Decider.decide("zz keyboard") == :off
    end
  end

  test "Laya is started as Whittle's engines are: its key in a file only you can read, never on its command line" do
    in_use(8090)
    engine = Decider.engine()
    key = Engine.key(engine)
    assert Bitwise.band(File.stat!(Path.join(Decider.dir(), "key")).mode, 0o777) == 0o600
    refute key == Engine.key()
    assert Engine.start(engine) == [Engine.laya_serve()]
    env = Map.new(Engine.env(engine), fn {k, v} -> {to_string(k), to_string(v)} end)

    assert %{"LAYA_API_KEY" => ^key, "LAYA_HOST" => "127.0.0.1", "LAYA_PORT" => "8090", "LAYA_MODELS" => "whittle"} = env
    assert JSON.decode!(env["LAYA_EXTRA_MODELS"]) == %{"whittle" => Decider.model_dir()}
    assert Engine.auth(engine) == [auth: {:bearer, key}]
    assert 8090 in Engine.ports()
    refute 8090 in Engine.ports(:decider)
  end

  describe "teaching" do
    # laya-train, as if it had taught one.
    defp trained(test) do
      fn data, eval, out ->
        send(test, {:trained, data, eval})
        File.mkdir_p!(Path.join(out, "checkpoint_latest"))
        File.write!(Path.join(out, "rl_agent_config.json"), "{}")
        :ok
      end
    end

    # Laya that says what each request is for, as `answers` has it, or none.
    defp candidate(answers) do
      fn dir, use ->
        assert File.exists?(Path.join(dir, "rl_agent_config.json"))
        use.(fn r -> answers.(r) end)
      end
    end

    defp right(items) do
      labels = Map.new(items, &{&1.text, &1.label})
      fn r -> {:ok, labels[r] || "none", 0.9} end
    end

    defp opts(more),
      do: Keyword.merge([say: fn _ -> :ok end, ready: fn -> :ok end, unsafe: fn -> nil end, train: trained(self())], more)

    test "one that scores at least as well as the medium model is used, with what it scored and its cut-off" do
      items = Data.items()
      none = fn use -> use.(fn _ -> nil end) end
      assert {:ok, said} = Decider.teach(opts(candidate: candidate(right(items)), current: none))
      assert said =~ "Laya decides from now on."
      assert said =~ ~r/Laya +helpers \d+ of \d+/
      assert said =~ "The medium model"

      assert_received {:trained, data, eval}
      assert data == Path.join(Decider.dir(), "data/train.jsonl") and File.exists?(eval)

      assert Decider.using() == "laya"

      assert %{"date" => _, "cutoff" => cutoff, "fingerprint" => fp, "scores" => %{"laya" => l, "against" => a}} =
               Decider.taught()

      assert is_float(cutoff) and fp == Decider.fingerprint()
      assert hd(l["total"]["helpers"]) > hd(a["total"]["helpers"])
      assert Map.keys(l) |> Enum.sort() == ~w(fresh held-out none total)
      refute File.exists?(Path.join(Decider.model_dir(), "checkpoint_latest"))
      refute File.exists?(Path.join(Decider.dir(), "new"))
      assert {true, "Laya, taught " <> _, nil} = Decider.state()
      assert Decider.said() =~ "With the rules, on the same requests"
    end

    test "one that scores lower is kept off, and what's in use stays" do
      items = Data.items()
      sets = Decider.sets(items)
      labels = for {_, rows} <- sets, {text, want} <- rows, into: %{}, do: {text, want}
      perfect = fn use -> use.(fn r -> labels[r] end) end
      always_none = candidate(fn _ -> {:ok, "none", 0.9} end)

      assert {:ok, said} = Decider.teach(opts(candidate: always_none, current: perfect))
      assert said =~ "It scored lower, so the medium model still decides. Nothing changed."
      assert Decider.using() == "off"
      assert Decider.taught() == nil
      refute File.exists?(Path.join(Decider.dir(), "new"))
      assert %{"passed" => false} = Decider.last()
      assert {false, "Kept off: Laya scored lower than the medium model" <> _, "whittle decider teach"} = Decider.state()

      # With one in use, it's compared against that one, which stays.
      in_use(fake_laya())
      before = Decider.taught()
      assert {:ok, said} = Decider.teach(opts(candidate: always_none, current: perfect))
      assert said =~ "the Laya in use still decides"
      assert Decider.taught() == before and Decider.using() == "laya"
    end

    test "it's only taught on a Mac ready for heavy work, once set up" do
      never = fn _, _, _ -> flunk("taught") end

      assert {:error, "Not started. Plugged in" <> _} =
               Decider.teach(opts(ready: fn -> {:error, "Not started. Plugged in: no."} end, train: never))

      File.rm!(Engine.laya_serve())
      assert {:error, "The decider isn't set up. Run: whittle setup decider"} = Decider.teach(opts(train: never))
    end

    test "laya-train runs offline, and stops once the Mac isn't fit for it" do
      script = Path.join(Path.dirname(Engine.laya_serve()), "laya-train")
      File.write!(script, "#!/bin/sh\necho 'epoch 1/6'\nsleep 30\n")
      File.chmod!(script, 0o755)
      me = self()

      assert {:error, "Stopped to be safe, as the Mac is unplugged. Nothing changed."} =
               Decider.teach(say: &send(me, {:said, &1}), ready: fn -> :ok end, unsafe: fn -> "the Mac is unplugged" end)

      refute File.exists?(Path.join(Decider.dir(), "new"))
    end
  end

  test "it's out of date once the models it chooses between change, and still works till taught again" do
    in_use(fake_laya())
    assert Decider.changed() == nil
    Models.add_requests("timezone", ["hour in reykjavik please"])
    assert Decider.changed() =~ "whittle decider teach"
    assert {false, "Laya, taught 2026-12-12, in use but out of date" <> _, "whittle decider teach"} = Decider.state()
    assert Decider.decide("zz keyboard thing") == {:ok, "bluetooth"}
  end

  test "the cut-off is where the fewest go wrong, a wrong helper costing more than none" do
    held = [%{text: "a", label: "curl"}, %{text: "b", label: "none"}, %{text: "c", label: "none"}]
    answers = %{"a" => {:ok, "curl", 0.9}, "b" => {:ok, "curl", 0.4}, "c" => {:ok, "curl", 0.6}}
    assert Decider.cutoff(held, answers) == 0.65
  end

  test "whittle decider, and check, say where it stands, and what to run next" do
    assert {:ok, said} = CLI.command(["decider"])
    assert said =~ "Decider: Set up, not taught.\nNext: whittle decider teach"
    assert {:error, "Laya hasn't been taught" <> _} = CLI.command(["decider", "laya"])
    assert {:error, "Try: whittle decider systemone" <> _} = CLI.command(["decider", "systemone"])
    assert {:ok, "The medium model decides" <> _} = CLI.command(["decider", "off"])

    assert {:ok, check} = CLI.command(["check"])
    assert check =~ "Not yet  Decider: Set up, not taught\n           Next: whittle decider teach"

    File.rm!(Engine.laya_serve())

    assert Whittle.Preflight.shown(Whittle.Preflight.parts()) =~
             "Decider: Not set up. The medium model decides. Laya, about 0.8 GB"
  end
end
