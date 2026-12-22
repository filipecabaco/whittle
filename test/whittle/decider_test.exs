defmodule Whittle.DeciderTest do
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Decide, Decider, Decider.Data, Decider.Generate, Decider.Rules, Models, Plainly}

  setup do
    home = Whittle.TestEnv.home("decider")
    {:ok, home: home}
  end

  describe "what rules are checked on" do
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

    test "what retro was told is never scored on" do
      {name, _, _} = Enum.find(Decide.offered(), fn {n, _, _} -> n != "none" end)
      # Held out, by its hash, were it not from retro.
      mine = Enum.find(Enum.map(1..200, &"zz my own request #{&1}"), &Data.held_out?/1)
      Models.add_requests(name, [mine])
      items = Data.items()
      assert %{label: ^name, eval: false, retro: true} = Enum.find(items, &(&1.text == mine))
      refute Enum.any?(Decider.sets(items), fn {_, rows} -> Enum.any?(rows, &(elem(&1, 0) == mine)) end)
    end

    test "a request said to be for two is left out" do
      Models.add_requests("timezone", ["set an alarm"])
      refute Enum.any?(Data.items(), &(&1.text == "set an alarm"))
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

      assert Decide.pick("zz gadget wobble", sort: never).model == "bluetooth"
      # Not when it sounds like work, and a model's own rules come first.
      refute Decide.pick("write a function to zz gadget wobble", sort: fn _ -> nil end).model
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
      assert Decide.pick("zz gadget wobble", sort: fn _ -> nil end).model == nil
      Rules.learn(offered, nil, labelled())
      assert Rules.stored() == %{}
      refute Rules.key(bluetooth) == Rules.key(put_in(bluetooth, ["route", "about"], "something else"))
    end

    test "whittle rules says how many there are, and rules remove forgets them" do
      Rules.learn(
        Decide.offered(),
        fn _, p, _ -> {:ok, if(p =~ "called bluetooth:", do: JSON.encode!([@good]), else: "[]")} end,
        labelled()
      )

      assert {:ok, said} = CLI.command(["rules"])
      assert said =~ "bluetooth: 1"
      assert said =~ "To forget them: whittle rules remove [NAME]"

      assert {:error, "There are no learned rules for curl."} = CLI.command(["rules", "remove", "curl"])
      assert {:ok, "Removed 1 learned rule for bluetooth." <> _} = CLI.command(["rules", "remove", "bluetooth"])
      assert Rules.of() == []
      assert {:ok, "Removed 0 learned rules." <> _} = CLI.command(["rules", "remove"])
      refute File.exists?(Rules.file())
      assert {:ok, said} = CLI.command(["rules"])
      assert said =~ "No learned rules."
    end
  end

  # Scores every routing set several times; slow on CI runners.
  @tag timeout: 300_000
  test "whittle rules learn writes the requests, then learns rules that are never wrong" do
    rules = fn name -> JSON.encode!([[[name], ["now", "please"]], [["what.*"], ["x"]]]) end
    me = self()

    assert {:ok, said} = Decider.learn(write: writer(self(), rules), ready: fn -> :ok end, say: &send(me, {:said, &1}))
    assert_received {:said, "Proposing rules for each model" <> _}
    assert [_ | _] = learned = Rules.of()
    assert said =~ "Learned rules, used after each model's own"

    # The rules settle more than deciding with none does.
    sets = Decider.sets(Data.items())
    with_rules = Decider.score(sets, fn _ -> nil end, learned)["total"]
    assert hd(with_rules["helpers"]) > hd(Decider.score(sets, fn _ -> nil end, [])["total"]["helpers"])

    # Each never wrong on anything it was checked on.
    labelled = Decider.labelled(Data.items(), Decide.offered())

    for {name, rules} <- learned,
        rule <- rules,
        {text, want} <- labelled,
        Plainly.match?(text, [rule]),
        do: assert(want == name, "#{inspect(rule)} said #{text}")

    # And everyday requests were written, for none.
    assert Enum.any?(Data.items(), &(&1.text =~ ~r/\Azz everyday chat \d+\z/ and &1.label == "none"))
  end

  test "rules are only learned on a Mac ready for heavy work" do
    not_ready = fn -> {:error, "Not now."} end
    assert Decider.learn(write: nil, ready: not_ready) == {:error, "Not now."}
  end

  test "the decider commands say Laya was removed, and a Laya left on doesn't change who decides" do
    dir = Path.join(Models.home(), "decider")
    File.mkdir_p!(dir)
    Models.write_json(Path.join(dir, "settings.json"), %{"use" => "laya", "port" => 8090})

    for args <- [["decider"], ["decider", "teach"], ["decider", "laya"], ["decider", "off"], ["setup", "decider"]] do
      assert {:error, "Laya and SystemOne servers were removed" <> _} = CLI.command(args)
    end

    assert Decide.pick("zz keyboard thing", sort: fn _ -> "curl" end, claim: fn _ -> nil end).model == "curl"
    assert {:ok, check} = CLI.command(["check"])
    refute check =~ "Decider"
  end
end
