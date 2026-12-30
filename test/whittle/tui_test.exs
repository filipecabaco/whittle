defmodule Whittle.TUITest do
  use ExUnit.Case
  alias Whittle.{Missed, Models}
  alias Whittle.Eval.Store
  alias Whittle.TUI
  alias Whittle.TUI.{Data, Draw, Effects, State, View}

  describe "starting" do
    test "it refuses, with a hint, without a terminal or one that can draw" do
      assert TUI.refusal(true, true, "xterm-256color") == nil
      assert TUI.refusal(false, true, "xterm-256color") =~ "needs a terminal"
      assert TUI.refusal(true, false, "xterm-256color") =~ "whittle list --json"
      assert TUI.refusal(true, true, nil) =~ "TERM is unset"
      assert TUI.refusal(true, true, "") =~ "TERM is unset"
      assert TUI.refusal(true, true, "dumb") =~ "TERM is dumb"
    end

    # It answers in a way Breeze 0.6.0 doesn't read, which ends up typed in the prompt.
    test "the terminal is never asked about its clipboard" do
      assert ExUnit.CaptureIO.capture_io(fn -> TUI.Terminal.write(:shell, "\eP+q4d73\e\\") end) == ""
    end

    test "run without a terminal says why, and draws nothing" do
      assert {:error, why} = TUI.run(tty: fn _ -> false end)
      assert why =~ "whittle tui needs a terminal"
    end
  end

  ## Plain data, as the effects give it

  @installed [
    %{name: "jq", about: "Pick things out of JSON", kind: "tool", needs: "none", score: nil, adapter: nil, state: :added},
    %{name: "timezone", about: "the time here", kind: "cli", needs: "tiny", score: "28 of 30", adapter: "shared", state: :added},
    %{name: "wombat", about: "Frobnicate it", kind: "draft", needs: nil, score: nil, adapter: nil, state: :building}
  ]

  @index {:ok,
          [
            %{"name" => "jq", "about" => "Pick things out of JSON", "kind" => "tool"},
            %{"name" => "elixir", "about" => "Write Elixir", "kind" => "writer"},
            %{"name" => "curl", "about" => "web addresses", "kind" => "cli", "adapter" => %{"fits" => "x"}},
            %{"name" => "future", "about" => "From later", "kind" => "text", "format" => 99}
          ]}

  @retro %{
    groups: [
      %{
        model: "timezone",
        source: :rule,
        items: [%{id: 4, request: "what time is it in lisbon", count: 2, model: "timezone", source: :rule}]
      },
      %{
        model: nil,
        source: nil,
        items: [
          %{id: 1, request: "write me a haiku", count: 1, model: nil, source: nil},
          %{id: 2, request: "who hosts example.com", count: 1, model: nil, source: nil}
        ]
      }
    ],
    failed: [%{model: "triage", failed: 3, examples: ["restart the computeer"], tunable: true, tuned: false}],
    large: true
  }

  defp loaded(changes \\ []) do
    struct(%State{installed: @installed, index: @index, retro: @retro}, changes)
  end

  defp keys(state, keys) do
    Enum.reduce(keys, {state, []}, fn k, {s, _} -> State.key(s, k) end)
  end

  describe "data" do
    test "the models here come first, then those shared, each saying what state it's in" do
      rows = Data.models(@installed, @index)
      assert Enum.map(rows, & &1.name) == ["jq", "timezone", "wombat", "curl", "elixir", "future"]
      assert Enum.map(rows, & &1.state) == [:added, :added, :building, :shared, :shared, :shared]
      assert Enum.find(rows, &(&1.name == "jq")).listed
      refute Enum.find(rows, &(&1.name == "timezone")).listed
      assert Enum.find(rows, &(&1.name == "curl")).adapter == "shared"
      assert Enum.find(rows, &(&1.name == "future")).newer

      assert Enum.map(Data.models(@installed, @index, :added), & &1.name) == ["jq", "timezone", "wombat"]
      assert Enum.map(Data.models(@installed, @index, :shared), & &1.name) == ["curl", "elixir", "future"]
      assert Data.models(@installed, {:error, "offline"}) |> length() == 3
    end

    test "an adapter is taught here, shared, none yet, or there's no reader to teach" do
      assert Data.adapter(false, nil, nil) == nil
      assert Data.adapter(true, nil, nil) == "none"
      assert Data.adapter(true, "/a/here", "/a/here") == "taught here"
      assert Data.adapter(true, "/a/.shared", "/a/here") == "shared"
      assert Data.adapter(true, "/a/.shared", nil) == "shared"
    end

    test "a score is Whittle's tests', or the last run here, or none" do
      assert Data.score([18, 20], nil) == "18 of 20"
      assert Data.score(nil, %{"rows" => [1, 2, 3], "passed" => 2}) == "2 of 3 here"
      assert Data.score(nil, nil) == nil
    end

    test "missed requests go by the model that might take them, those for none last" do
      missed = [
        %{"id" => 1, "request" => "headphone battery", "count" => 1},
        %{"id" => 2, "request" => "what time is it in lisbon", "count" => 3},
        %{"id" => 3, "request" => "time in oslo", "count" => 1}
      ]

      suggest = fn r -> if r =~ "time", do: {"timezone", :rule}, else: "none" end
      shaped = Data.shape(missed, suggest, [%{model: "triage", failed: 2, examples: ["x"], missed: 0}])

      assert [
               %{model: "timezone", source: :rule, items: [%{id: 2}, %{id: 3}]},
               %{model: nil, source: nil, items: [%{id: 1}]}
             ] = shaped.groups

      assert shaped.failed == [%{model: "triage", failed: 2, examples: ["x"], tunable: false, tuned: false}]

      # Each group comes before its requests, so Enter on it can act on all of them.
      assert [
               {:group, %{model: "timezone"}},
               {:missed, %{id: 2}},
               {:missed, %{id: 3}},
               {:group, %{model: nil}},
               {:missed, %{id: 1}},
               {:failed, _}
             ] = Data.retro_items(shaped)

      # One that can't be suggested is for none, and a plain name is taken too.
      assert [%{model: nil}] = Data.shape([hd(missed)], fn _ -> raise "no" end, []).groups
      assert [%{model: "timezone", source: nil}] = Data.shape([hd(missed)], fn _ -> "timezone" end, []).groups
      assert Data.why(:rule) == "its words match" and Data.why(:claim) == "it's like what that's for"
    end

    test "times and shares read plainly" do
      assert Data.time(nil) == "-"
      assert Data.time(85) == "85 ms"
      assert Data.time(3_640) == "3.6 s"
      assert Data.time(125_000) == "2 min"
      assert Data.pct(0.944) == "94%"
    end
  end

  describe "keys" do
    test "it starts by reading everything, and switches screens with numbers and Tab" do
      assert {%State{screen: :chat}, effects} = State.start()
      assert {:load, :chat} in effects
      assert {:load, :installed} in effects and {:load, :index} in effects and {:load, :stats} in effects

      s = loaded()
      assert {%{screen: :chat}, [{:load, :chat}]} = State.key(s, "1")
      assert {%{screen: :stats}, [{:load, :stats}]} = State.key(s, "3")
      assert {%{screen: :retro}, []} = State.key(s, "4")
      assert {%{screen: :stats}, _} = State.key(s, "\t")
      assert {%{screen: :chat}, [{:load, :chat}]} = State.key(s, "ShiftTab")
      assert {_, [:quit]} = State.key(s, "q")
      assert {%{mode: :help}, []} = State.key(s, "?")
      assert {%{mode: :list}, []} = State.key(%{s | mode: :help}, "x")
    end

    test "moving stays on the list" do
      s = loaded()
      assert {%{at: %{models: 1}}, []} = State.key(s, "j")
      assert {%{at: %{models: 0}}, []} = State.key(s, "k")
      assert {%{at: %{models: 5}}, []} = State.key(s, "G")
      assert {%{at: %{models: 5}}, []} = State.key(%{s | at: %{s.at | models: 5}}, "ArrowDown")
      assert {%{at: %{models: 0}}, []} = State.key(%{s | at: %{s.at | models: 5}}, "Home")
    end

    test "reading the models again keeps the same model picked, or the nearest row once it's gone" do
      # jq, timezone, wombat, then curl, elixir, future: wombat's picked.
      s = loaded(at: %{models: 2, retro: 0})
      assert State.picked(s).name == "wombat"

      # A model added before it moves it down a row, and it stays picked.
      added = [%{hd(@installed) | name: "git", about: "git"} | @installed]
      {s, []} = State.got(s, {:installed, added})
      assert s.at.models == 3 and State.picked(s).name == "wombat"

      # The index read again, with another shared model, leaves it where it is.
      {:ok, list} = @index
      {s, []} = State.got(s, {:index, {:ok, [%{"name" => "aardvark", "about" => "a", "kind" => "text"} | list]}})
      assert State.picked(s).name == "wombat"

      # Once it's removed, the pick stays on its row, now the next model.
      {s, []} = State.got(s, {:installed, Enum.reject(added, &(&1.name == "wombat"))})
      assert s.at.models == 3 and State.picked(s).name == "aardvark"

      # Past the end of a list that got shorter, it's the last row.
      s = %{s | at: %{s.at | models: 6}}
      assert State.picked(s).name == "future"
      {s, []} = State.got(s, {:index, {:ok, []}})
      assert s.at.models == length(State.models(s)) - 1 and State.picked(s).name == "timezone"
    end

    test "f shows every model, only those added, or only those not" do
      {s, _} = keys(loaded(), ["f"])
      assert s.filter == :added and s.flash =~ "only models added"
      assert Enum.map(State.models(s), & &1.name) == ["jq", "timezone", "wombat"]
      {s, _} = keys(s, ["f"])
      assert s.filter == :shared
      {s, _} = keys(s, ["f"])
      assert s.filter == :all
    end

    test "Enter shows a model's details: one here as it is, a shared one once it's fetched" do
      assert {%{mode: {:details, %{title: "jq"}}}, [{:details, "jq"}]} = State.key(loaded(), "Enter")
      assert {%{mode: {:details, %{title: "curl"}}}, [{:fetch, "curl", :details}]} = keys(loaded(), ["j", "j", "j", "Enter"])

      {s, _} = State.key(loaded(), "Enter")
      {s, []} = State.got(s, {:details, "jq", {:ok, "jq: Pick things\n\nExamples"}})
      assert {:details, %{lines: ["jq: Pick things", "", "Examples"]}} = s.mode
      # What comes for another model, after going back, changes nothing.
      {s, _} = State.key(s, "Escape")
      assert {%{mode: :list}, []} = State.got(s, {:details, "jq", {:ok, "late"}})
    end

    test "adding fetches it first, shows what it does, and adds only on y" do
      {s, effects} = keys(loaded(), ["j", "j", "j", "a"])
      assert effects == [{:fetch, "curl", :add}]
      assert {:busy, _} = s.mode
      # Nothing else happens while it's busy.
      assert {^s, []} = State.key(s, "q")

      model = %{"name" => "curl"}

      {s, []} =
        State.got(
          s,
          {:prepared, "curl",
           {:ok,
            %{
              models: [model],
              about: "curl: web addresses\n  Runs curl",
              question: "Only add models from people you trust. Add curl?"
            }}}
        )

      assert {:confirm,
              %{title: "Only add models from people you trust. Add curl?", lines: ["curl: web addresses", "  Runs curl"]}} =
               s.mode

      assert {%{mode: :list, flash: "Nothing changed."}, []} = State.key(s, "n")
      assert {%{mode: :list}, []} = State.key(s, "Escape")
      assert {%{mode: {:busy, "Adding curl..."}}, [{:add, [^model]}]} = State.key(s, "y")

      {s, effects} = State.got(s, {:done, "Adding curl", {:ok, "Added curl."}, [:installed]})
      assert {:message, %{title: "Adding curl", lines: ["Added curl."]}} = s.mode
      assert effects == [{:load, :installed}]
    end

    test "a long question scrolls, and a chain adds its steps with it" do
      {s, _} = keys(loaded(), ["j", "j", "j", "j", "a"])
      about = Enum.map_join(1..80, "\n", &"line #{&1}")
      models = [%{"name" => "curl"}, %{"name" => "repo-stats"}]
      {s, []} = State.got(s, {:prepared, "repo-stats", {:ok, %{models: models, about: about, question: "Add?"}}})
      assert {:confirm, %{yes: "add all 2", scroll: 0}} = s.mode
      {s, []} = keys(s, ["j", "j", "k"])
      assert {:confirm, %{scroll: 1}} = s.mode
      frame = Draw.frame(s, {100, 30}) |> inspect(limit: :infinity, printable_limit: :infinity)
      assert frame =~ "line 2" and frame =~ "of 80" and frame =~ "add all 2"
      refute frame =~ "line 1\""
      assert {%{mode: {:busy, _}}, [{:add, ^models}]} = State.key(s, "y")
    end

    test "one that needs a newer Whittle isn't fetched, nor one added already" do
      assert {%{flash: flash, mode: :list}, []} = keys(loaded(), ["G", "a"])
      assert flash =~ "needs a newer Whittle"
      assert {%{flash: "jq is added already."}, []} = State.key(loaded(), "a")
    end

    test "removing asks first, and only one that's here" do
      {s, []} = State.key(loaded(), "d")
      assert {:confirm, %{title: "Remove jq?", lines: [_, "To add it again: whittle add jq"]}} = s.mode
      assert {_, [{:remove, "jq"}]} = State.key(s, "y")
      # It isn't in the index, so it isn't said how to add it again.
      assert {%{mode: {:confirm, %{lines: [_]}}}, []} = keys(loaded(), ["j", "d"])
      assert {%{flash: "curl isn't added."}, []} = keys(loaded(), ["j", "j", "j", "d"])
    end

    test "on retro, t has a model take a request, from a list that starts at the one suggested" do
      {s, []} = keys(loaded(screen: :retro), ["j", "t"])
      assert {:pick, %{options: ["jq", "timezone", "wombat"], at: 1, items: [%{id: 4}]}} = s.mode
      {s, []} = State.key(s, "ArrowUp")
      {s, []} = State.key(s, "Enter")
      assert {:confirm, %{title: "Teach jq request 4?", lines: lines}} = s.mode
      assert "Nothing is trained now." in lines
      assert {_, [{:teach, "jq", [4]}]} = State.key(s, "y")
    end

    test "Enter on a group teaches all of it to the model shown, after one question" do
      s = loaded(screen: :retro)
      assert {:group, %{model: "timezone"}} = State.picked(s)
      assert {"enter", "teach timezone it"} in Draw.keys(s)
      {s, []} = State.key(s, "Enter")
      assert {:confirm, %{title: "Teach timezone request 4?", yes: "teach timezone"}} = s.mode
      assert {%{taught: true, mode: {:busy, _}}, [{:teach, "timezone", [4]}]} = State.key(s, "y")
      assert {%{mode: :list, taught: false}, []} = State.key(s, "n")

      # Enter on a request in it teaches only that one; on the large model's, it offers to forget them, or keep them.
      {s, []} = keys(loaded(screen: :retro), ["j", "Enter"])
      assert {:confirm, %{effect: {:teach, "timezone", [4]}}} = s.mode
      {s, []} = keys(loaded(screen: :retro), ["j", "j", "Enter"])
      assert {:confirm, %{title: "Forget these 2 requests?", yes: "forget", no: "keep them", lines: lines}} = s.mode
      assert Enum.any?(lines, &(&1 =~ "the large model answers them"))
      assert Draw.keys(s) == [{"y", "forget"}, {"n", "keep them"}]
      assert {_, [{:forget, [1, 2]}]} = State.key(s, "y")
      assert {%{mode: :list, flash: "Nothing changed."}, []} = State.key(s, "n")
    end

    test "space marks several, a group at once, and what's done is done to those marked; c or Esc clears them" do
      {s, []} = keys(loaded(screen: :retro), ["j", " ", "j", " "])
      assert s.marked == MapSet.new([4, 1])
      assert {:missed, %{id: 2}} = State.picked(s)
      assert {"c", "clear marks"} in Draw.keys(s) and {"t", "teach 2 marked"} in Draw.keys(s)
      {f, []} = State.key(s, "f")
      assert {:confirm, %{title: "Forget these 2 requests?"}} = f.mode
      assert {_, [{:forget, [4, 1]}]} = State.key(f, "y")

      assert {%{marked: marked, flash: "No requests marked."}, []} = State.key(s, "c")
      assert marked == MapSet.new()
      assert {%{marked: marked}, []} = State.key(s, "Escape")
      assert marked == MapSet.new()

      # Space on a group marks all of it, and again, none of it.
      {g, []} = keys(loaded(screen: :retro), ["j", "j", " "])
      assert g.marked == MapSet.new([1, 2])
      {g, []} = State.key(g, " ")
      assert g.marked == MapSet.new()

      # Reading them again clears the marks.
      {s, []} = State.got(s, {:retro, @retro})
      assert s.marked == MapSet.new()
    end

    test "n starts a new model, asking its name and what it's for, typed here" do
      {s, []} = keys(loaded(screen: :retro), ["j", "j", "j", "n"])
      assert {:input, %{at: 0}} = s.mode
      # Typing q types it, and doesn't quit.
      {s, []} = keys(s, ["Enter"])
      assert {:input, %{error: "Say its name, such as git-helper."}} = s.mode
      {s, []} = keys(s, ~w(b a t q x Backspace) ++ ["Enter"])
      assert {:input, %{at: 1, fields: [%{value: "batq"}, _]}} = s.mode
      {s, []} = keys(s, ["h", "i", " ", "x", "Enter"])
      assert {:confirm, %{title: "Start batq from request 1?"}} = s.mode
      assert {_, [{:new, "batq", "hi x", [1]}]} = State.key(s, "y")
      assert {%{mode: :list}, []} = keys(loaded(screen: :retro), ["n", "Escape"])
    end

    test "the orchestrator is asked about once, after the last group is taught or on leaving Retro" do
      {s, _} = keys(loaded(screen: :retro), ["Enter", "y"])
      assert s.taught
      done = {:done, "Teaching timezone", {:ok, "timezone now takes 1 of 1."}, [:retro, :installed], []}
      {s, [{:load, :retro}, {:load, :installed}]} = State.got(s, done)

      # Groups with a model are left: not yet.
      assert {%{taught: true} = left, []} = State.got(s, {:retro, @retro})
      # Leaving Retro asks.
      {left, []} = State.key(left, "x")
      assert {%{taught: false, screen: :models}, [:teach_offers]} = State.key(left, "2")

      # None left: it asks now, and what's offered waits for what's shown to be answered.
      only_large = %{@retro | groups: tl(@retro.groups)}
      assert {%{taught: false} = s, [:teach_offers]} = State.got(s, {:retro, only_large})

      offer =
        {:confirm,
         %{title: "Teach the orchestrator now?", lines: [], yes: "teach it", effect: :teach_orchestrator, doing: "x", job: true}}

      {s, []} = State.got(s, {:offered, [offer]})
      assert {:message, %{title: "Teaching timezone"}} = s.mode
      {s, []} = State.key(s, "x")
      assert {:confirm, %{title: "Teach the orchestrator now?"}} = s.mode
      # Nothing to offer, nothing shown; with nothing shown, it's shown at once.
      assert State.got(left, {:offered, []}) == {left, []}
      assert {%{mode: {:confirm, _}}, []} = State.got(%{left | mode: :list}, {:offered, [offer]})
    end

    test "a model that failed its checks: the large model suggests words, kept or dropped each, then saved" do
      s = loaded(screen: :retro)
      {s, []} = keys(s, ["G"])
      assert Draw.keys(s) |> hd() == {"enter", "better words"}
      {s, []} = State.key(s, "Enter")
      assert {:confirm, %{title: "Have the large model suggest better words for triage?", effect: {:suggest, "triage"}}} = s.mode
      {s, [{:suggest, "triage"}]} = State.key(s, "y")
      assert s.mode == :job

      change = %{"more_instructions" => "Say bug for a crash.", "more_examples" => [["it crashed", "bug"], ["thanks!", "thanks"]]}
      scores = %{unseen: 5, before: 1, after: 4, passed: 8, kept_before: 8, kept_after: 8}
      {s, []} = State.got(s, {:suggested, "triage", {:ok, change, scores}})
      assert {:review, %{items: [%{kind: :instructions}, %{kind: :example}, %{kind: :example}]} = r} = s.mode
      assert r.on == MapSet.new([0, 1, 2]) and s.job == nil
      text = dialog_text(s)
      assert text =~ "1 of 5 right before, 4 after" and text =~ "◉ keep" and text =~ "Say bug for a crash."

      # y keeps and n drops, each going on to the next; space switches; Enter saves those kept.
      {s, []} = keys(s, ["j", "n"])
      assert {:review, %{on: on, at: 2}} = s.mode
      assert on == MapSet.new([0, 2])
      assert {"enter", "save 2 kept"} in Draw.keys(s)
      {kept, [{:keep, "triage", saved, ^scores}]} = State.key(s, "Enter")
      assert saved == %{"more_instructions" => "Say bug for a crash.", "more_examples" => [["thanks!", "thanks"]]}
      assert {:busy, _} = kept.mode

      # Esc keeps none, and that's noted as `whittle retro NAME` notes a no.
      assert {%{mode: :list, flash: "Nothing changed."}, [{:not_kept, "triage", ^scores}]} = State.key(s, "Escape")
      {none, []} = keys(s, ["k", "k", " ", "j", "j", " "])
      assert {_, [{:not_kept, _, _}]} = State.key(none, "Enter")

      # What went wrong is said plainly.
      {s, []} = State.got(loaded(screen: :retro, mode: :job), {:suggested, "triage", {:error, "It hasn't been wrong enough."}})
      assert {:message, %{title: "No better words for triage", lines: ["It hasn't been wrong enough."]}} = s.mode
    end

    test "with no large model, or nothing to change, it says so and how, and u puts words back" do
      no_large = %{@retro | large: false}
      {s, []} = keys(loaded(screen: :retro, retro: no_large), ["G", "Enter"])
      assert {:message, %{title: "No large model to ask about triage", lines: lines}} = s.mode
      assert Enum.any?(lines, &(&1 =~ "whittle large add"))

      tool = %{@retro | failed: [%{model: "jq", failed: 2, examples: [], tunable: false, tuned: false}]}

      assert {%{mode: {:message, %{title: "jq has no words to change"}}}, []} =
               keys(loaded(screen: :retro, retro: tool), ["G", "Enter"])

      assert {%{flash: "triage's words haven't been changed here."}, []} = keys(loaded(screen: :retro), ["G", "u"])
      tuned = %{@retro | failed: [%{hd(@retro.failed) | tuned: true}]}
      {s, []} = keys(loaded(screen: :retro, retro: tuned), ["G", "u"])
      assert {:confirm, %{title: "Put triage's words back as they came?", effect: {:undo, "triage"}}} = s.mode
      assert {"u", "undo words"} in Draw.keys(%{s | mode: :list})
    end

    test "a session opens on its last request, and what's folded unfolds" do
      s = loaded(screen: :stats, stats: {:ok, %{sessions: [%{id: "new"}, %{id: "chat"}]}})
      {s, []} = State.key(s, "j")
      # A newer one above it doesn't move what's picked.
      {s, []} = State.got(s, {:stats, {:ok, %{sessions: [%{id: "newer"}, %{id: "new"}, %{id: "chat"}]}}, 0})
      assert {%{mode: {:session, %{id: "chat", found: :loading}}} = s, [{:session, "chat"}]} = State.key(s, "Enter")

      step = %{n: 1, parent: nil, kind: "agent", calls: 1, tools: 0}
      inner = %{n: 2, parent: 1, kind: "large", calls: 0, tools: 0}
      requests = [%{id: 7, rows: [inner], hints: []}, %{id: 8, rows: [step, inner], hints: [%{what: "x", says: "slow"}]}]

      # One that was closed meanwhile isn't opened again.
      assert {%{mode: :list}, []} = State.got(%{s | mode: :list}, {:session, "chat", {:ok, %{requests: requests}}})
      {s, []} = State.got(s, {:session, "chat", {:ok, %{requests: requests}}})
      keys = fn s -> for r <- State.session_rows(s), do: r.key end
      assert keys.(s) == [{:request, 7}, {:request, 8}, {:step, 8, 1}, {:hint, 8, "x"}]
      assert {:session, %{at: 1}} = s.mode

      {s, []} = keys(s, ["j", "Enter"])
      assert keys.(s) == [{:request, 7}, {:request, 8}, {:step, 8, 1}, {:step, 8, 2}, {:hint, 8, "x"}]
      {s, []} = keys(s, ["k", "Enter"])
      assert keys.(s) == [{:request, 7}, {:request, 8}]
      assert {%{mode: :list, at: %{stats: 2}}, []} = State.key(s, "Escape")

      assert {%{mode: {:session, %{found: {:error, "gone"}}}}, []} = State.got(s, {:session, "chat", {:error, "gone"}})
    end

    test "only the Stats screen reads again as time goes by" do
      assert {_, []} = State.tick(loaded())
      assert {_, [{:load, :stats}]} = State.tick(loaded(screen: :stats))
      assert {_, []} = State.tick(loaded(screen: :stats, mode: :help))
    end
  end

  describe "drawing" do
    @summary %{
      days: 7,
      total: 3,
      recording: true,
      kept_days: 90,
      outcomes: %{"answered" => 2, "composed" => 0, "handed" => 1, "missed" => 0, "failed" => 0},
      median_ms: 120,
      p90_ms: 4000,
      sizes: %{small_share: 0.667},
      models: [
        %{model: "timezone", requests: 2, success_rate: 1.0, handed: 0, missed: 0, failed: 0, median_ms: 99, p90_ms: 107}
      ],
      hours: [%{hour: 14, requests: 2}, %{hour: 9, requests: 1}],
      recent: [%{at: 0, model: "timezone", outcome: "answered", ms: 99, text: "what time\nis it in oslo"}]
    }

    @step %{n: 1, parent: nil, depth: 0, kind: "large", label: "glimmer", model: "glimmer", tool: nil, effort: "medium"}
          |> Map.merge(%{start_ms: 1000, ms: 3000, wait_ms: 1000, tokens_in: 9100, tokens_out: 210, tokens_cached: 1964})
          |> Map.merge(%{outcome: nil, error: nil, calls: 0, tools: 0, last: false})
    @session %{id: "c", request: 12, at: 0, last_at: 0, via: "acp", client: "yaah", title: "compare\nthem", asked: 1, ms: 4000}
             |> Map.merge(%{failed: 0, times: 1, calls: 1, tools: 1, agents: 0, tokens_in: 9100, tokens_out: 210})
             |> Map.put(:requests, [
               %{id: 12, text: "compare\nthem", outcome: "handed", ms: 4000, why: nil, placed: true, rest_ms: 0}
               |> Map.put(:hints, [%{what: "before_large", says: "1.0 s went before the large model was asked."}])
               |> Map.put(:rows, [
                 @step,
                 %{
                   @step
                   | n: 2,
                     kind: "tool",
                     label: "web_fetch",
                     model: nil,
                     wait_ms: nil,
                     outcome: "failed",
                     error: "no\nsuch page"
                 }
               ])
             ])

    test "a session draws each step against its request's time, with what stands out" do
      s = loaded(screen: :stats, mode: {:session, %{id: "c", at: 1, folded: MapSet.new(), found: {:ok, @session}}})
      text = s |> Draw.frame({110, 30}) |> said()
      assert text =~ "Session #12, acp yaah"
      assert text =~ ~r/glimmer +░+█+ +3\.0 s +9,100 in/u
      assert text =~ ~r/web_fetch +▒+ /u
      assert text =~ "→ 1.0 s went before"
      # The one picked is said in full.
      assert text =~ "glimmer: started 1.0 s in, took 3.0 s, 1.0 s of it to the first words."
      assert text =~ "1,964 already read, 210 out, effort medium"
    end

    test "the key has each mark in its bars' colour, and leaves out whole what doesn't fit" do
      s = loaded(screen: :stats, mode: {:session, %{id: "c", at: 1, folded: MapSet.new(), found: {:ok, @session}}})
      lines = fn w -> for row <- Draw.frame(s, {w, 30}).rows, p <- row, line <- p.lines, do: line end
      key = fn w -> Enum.find(lines.(w), fn l -> Enum.any?(l, &(elem(&1, 0) =~ "a model working")) end) end

      bar = Enum.find_value(lines.(110), fn l -> Enum.find_value(l, fn {t, tone} -> t =~ ~r/\A█{3,}\z/u && tone end) end)
      assert is_atom(bar) and {"█", bar} in key.(110)
      assert {"·", :warning} in key.(110)
      refute List.keymember?(key.(60), "·", 0)
    end

    # How wide a line is drawn.
    defp line_width(line), do: Enum.sum_by(line, fn {text, _} -> Draw.width(text) end)

    # Every line of every panel, the dialog's last, as text.
    defp said(frame) do
      panels = for row <- frame.rows, p <- row, do: p
      boxes = panels ++ List.wrap(frame.dialog)

      Enum.map_join(
        [frame.tabs | Enum.flat_map(boxes, &[[{&1.title, :bold}] | &1.lines])],
        "\n",
        &Enum.map_join(&1, fn {t, _} -> t end)
      )
    end

    test "the panels fill the window, each line exactly as wide as its room" do
      states = [
        loaded(),
        loaded(screen: :stats, stats: {:ok, @summary}),
        loaded(screen: :stats, stats: {:ok, Map.put(@summary, :sessions, [@session])}),
        loaded(screen: :stats, mode: {:session, %{id: "c", at: 0, folded: MapSet.new(), found: :loading}}),
        loaded(screen: :stats, mode: {:session, %{id: "c", at: 1, folded: MapSet.new(), found: {:ok, @session}}}),
        loaded(screen: :retro),
        loaded(mode: :help),
        loaded(mode: {:confirm, %{title: "Remove jq?", lines: ["It's removed."], yes: "remove it", effect: nil, doing: ""}}),
        State.start() |> elem(0)
      ]

      for s <- states, {w, h} = size <- [{80, 24}, {100, 30}, {120, 40}, {40, 10}] do
        frame = Draw.frame(s, size)
        assert line_width(frame.tabs) == w and line_width(frame.rule) == w

        assert frame.rows |> Enum.map(fn row -> row |> Enum.map(& &1.height) |> Enum.max() end) |> Enum.sum() <= h - 3

        # Drawn as text, a line each, with their borders: every line as wide as the window.
        lines = Draw.screen_lines(frame.rows)
        assert length(lines) <= h - 3
        for l <- lines, do: assert(line_width(l) == w)

        for row <- frame.rows do
          assert Enum.sum_by(row, & &1.width) == w

          for p <- row do
            assert length(p.lines) == p.height - 2
            for l <- p.lines, do: assert(line_width(l) == p.width - 4)
          end
        end

        if d = frame.dialog do
          assert d.width <= w and d.height <= h
          for l <- d.lines, do: assert(line_width(l) == d.width - 6)
        end
      end
    end

    test "the screen shown and the row picked are the ones in the accent" do
      # A narrower window says only how many are added.
      assert said(Draw.frame(loaded(), {110, 20})) =~ "2 added"
      frame = Draw.frame(loaded(), {135, 20})
      assert {"Models", :picked} in frame.tabs
      assert {" 3 Stats", :muted} in frame.tabs
      assert said(frame) =~ "2 added,  3 more shared"
      [[list, card]] = frame.rows
      assert [{name, :picked}] = for(l <- list.lines, {t, :picked} <- l, do: {t, :picked})
      assert name =~ "jq"
      assert card.title == "jq"
      assert said(frame) =~ ~r/Needs\s+no model/

      down = Draw.frame(elem(State.key(loaded(), "ArrowDown"), 0), {100, 20})
      assert [[_, %{title: "timezone"}]] = down.rows
    end

    test "the one colour is Whittle's blue, in RGB where the terminal shows it, and only marks" do
      assert Draw.style(:accent, "truecolor") == %{foreground_color: {90, 169, 255}}
      assert Draw.style(:accent, "24bit") == %{foreground_color: {90, 169, 255}}
      assert Draw.style(:accent, nil) == %{foreground_color: 75}
      assert %{background_color: {90, 169, 255}, bold: true} = Draw.style(:chip, "truecolor")
      assert %{background_color: 75} = Draw.style(:chip, nil)
      # Keys and what's picked are bold, in the terminal's own colour.
      for tone <- [:key, :picked, :bold], do: assert(Draw.style(tone, "truecolor") == %{bold: true})

      for tone <- [:plain, :muted, :border, :success, :warning, :error],
          do: refute(Map.has_key?(Draw.style(tone, nil), :background_color))

      # On the Models screen: the mark under the screen shown, and the one by the row picked.
      frame = Draw.frame(loaded(), {100, 20})
      blue = for l <- [frame.tabs, frame.rule | Draw.screen_lines(frame.rows)], {t, :accent} <- l, do: String.trim(t)
      assert [rule, "▍"] = blue
      assert rule =~ ~r/^━+$/u
      drawn = Enum.map_join(Draw.screen_lines(frame.rows), "\n", fn l -> Enum.map_join(l, &elem(&1, 0)) end)
      assert drawn =~ "┌─ Models" and drawn =~ "┘"
      refute drawn =~ ~r/[╭╮╰╯]/u
    end

    test "on a narrow window the model picked is under the list" do
      assert [[%{title: "Models", width: 80}], [%{title: "jq", width: 80}]] = Draw.frame(loaded(), {80, 24}).rows
      assert [[%{title: "Models"}]] = Draw.frame(loaded(), {80, 12}).rows
    end

    test "a model's row says its name, kind and state, each in its tone" do
      [jq, timezone, wombat, curl, elixir, future] = Data.models(@installed, @index)
      line = Draw.model_line(timezone, name: 16, kind: 9, needs: 10, state: 14, about: 20)
      assert Enum.map_join(line, fn {t, _} -> t end) =~ ~r/timezone\s+cli\s+tiny\s+● added\s+the time here/u
      assert {"● added       ", :success} in line
      assert [{"▍ ", :accent}, {"jq" <> _, :picked} | _] = Draw.model_line(jq, [name: 16], true)

      assert Draw.state(wombat) == {"◐ building", :warning}
      assert Draw.state(curl) == {"○ not added", :muted}
      assert Draw.state(elixir) == {"○ not added", :muted}
      assert Draw.state(future) == {"◇ needs newer", :warning}
      assert Draw.score_tone("14 of 14") == :success
      assert Draw.score_tone("26 of 100 here") == :warning
    end

    test "stats say the totals, each model with a bar, the busiest hours and what came lately" do
      text = loaded(screen: :stats, stats: {:ok, @summary}) |> Draw.frame({100, 30}) |> said()

      assert text =~ "The last 7 days"
      assert text =~ "3 requests   noting, kept 90 days"
      assert text =~ ~r/answered 2\s+● composed 0\s+● handed on 1\s+● missed 0\s+● failed 0/u
      assert text =~ ~r/median 120 ms\s+p90 4.0 s/
      assert text =~ ~r/small models 67%\s+█+░+  33% large/u
      assert text =~ ~r/timezone\s+█+\s+2\s+100%\s+99 ms\s+107 ms/u
      assert text =~ "busiest  14:00   09:00"
      assert text =~ ~r/timezone\s+answered\s+99 ms  what time is it in oslo/

      assert loaded(screen: :stats, stats: {:ok, %{@summary | total: 0}}) |> Draw.frame({100, 30}) |> said() =~ "Nothing yet"
    end

    test "each hour of the day has a bar, two lines high, as high as it was busy" do
      [[{upper, _}], [{lower, _}], [{axis, _}] | _] = Draw.hours([%{hour: 3, requests: 8}, %{hour: 4, requests: 1}], 30)
      assert upper == "   █" <> String.duplicate(" ", 20)
      assert lower == "   █▂" <> String.duplicate(" ", 19)
      assert axis =~ ~r/^0\s+6\s+12\s+18\s+23$/
    end

    test "a bar is filled to an eighth of a column" do
      assert Draw.bar(0.5, 10) == "█████     "
      assert Draw.bar(0.05, 10) == "▌         "
      assert Draw.bar(1, 4) == "████"
    end

    test "on retro, what's marked and what's picked are plain to see" do
      {s, []} = keys(loaded(screen: :retro), ["j", " ", "j"])
      text = s |> Draw.frame({100, 30}) |> said()
      assert text =~ "1 marked" or Enum.any?(hd(Draw.frame(s, {100, 30}).rows), &(&1.aside == "1 marked"))
      assert text =~ ~r/◉\s+4  what time is it in lisbon  2 times/u
      # What to do is said at the top; each group says the model it's for, and why.
      assert text =~ "enter on a group teaches it to the model shown   space marks your own   f forgets"
      assert text =~ "timezone   1 request · its words match"
      assert text =~ "  The large model   2 requests · no small model does these"
      assert text =~ ~r/▍\s+○\s+1  write me a haiku/u
      assert text =~ ~r/○\s+1  write me a haiku/u
      assert text =~ ~r/triage\s+3 times\s+such as "restart the computeer"/
    end

    test "a question is a dialog over the screen, with the answer it asks for marked" do
      {s, []} = State.key(loaded(), "d")
      frame = Draw.frame(s, {100, 30})
      assert frame.dialog.title == "Remove jq?"
      assert Enum.any?(frame.dialog.lines, &({" y ", :chip} in &1))
      assert frame.keys == [{"y", "remove it"}, {"n", "no, change nothing"}]
    end

    test "long text is cut, and wrapped between words" do
      assert Draw.cut("timezone", 20) == "timezone"
      assert "shell-h" <> _ = cut = Draw.cut("shell-helper here", 8)
      assert String.ends_with?(cut, "…") and Draw.width(cut) == 8
      assert Draw.cut("shell-helper here", 8, "") == "shell-he"
      assert Draw.wrap("one two three four", 9) == ["one two", "three", "four"]
      assert Draw.wrap("  indented and long", 12) == ["  indented", "  and long"]
      assert Draw.wrap(String.duplicate("x", 25), 10) == ["xxxxxxxxxx", "xxxxxxxxxx", "xxxxx"]
    end

    test "the terminal is told to take UTF-8, whatever the locale, and what it was is given back" do
      task =
        Task.async(fn ->
          {:ok, io} = StringIO.open("")
          Process.group_leader(self(), io)
          :ok = :io.setopts(:standard_io, encoding: :latin1)
          was = TUI.unicode()
          {was, :io.getopts(:standard_io)[:encoding]}
        end)

      assert Task.await(task) == {:latin1, :unicode}
    end
  end

  describe "the view" do
    # What the effects would find, without reading this Mac.
    defp found(effect) do
      send(self(), {:effect, effect})

      case effect do
        {:load, :installed} -> {:installed, @installed}
        {:load, :index} -> {:index, @index}
        {:load, :stats} -> {:stats, {:error, "No stats here."}, 0}
        {:load, :retro} -> {:retro, @retro}
        {:remove, name} -> {:done, "Removing #{name}", {:ok, "Removed #{name}."}, [:installed]}
        _ -> {:ok, nil}
      end
    end

    defp text(session), do: Breeze.Test.render_text!(session)

    defp ran(test, effect) do
      send(test, {:ran, effect})
      found(effect)
    end

    test "it draws each screen, and carries out what's agreed to" do
      me = self()
      session = Breeze.Test.start!(View, size: {110, 24}, start_opts: [screen: :models, async: false, run: &ran(me, &1)])
      on_exit(fn -> Breeze.Test.stop(session) end)

      assert text(session) =~ ~r/┌─ Models ─+┐┌─ jq ─+┐/u
      assert text(session) =~ ~r/▍ jq\s+tool\s+● added/u
      assert text(session) =~ ~r/Needs\s+no model/
      assert text(session) =~ "2 added"

      Breeze.Test.input(session, "3")
      assert text(session) =~ "No stats here."
      Breeze.Test.input(session, "4")
      assert text(session) =~ ~r/▍ timezone   1 request/u
      assert text(session) =~ ~r/○\s+4  what time is it in lisbon  2 times/u
      assert text(session) =~ "enter teach timezone it"

      Breeze.Test.input(session, "2")
      Breeze.Test.input(session, "d")
      assert text(session) =~ ~r/┌─ Remove jq\? ─+┐/u
      refute_received {:ran, {:remove, _}}
      Breeze.Test.input(session, "y")
      assert_received {:ran, {:remove, "jq"}}
      assert text(session) =~ "Removed jq."
      Breeze.Test.input(session, "x")
      refute text(session) =~ "Removed jq."
    end

    test "Esc on a question changes nothing" do
      me = self()
      session = Breeze.Test.start!(View, size: {100, 24}, start_opts: [screen: :models, async: false, run: &ran(me, &1)])
      on_exit(fn -> Breeze.Test.stop(session) end)

      Breeze.Test.input(session, "d")
      assert text(session) =~ "Remove jq?"
      Breeze.Test.input(session, "Escape")
      refute text(session) =~ "Remove jq?"
      assert text(session) =~ "Nothing changed."
      refute_received {:ran, {:remove, _}}
    end

    test "it reflows when the window is resized" do
      session = Breeze.Test.start!(View, size: {100, 24}, start_opts: [screen: :models, async: false, run: &found/1])
      on_exit(fn -> Breeze.Test.stop(session) end)
      assert text(session) =~ ~r/┐┌─ jq/u

      session = Breeze.Test.resize(session, {80, 24})
      [first | _] = String.split(text(session), "\n")
      assert Draw.width(first) == 80
      refute text(session) =~ ~r/┐┌─ jq/u
      assert text(session) =~ ~r/┌─ jq ─+┐/u
    end

    test "q stops it, and so does Ctrl+C, which Whittle.TUI binds for every screen" do
      session = Breeze.Test.start!(View, start_opts: [screen: :models, async: false, run: &found/1])
      on_exit(fn -> Breeze.Test.stop(session) end)
      assert {:stop, _, _} = Breeze.Test.input(session, "q")
    end

    test "keys come as State takes them" do
      assert View.key(%{"key" => "i", "ctrlKey" => true}) == "\t"
      assert View.key(%{"key" => "\d"}) == "Backspace"
      assert View.key(%{"key" => "j"}) == "j"
      assert View.key("Enter") == "Enter"
    end
  end

  describe "effects, on a home of their own" do
    setup do: Whittle.TestEnv.home("tui", models: ["jq", "timezone", "shell-helper"]) && :ok

    test "adding goes as whittle add does: fetched, shown, then added" do
      assert {:prepared, "triage", {:ok, p}} = Effects.run({:fetch, "triage", :add})
      assert p.question == "Only add models from people you trust. Add triage?"
      assert p.about =~ "triage: "
      refute match?({:ok, _}, Models.find("triage"))

      assert {:done, "Adding triage", {:ok, said}, [:installed], _offers} = Effects.run({:add, p.models})
      assert said =~ "Added triage."
      assert {:ok, _} = Models.find("triage")
      assert Enum.any?(Data.installed(), &(&1.name == "triage" and &1.state == :added))
    end

    test "one with a lab shows what its lab runs, and asks to let it run" do
      assert {:prepared, "elixir", {:ok, p}} = Effects.run({:fetch, "elixir", :add})
      assert [%{"name" => "elixir"}] = p.models
      assert p.about =~ "Its lab runs lab/"
      assert p.question =~ "let its lab run?"
    end

    test "a chain whose steps aren't added asks about them with it" do
      assert {:prepared, "repo-stats", {:ok, p}} = Effects.run({:fetch, "repo-stats", :add})
      assert Enum.map(p.models, & &1["name"]) == ["curl", "repo-stats"]
      assert p.question =~ "Add repo-stats, and curl, which it uses?"
      assert p.about =~ "curl: " and p.about =~ "repo-stats: "
    end

    test "removing is whittle remove" do
      assert {:done, "Removing jq", {:ok, "Removed jq." <> _}, [:installed], _} = Effects.run({:remove, "jq"})
      assert {:error, _} = Models.find("jq")
      assert {:done, _, {:error, "nothing isn't a model you added."}, _, _} = Effects.run({:remove, "nothing"})
    end

    test "details are whittle show's, with what it can do" do
      assert {:details, "jq", {:ok, text}} = Effects.run({:details, "jq"})
      assert text =~ "jq: " and text =~ "How its answers are checked"
      assert {:details, "triage", {:ok, shared}} = Effects.run({:fetch, "triage", :details})
      assert shared =~ "Not added yet" and shared =~ "What it can do"
    end

    test "teaching, starting a model and forgetting are whittle retro's" do
      for r <- ["Frobnicate the wombat", "Frobnicate every wombat", "Keep me", "Start me"], do: Missed.add(r)
      assert %{groups: [_ | _]} = Data.retro()

      assert {:done, "Teaching shell-helper", {:ok, said}, [:retro, :installed], _} =
               Effects.run({:teach, "shell-helper", [1, 2]})

      assert said =~ "shell-helper now takes"
      assert "Frobnicate the wombat" in Models.yours("shell-helper")

      assert {:done, _, {:ok, started}, _} = Effects.run({:new, "wombat-maker", "make wombats", [4]})
      assert started =~ "Started wombat-maker from 1 request" and started =~ "Nothing has been trained"
      assert [%{"name" => "wombat-maker", "draft" => true}] = Models.drafts()

      assert {:done, "Forgetting", {:ok, "Forgotten."}, [:retro]} = Effects.run({:forget, [3]})
      assert Missed.load() == []
    end
  end

  describe "retro, on a home of its own" do
    setup do
      Whittle.TestEnv.home("tui retro",
        models: ["bluetooth", "docker", "timezone", "github", "curl", "shell-helper", "triage", "jq"]
      )

      :ok
    end

    test "missed requests are put under the model Whittle would pick for them now, and the rest under the large model" do
      for r <- [
            "headphone battery",
            "what is my airpods battery",
            "what docker containers are running?",
            "what time is it in san francisco",
            "how many open PRs do I have where I am the author?",
            "write me a haiku about rain"
          ],
          do: Missed.add(r)

      %{groups: groups, large: large} = Data.retro()
      by = Map.new(groups, &{&1.model, Enum.map(&1.items, fn i -> i.request end)})

      assert by["bluetooth"] == ["headphone battery", "what is my airpods battery"]
      assert by["docker"] == ["what docker containers are running?"]
      assert by["timezone"] == ["what time is it in san francisco"]
      assert by["github"] == ["how many open PRs do I have where I am the author?"]
      assert by[nil] == ["write me a haiku about rain"]
      # The large model's come last, and there's none set up here.
      assert List.last(groups).model == nil and large == false
    end

    test "the large model's suggestion is asked for, kept and put back as whittle retro NAME does" do
      assert {:error, "There's no large model set up" <> _} = Whittle.Retro.suggestion("triage")
      assert {:error, "Only text models and writers can be tuned."} = Whittle.Retro.suggestion("jq")

      change = %{"more_instructions" => "Say bug for a crash.", "more_examples" => [["it crashed", "bug"]]}
      scores = %{unseen: 4, before: 1, after: 3, passed: 2, kept_before: 2, kept_after: 2}

      Application.put_env(:whittle, :tui_suggest, fn name, say ->
        say.("Asking the large model…")
        {:ok, Map.put(change, "for", name), scores}
      end)

      on_exit(fn -> Application.delete_env(:whittle, :tui_suggest) end)

      assert {:suggested, "triage", {:ok, %{"for" => "triage"}, ^scores}} = Effects.run({:suggest, "triage"})

      refute Whittle.Retro.changed?("triage")
      assert {:done, "triage's new words", {:ok, said}, [:retro]} = Effects.run({:keep, "triage", change, scores})
      assert said =~ "whittle retro undo triage"
      assert Whittle.Retro.changed?("triage")
      {:ok, triage} = Models.get("triage")
      assert Whittle.Retro.tuned(triage)["instructions"] =~ "Say bug for a crash."

      assert {:done, "Putting triage back", {:ok, "triage is back as it came."}, [:retro]} = Effects.run({:undo, "triage"})
      refute Whittle.Retro.changed?("triage")
    end

    test "teaching on Retro doesn't offer the orchestrator; asking for it afterwards does, if it's out of date" do
      Missed.add("headphone battery")
      assert {:done, "Teaching bluetooth", {:ok, said}, _, []} = Effects.run({:teach, "bluetooth", [1]})
      assert said =~ "bluetooth now takes 1 of 1."
      assert {:offered, offers} = Effects.run(:teach_offers)
      assert is_list(offers)
    end
  end

  describe "jobs, and what's offered after" do
    @teach %{
      title: "Teach the orchestrator now?",
      lines: ["It's out of date."],
      yes: "teach it",
      effect: :teach_orchestrator,
      doing: "Teaching the orchestrator",
      job: true
    }

    defp dialog_text(s, size \\ {100, 30}) do
      %{dialog: d} = Draw.frame(s, size)
      Enum.map_join(d.lines, "\n", fn pieces -> Enum.map_join(pieces, &elem(&1, 0)) end)
    end

    test "a yes to something long shows how far it's got; Esc hides it, and it carries on until it says it's done" do
      {s, [:teach_orchestrator]} = State.key(loaded(mode: {:confirm, @teach}), "y")
      assert s.mode == :job and s.job.doing == "Teaching the orchestrator"
      assert dialog_text(s) =~ "doesn't say how far it's got"

      s =
        State.progress(s, [
          %{line: "Writing requests for jq, and checking each…"},
          %{line: "epoch 1/6 step 10 loss 0.5"},
          %{line: "epoch 1/6 step 20 loss 0.4"},
          %{line: "epoch 2/6 step 5 loss 0.3"}
        ])

      # 20 steps an epoch, once the first is done: 25 of 120.
      assert s.job.progress.done == 25 and s.job.progress.total == 120
      text = dialog_text(s)
      assert text =~ "█" and text =~ "░" and text =~ "20%" and text =~ "epoch 2 of 6" and text =~ "epoch 2/6 step 5"
      assert Draw.keys(s) == [{"esc", "hide it, it carries on"}]
      # Other keys don't hide it, or start anything.
      assert State.key(s, "a") == {s, []}

      {s, []} = State.key(s, "Escape")
      assert s.mode == :list and s.flash =~ "carries on"
      frame = Draw.frame(s, {100, 30})
      assert frame.dialog == nil and frame.busy =~ "Teaching the orchestrator 20%" and frame.busy =~ "█"
      assert hd(Draw.keys(s)) == {"p", "progress"}

      # Nothing else that changes anything starts meanwhile, and quitting asks, as it stops it.
      assert {%{flash: "Teaching the orchestrator is still going" <> _, mode: :list}, []} = State.key(s, "d")
      assert {%{mode: :list}, []} = State.key(s, "f")
      {asked, []} = State.key(s, "q")
      assert {:confirm, %{title: "Quit while it's still going?"}} = asked.mode
      assert {_, [:quit]} = State.key(asked, "y")
      assert {%{mode: :list}, []} = State.key(asked, "n")
      assert {%{mode: :job}, []} = State.key(s, "p")

      {done, [{:load, :installed}]} = State.got(s, {:done, "Teaching the orchestrator", {:ok, "It's kept."}, [:installed], []})
      assert done.job == nil and done.mode == {:message, %{title: "Teaching the orchestrator", lines: ["It's kept."]}}
      # What it reports too late is let go.
      assert State.progress(done, [%{line: "late"}]) == done
    end

    test "f goes on to the next filter even when this one shows nothing" do
      {s, []} = State.key(loaded(installed: [], index: {:ok, []}), "f")
      assert s.filter == :added
      {s, []} = State.key(s, "f")
      assert s.filter == :shared
    end

    test "what's offered comes with what was done, a question at a time, and n goes on to the next" do
      offers = [
        {:confirm,
         %{
           title: "Install Elixir now?",
           lines: ["Whittle runs:  mise use -g elixir@latest"],
           yes: "install it",
           effect: {:get_runtime, "elixir", ["elixir"]},
           doing: "Installing Elixir",
           job: true
         }},
        {:message, %{title: "The orchestrator is out of date", lines: ["It can't start now."]}}
      ]

      {s, [{:load, :installed}]} = State.got(loaded(), {:done, "Adding elixir", {:ok, "Added elixir."}, [:installed], offers})
      assert {:confirm, c} = s.mode
      assert c.title == "Install Elixir now?" and c.lines == ["Added elixir.", "", "Whittle runs:  mise use -g elixir@latest"]
      assert Draw.keys(s) == [{"y", "install it"}, {"n", "no, change nothing"}]
      assert dialog_text(s) =~ "mise use -g elixir@latest"

      {s, []} = State.key(s, "n")
      assert {:message, %{title: "The orchestrator is out of date"}} = s.mode
      {s, []} = State.key(s, "x")
      assert s.mode == :list and s.offers == []

      # A yes runs it, and what's left is offered again after it, if it still applies.
      {s, _} = State.got(loaded(), {:done, "Adding elixir", {:ok, "Added elixir."}, [:installed], offers})
      {s, [{:get_runtime, "elixir", ["elixir"]}]} = State.key(s, "y")
      assert s.mode == :job and s.offers == []
    end

    test "a command's output and reports reach the view, a few at a time, and a question gets no answer" do
      out = Whittle.TUI.Output.start(self())

      task =
        Task.async(fn ->
          Process.group_leader(self(), out)
          IO.puts("one\ntwo")
          IO.write("\e[32m50%\e[0m\r")
          Whittle.Progress.with(Whittle.TUI.Output.reporter(out), fn -> Whittle.Progress.report(%{done: 3, total: 4}) end)
          IO.gets("Install it? ")
        end)

      assert Task.await(task) == :eof
      assert_receive {:tui_progress, [%{line: "one"}, %{line: "two"}, %{line: "50%"}, %{done: 3, total: 4}]}, 1000
    end
  end

  describe "offers, on a home of their own" do
    setup do: Whittle.TestEnv.home("tui offers", models: ["jq", "elixir"]) && :ok

    @out_of_date ["The orchestrator is out of date: whittle orchestrator teach"]
    @unplugged %{name: "Plugged in", ok: false, detail: "Running on battery", next: "Plug the Mac in"}

    test "S unloads every model, and says what it did" do
      assert {%{flash: "Unloading the models..."}, [:stop_models]} = State.key(%State{}, "S")
      Application.put_env(:whittle, :tui_stop, fn -> "Unloaded 2 models." end)
      on_exit(fn -> Application.delete_env(:whittle, :tui_stop) end)
      assert {:flash, "Unloaded 2 models."} = Effects.run(:stop_models)
      assert {%{flash: "Unloaded 2 models."}, []} = State.got(%State{}, {:flash, "Unloaded 2 models."})
    end

    test "T offers teaching again whenever it's asked, up to date or not, plugged in or not" do
      assert {%{flash: "Checking the Mac..."}, [:retrain_offers]} = State.key(%State{}, "T")
      asked = %State{mode: {:confirm, %{effect: :teach_orchestrator, title: "", lines: [], yes: "", doing: ""}}}
      assert {%{flash: "Nothing changed. T teaches it later."}, []} = State.key(asked, "n")

      assert [{:confirm, d}] = Effects.retrain_offers(changed: @out_of_date, unfit: [])
      assert d.title == "Teach the orchestrator now?" and d.effect == :teach_orchestrator

      assert [{:confirm, o}] = Effects.retrain_offers(changed: [], unfit: [])
      assert o.title == "Teach the orchestrator again?" and o.effect == :teach_orchestrator
      assert hd(o.lines) =~ "up to date"

      assert [{:confirm, d}] = Effects.retrain_offers(changed: @out_of_date, unfit: [@unplugged])
      assert d.title == "Teach the orchestrator on battery?" and d.effect == {:on_battery, :teach_orchestrator}

      assert [{:confirm, d}] = Effects.retrain_offers(changed: [], unfit: [@unplugged])
      assert d.title == "Teach the orchestrator again, on battery?" and d.effect == {:on_battery, :teach_orchestrator}

      low = %{name: "Battery above 50%", ok: false, detail: "20% charged", next: "Charge it to 50%"}
      assert [{:message, m}] = Effects.retrain_offers(changed: [], unfit: [low])
      assert m.title == "The orchestrator can't be taught now" and Enum.join(m.lines, "\n") =~ "20% charged"
    end

    test "what a lab needs is offered with the command that installs it, and the orchestrator with whether the Mac is fit" do
      installer = fn "elixir" -> %{shown: "mise use -g elixir@latest", takes: "a minute or so"} end

      assert [{:confirm, install}, {:confirm, teach}] =
               Effects.offers(["elixir", "jq"], [],
                 status: fn _ -> {:needs, "elixir"} end,
                 installer: installer,
                 changed: @out_of_date,
                 unfit: []
               )

      assert install.title == "Install Elixir now?" and install.effect == {:get_runtime, "elixir", ["elixir"]} and install.job
      assert Enum.join(install.lines, "\n") =~ "Whittle runs:  mise use -g elixir@latest"
      assert teach.title == "Teach the orchestrator now?" and teach.effect == :teach_orchestrator and teach.job

      assert Enum.join(teach.lines, "\n") =~ "up to 90 minutes" and
               Enum.join(teach.lines, "\n") =~ "The Mac is fit for it now"

      # Unplugged alone, it's theirs to say whether to go on battery.
      assert [{:confirm, b}] = Effects.offers([], [], changed: @out_of_date, unfit: [@unplugged])
      assert b.title == "Teach the orchestrator on battery?" and b.effect == {:on_battery, :teach_orchestrator} and b.job
      assert Enum.join(b.lines, "\n") =~ "stops below 30%"

      # Unfit otherwise, it's only said why it can't start, with nothing to say yes to.
      low = %{name: "Battery above 50%", ok: false, detail: "20% charged", next: "Charge it to 50%"}
      assert [{:message, m}] = Effects.offers([], [], changed: @out_of_date, unfit: [@unplugged, low])
      assert Enum.join(m.lines, "\n") =~ "Plugged in: Running on battery. Plug the Mac in."

      # With neither mise nor Homebrew, what was said, with its link, is all.
      assert [] = Effects.offers(["elixir"], [], status: fn _ -> {:needs, "elixir"} end, installer: fn _ -> nil end, changed: [])

      assert [{:confirm, %{effect: {:setup_lab, "elixir"}}}] =
               Effects.offers(["elixir"], [], status: fn _ -> :uninstalled end, changed: [])

      assert [{:confirm, %{effect: :update}}] =
               Effects.offers(
                 [],
                 ["Couldn't get jq's shared adapter: no. It works by its rules until then. To try again: whittle update"],
                 changed: []
               )
    end

    test "teaching the orchestrator only starts if the Mac is fit for it then, and says how far it's got" do
      on_exit(fn -> for k <- [:tui_teach_orchestrator, :tui_preflight], do: Application.delete_env(:whittle, k) end)
      me = self()

      Application.put_env(:whittle, :tui_preflight, fn -> [%{@unplugged | ok: true}] end)

      Application.put_env(:whittle, :tui_teach_orchestrator, fn opts ->
        opts[:say].("epoch 1/6 mean loss 0.3")
        {:ok, "It's kept."}
      end)

      assert {:done, "Teaching the orchestrator", {:ok, "It's kept."}, [:installed]} =
               Whittle.Progress.with(&send(me, {:reported, &1}), fn -> Effects.run(:teach_orchestrator) end)

      assert_received {:reported, %{line: "epoch 1/6 mean loss 0.3"}}

      Application.put_env(:whittle, :tui_preflight, fn -> [@unplugged] end)
      Application.put_env(:whittle, :tui_teach_orchestrator, fn _ -> flunk("it was taught") end)
      assert {:done, _, {:error, why}, _} = Effects.run(:teach_orchestrator)
      assert why =~ "didn't start" and why =~ "Running on battery" |> String.downcase()
    end
  end

  ## Settings

  @all %{
    auto: false,
    engine: %{"tiny" => %{"kind" => "mlx"}, "medium" => %{"kind" => "mlx"}},
    engine_idle_minutes: 60,
    large: %{default: nil, models: %{}},
    websearch: %{"searxng" => nil},
    folders: [],
    orchestrator: %{on: false, adapter: nil},
    serve_specialists: true,
    stats: %{on: true, keep_days: 90}
  }

  defp on_settings(all \\ @all, at \\ 0) do
    loaded(screen: :settings, settings: Data.settings(all), at: %{models: 0, retro: 0, settings: at})
  end

  defp at_setting(s, key), do: %{s | at: %{s.at | settings: Enum.find_index(State.settings(s), &(&1.key == key))}}

  describe "settings" do
    test "every setting is a row: those switched, those chosen, then those changed in a terminal" do
      rows = Data.settings(@all)

      assert Enum.map(rows, &{&1.key, &1.kind}) == [
               orchestrator: :toggle,
               serve_specialists: :toggle,
               stats: :toggle,
               auto: :toggle,
               stats_keep: :choose,
               engine_idle: :choose,
               websearch: :choose,
               large_default: :fixed,
               engine: :fixed,
               folders: :fixed
             ]

      idle = Enum.find(rows, &(&1.key == :engine_idle))
      assert idle.value == "60 minutes" and idle.current == "60"
      assert Enum.map(idle.options, &elem(&1, 1)) == ["10", "30", "60", "120", "240"]
      assert Enum.find(rows, &(&1.key == :large_default)).command =~ "whittle large add"

      # With a large model, the default is chosen here.
      rows = Data.settings(%{@all | large: %{default: "big", models: %{"big" => %{}, "art" => %{}}}})
      large = Enum.find(rows, &(&1.key == :large_default))
      assert large.kind == :choose and large.options == [{"art", "art"}, {"big", "big"}] and large.current == "big"

      assert Enum.find(Data.settings(%{@all | websearch: %{"searxng" => "https://s.example"}}), &(&1.key == :websearch)).current ==
               :url
    end

    test "5 shows it, read each time, and Tab gets there too" do
      assert {%{screen: :settings}, [{:load, :settings}]} = State.key(loaded(), "5")
      assert {%{screen: :settings}, [{:load, :settings}]} = State.key(loaded(screen: :retro), "\t")
      assert {%{screen: :evals}, [{:load, :evals}]} = State.key(on_settings(), "\t")
      assert {%{flash: "Reading again..."}, [{:load, :settings}]} = State.key(on_settings(), "r")
      assert {%{at: %{settings: 8}}, []} = State.key(on_settings(), "PageDown") |> elem(0) |> State.key("k")
    end

    test "Enter or space switches one that's on or off, at once, as its command does" do
      s = on_settings()
      assert {%{mode: {:busy, "Turning orchestrator on…"}}, [{:setting, :orchestrator, true}]} = State.key(s, "Enter")
      s = at_setting(s, :serve_specialists)
      assert {%{mode: {:busy, "Turning specialists off…"}}, [{:setting, :serve_specialists, false}]} = State.key(s, " ")
    end

    test "what it says comes back as a flash, and the screen's read again" do
      s = %{on_settings() | mode: {:busy, "Turning orchestrator on…"}}

      assert {%{mode: :list, flash: "Orchestrator is on."}, [{:load, :settings}]} =
               State.got(s, {:set, :orchestrator, true, {:ok, "When Whittle isn't sure, it asks. To stop that: off"}})

      assert {%{flash: "Stats is off."}, [{:load, :settings}, {:load, :stats}]} = State.got(s, {:set, :stats, false, {:ok, "x"}})

      assert {%{flash: "Whittle keeps what it does for 30 days."}, [{:load, :settings}, {:load, :stats}]} =
               State.got(s, {:set, :stats_keep, "30", {:ok, "Whittle keeps what it does for 30 days. More here."}})

      assert {%{flash: "Done."}, _} = State.got(s, {:set, :engine_idle, "30", :ok})

      # An error is a message, not a crash, and the screen's still read again.
      assert {%{mode: {:message, m}}, [{:load, :settings}]} =
               State.got(s, {:set, :engine_idle, "0", {:error, "Give the minutes, from 1 to 1440."}})

      assert m.title == "Engine idle didn't change" and m.lines == ["Give the minutes, from 1 to 1440."]
      assert {%{settings: [_ | _] = rows}, []} = State.got(%State{}, {:settings, Data.settings(@all)})
      assert length(rows) == 10
    end

    test "a number is chosen from a few, or typed" do
      s = at_setting(on_settings(), :engine_idle)
      {s, []} = State.key(s, "Enter")
      assert {:choose, %{at: 2, setting: :engine_idle, number: "minutes, from 1 to 1440"}} = s.mode
      assert {%{flash: "It's 60 minutes already.", mode: :list}, []} = State.key(s, "Enter")
      assert {%{mode: {:busy, _}}, [{:setting, :engine_idle, "120"}]} = keys(s, ["j", "Enter"])

      {typed, []} = keys(s, ["4", "5", "x", "7", "Backspace"])
      assert {:choose, %{typed: "45"}} = typed.mode
      assert {_, [{:setting, :engine_idle, "45"}]} = State.key(typed, "Enter")
      assert {%{mode: :list, flash: "Nothing changed."}, []} = State.key(typed, "Escape")

      # Typed digits the command refuses come back as its error.
      assert {_, [{:setting, :engine_idle, "0"}]} = keys(s, ["0", "Enter"])
    end

    test "websearch takes an address, typed" do
      s = at_setting(on_settings(), :websearch)
      {s, []} = keys(s, ["Enter", "j", "Enter"])
      assert {:input, %{setting: :websearch, fields: [%{value: ""}]}} = s.mode
      {s, _} = keys(s, String.graphemes("https://s.example"))
      assert {%{mode: {:busy, _}}, [{:setting, :websearch, "https://s.example"}]} = State.key(s, "Enter")

      assert {_, [{:setting, :websearch, :parallel}]} =
               keys(on_settings(%{@all | websearch: %{"searxng" => "x"}}, 6), ["Enter", "k", "Enter"])
    end

    test "one changed in a terminal says the command, and nothing changes while a job runs" do
      s = at_setting(on_settings(), :engine)
      assert {%{mode: {:message, %{lines: lines}}}, []} = State.key(s, "Enter")
      assert List.last(lines) == "In a terminal: whittle engine SIZE KIND [MODEL]"

      busy = %{on_settings() | job: %{doing: "Teaching the orchestrator", progress: %{}}}
      assert {%{flash: "Teaching the orchestrator is still going. p shows how far."}, []} = State.key(busy, "Enter")
      assert {%{flash: "Teaching the orchestrator is still going. p shows how far."}, []} = State.key(busy, " ")
    end

    test "it's drawn with each value, the one picked in full, and its keys" do
      for size <- [{120, 30}, {80, 24}, {40, 10}] do
        frame = Draw.frame(on_settings(), size)
        for l <- Draw.screen_lines(frame.rows), do: assert(line_width(l) == elem(size, 0))
      end

      frame = Draw.frame(on_settings(), {120, 30})
      assert {"Settings", :picked} in frame.tabs
      assert said(frame) =~ ~r/▍ orchestrator\s+○ off/u
      assert said(frame) =~ ~r/specialists\s+● on/u
      assert said(frame) =~ ~r/engine idle\s+60 minutes/
      assert said(frame) =~ "Changed in a terminal"
      assert said(frame) =~ ~r/Command\s+whittle orchestrator on, or off/
      assert frame.keys == [{"enter", "turn on"}, {"T", "teach"}, {"r", "reload"}, {"?", "keys"}, {"q", "quit"}]
      assert Draw.keys(at_setting(on_settings(), :folders)) |> hd() == {"enter", "how to change it"}

      {choosing, []} = State.key(at_setting(on_settings(), :engine_idle), "Enter")
      frame = Draw.frame(choosing, {100, 30})
      assert frame.dialog.title == "Engine idle: 60 minutes"
      assert said(frame) =~ ~r/▍ 60 minutes\s+now/u
      assert said(frame) =~ "Or type the minutes, from 1 to 1440"
      assert {"0-9", "type a number"} in frame.keys

      help = Draw.frame(%{on_settings() | mode: :help}, {100, 40})
      assert said(help) =~ "Models, Stats, Retro, Settings"
      assert said(help) =~ "turn a setting that's on or off the other way"
    end

    test "the view shows them, and carries out a change" do
      me = self()

      run = fn
        {:load, :settings} ->
          {:settings, Data.settings(@all)}

        {:setting, key, _} = effect ->
          send(me, {:ran, effect})
          {:set, key, true, {:ok, "Changed."}}

        effect ->
          found(effect)
      end

      session = Breeze.Test.start!(View, size: {100, 24}, start_opts: [screen: :models, async: false, run: run])
      on_exit(fn -> Breeze.Test.stop(session) end)

      Breeze.Test.input(session, "5")
      assert text(session) =~ ~r/┌─ Settings ─+┐┌─ orchestrator ─+┐/u
      assert text(session) =~ ~r/▍ orchestrator\s+○ off/u
      Breeze.Test.input(session, "Enter")
      assert_received {:ran, {:setting, :orchestrator, true}}
      assert text(session) =~ "Orchestrator is on."
    end
  end

  describe "settings, on a home of their own" do
    setup do: Whittle.TestEnv.home("tui settings", models: []) && :ok

    test "they're read as whittle settings reads them" do
      assert {:settings, rows} = Effects.run({:load, :settings})
      assert Enum.find(rows, &(&1.key == :engine_idle)).current == "#{Whittle.Engine.idle()}"
    end

    test "each change is its command's, checked the same way" do
      assert {:set, :engine_idle, _, {:ok, said}} = Effects.run({:setting, :engine_idle, "45"})
      assert said =~ "45 unused minutes" and Whittle.Engine.idle() == 45
      assert {:set, :engine_idle, _, {:error, "Give the minutes" <> _}} = Effects.run({:setting, :engine_idle, "0"})
      assert Whittle.Engine.idle() == 45

      assert {:set, :stats_keep, _, {:ok, _}} = Effects.run({:setting, :stats_keep, "30"})
      assert Whittle.Stats.settings().days == 30
      assert {:set, :stats_keep, _, {:error, _}} = Effects.run({:setting, :stats_keep, "99999"})

      for {key, read} <- [
            orchestrator: &Whittle.Orchestrator.on?/0,
            serve_specialists: &Whittle.Service.Specialists.on?/0,
            stats: fn -> Whittle.Stats.settings().on end
          ],
          on <- [true, false] do
        assert {:set, ^key, _, {:ok, _}} = Effects.run({:setting, key, on})
        assert read.() == on
      end

      assert {:set, :websearch, _, {:error, "Give the address of your SearXNG" <> _}} =
               Effects.run({:setting, :websearch, "nope"})

      assert {:set, :websearch, _, {:ok, _}} = Effects.run({:setting, :websearch, "https://s.example"})
      assert Whittle.ACP.Web.searxng()["searxng"] == "https://s.example"

      assert {:set, :websearch, _, {:ok, "The agent searches with Parallel."}} =
               Effects.run({:setting, :websearch, :parallel})

      assert Whittle.ACP.Web.searxng() == nil

      assert {:set, :large_default, _, {:error, _}} = Effects.run({:setting, :large_default, "nobody"})
      {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:1/v1", model: "big")
      {:ok, _} = Whittle.Teacher.add("art", "openai", at: "http://127.0.0.1:1/v1", model: "art")
      assert {:set, :large_default, _, {:ok, "art is the default large model."}} = Effects.run({:setting, :large_default, "art"})
      assert Whittle.Teacher.default() == "art"

      assert {:set, :engine, _, {:error, _}} = Effects.run({:setting, :engine, "llama.cpp"})
    end

    test "the change itself can be swapped" do
      Application.put_env(:whittle, :tui_set, fn key, value -> {:ok, "#{key} #{inspect(value)}"} end)
      on_exit(fn -> Application.delete_env(:whittle, :tui_set) end)
      assert {:set, :websearch, _, {:ok, ~s(websearch "off")}} = Effects.run({:setting, :websearch, "off"})
    end
  end

  ## Evals

  # A finished run of `model`, kept through the eval store, as whittle eval keeps one:
  # `tools` each `{case, attempt, passed, what went wrong}`, `speed` each `{case, metrics}`, measured twice.
  # `opts` are more of the run's, such as its effort.
  defp evaluated(model, tools, speed, device \\ %{chip: "Apple M3 Max", memory_gb: 64, macos: "26.1"}, opts \\ %{}) do
    engine = %{"kind" => "llama.cpp", "said" => "llama.cpp, #{model}.gguf"}
    suites = Enum.reject(["speed", "tools"], &((&1 == "speed" and speed == []) or (&1 == "tools" and tools == [])))
    run = Store.start(model, engine, device, Map.merge(%{suites: suites, repeat: 2}, opts))

    for {name, metrics} <- speed,
        attempt <- 1..2,
        do: Store.result(run, %{suite: "speed", name: name, attempt: attempt, pass: true, metrics: metrics})

    for {name, attempt, pass, detail} <- tools,
        do:
          Store.result(run, %{suite: "tools", name: name, attempt: attempt, pass: pass, metrics: %{"ms" => 100}, detail: detail})

    Store.finish(run)
    run
  end

  @qwen_tools [
    {"one-call", 1, true, nil},
    {"one-call", 2, false, ~s(called get_weather with {"city":"Lisbon"}, not {"city":"Porto"})},
    {"ask-first", 1, false, "called book_flight without asking which day"},
    {"ask-first", 2, false, "answered without a call"}
  ]

  @qwen_speed [
    {"load", %{"ms" => 4200, "cold" => true}},
    {"read-2k", %{"read_tps" => 610.0, "tokens" => 2000, "ttft_ms" => 3300}},
    {"read-8k", %{"read_tps" => 480.5, "tokens" => 8000, "ttft_ms" => 16_600}},
    {"write-400", %{"write_tps" => 38.2, "tokens" => 400, "ttft_ms" => 310}}
  ]

  @glimmer_tools [
    {"one-call", 1, true, nil},
    {"one-call", 2, true, nil},
    {"ask-first", 1, true, nil},
    {"ask-first", 2, false, "called book_flight without asking which day"}
  ]

  @glimmer_speed [
    {"load", %{"ms" => 2100, "cold" => false}},
    {"read-2k", %{"read_tps" => 702.3, "tokens" => 2000, "ttft_ms" => 2800}},
    {"write-400", %{"write_tps" => 51.7, "tokens" => 400, "ttft_ms" => 420, "draft_accepted" => 0.71}},
    {"memory", %{"peak_mb" => 41_230}}
  ]

  defp on_evals(evals, changes \\ []), do: loaded([screen: :evals, evals: evals] ++ changes)

  # The screen as text, a line each, without the borders' tones.
  defp drawn(s, size) do
    frame = Draw.frame(s, size)
    Enum.map_join(Draw.screen_lines(frame.rows), "\n", fn l -> Enum.map_join(l, &elem(&1, 0)) end)
  end

  describe "evals" do
    test "6 shows them, read each time, and Tab and Shift+Tab get there too" do
      assert {%{screen: :evals}, [{:load, :evals}]} = State.key(loaded(), "6")
      assert {%{screen: :evals}, [{:load, :evals}]} = State.key(loaded(screen: :settings), "\t")
      assert {%{screen: :memory}, [{:load, :memory}]} = State.key(on_evals([]), "\t")
      assert {%{screen: :settings}, [{:load, :settings}]} = State.key(on_evals([]), "ShiftTab")
      assert {%{flash: "Reading again..."}, [{:load, :evals}]} = State.key(on_evals([]), "r")
      # Nothing to pick, nothing to do.
      assert {%{mode: :list}, []} = State.key(on_evals([]), "Enter")

      frame = Draw.frame(loaded(screen: :evals), {100, 24})
      assert {"Evals", :picked} in frame.tabs
      assert frame.busy == "Reading the evals…"
      assert said(%{loaded(mode: :help) | screen: :evals} |> Draw.frame({100, 40})) =~ "Models, Stats, Retro, Settings, Evals"
    end

    test "with none, it says how to make one, which isn't done here" do
      text = drawn(on_evals([]), {100, 24})
      assert text =~ "No large model has been evaluated on this Mac yet."
      assert text =~ "To make one, in a terminal: whittle eval NAME"
      assert text =~ "An eval loads the model and takes minutes"
      assert Draw.keys(on_evals([])) == [{"r", "reload"}, {"?", "keys"}, {"q", "quit"}]

      error = drawn(on_evals({:error, "Couldn't read evals.db: locked"}), {100, 24})
      assert error =~ "Couldn't read evals.db: locked"
    end
  end

  describe "evals, on a home of their own" do
    setup do: Whittle.TestEnv.home("tui evals", models: []) && :ok

    test "they're read through the eval store, and evals.db isn't made when there's none" do
      assert {:evals, []} = Effects.run({:load, :evals})
      refute File.exists?(Store.file())

      qwen = evaluated("qwen", @qwen_tools, @qwen_speed)
      # Stopped before it finished: not shown.
      Store.start("glimmer", %{}, %{}, %{suites: ["tools"], repeat: 1})
      assert {:evals, [%{id: ^qwen, model: "qwen", suites: [_, _]}]} = Effects.run({:load, :evals})
    end

    test "one model: its row, and its numbers alone" do
      evaluated("qwen", @qwen_tools, @qwen_speed)
      {:evals, runs} = Effects.run({:load, :evals})
      {s, []} = State.got(on_evals(:loading), {:evals, runs})

      text = drawn(s, {120, 30})
      assert text =~ ~r/┌─ Evaluated on this Mac ─+┐/u

      assert text =~
               ~r/▍ ○ qwen · effort not kept\s+\d{4}-\d\d-\d\d \d\d:\d\d  tools 25%  writes 38.2 tok\/s  Apple M3 Max, 64 GB, macOS 26.1/u

      assert text =~ ~r/┌─ qwen · effort not kept ─+┐/u
      assert text =~ ~r/tools\s+1\/4 \(25%\)/
      assert text =~ ~r/read-8k\s+480.5 tok\/s/
      assert text =~ ~r/first token\s+0.3 s/
      refute text =~ "●"
      assert text =~ "To set another beside it, evaluate it in a terminal: whittle eval NAME."
      assert Draw.keys(s) == [{"enter", "cases"}, {"space", "mark to compare"}, {"r", "reload"}, {"?", "keys"}, {"q", "quit"}]
    end

    test "two models side by side, the better number marked, or two marked with space" do
      evaluated("qwen", @qwen_tools, @qwen_speed)
      evaluated("glimmer", @glimmer_tools, @glimmer_speed, %{chip: "Apple M4 Pro", memory_gb: 48, macos: "26.2"})
      {:evals, runs} = Effects.run({:load, :evals})
      s = on_evals(runs)

      # The newest first, so it's on the left.
      text = drawn(s, {120, 34})
      assert text =~ ~r/┌─ glimmer · effort not kept beside qwen · effort not kept ─+┐/u
      assert text =~ ~r/glimmer · effort not kept, run \d+\s+qwen · effort not kept, run \d+/
      assert text =~ ~r/Apple M4 Pro, 48 GB, macOS 26.2\s+Apple M3 Max, 64 GB, macOS 26.1/
      assert text =~ ~r/tools\s+● 3\/4 \(75%\)\s+1\/4 \(25%\)/u
      assert text =~ ~r/read-2k\s+● 702.3 tok\/s\s+610.0 tok\/s/u
      assert text =~ ~r/read-8k\s+-\s+480.5 tok\/s/u
      assert text =~ ~r/write-400\s+● 51.7 tok\/s\s+38.2 tok\/s/u
      assert text =~ ~r/first token\s+0.4 s\s+● 0.3 s/u
      assert text =~ ~r/drafts kept\s+71%\s+-/u
      assert text =~ ~r/memory\s+41230 MB\s+-/u
      # Already loaded, so its load time isn't set against one that loaded.
      assert text =~ ~r/load\s+2.1 s \(loaded\)\s+4.2 s/u
      refute text =~ ~r/● 2.1 s|● 4.2 s/u
      assert text =~ "● marks the better of the two."

      # The better one is in green, its mark too, and nothing new is in the accent.
      frame = Draw.frame(s, {120, 34})
      assert {"● ", :success} in List.flatten(Draw.screen_lines(frame.rows))
      blue = for l <- Draw.screen_lines(frame.rows), {t, :accent} <- l, do: String.trim(t)
      assert blue == ["▍"]

      # A third, marked with the oldest: those two.
      evaluated("art", @glimmer_tools, [])
      {:evals, runs} = Effects.run({:load, :evals})
      s = on_evals(runs)
      assert drawn(s, {120, 34}) =~ "art · effort not kept beside glimmer"
      {s, []} = keys(s, ["G", " "])
      assert s.pair == [{"qwen", nil}]
      assert drawn(s, {120, 34}) =~ "qwen · effort not kept beside art"
      assert drawn(s, {120, 34}) =~ ~r/1 marked ─┐/u
      {s, []} = keys(s, ["k", " "])
      assert drawn(s, {120, 34}) =~ "glimmer · effort not kept beside qwen"
      assert Draw.keys(s) |> Enum.take(3) == [{"enter", "cases"}, {"space", "unmark"}, {"c", "clear marks"}]
      # A third marked lets the first go.
      {s, []} = keys(s, ["k", " "])
      assert s.pair == [{"glimmer", nil}, {"art", nil}]
      assert {%{pair: [], flash: "The newest two are side by side."}, []} = State.key(s, "c")
      # Read again without one marked, its mark goes.
      assert {%{pair: [{"art", nil}]}, []} = State.got(s, {:evals, Enum.reject(runs, &(&1.model == "glimmer"))})
    end

    test "Enter shows each case, attempt by attempt, and what went wrong" do
      evaluated("qwen", @qwen_tools, @qwen_speed)
      {:evals, runs} = Effects.run({:load, :evals})
      {s, []} = State.key(on_evals(runs), "Enter")
      assert {:cases, %{key: {"qwen", nil}, scroll: 0}} = s.mode
      assert Draw.keys(s) == [{"▴▾", "scroll"}, {"esc", "back"}]

      frame = Draw.frame(s, {120, 40})
      assert frame.dialog.title == "qwen · effort not kept: each case"
      text = said(frame)
      # Where it wraps depends on how wide each symbol's measured, which isn't the same on Linux.
      assert String.replace(text, ~r/\s+/u, " ") =~ "llama.cpp, qwen.gguf · each case 2 times"
      assert String.replace(text, ~r/\s+/u, " ") =~ "effort not kept · "
      assert text =~ "tools  1 of 4 passed (25%)"
      assert text =~ ~r/one-call\s+✓ ✗  1\/2/u
      assert text =~ ~s(2: called get_weather with {"city":"Lisbon"}, not {"city":"Porto"})
      assert text =~ ~r/ask-first\s+✗ ✗  0\/2/u
      assert text =~ "1: called book_flight without asking which day"
      assert text =~ "2: answered without a call"
      assert text =~ "speed  measured, not passed or failed"
      assert text =~ "38.2 tok/s writing 400 tokens, first token in 0.3 s"
      assert {"✗", :error} in List.flatten(frame.dialog.lines)

      # Too long for a small window: it scrolls, and Esc goes back.
      small = Draw.frame(s, {80, 20})
      assert small.dialog.title =~ ~r/qwen · effort not kept: each case   1-10 of \d+/
      {down, []} = keys(s, ["j", "j"])
      assert Draw.frame(down, {80, 20}).dialog.title =~ ~r/3-12 of/
      assert {%{mode: :list}, []} = State.key(down, "Escape")
    end

    test "a row for each model and effort, each suite from the newest run that has it, and the effort it runs at now marked" do
      old = evaluated("glimmer", @glimmer_tools, @glimmer_speed)
      xhigh = evaluated("glimmer", @glimmer_tools, @glimmer_speed, %{chip: "Apple M4 Pro"}, %{effort: "xhigh"})
      low = evaluated("glimmer", @qwen_tools, @qwen_speed, %{chip: "Apple M4 Pro"}, %{effort: "low"})
      # A later run of tools alone doesn't hide speed, from the run before.
      tools = evaluated("glimmer", Enum.take(@glimmer_tools, 2), [], %{chip: "Apple M4 Pro"}, %{effort: "low"})
      Store.start("glimmer", %{}, %{}, %{suites: ["tools"], repeat: 1, effort: "low"})

      # Its levels are low and high: it answers at low, medium being as far from both.
      runs = Data.evals(%{"glimmer" => %{"thinking" => %{"levels" => ["low", "high"]}}})
      assert Enum.map(runs, &Data.eval_key/1) == [{"glimmer", "low"}, {"glimmer", "xhigh"}, {"glimmer", nil}]
      assert Enum.map(runs, & &1.now) == [true, false, false]
      assert [%{id: ^tools, runs: [^tools, ^low], from: %{"tools" => ^tools, "speed" => ^low}} | _] = runs
      assert [%{suites: [%{name: "tools", passed: 2, attempts: 2}, %{name: "speed"}]} | _] = runs
      assert Enum.map(runs, & &1.id) == [tools, xhigh, old]
      # Read as the screen reads them, nothing is marked as running now: there's no large model here.
      assert {:evals, read} = Effects.run({:load, :evals})
      refute Enum.any?(read, & &1.now)

      s = on_evals(runs)
      text = drawn(s, {140, 40})
      assert text =~ ~r/▍ ○ glimmer · low\s+now  \d{4}-\d\d-\d\d \d\d:\d\d  runs #{tools}, #{low}  tools 100%/u
      assert text =~ ~r/○ glimmer · xhigh\s+\d{4}/u
      assert text =~ ~r/○ glimmer · effort not kept\s+\d{4}/u

      # The newest two are one model at two efforts.
      assert text =~ ~r/┌─ glimmer, two efforts: low beside xhigh ─+┐/u
      assert text =~ ~r/glimmer · low, runs #{tools}, #{low}\s+glimmer · xhigh, run #{xhigh}/u
      assert text =~ ~r/as it runs now/
      flat = String.replace(text, ~r/[\s│]+/u, " ")

      assert flat =~
               "They thought first at different efforts (effort low and effort xhigh), so their numbers aren't like for like."

      # Marked: the oldest, beside the newest.
      {s, []} = keys(s, ["G", " "])
      assert s.pair == [{"glimmer", nil}]
      text = drawn(s, {140, 40})
      assert text =~ "glimmer, two efforts: effort not kept beside low"
      assert String.replace(text, ~r/[\s│]+/u, " ") =~ "different efforts (not kept and effort low)"

      # Each case of the row, with its effort and the runs it's from.
      {s, []} = keys(s, ["g", "Enter"])
      assert {:cases, %{key: {"glimmer", "low"}}} = s.mode
      frame = Draw.frame(s, {120, 40})
      assert frame.dialog.title == "glimmer · low: each case"
      dialog = String.replace(said(frame), ~r/\s+/u, " ")
      assert dialog =~ "effort low · as it runs now · runs #{tools}, #{low} ·"
      assert dialog =~ "tools 2 of 2 passed (100%), run #{tools}"
      assert dialog =~ "speed measured, not passed or failed, run #{low}"

      for {w, _} = size <- [{40, 10}, {60, 16}, {100, 30}], state <- [on_evals(runs), s] do
        frame = Draw.frame(state, size)
        for l <- Draw.screen_lines(frame.rows), do: assert(line_width(l) == w)
        if d = frame.dialog, do: for(l <- d.lines, do: assert(line_width(l) == d.width - 6))
      end

      # Two models: each by its name and effort.
      assert Data.pair_title([hd(runs), %{model: "qwen", opts: %{}}]) == "glimmer · low beside qwen · effort not kept"
    end

    test "every line fits, however narrow the window" do
      evaluated("qwen", @qwen_tools, @qwen_speed)
      evaluated("a-model-with-a-very-long-name", @glimmer_tools, @glimmer_speed)
      {:evals, runs} = Effects.run({:load, :evals})

      for s <- [on_evals(runs), elem(State.key(on_evals(runs), "Enter"), 0), on_evals([])],
          {w, h} = size <- [{40, 10}, {60, 16}, {80, 24}, {100, 30}, {160, 50}] do
        frame = Draw.frame(s, size)
        lines = Draw.screen_lines(frame.rows)
        assert length(lines) <= h - 3
        for l <- lines, do: assert(line_width(l) == w)

        if d = frame.dialog do
          assert d.width <= w and d.height <= h
          for l <- d.lines, do: assert(line_width(l) == d.width - 6)
        end
      end

      narrow = drawn(on_evals(runs), {60, 24})
      assert narrow =~ ~r/▍ ○ a-model-with-a\S*… \d{4}/u
      # What doesn't fit whole is left out, not cut.
      assert narrow =~ ~r/tools 75%\s+│/u
      refute narrow =~ "writes"
      assert narrow =~ ~r/tools\s+● 3\/4 \(75%\)\s+1\/4 \(25%\)/u
    end

    test "the view shows them when 6 is pressed" do
      evaluated("qwen", @qwen_tools, @qwen_speed)

      run = fn
        {:load, :evals} = effect -> Effects.run(effect)
        effect -> found(effect)
      end

      session = Breeze.Test.start!(View, size: {120, 30}, start_opts: [screen: :models, async: false, run: run])
      on_exit(fn -> Breeze.Test.stop(session) end)

      Breeze.Test.input(session, "6")
      assert text(session) =~ ~r/▍ ○ qwen/u
      assert text(session) =~ ~r/┌─ qwen\s\S?\s?effort not kept ─+┐/u
      Breeze.Test.input(session, "Enter")
      assert text(session) =~ "effort not kept: each case"
    end
  end
end
