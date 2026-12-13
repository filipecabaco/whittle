defmodule Whittle.DeciderTest do
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Decide, Decider, Decider.Data, Decider.Generate, Decider.Rules, Engine, Models, Plainly}
  import ExUnit.CaptureIO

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
      {choice, confidence, more} =
        cond do
          state =~ "boom" -> {:error, 0, %{}}
          state =~ "odd" -> {"nope", 0.9, %{}}
          state =~ "keyboard" -> {"bluetooth", 0.95, %{probabilities: %{bluetooth: 0.95, none: 0.05}}}
          state =~ "unsure" -> {"curl", 0.1, %{}}
          # Sure by its calibrated confidence, but not by its top probability.
          state =~ "spread" -> {"curl", 0.95, %{probabilities: %{curl: 0.55, none: 0.45}}}
          state =~ "doubt" -> {"curl", 0.95, %{abstain: true}}
          state =~ "pair" -> {"curl", 0.95, %{prediction_set: ["curl", "none"]}}
          state =~ "single" -> {"curl", 0.95, %{prediction_set: ["curl"], abstain: false}}
          true -> {"none", 0.8, %{}}
        end

      if choice == :error,
        do: send_resp(conn, 500, ~s({"detail":"inference failed"})),
        else:
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            200,
            JSON.encode!(%{
              answers: %{
                helper: Map.merge(%{type: "choice", choice: choice, confidence: 0.5, answer_confidence: confidence}, more)
              }
            })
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

    test "nothing the gate scores it on is ever taught, however it got there" do
      # As if a model, retro or the writer had said them.
      {name, _, _} = Enum.find(Decide.offered(), fn {n, _, _} -> n != "none" end)
      Models.add_requests(name, ["Who wrote Don Quixote", "WHATS THE TIEM IN NEW YROK!"])
      File.mkdir_p!(Generate.dir())

      File.write!(
        Path.join(Generate.dir(), "#{name}.jsonl"),
        Enum.map_join([%{key: "x"}, %{text: "explain what a monad is", label: "none"}], "", &(JSON.encode!(&1) <> "\n"))
      )

      gate = Data.gate()
      assert MapSet.size(gate) > 40
      items = Data.items()
      assert items != []
      refute Enum.any?(items, &(Generate.normal(&1.text) in gate))
    end

    test "what retro was told is only taught, three times over, never scored on", %{home: home} do
      {name, _, _} = Enum.find(Decide.offered(), fn {n, _, _} -> n != "none" end)
      # Held out, by its hash, were it not from retro.
      mine = Enum.find(Enum.map(1..200, &"zz my own request #{&1}"), &Data.held_out?/1)
      Models.add_requests(name, [mine])
      items = Data.items()
      assert %{label: ^name, eval: false, retro: true} = Enum.find(items, &(&1.text == mine))
      refute Enum.any?(Decider.sets(items), fn {_, rows} -> Enum.any?(rows, &(elem(&1, 0) == mine)) end)

      Data.write(Path.join(home, "data"), items, Data.question())
      train = home |> Path.join("data/train.jsonl") |> File.read!()
      assert length(String.split(train, JSON.encode!(mine))) - 1 == 3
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

  describe "requests written for it" do
    # A writer that writes what it's asked for, numbered, with some lines it can't help, and a
    # checker that labels blind: one written for the model it files under none, and one it skips.
    # Everyday requests are for none, but one it files under timezone. Asked for rules for a
    # model, it answers what `rules` gives for its name.
    defp writer(test, rules \\ fn _ -> "[]" end) do
      fn instructions, prompt, how ->
        send(test, {:asked, how, prompt})
        name = with [_, name] <- Regex.run(~r/called ([a-z0-9-]+):/, prompt), do: name

        case how do
          :rules ->
            {:ok, rules.(name)}

          :write when name == nil ->
            assert prompt =~ "belong to no helper"
            n = len(prompt)
            {:ok, "1. zz everyday chat #{n}\n2. zz how does docker networking work, everyday #{n}\n3. timezone sneaky #{n}"}

          :write ->
            if prompt =~ "aren't for it",
              do:
                {:ok, "Sure! Here they are:\n1. explain how #{name} works #{len(prompt)}\n2) script for #{name} #{len(prompt)}"},
              else:
                {:ok,
                 "1. #{name} now #{len(prompt)}\n2. \"#{name} please #{len(prompt)}\"\n3. **#{name} bad #{len(prompt)}**\n4. #{name} skipped #{len(prompt)}"}

          :check ->
            assert instructions =~ "none:"
            refute prompt =~ ~r/\b(label|for none)\b/

            answers =
              for [_, n, text] <- Regex.scan(~r/^(\d+)\. (.+)$/m, prompt), not (text =~ "skipped") do
                [first | _] = String.split(text)
                "#{n}. " <> if(text =~ ~r/explain|script|bad|everyday/, do: "none", else: first)
              end

            {:ok, Enum.join(answers, "\n")}
        end
      end
    end

    defp len(prompt), do: rem(String.length(prompt), 97)

    defp two do
      models = Decide.offered() |> Enum.reject(&(elem(&1, 0) == "none")) |> Enum.take(2)
      models ++ [List.last(Decide.offered())]
    end

    test "only what the blind check agrees with is kept, near misses for none, parsed line by line" do
      [{name, _, _} | _] = offered = two()
      :ok = Generate.refresh(offered, writer(self()))
      {key, rows} = Generate.cached(name)
      assert key == Generate.key(hd(offered))

      assert Enum.any?(rows, &match?({"explain how " <> _, "none"}, &1))
      assert Enum.any?(rows, &match?({"script for " <> _, "none"}, &1))
      assert Enum.any?(rows, fn {t, l} -> l == name and t =~ ~r/\A#{name} please \d+\z/ end)
      # Mislabelled by the writer, or not answered by the check: left out.
      refute Enum.any?(rows, fn {t, _} -> t =~ "bad" or t =~ "skipped" end)

      # Taught from, with typos, on top of what each model says.
      assert Enum.any?(Data.items(), &(&1.text =~ ~r/\A#{name} please \d+\z/ and &1.label == name))
      assert Bitwise.band(File.stat!(Path.join(Generate.dir(), "#{name}.jsonl")).mode, 0o777) == 0o600
    end

    test "only a model that's new or changed is written for again, and one that's gone is dropped" do
      [{a, _, _}, {b, _, _} | _] = offered = two()
      :ok = Generate.refresh(offered, writer(self()))
      flush()

      :ok = Generate.refresh(offered, writer(self()))
      refute_received {:asked, _, _}

      Models.add_requests(b, ["zz something new for it"])
      :ok = Generate.refresh(offered, writer(self()))
      assert_received {:asked, :write, prompt}
      assert prompt =~ "called #{b}:"
      refute Enum.any?(flush(), fn {_, _, p} -> p =~ "called #{a}:" end)

      :ok = Generate.refresh(offered -- [Enum.at(offered, 1)], writer(self()))
      refute File.exists?(Path.join(Generate.dir(), "#{b}.jsonl"))
      assert File.exists?(Path.join(Generate.dir(), "#{a}.jsonl"))
    end

    test "with no model to write them, it's taught with what was written before, and says so" do
      [{name, _, _} | _] = offered = two()
      :ok = Generate.refresh(offered, writer(self()))
      before = Generate.cached(name)
      Models.add_requests(name, ["zz changed"])
      me = self()
      :ok = Generate.refresh(offered, nil, &send(me, {:said, &1}))
      assert_received {:said, "No model to write requests for " <> _}
      assert Generate.cached(name) == before

      broken = fn _, _, _ -> {:error, "it isn't running"} end
      :ok = Generate.refresh(offered, broken, &send(me, {:said, &1}))
      assert_received {:said, "Stopped writing requests (it isn't running)" <> _}
      assert Generate.cached(name) == before
    end

    test "everyday requests for none are written once for the models offered, checked blind, and taught as none" do
      offered = two()
      :ok = Generate.refresh(offered, writer(self()))
      asked = flush()
      everyday = for {:asked, :write, p} <- asked, p =~ "belong to no helper", do: p
      assert length(everyday) >= 8
      assert Enum.any?(everyday, &(&1 =~ "compare tools"))
      assert Enum.any?(everyday, &(&1 =~ "mention one of these topics" and &1 =~ elem(hd(offered), 1)))

      {key, rows} = Generate.cached("none")
      assert key == Generate.everyday_key(offered)
      assert Enum.any?(rows, &match?({"zz everyday chat " <> _, "none"}, &1))
      # The check filed it under a helper, so it isn't kept.
      refute Enum.any?(rows, fn {t, _} -> t =~ "sneaky" end)

      items = Data.items(offered)
      assert Enum.any?(items, &(&1.text =~ ~r/\Azz everyday chat \d+\z/ and &1.label == "none"))

      # Written again only once the models offered are others.
      :ok = Generate.refresh(offered, writer(self()))
      refute Enum.any?(flush(), fn {_, _, p} -> p =~ "belong to no helper" end)
      Models.add_requests(elem(hd(offered), 0), ["zz something new"])
      :ok = Generate.refresh(offered, writer(self()))
      refute Enum.any?(flush(), fn {_, _, p} -> p =~ "belong to no helper" end)
      :ok = Generate.refresh(offered -- [Enum.at(offered, 1)], writer(self()))
      assert Enum.any?(flush(), fn {_, _, p} -> p =~ "belong to no helper" end)
    end

    test "numbered answers are read a line at a time, whatever's around them" do
      assert Generate.numbered("Here:\n1. one\n2) \"two\"\n\n3: **three**\nfour\n12 - twelve") ==
               %{1 => "one", 2 => "two", 3 => "three", 12 => "twelve"}
    end

    defp flush(acc \\ []) do
      receive do
        {:asked, _, _} = m -> flush([m | acc])
      after
        0 -> acc
      end
    end
  end

  describe "learned rules" do
    @good [["zz gadget"], ["frobnicate", "wobble"]]

    # Three of bluetooth's own the good rule says, and what it mustn't.
    defp labelled do
      [
        {"zz gadget frobnicate now", "bluetooth"},
        {"please zz gadget wobble", "bluetooth"},
        {"zz gadget frobnicate it", "bluetooth"},
        {"zz gadget battery", "bluetooth"},
        {"zz gizmo frobnicate", nil},
        {"zz gizmo wobble too", nil},
        {"zz gizmo frobnicate again", nil},
        {"zz gadget gizmo", "curl"}
      ]
    end

    test "proposals are read from what the writer says, and those that aren't plain words left out" do
      assert Rules.parse("Here you go:\n```json\n[[[\"zz gadget\"], [\"wobble\"]]]\n```") == {:ok, [[["zz gadget"], ["wobble"]]]}
      assert Rules.parse(~s({"plainly": [[["a b"]]]})) == {:ok, [[["a b"]]]}
      assert {:error, _} = Rules.parse("I can't think of any")
      assert {:error, _} = Rules.parse(~s({"rules": 1}))

      assert {[@good], rejected} = Rules.check([@good, [["what.*time"], ["x"]], [["time"]], "time", [["{home}"], ["x"]]])
      assert length(rejected) == 4
      assert Enum.all?(rejected, fn {_, why} -> is_binary(why) end)

      {:ok, bluetooth} = Models.find("bluetooth")
      [own | _] = bluetooth["route"]["plainly"]
      me = self()

      ask = fn instructions, prompt, how ->
        send(me, {:asked, instructions, prompt, how})
        {:ok, JSON.encode!([@good, own, [["what.*"], ["x"]]])}
      end

      # Its own rule isn't proposed back to it.
      assert {:ok, [@good], [{[["what.*"], ["x"]], _}]} = Rules.propose(bluetooth, labelled(), ask)
      assert_received {:asked, instructions, prompt, :rules}
      assert instructions =~ "{place}" and prompt =~ "called bluetooth:"
      assert prompt =~ "zz gadget frobnicate now" and prompt =~ "zz gizmo wobble too"

      assert {:error, _} = Rules.propose(bluetooth, labelled(), fn _, _, _ -> {:ok, "no"} end)
      assert {:error, "down"} = Rules.propose(bluetooth, labelled(), fn _, _, _ -> {:error, "down"} end)
    end

    test "the writer is shown an answer the validator takes, and answers are read leniently" do
      assert Plainly.wrong(JSON.decode!(Rules.example())) == nil

      # The first JSON list, past words in brackets, thinking and a code block.
      assert Rules.parse("Rules for [place] lookups:\n```json\n[[[\"what time\"], [\"{place}\"]]]\n```\nHope [this] helps") ==
               {:ok, [[["what time"], ["{place}"]]]}

      assert Rules.parse("<think>maybe [[\"x\"]]?</think>\n[[[\"a b\"]]]") == {:ok, [[["a b"]]]}
      assert Rules.parse("[[\"x\"]]</think>[[[\"a b\"]]]") == {:ok, [[["a b"]]]}
      assert Rules.parse(~s({"rules": [[["a b"]]]})) == {:ok, [[["a b"]]]}
      assert Rules.parse("[]") == {:ok, []}

      # Cut short: the rules that are whole are taken.
      assert Rules.parse(~s([[["zz gadget"], ["wobble"]], [["zz gad)) == {:ok, [[["zz gadget"], ["wobble"]]]}
      # A single rule on its own is a list of one.
      assert Rules.parse(~s([["what time"], ["{place}"]])) == {:ok, [[["what time"], ["{place}"]]]}
      # Case and spaces are tidied.
      assert Rules.parse(~s([[["What  Time?"], ["{place}"]]])) == {:ok, [[["what time"], ["{place}"]]]}

      # What isn't valid is dropped and said why, not the whole answer.
      assert {:ok, rules} = Rules.parse(~s(Here: [[["a b"]], [["c.*"]], nonsense, [["clock"]]]))
      assert {[[["a b"]]], rejected} = Rules.check(rules)

      assert [
               {[["c.*"]], "plainly rule with \"c.*\", which isn't a few plain words"},
               {"nonsense", "isn't a list of groups of words"},
               {[["clock"]], "plainly rule of one group" <> _}
             ] =
               rejected

      assert {:error, "it didn't answer with a list of rules (it said: \"I can't think of any\")"} =
               Rules.parse("I can't think of any")
    end

    test "teaching says each rule that's rejected, and why" do
      me = self()
      bad = [[["zz gadget"], ["frobnicate", "wobble"]], [["zz gizmo"], ["frobnicate"]], [["zz gadget"], ["battery"]], [["a.*"]]]

      Rules.learn(
        Decide.offered(),
        fn _, p, _ -> {:ok, if(p =~ "called bluetooth:", do: "Sure!\n" <> JSON.encode!(bad), else: "[]")} end,
        labelled(),
        &send(me, {:said, &1})
      )

      assert_received {:said, "  bluetooth: kept 1 learned rule of 4 proposed"}
      assert_received {:said, ~s(    rejected [["a.*"]]: plainly rule with "a.*", which isn't a few plain words)}
      assert_received {:said, ~s(    rejected [["zz gizmo"],["frobnicate"]]: says 2 not for bluetooth, such as ) <> _}
      assert_received {:said, ~s(    rejected [["zz gadget"],["battery"]]: says only 1 of bluetooth's own, fewer than 3)}
    end

    test "a rule is kept only if it's never wrong, and says a few of the model's own" do
      wrong_none = [["frobnicate", "wobble"], ["zz"]]
      wrong_model = [["zz gadget"]]
      too_few = [["zz gadget"], ["now", "wobble"]]
      assert Rules.keep("bluetooth", [wrong_none, @good, wrong_model, too_few], labelled()) == [@good]
      # A request said for two counts against it.
      assert Rules.keep("bluetooth", [@good], [{"zz gadget wobble", "curl"} | labelled()]) == []
    end

    test "they're kept with the model's route, used by pick after a model's own, and dropped once it changes" do
      offered = Decide.offered()
      never = fn r -> flunk("#{r} was sorted") end

      assert [{"bluetooth", [@good]}] =
               Rules.learn(
                 offered,
                 fn _, prompt, :rules -> {:ok, if(prompt =~ "called bluetooth:", do: JSON.encode!([@good]), else: "[]")} end,
                 labelled()
               )

      assert %{"bluetooth" => %{"key" => key, "rules" => [@good]}} = Rules.stored()
      {:ok, bluetooth} = Models.find("bluetooth")
      assert key == Rules.key(bluetooth)
      assert Bitwise.band(File.stat!(Rules.file()).mode, 0o777) == 0o600

      assert Decide.pick("zz gadget wobble", sort: never, decider: fn _ -> :off end).model == "bluetooth"
      # Not when it sounds like work, and a model's own rules come first.
      refute Decide.pick("write a function to zz gadget wobble", sort: fn _ -> nil end, decider: fn _ -> :off end).model
      {:ok, timezone} = Models.find("timezone")
      own = Plainly.of([timezone])
      assert own != []

      assert Decide.pick("what time is it in tokyo", sort: never, learned: [{"bluetooth", [[["what time"], ["tokyo"]]]}]).model ==
               "timezone"

      # Asked again, it's only checked again, not proposed.
      assert [{"bluetooth", [@good]}] = Rules.learn(offered, fn _, _, _ -> flunk("proposed again") end, labelled())
      # And dropped once what it's checked on makes it wrong.
      assert [] = Rules.learn(offered, nil, [{"zz gadget wobble", nil} | labelled()])
      assert %{"bluetooth" => %{"rules" => []}} = Rules.stored()

      # A model whose route changed drops its rules, in use at once, and when learned again.
      Models.write_json(Rules.file(), %{"models" => %{"bluetooth" => %{"key" => "before", "rules" => [@good]}}})
      assert Rules.of() == []
      assert Decide.pick("zz gadget wobble", sort: fn _ -> nil end, decider: fn _ -> :off end).model == nil
      Rules.learn(offered, nil, labelled())
      assert Rules.stored() == %{}
      refute Rules.key(bluetooth) == Rules.key(put_in(bluetooth, ["route", "about"], "something else"))
    end

    test "whittle decider says how many there are, and decider rules remove forgets them" do
      Rules.learn(
        Decide.offered(),
        fn _, p, _ -> {:ok, if(p =~ "called bluetooth:", do: JSON.encode!([@good]), else: "[]")} end,
        labelled()
      )

      assert {:ok, said} = CLI.command(["decider"])
      assert said =~ "Learned rules: 1, for 1 model. To forget them: whittle decider rules remove [NAME]"

      assert {:error, "There are no learned rules for curl."} = CLI.command(["decider", "rules", "remove", "curl"])
      assert {:ok, "Removed 1 learned rule for bluetooth." <> _} = CLI.command(["decider", "rules", "remove", "bluetooth"])
      assert Rules.of() == []
      assert {:ok, "Removed 0 learned rules." <> _} = CLI.command(["decider", "rules", "remove"])
      refute File.exists?(Rules.file())
      assert {:ok, said} = CLI.command(["decider"])
      assert said =~ "Learned rules: none yet."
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
      do:
        Keyword.merge(
          [say: fn _ -> :ok end, ready: fn -> :ok end, unsafe: fn -> nil end, train: trained(self()), write: nil],
          more
        )

    test "one that scores at least as well as the medium model is used, with what it scored and its cut-off" do
      items = Data.items()
      none = fn use -> use.(fn _ -> nil end) end
      assert {:ok, said} = Decider.teach(opts(candidate: candidate(right(items)), sorter: none))
      assert said =~ "Laya decides from now on, alone."
      assert said =~ ~r/Laya alone +helpers \d+ of \d+/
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
      always_none = candidate(fn _ -> {:ok, "none", 0.99} end)

      assert {:ok, said} = Decider.teach(opts(candidate: always_none, sorter: perfect))
      assert said =~ "It scored lower, so the medium model still decides. Nothing changed."
      assert Decider.using() == "off"
      assert Decider.taught() == nil
      refute File.exists?(Path.join(Decider.dir(), "new"))
      assert %{"passed" => false} = Decider.last()
      assert {false, "Kept off: Laya scored lower than the medium model" <> _, "whittle decider teach"} = Decider.state()

      # With one in use, it's compared against that one, which stays.
      in_use(fake_laya())
      before = Decider.taught()
      assert {:ok, said} = Decider.teach(opts(candidate: always_none, sorter: perfect))
      assert said =~ "the Laya in use still decides"
      assert Decider.taught() == before and Decider.using() == "laya"
    end

    # Scores every routing set several times; slow on CI runners.
    @tag timeout: 300_000
    test "with a writer, rules are learned after the requests are written, and count for both in the gate" do
      none = fn use -> use.(fn _ -> nil end) end
      rules = fn name -> JSON.encode!([[[name], ["now", "please"]], [["what.*"], ["x"]]]) end
      me = self()

      assert {:ok, said} =
               Decider.teach(
                 opts(
                   write: writer(self(), rules),
                   candidate: candidate(fn _ -> {:ok, "none", 0.9} end),
                   sorter: none,
                   say: &send(me, {:said, &1})
                 )
               )

      assert_received {:said, "Proposing rules for each model" <> _}
      assert [_ | _] = learned = Rules.of()
      n = Enum.sum_by(learned, &length(elem(&1, 1)))
      assert said =~ "With the rules and #{n} learned ones, on the same requests"
      assert %{"learned" => ^n, "scores" => %{"laya" => l, "against" => a}} = Decider.last()

      # Both said what the rules settled, and the same.
      sets = Decider.sets(Data.items())
      assert l["total"] == a["total"]
      assert hd(a["total"]["helpers"]) > hd(Decider.score(sets, fn _ -> nil end, [])["total"]["helpers"])
      assert a["total"] == Decider.score(sets, fn _ -> nil end, learned)["total"]

      # Each never wrong on anything it was checked on.
      labelled = Decider.labelled(Data.items(), Decide.offered())

      for {name, rules} <- learned,
          rule <- rules,
          {text, want} <- labelled,
          Plainly.match?(text, [rule]),
          do: assert(want == name, "#{inspect(rule)} said #{text}")

      # And taught everyday requests, as none.
      assert Enum.any?(Data.items(), &(&1.text =~ ~r/\Azz everyday chat \d+\z/ and &1.label == "none"))
    end

    test "after decider off, it's taught and kept, but stays off" do
      items = Data.items()
      none = fn use -> use.(fn _ -> nil end) end
      assert {:ok, _} = Decider.off()
      assert {:ok, said} = Decider.teach(opts(candidate: candidate(right(items)), sorter: none))
      assert said =~ "Taught; still off (whittle decider laya to use it)."
      assert Decider.using() == "off"
      assert %{"passed" => true} = Decider.taught()
      # Nor is it nagged about, once off.
      Models.add_requests("timezone", ["hour in reykjavik please"])
      assert Decider.changed() == nil

      assert {:ok, _} = Decider.use_laya()
      assert Decider.using() == "laya"
      assert Decider.changed() =~ "The decider is out of date: whittle decider teach"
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
    assert Decider.changed() == "The decider is out of date: whittle decider teach"
    assert {false, "Laya, taught 2026-12-12, in use alone, but out of date" <> _, "whittle decider teach"} = Decider.state()
    assert Decider.decide("zz keyboard thing") == {:ok, "bluetooth"}
  end

  test "after the models change, remove, retro teach and retro say it's out of date in one line, and never ask off a terminal" do
    in_use(8090)
    {name, _, _} = Enum.find(Decide.offered(), fn {n, _, _} -> n not in ["none", "timezone"] end)
    assert {:ok, said} = CLI.command(["remove", name])
    assert said == "Removed #{name}.\nThe decider is out of date: whittle decider teach"

    out = capture_io(fn -> CLI.command(["retro"]) end)
    assert out =~ "\nThe decider is out of date: whittle decider teach\n"
    refute out =~ "Teach it now?"

    # Nothing to say while it's up to date.
    Models.write_json(Path.join(Decider.model_dir(), "whittle.json"), %{Decider.taught() | "fingerprint" => Decider.fingerprint()})

    refute capture_io(fn -> CLI.command(["retro"]) end) =~ "out of date"
  end

  test "the cut-off is where the fewest go wrong, a wrong helper costing more than none" do
    held = [{"a", "curl"}, {"b", nil}, {"c", nil}]
    answers = %{"a" => {:ok, "curl", 0.9}, "b" => {:ok, "curl", 0.4}, "c" => {:ok, "curl", 0.6, %{top: 0.6}}}
    assert Decider.cutoff(held, answers) == 0.65
  end

  describe "the cascade" do
    # A Laya taught here, in use in a cascade at 0.8.
    defp cascade(port), do: in_use(port, %{"mode" => "cascade", "threshold" => 0.8})

    defp pick(request, sort), do: Decide.pick(request, sort: sort, claim: fn _ -> nil end).model

    test "Laya decides when it's sure; when it's unsure, abstains, gives a set of two, or fails, the medium model does" do
      cascade(fake_laya())
      never = fn r -> flunk("#{r} went to the medium model") end
      me = self()

      medium = fn r ->
        send(me, {:sorted, r})
        "docker"
      end

      # Sure: Laya decides, and the medium model isn't asked.
      assert pick("zz keyboard thing", never) == "bluetooth"
      assert pick("zz single one", never) == "curl"
      assert pick("tell me more", never) == nil
      assert Decider.decide("zz keyboard thing") == {:ok, "bluetooth"}

      # Not sure: the medium model decides.
      for request <- ["unsure what this is", "spread thin", "zz doubt it", "zz pair of them"] do
        assert Decider.decide(request) == :off, request
        assert pick(request, medium) == "docker"
        assert_received {:sorted, ^request}
      end

      # It can't say: the medium model decides, and why is noted.
      assert pick("boom goes it", medium) == "docker"
      assert [%{"why" => "it said 500"}] = Decider.troubles()

      assert {true, "Laya, taught 2026-12-12, in use in a cascade: when it's at least 0.8 sure, else the medium model", nil} =
               Decider.state()
    end

    test "sure means its top probability at the threshold, not abstaining, and a set of one if it gives one" do
      sure = %{choice: "curl", confidence: 0.9, top: 0.9, abstain: false, set: nil}
      assert Decider.sure?(sure, 0.9)
      refute Decider.sure?(sure, 0.95)
      refute Decider.sure?(%{sure | abstain: true}, 0.5)
      assert Decider.sure?(%{sure | set: ["curl"]}, 0.5)
      refute Decider.sure?(%{sure | set: ["curl", "none"]}, 0.5)
      refute Decider.sure?(%{sure | set: []}, 0.5)
      refute Decider.sure?(nil, 0.5)
      refute Decider.sure?({:error, "down"}, 0.5)
      assert Decider.answer({:ok, "curl", 0.7}) == %{choice: "curl", confidence: 0.7, top: 0.7, abstain: false, set: nil}
    end

    # What Laya says and what's right, as `{text, want, laya's choice, its confidence}`.
    defp sets(held_out, others) do
      row = fn {text, want, _, _} -> {text, want} end
      laya = for {text, _, choice, p} <- held_out ++ others, into: %{}, do: {text, {:ok, choice, p}}
      {[{"held-out", Enum.map(held_out, row)}, {"fresh", Enum.map(others, row)}], laya}
    end

    test "its threshold is chosen on the held-out requests alone, never the other sets" do
      # On the held-out ones, 0.9 costs least: below it, zz a2 is a wrong helper.
      held_out = [{"zz a1", "curl", "curl", 0.75}, {"zz a2", nil, "curl", 0.85}]
      # On the others, anything up to 0.8 would be right on all five.
      others = for n <- 1..5, do: {"zz f#{n}", "curl", "curl", 0.85}
      {sets, laya} = sets(held_out, others)
      # The medium model leaves all to the large one.
      sorted = Map.new(held_out ++ others, &{elem(&1, 0), nil})

      cascade = fn t -> fn r -> if elem(laya[r], 2) >= t, do: "curl", else: sorted[r] end end
      assert Decider.threshold(Enum.map(held_out, &{elem(&1, 0), elem(&1, 1)}), cascade) == 0.9

      result = Decider.judge(sets, laya, sorted)
      assert result["threshold"] == 0.9
      # Every one was asked about, and none was sure enough at 0.9.
      assert result["deferred"] == [7, 7]
      assert result["scores"]["cascade"]["fresh"]["helpers"] == [0, 5]
    end

    test "of Laya alone and the cascade, one as good as the medium model is used, the faster when they're as right" do
      s = fn h, n -> %{"total" => %{"helpers" => [h, 10], "none" => [n, 10]}} end
      medium = s.(8, 8)

      assert Decider.mode(%{"laya" => s.(8, 8), "cascade" => s.(9, 9), "against" => medium}) == "cascade"
      assert Decider.mode(%{"laya" => s.(9, 8), "cascade" => s.(8, 9), "against" => medium}) == "laya"
      assert Decider.mode(%{"laya" => s.(9, 7), "cascade" => s.(8, 8), "against" => medium}) == "cascade"
      assert Decider.mode(%{"laya" => s.(9, 9), "cascade" => s.(7, 9), "against" => medium}) == "laya"
      assert Decider.mode(%{"laya" => s.(9, 7), "cascade" => s.(7, 9), "against" => medium}) == nil
    end

    test "teaching scores all three, and switches on the cascade when only it's as good as the medium model" do
      items = Data.items()
      labels = for {_, rows} <- Decider.sets(items), {text, want} <- rows, into: %{}, do: {String.trim(text), want}
      names = Decide.offered() |> Enum.map(&elem(&1, 0)) |> Enum.reject(&(&1 == "none"))
      perfect = fn use -> use.(&labels[&1]) end

      # Laya is unsure, and wrong, of each for a helper, and sure of each for none.
      laya = fn r ->
        case labels[String.trim(r)] do
          nil -> {:ok, "none", 0.99}
          want -> {:ok, Enum.find(names, &(&1 != want)), 0.55}
        end
      end

      assert {:ok, said} = Decider.teach(opts(candidate: candidate(laya), sorter: perfect))
      assert said =~ "Laya decides from now on, in a cascade: when it's at least 0.6 sure, else the medium model."
      assert said =~ ~r/Laya alone +helpers/ and said =~ ~r/Cascade at 0\.6 +helpers/
      assert said =~ ~r/In the cascade, \d+ of the \d+ requests a model was asked about went to the medium model/

      assert %{"mode" => "cascade", "threshold" => 0.6, "deferred" => [n, of], "scores" => scores} = Decider.taught()
      assert n > 0 and n < of
      assert scores["cascade"]["total"] == scores["against"]["total"]
      assert hd(scores["laya"]["total"]["helpers"]) < hd(scores["against"]["total"]["helpers"])
      assert Decider.using() == "laya"
      assert Decider.said() =~ "in use in a cascade"
    end

    test "decider score scores the Laya taught here again, without teaching, kept though it scored lower" do
      never = fn _, _, _ -> flunk("taught") end
      capture_io(fn -> send(self(), CLI.command(["decider", "score"])) end)
      assert_received {:error, "There's no Laya taught here to score." <> _}

      items = Data.items()
      labels = for {_, rows} <- Decider.sets(items), {text, want} <- rows, into: %{}, do: {String.trim(text), want}
      perfect = fn use -> use.(&labels[&1]) end
      always_none = candidate(fn _ -> {:ok, "none", 0.99} end)
      assert {:ok, said} = Decider.teach(opts(candidate: always_none, sorter: perfect))
      assert said =~ "It scored lower"
      assert Decider.said() =~ "whittle decider score"

      # Scored again, as if the gate had changed: now it's right.
      me = self()

      right = fn dir, use ->
        send(me, {:scored, dir})
        use.(fn r -> {:ok, labels[String.trim(r)] || "none", 0.95} end)
      end

      none = fn use -> use.(fn _ -> nil end) end
      assert {:ok, said} = Decider.rescore(opts(candidate: right, sorter: none, train: never))
      assert said =~ "Laya decides from now on, alone."
      assert_received {:scored, dir}
      assert dir == Path.join(Decider.dir(), "kept")
      assert Decider.using() == "laya"
      refute File.exists?(dir)

      # The one in use, scored again lower, is switched off, and kept.
      assert {:ok, said} = Decider.rescore(opts(candidate: always_none, sorter: perfect))
      assert said =~ "so the medium model decides from now on"
      assert Decider.using() == "off"
      assert File.exists?(Path.join(Decider.dir(), "kept/rl_agent_config.json"))
    end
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
