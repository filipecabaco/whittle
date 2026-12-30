defmodule Whittle.TUIProjectsTest do
  # Projects and the mouse in whittle tui. Projects are kept in WHITTLE_HOME, so it's not async.
  use ExUnit.Case
  alias Whittle.Projects
  alias Whittle.TUI.{ChatState, Commands, Data, Draw, Effects, Mouse, State, View, Writing}

  @size {120, 30}
  @garden %{"id" => "garden", "name" => "My Garden", "brief" => "Beans", "folders" => ["/g", "/h"], "tag" => "garden"}
  @shop %{"id" => "shop", "name" => "Shop", "brief" => "", "folders" => [], "tag" => "shop"}
  @kept [
    %{id: "k1", title: "in the garden", cwd: "/g", at: nil, project: "garden"},
    %{id: "k2", title: "here", cwd: "/work", at: nil, project: nil}
  ]

  defp chat(more \\ %{}) do
    found = %{
      here: "/work",
      kept: @kept,
      projects: [@garden, @shop],
      large: ["big"],
      default: "big",
      efforts: ["low"],
      small: true
    }

    %State{screen: :chat, size: @size} |> State.got({:chats, Map.merge(found, more)}) |> elem(0)
  end

  defp projects do
    rows = for p <- [@garden, @shop], do: Map.merge(p, %{"chats" => 1, "memories" => [], "remembered" => 0, "missing" => []})
    %{chat() | screen: :projects} |> State.got({:projects, rows}) |> elem(0)
  end

  defp key(s, k), do: s |> State.key(k) |> elem(0)
  defp typed(s, text), do: text |> String.graphemes() |> Enum.reduce(s, &key(&2, &1))
  defp talk(s), do: ChatState.talk(s.chat)
  defp lines(s, size \\ @size), do: Draw.frame(s, size).rows |> Draw.screen_lines() |> Enum.map(&text/1)
  defp text(line), do: Enum.map_join(line, &elem(&1, 0))

  # Where `words` start on the screen, below the tabs and their rule, or among an open dialog's lines.
  defp find(lines, words) do
    y = Enum.find_index(lines, &(&1 =~ words)) || flunk("#{words} isn't in:\n#{Enum.join(lines, "\n")}")
    {lines |> Enum.at(y) |> String.split(words) |> hd() |> Draw.width(), y}
  end

  defp press(x, y, button \\ "left"), do: %{"button" => button, "action" => "press", "x" => x, "y" => y}

  defp click(s, words, button \\ "left") do
    if dialog = Draw.frame(s, s.size).dialog do
      Mouse.event(s, press(0, 5, button), dialog.lines |> Enum.map(&text/1) |> find(words))
    else
      {x, y} = s |> lines(s.size) |> find(words)
      Mouse.event(s, press(x, y + 2, button), nil)
    end
  end

  defp footer(s, words) do
    {x, _} = find([text(Draw.frame(s, s.size).footer)], words)
    Mouse.event(s, press(x, elem(s.size, 1) - 1), nil)
  end

  describe "a chat in a project" do
    test "one started in a project's folder is in it, and its list has the project's chats" do
      s = chat(%{here: "/g/deep"})
      assert %{project: "garden", cwd: "/g/deep"} = talk(s)
      assert Enum.any?(lines(s), &(&1 =~ "Chats in My Garden"))
      assert [:new, "k1"] = Enum.map(ChatState.rows(s.chat), & &1.id)
      {_, [{:chat, {:new, "/g/deep", "hi", %{"project" => "garden"}}}]} = s |> typed("hi") |> State.key("Enter")
    end

    test "/project starts a new one, by name or from a list" do
      s = chat()
      assert %{project: nil, cwd: "/work"} = talk(s)
      {s, _} = s |> typed("/project my garden") |> State.key("Enter")
      assert %{project: "garden", cwd: "/g", before: ""} = talk(s)

      {s, _} = s |> typed("/project ") |> State.key("Enter")
      assert %{options: ["No project", "My Garden", "Shop"], at: 1} = s.chat.pick
      s = s |> key("ArrowUp") |> key("Enter")
      assert %{project: nil, cwd: "/work"} = talk(s)

      # One with no folder is worked in from here.
      {s, _} = s |> typed("/project shop") |> State.key("Enter")
      assert %{project: "shop", cwd: "/work"} = talk(s)
      {s, _} = s |> typed("/project nope") |> State.key("Enter")
      assert s.flash =~ "no project called nope" and talk(s).project == "shop"
      assert chat(%{projects: []}) |> typed("/project ") |> key("Enter") |> Map.get(:flash) =~ "no projects yet"
    end

    test "a kept one opens in its project, and a new one after it is in that too" do
      s = chat() |> key("Escape") |> key("f")
      assert Enum.any?(lines(s), &(&1 =~ "My Garden: in the garden"))
      {s, [{:chat, {:open, "k1", "/g"}}]} = click(s, "My Garden: in the")
      assert talk(s).project == "garden"
      {s, _} = State.got(s, {:chat, {:opened, "k1", "k1", %{}}})
      assert %{project: "garden", cwd: "/g"} = s |> typed("/new") |> key("Enter") |> talk()
    end

    test "only a project's name can be more than a word" do
      assert Commands.asked("/project my garden") == {{:choose, "project"}, "my garden"}
      assert Commands.asked("/model big") == {{:choose, "model"}, "big"}
      assert Commands.asked("/model a b") == nil
      assert Commands.asked("/new thing") == nil
    end
  end

  describe "the Projects screen" do
    test "it's the ninth, and shows each with its brief" do
      assert {%{screen: :projects}, [{:load, :projects}]} = State.key(%State{}, "9")
      for size <- [{120, 30}, {80, 24}, {40, 10}], line <- lines(projects(), size), do: assert(Draw.width(line) == elem(size, 0))
      assert Enum.any?(lines(projects()), &(&1 =~ "Beans"))
      assert text(Draw.frame(projects(), {80, 24}).tabs) =~ "9 Projects"
    end

    test "c starts a chat in the one picked" do
      {s, _} = State.key(projects(), "c")
      assert s.screen == :chat and talk(s).project == "garden"
    end

    test "one is made in a dialog, its brief over many lines, and what's typed isn't lost when it's refused" do
      home = Whittle.TestEnv.home("tui projects", models: [])
      s = projects() |> key("n") |> typed("New one") |> key("Enter") |> typed("one") |> key("NewLine") |> typed("three")
      s = s |> key("ArrowUp") |> key("End") |> key("NewLine") |> typed("two") |> key("Enter")
      s = s |> key("^u") |> typed("/nowhere/x")
      {busy, [{:save_project, _, _} = save]} = State.key(s, "Enter")
      {s, _} = State.got(busy, Effects.run(save))
      assert {:input, %{error: "There's no folder at /nowhere/x."}} = s.mode
      assert Projects.list() == []

      {s, [save]} = s |> key("^u") |> typed(home) |> State.key("Enter")
      {s, _} = State.got(s, Effects.run(save))
      assert s.mode == :list and s.flash =~ "New one is saved"
      assert [%{"name" => "New one", "brief" => "one\ntwo\nthree", "folders" => [^home]}] = Projects.list()
      assert [%{"chats" => 0, "missing" => []}] = Data.projects()

      # Another change to the brief since it was opened isn't written over.
      {:projects, rows} = Effects.run({:load, :projects})
      {s, _} = State.got(s, {:projects, rows})
      s = s |> key("e") |> key("Enter") |> typed("!")
      {:ok, _} = Projects.put("new-one", %{"brief" => "theirs"})
      {s, [save]} = s |> key("Enter") |> State.key("Enter")
      {s, _} = State.got(s, Effects.run(save))
      assert {:input, %{error: "The brief has changed" <> _}} = s.mode
      assert [%{"brief" => "theirs"}] = Projects.list()
    end

    test "removing one, and bringing the Assistant's over, ask first" do
      s = key(projects(), "x")
      assert {:confirm, %{effect: {:remove_project, "garden"}}} = s.mode
      assert {_, []} = State.key(s, "n")
      {s, [:their_projects]} = State.key(projects(), "i")
      assert {%{mode: {:confirm, %{effect: {:bring_projects, [@shop]}}}}, []} = State.got(s, {:their_projects, {:ok, [@shop]}})
      assert {%{mode: :list}, []} = State.got(s, {:their_projects, {:ok, []}})
    end
  end

  test "the cursor goes up and down lines, as far along as it can" do
    t = %{before: "long line\nab\nlonger", after: " one"}
    t = Writing.key(t, "LineUp")
    assert t == %{before: "long line\nab", after: "\nlonger one"}
    assert %{before: "lo", after: "ng line\nab\nlonger one"} = up = Writing.key(t, "LineUp")
    assert Writing.key(up, "LineUp") == up
    assert Writing.key(up, "LineDown") == t
    assert %{before: "long line\nab\nlo", after: "nger one"} = Writing.key(t, "LineDown")
  end

  describe "the mouse" do
    test "a click picks a row, one on what's picked is Enter, also past the end of its words" do
      {s, []} = click(projects(), "Shop")
      assert s.at.projects == 1 and s.mode == :list
      {_, y} = s |> lines() |> find("Shop")
      {s, []} = Mouse.event(s, press(115, y + 2), nil)
      assert {:details, %{title: "Shop"}} = s.mode
      # The border and an empty line are nothing.
      assert {^s, []} = Mouse.event(s, press(0, 5), nil)
    end

    test "the screens along the top and the keys along the bottom are clicked once" do
      {x, _} = find([text(Draw.frame(projects(), @size).tabs)], "Memory")
      assert {%{screen: :memory}, [{:load, :memory}]} = Mouse.event(projects(), press(x, 0), nil)
      assert {%{mode: {:confirm, _}} = s, []} = footer(projects(), "remove")
      assert {%{mode: :list}, []} = click(s, "no, change nothing")
      assert {%{mode: {:busy, _}}, [{:remove_project, "garden"}]} = click(s, "remove it")
      # With a dialog open, what's under it isn't clicked.
      assert {^s, []} = Mouse.event(s, press(x, 0), nil)
      assert {_, [:quit]} = footer(projects(), "quit")
    end

    test "every key at the bottom is one that can be clicked, or isn't one key" do
      long = [%{"content" => %{"type" => "text", "text" => String.duplicate("a line\n", 60)}}]
      asks = [%{id: "a", call: %{"title" => "Run it", "content" => long}, options: [%{"optionId" => "y", "name" => "Yes"}]}]
      asked = put_in(chat().chat.open[:new].asks, asks)

      for s <- [
            typed(chat(), "hi"),
            key(chat(), "Escape"),
            asked,
            projects(),
            key(projects(), "n"),
            key(projects(), "x"),
            key(projects(), "?")
          ],
          {name, label} <- Draw.keys(s),
          name not in ["▴▾", "0-9"],
          do: assert({name, footer(s, name <> " " <> label)} != {name, {s, []}})
    end

    test "an answer to a question takes two clicks, and the wheel never picks one" do
      {s, _} = chat() |> typed("go") |> State.key("Enter")
      {s, _} = State.got(s, {:chat, {:opened, :new, "id1", %{}}})
      long = for i <- 1..60, do: "line #{i}\n"

      ask = %{
        id: "a1",
        call: %{"title" => "Run it", "content" => [%{"content" => %{"type" => "text", "text" => Enum.join(long)}}]},
        options: [%{"optionId" => "yes", "name" => "Allow it"}, %{"optionId" => "no", "name" => "Don't"}]
      }

      {s, _} = State.got(s, {:chat, {:ask, "id1", ask}})
      {s, []} = click(s, "Allow it", "wheel_down")
      assert %{ask_at: nil, ask_top: 3} = talk(s)
      {s, []} = click(s, "Allow it")
      assert talk(s).ask_at == 0
      assert {_, [{:chat, {:answer, "a1", "yes"}}]} = click(s, "Allow it")
    end

    test "a chat, a / command and the line that's written on are clicked, and the wheel scrolls" do
      {s, [{:chat, {:open, "k2", "/work"}}]} = click(chat(), "  here")
      {s, _} = State.got(s, {:chat, {:opened, "k2", "k2", %{}}})
      words = %{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => Enum.map_join(1..90, "\n", &"line #{&1}")}}
      {s, _} = State.got(s, {:chat, {:said, "k2", [words]}})
      {s, []} = click(s, "line 80", "wheel_up")
      assert talk(s).scroll == 3
      {s, []} = click(s, "line 80", "wheel_down")
      assert talk(s).scroll == 0

      {s, []} = click(key(s, "Escape"), "Ask Whittle")
      assert s.chat.focus == :write
      {s, []} = s |> typed("/") |> click("/chats")
      assert talk(s).menu == 1
      {s, []} = click(s, "/chats")
      assert s.chat.focus == :list
    end

    test "what's asked for another way isn't a click" do
      s = projects()

      for {button, action} <- [{"left", "release"}, {"right", "press"}, {"left", "move"}],
          do: assert(Mouse.event(s, %{press(5, 3, button) | "action" => action}, nil) == {s, []})
    end

    test "/mouse gives it back, and takes it again" do
      {s, [{:mouse, false}]} = chat() |> typed("/mouse") |> State.key("Enter")
      assert {%{mouse: true}, [{:mouse, true}]} = s |> typed("/mouse") |> State.key("Enter")
    end

    test "clicks come through the screen itself, in a dialog too" do
      me = self()

      run = fn
        {:load, :projects} -> {:projects, projects().projects}
        {:load, :installed} -> {:installed, []}
        {:remove_project, _} = e -> tap(:nothing, fn _ -> send(me, e) end)
        _ -> :nothing
      end

      session = Breeze.Test.start!(View, size: @size, start_opts: [screen: :projects, async: false, run: run])
      on_exit(fn -> Breeze.Test.stop(session) end)

      at = fn words -> session |> Breeze.Test.render_text!() |> String.split("\n") |> find(words) end
      go = fn {x, y} -> Breeze.Test.input(session, %{"mouse" => press(x, y)}) end

      go.(at.("Shop"))
      go.(at.("x remove"))
      assert Breeze.Test.render_text!(session) =~ "Remove Shop?"
      go.(at.("  remove it"))
      assert_received {:remove_project, "shop"}
    end
  end
end
