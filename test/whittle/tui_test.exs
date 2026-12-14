defmodule Whittle.TUITest do
  use ExUnit.Case
  alias Whittle.{Missed, Models}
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
      %{model: "timezone", items: [%{id: 4, request: "what time is it in lisbon", count: 2, model: "timezone"}]},
      %{
        model: nil,
        items: [%{id: 1, request: "headphone battery", count: 1, model: nil}, %{id: 2, request: "airpods", count: 1, model: nil}]
      }
    ],
    failed: [%{model: "triage", failed: 3, examples: ["restart the computeer"]}]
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

      suggest = fn r -> if r =~ "time", do: "timezone", else: "none" end
      shaped = Data.shape(missed, suggest, [%{model: "triage", failed: 2, examples: ["x"], missed: 0}])

      assert [%{model: "timezone", items: [%{id: 2}, %{id: 3}]}, %{model: nil, items: [%{id: 1}]}] = shaped.groups
      assert shaped.failed == [%{model: "triage", failed: 2, examples: ["x"]}]
      assert [{:missed, %{id: 2}}, {:missed, %{id: 3}}, {:missed, %{id: 1}}, {:failed, _}] = Data.retro_items(shaped)
      # One that can't be suggested is for none.
      assert [%{model: nil}] = Data.shape([hd(missed)], fn _ -> raise "no" end, []).groups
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
      assert {%State{screen: :models}, effects} = State.start()
      assert {:load, :installed} in effects and {:load, :index} in effects and {:load, :stats} in effects

      s = loaded()
      assert {%{screen: :stats}, [{:load, :stats}]} = State.key(s, "2")
      assert {%{screen: :retro}, []} = State.key(s, "3")
      assert {%{screen: :stats}, _} = State.key(s, "\t")
      assert {%{screen: :retro}, _} = State.key(s, "ShiftTab")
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
      {s, []} = keys(loaded(screen: :retro), ["t"])
      assert {:pick, %{options: ["jq", "timezone", "wombat"], at: 1, items: [%{id: 4}]}} = s.mode
      {s, []} = State.key(s, "ArrowUp")
      {s, []} = State.key(s, "Enter")
      assert {:confirm, %{title: "Have jq take request 4 from now on?", lines: lines}} = s.mode
      assert "Nothing is trained." in lines
      assert {_, [{:teach, "jq", [4]}]} = State.key(s, "y")
    end

    test "space marks several, and what's done is done to those marked" do
      {s, []} = keys(loaded(screen: :retro), [" ", " "])
      assert s.marked == MapSet.new([4, 1])
      assert {:missed, %{id: 2}} = State.picked(s)
      {s, []} = State.key(s, "f")
      assert {:confirm, %{title: "Forget requests 4, 1?"}} = s.mode
      assert {_, [{:forget, [4, 1]}]} = State.key(s, "y")
      # Reading them again clears the marks.
      {s, []} = State.got(s, {:retro, @retro})
      assert s.marked == MapSet.new()
    end

    test "n starts a new model, asking its name and what it's for, typed here" do
      {s, []} = keys(loaded(screen: :retro), ["j", "n"])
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

    test "a model that failed its checks has its command said, as there's nothing to teach from" do
      {s, []} = keys(loaded(screen: :retro), ["G", "t"])
      assert {:message, %{title: "triage failed its checks 3 times", lines: lines}} = s.mode
      assert "  whittle retro triage" in lines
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
      frame = Draw.frame(loaded(), {100, 20})
      assert {"Models", :picked} in frame.tabs
      assert {" 2 Stats", :muted} in frame.tabs
      assert said(frame) =~ "2 added,  3 more shared"
      [[list, card]] = frame.rows
      assert [{name, :picked}] = for(l <- list.lines, {t, :picked} <- l, do: {t, :picked})
      assert name =~ "jq"
      assert card.title == "jq"
      assert said(frame) =~ ~r/Needs\s+no model/

      down = Draw.frame(elem(State.key(loaded(), "ArrowDown"), 0), {100, 20})
      assert [[_, %{title: "timezone"}]] = down.rows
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
      s = elem(State.key(loaded(screen: :retro), " "), 0)
      text = s |> Draw.frame({100, 30}) |> said()
      assert text =~ "1 marked" or Enum.any?(hd(Draw.frame(s, {100, 30}).rows), &(&1.aside == "1 marked"))
      assert text =~ ~r/◉\s+4  what time is it in lisbon  2 times/u
      assert text =~ ~r/▍ ○\s+1  headphone battery/u
      assert text =~ "Might be for timezone"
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
      session = Breeze.Test.start!(View, size: {100, 24}, start_opts: [async: false, run: &ran(me, &1)])
      on_exit(fn -> Breeze.Test.stop(session) end)

      assert text(session) =~ ~r/╭─ Models ─+╮╭─ jq ─+╮/u
      assert text(session) =~ ~r/▍ jq\s+tool\s+● added/u
      assert text(session) =~ ~r/Needs\s+no model/
      assert text(session) =~ "2 added,  3 more shared"

      Breeze.Test.input(session, "2")
      assert text(session) =~ "No stats here."
      Breeze.Test.input(session, "3")
      assert text(session) =~ "Might be for timezone"
      assert text(session) =~ ~r/○\s+4  what time is it in lisbon  2 times/u

      Breeze.Test.input(session, "1")
      Breeze.Test.input(session, "d")
      assert text(session) =~ ~r/╭─ Remove jq\? ─+╮/u
      refute_received {:ran, {:remove, _}}
      Breeze.Test.input(session, "y")
      assert_received {:ran, {:remove, "jq"}}
      assert text(session) =~ "Removed jq."
      Breeze.Test.input(session, "x")
      refute text(session) =~ "Removed jq."
    end

    test "Esc on a question changes nothing" do
      me = self()
      session = Breeze.Test.start!(View, size: {100, 24}, start_opts: [async: false, run: &ran(me, &1)])
      on_exit(fn -> Breeze.Test.stop(session) end)

      Breeze.Test.input(session, "d")
      assert text(session) =~ "Remove jq?"
      Breeze.Test.input(session, "Escape")
      refute text(session) =~ "Remove jq?"
      assert text(session) =~ "Nothing changed."
      refute_received {:ran, {:remove, _}}
    end

    test "it reflows when the window is resized" do
      session = Breeze.Test.start!(View, size: {100, 24}, start_opts: [async: false, run: &found/1])
      on_exit(fn -> Breeze.Test.stop(session) end)
      assert text(session) =~ ~r/╮╭─ jq/u

      session = Breeze.Test.resize(session, {80, 24})
      [first | _] = String.split(text(session), "\n")
      assert Draw.width(first) == 80
      refute text(session) =~ ~r/╮╭─ jq/u
      assert text(session) =~ ~r/╭─ jq ─+╮/u
    end

    test "q stops it, and so does Ctrl+C, which Whittle.TUI binds for every screen" do
      session = Breeze.Test.start!(View, start_opts: [async: false, run: &found/1])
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

      assert {:done, "Adding triage", {:ok, said}, [:installed]} = Effects.run({:add, p.models})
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
      assert {:done, "Removing jq", {:ok, "Removed jq." <> _}, [:installed]} = Effects.run({:remove, "jq"})
      assert {:error, _} = Models.find("jq")
      assert {:done, _, {:error, "nothing isn't a model you added."}, _} = Effects.run({:remove, "nothing"})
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

      assert {:done, "Teaching shell-helper", {:ok, said}, [:retro, :installed]} = Effects.run({:teach, "shell-helper", [1, 2]})
      assert said =~ "shell-helper now takes"
      assert "Frobnicate the wombat" in Models.yours("shell-helper")

      assert {:done, _, {:ok, started}, _} = Effects.run({:new, "wombat-maker", "make wombats", [4]})
      assert started =~ "Started wombat-maker from 1 request" and started =~ "Nothing has been trained"
      assert [%{"name" => "wombat-maker", "draft" => true}] = Models.drafts()

      assert {:done, "Forgetting", {:ok, "Forgotten."}, [:retro]} = Effects.run({:forget, [3]})
      assert Missed.load() == []
    end
  end
end
