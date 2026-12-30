defmodule Whittle.TUIChatTest do
  # Its chats are kept in WHITTLE_HOME, and a function stands in for the large model.
  use ExUnit.Case
  alias Whittle.{ACP, Models}
  alias Whittle.ACP.Tools
  alias Whittle.TUI.{Chat, ChatDraw, ChatState, Data, Draw, State, View}

  setup do
    home = Whittle.TestEnv.home("tui chat", models: [])
    folder = Path.join(home, "work")
    File.mkdir_p!(folder)
    {:ok, folder: folder}
  end

  defp found(folder, more \\ %{}) do
    Map.merge(
      %{here: folder, kept: [], large: ["big", "bigger"], default: "big", efforts: ["low", "high"], small: true},
      more
    )
  end

  defp on_chat(folder, more \\ %{}),
    do: %State{screen: :chat, size: {120, 30}} |> State.got({:chats, found(folder, more)}) |> elem(0)

  defp keys(s, keys), do: Enum.reduce(keys, {s, []}, fn k, {s, _} -> State.key(s, k) end)
  defp typed(s, text), do: s |> keys(String.graphemes(text)) |> elem(0)
  defp got(s, events), do: Enum.reduce(events, s, &elem(State.got(&2, {:chat, &1}), 0))
  defp talk(s), do: ChatState.talk(s.chat)

  defp drawn(s, size \\ {120, 30}),
    do: Draw.frame(s, size).rows |> Draw.screen_lines() |> Enum.map_join("\n", fn line -> Enum.map_join(line, &elem(&1, 0)) end)

  defp text(words), do: %{"sessionUpdate" => "agent_message_chunk", "content" => %{"type" => "text", "text" => words}}

  defp ask(id \\ "a1", content \\ []) do
    %{
      id: id,
      call: %{"title" => "Run rm notes.txt", "content" => content},
      options: [
        %{"optionId" => "allow_once", "name" => "Allow", "kind" => "allow_once"},
        %{"optionId" => "reject_once", "name" => "Don't allow", "kind" => "reject_once"}
      ]
    }
  end

  describe "writing" do
    test "letters are written, not keys, and Enter sends them in the folder it's in", %{folder: folder} do
      s = folder |> on_chat() |> typed("quit 1 S?")
      assert %{before: "quit 1 S?"} = talk(s)
      assert s.mode == :list and s.screen == :chat

      {s, [{:chat, {:new, ^folder, "quit 1 S?", %{}}}]} = State.key(s, "Enter")
      assert %{before: "", turn: turn, title: "quit 1 S?"} = talk(s)
      assert is_binary(turn)
      assert drawn(s) =~ "▸ quit 1 S?"

      s =
        got(s, [
          {:opened, :new, "id1", %{"model" => "big"}},
          {:said, "id1", [text("Hel"), text("lo")]},
          {:done, "id1", "end_turn"}
        ])

      assert s.chat.shown == "id1"
      assert [{:whittle, "Hello"}, {:you, _}] = talk(s).said
      assert {_, [{:chat, {:prompt, "id1", ^folder, "more"}}]} = s |> typed("more") |> State.key("Enter")
    end

    # A chat that's being answered, with two waiting.
    defp waiting(folder) do
      {s, _} = folder |> on_chat() |> typed("one") |> State.key("Enter")
      s = got(s, [{:opened, :new, "id1", %{}}])
      {s, []} = s |> typed("two") |> State.key("Enter")
      {s, []} = s |> typed("three") |> State.key("Enter")
      s
    end

    defp done(s, why), do: State.got(s, {:chat, {:done, "id1", why}})

    test "what's sent while it answers waits, and goes as one message after it", %{folder: folder} do
      s = waiting(folder)
      assert %{queue: ["two", "three"], before: ""} = talk(s)
      assert drawn(s) =~ ~r/Goes once this is answered\..*◦ two.*◦ three/s

      {s, effects} = done(s, "end_turn")
      assert {:chat, {:prompt, "id1", folder, "two\n\nthree"}} in effects
      assert %{queue: [], title: "one", said: [{:you, "two\n\nthree"}, {:you, "one"}], turn: "Working out" <> _} = talk(s)
      refute drawn(s) =~ "◦"
    end

    test "Enter with nothing written, or Ctrl+Enter, stops the answer and sends them", %{folder: folder} do
      for {written, key, sent} <- [{"", "Enter", "two\n\nthree"}, {"four", "SendNow", "two\n\nthree\n\nfour"}] do
        assert {s, [{:chat, {:stop, "id1"}}]} = folder |> waiting() |> typed(written) |> State.key(key)
        assert talk(s).before == ""
        {s, effects} = done(s, "cancelled")
        assert {:chat, {:prompt, "id1", folder, sent}} in effects
        assert [{:you, ^sent}, {:note, "Stopped."} | _] = talk(s).said
        # The next one that's stopped isn't followed by anything.
        refute talk(s).now
      end

      # With nothing waiting there's nothing to stop it for.
      {s, _} = folder |> on_chat() |> typed("one") |> State.key("Enter")
      assert {_, []} = State.key(s, "Enter")
    end

    test "stopped, or gone wrong, what's waiting stays until it's sent", %{folder: folder} do
      {s, [{:chat, {:stop, "id1"}}]} = folder |> waiting() |> State.key("Escape")

      for {s, why} <- [{s, "cancelled"}, {waiting(folder), "broke"}] do
        {s, [{:load, :chat}]} = done(s, why)
        assert %{queue: ["two", "three"], turn: nil} = talk(s)
        assert drawn(s) =~ "Not sent yet"
        assert {_, [{:chat, {:prompt, "id1", ^folder, "two\n\nthree"}}]} = State.key(s, "Enter")
        assert {s, [{:chat, {:prompt, "id1", ^folder, "two\n\nthree\n\nfour"}}]} = s |> typed("four") |> State.key("Enter")
        assert talk(s).queue == []
      end

      {s, _} = State.got(waiting(folder), {:chat, {:broke, :killed}})
      assert %{queue: [_, _], turn: nil} = talk(s)
    end

    test "the last one waiting can be changed", %{folder: folder} do
      {s, []} = folder |> waiting() |> State.key("ArrowUp")
      assert %{queue: ["two"], before: "three"} = talk(s)
      # There's something written, so it scrolls as before.
      {s, []} = State.key(s, "ArrowUp")
      assert %{queue: ["two"], before: "three"} = talk(s)
    end

    test "one that starts with / goes on its own, and Whittle's own are done at once", %{folder: folder} do
      {s, _} = folder |> waiting() |> State.key({:text, "/large why"})
      {s, []} = State.key(s, "Enter")
      {s, []} = s |> typed("five") |> State.key("Enter")
      {s, _} = keys(s, ["/", "s", "t", "e", "p", "s", "Enter"])
      assert %{steps: true, queue: ["two", "three", "/large why", "five"]} = talk(s)

      for sent <- ["two\n\nthree", "/large why", "five"], reduce: s do
        s ->
          {s, effects} = done(s, "end_turn")
          assert {:chat, {:prompt, "id1", folder, sent}} in effects
          s
      end
    end

    test "they go in their own chat, whichever is shown, and once one that's being opened is", %{folder: folder} do
      s = waiting(folder)
      {s, _} = keys(s, ["Escape"])
      s = put_in(s.chat.shown, :new)
      {s, effects} = done(s, "cancelled")
      refute Enum.any?(effects, &match?({:chat, _}, &1))
      assert s.chat.open["id1"].queue == ["two", "three"]

      kept = [%{id: "old", title: "Old", cwd: folder, at: nil}]
      s = on_chat(folder, %{kept: kept})
      {s, _} = keys(s, ["Escape", "ArrowDown"])
      {s, [{:chat, {:open, "old", ^folder}}]} = State.key(s, "Enter")
      {s, []} = s |> typed("more") |> State.key("Enter")
      # There's no answer to stop yet.
      {s, []} = State.key(s, "Enter")
      assert {_, [{:chat, {:prompt, "old", ^folder, "more"}}]} = State.got(s, {:chat, {:opened, "old", "old", %{}}})
    end

    test "one stopped before it had a session is stopped once it has", %{folder: folder} do
      {s, _} = folder |> on_chat() |> typed("one") |> State.key("Enter")
      {s, _} = State.key(s, "Escape")
      assert {_, [{:chat, {:stop, "id1"}}]} = State.got(s, {:chat, {:opened, :new, "id1", %{}}})
    end

    test "the line is edited as in a shell", %{folder: folder} do
      s = folder |> on_chat() |> typed("one two")

      for {ks, before, rest} <- [
            {["^a", "X"], "X", "one two"},
            {["ArrowLeft", "Backspace"], "one t", "o"},
            {["WordLeft"], "one ", "two"},
            {["^w"], "one ", ""},
            {["^u"], "", ""},
            {["WordLeft", "^k"], "one ", ""},
            {["Home", "Delete", "End"], "ne two", ""},
            {["NewLine", "a", "Home"], "one two\n", "a"}
          ] do
        assert %{before: ^before, after: ^rest} = s |> keys(ks) |> elem(0) |> talk()
      end
    end

    test "a paste is text, however it comes, and is never sent or taken for keys", %{folder: folder} do
      assert {:key, {:text, "a\rb"}} = View.pasted(nil, "200~a\rb\e[201~")
      assert {:more, one} = View.pasted(nil, "200~a")
      assert {:more, two} = View.pasted(one, "Enter")
      assert {:more, three} = View.pasted(two, "d")
      assert {:key, {:text, "a\nd"} = pasted} = View.pasted(three, "201~")

      {s, []} = folder |> on_chat() |> State.key(pasted)
      assert talk(s).before == "a\nd"
      {s, []} = State.key(s, {:text, "\e[31mred\e[0m\tx\r\ny\a"})
      assert talk(s).before == "a\ndred    x\ny"
      # Elsewhere it's nothing at all.
      assert {%State{mode: :list}, []} = State.key(%State{}, {:text, "dy"})
    end

    test "keys come as the terminal has them" do
      assert View.key(%{"ctrlKey" => true, "key" => "j"}) == "NewLine"
      assert View.key(%{"shiftKey" => true, "key" => "Enter"}) == "NewLine"
      assert View.key("\e\r") == "NewLine"
      assert View.key(%{"ctrlKey" => true, "key" => "Enter"}) == "SendNow"
      # Anywhere but where something's written, it's Enter.
      help = %State{screen: :chat, mode: :help}
      assert State.key(help, "SendNow") == State.key(help, "Enter")
      assert View.key(%{"ctrlKey" => true, "key" => "d"}) == "^d"
      assert View.key(%{"altKey" => true, "key" => "ArrowLeft"}) == "WordLeft"
      assert View.key(%{"ctrlKey" => true, "key" => "i"}) == "\t"
      # Several at once: a line and its Enter, or a paste the terminal didn't mark.
      assert View.key("hello\r") == {:line, "hello"}
      assert View.key("one\rtwo\r") == {:text, "one\rtwo\r"}
      assert View.key("200~one\rtwo") == "200~one\rtwo"
      assert {:more, "a\r"} = View.pasted("", View.key("a\r"))
      assert {:key, {:text, "ab\r"}} = View.pasted("a", View.key("b\r\e[201~"))
      for name <- ["ArrowUp", "Enter", "F1"], do: assert(View.key(name) == name)
    end

    test "Tab writes the first out", %{folder: folder} do
      s = folder |> on_chat() |> typed("/mem")
      {s, []} = State.key(s, "\t")
      assert talk(s).before == "/memory"
      s = put_in(s.chat.open[s.chat.shown].before, "/memory of it")
      # With none to take, it's the next screen, as everywhere.
      assert {%State{screen: :models}, _} = State.key(s, "\t")
    end

    test "/ lists commands and skills, and the arrows pick one", %{folder: folder} do
      # The folder's skills are looked for once.
      {s, [{:chat, {:skills, ^folder}}]} = folder |> on_chat() |> State.key("/")
      assert drawn(s) =~ "/new" and drawn(s) =~ "Looking for your skills…"
      assert {_, []} = State.key(s, "x")

      s = got(s, [{:skills, folder, [%{name: "elixir:otp-thinking", about: "processes", kind: :skill}]}])
      refute drawn(s) =~ "Looking for"
      # Never a small model, or the large one.
      assert s.chat |> ChatState.commands() |> Enum.map(& &1.kind) |> Enum.uniq() == [:own, :skill]
      assert {"esc", "close the list"} in Draw.frame(s, {120, 30}).keys

      # The names that start with it, then a word that does.
      assert ["model", "models"] = s |> typed("model") |> then(&ChatState.commands(&1.chat)) |> Enum.map(& &1.name)
      assert [%{name: "elixir:otp-thinking"}] = s |> typed("otp") |> then(&ChatState.commands(&1.chat))
      assert s |> typed("zzz") |> drawn() =~ "is called that"

      # Up from the first is the last.
      {s, []} = State.key(s, "ArrowUp")
      assert drawn(s) =~ ~r/skill +processes/
      {s, []} = State.key(s, "Enter")
      assert talk(s).before == "/elixir:otp-thinking "
      assert ChatState.commands(s.chat) == nil

      # Its whole name, and nothing more, uses it as it is.
      {s, []} = State.key(s, "Backspace")
      assert {_, [{:chat, {:new, ^folder, "/elixir:otp-thinking", %{}}}]} = State.key(s, "Enter")

      # A path isn't a command, and neither is one in the middle of a line.
      assert folder |> on_chat() |> typed("/etc/hosts what's that") |> then(&ChatState.commands(&1.chat)) == nil
      assert folder |> on_chat() |> typed("a /model") |> then(&ChatState.commands(&1.chat)) == nil
    end

    test "Esc puts the list away and keeps what's written", %{folder: folder} do
      {s, []} = folder |> on_chat() |> typed("/mo") |> State.key("Escape")
      assert talk(s).before == "/mo" and s.chat.focus == :write
      refute drawn(s) =~ "/models"
      refute s |> typed("d") |> drawn() =~ "/models"
      # Then it's what it always is.
      {list, []} = State.key(s, "Escape")
      assert list.chat.focus == :list
      # Another line starts afresh.
      assert s |> keys(["Backspace", "Backspace", "Backspace"]) |> elem(0) |> typed("/mo") |> drawn() =~ "/models"
    end

    test "Whittle's own commands are done at once, and sent to no model", %{folder: folder} do
      enter = fn text -> folder |> on_chat() |> typed(text) |> State.key("Enter") end

      for {text, screen} <- [
            {"/settings", :settings},
            {"/sett", :settings},
            {"/jobs", :jobs},
            {"/missed", :retro},
            {"/models", :models}
          ] do
        {s, effects} = enter.(text)
        assert s.screen == screen
        refute Enum.any?(effects, &match?({:chat, _}, &1))
        assert talk(s).before == ""
      end

      assert {%{chat: %{pick: %{what: "model"}}}, []} = enter.("/model")
      assert {%{chat: %{pick: %{what: "effort"}}}, []} = enter.("/effort")
      assert {%{chat: %{focus: :list}}, []} = enter.("/chats")
      assert {%{mode: :help}, []} = enter.("/help")
      assert {_, [:quit]} = enter.("/quit")
      assert {%{mode: {:busy, _}}, [{:read, "MCP servers", ["servers"]}]} = enter.("/servers")
      assert {%{flash: "Nothing's being answered" <> _}, []} = enter.("/stop")
      {s, []} = enter.("/steps")
      assert talk(s).steps

      # What's after /model or /effort is picked.
      {s, []} = enter.("/model bigger")
      assert talk(s).options == %{"model" => "bigger"} and s.flash =~ "bigger"
      {s, []} = enter.("/effort huge")
      assert talk(s).options == %{} and s.flash =~ "no effort called huge"

      # The others take nothing, so with more it's for Whittle.
      assert {_, [{:chat, {:new, _, "/jobs in the queue", _}}]} = enter.("/jobs in the queue")
    end

    test "a command works while an answer's being written, and /new keeps that chat", %{folder: folder} do
      {s, _} = folder |> on_chat() |> typed("hello") |> State.key("Enter")
      s = got(s, [{:opened, :new, "id1", %{}}])
      assert {%{chat: %{shown: "id1"}}, [{:chat, {:stop, "id1"}}]} = s |> typed("/stop") |> State.key("Enter")
      {s, []} = s |> typed("/new") |> State.key("Enter")
      assert s.chat.shown == :new and s.chat.open["id1"].turn
      assert talk(s).said == []
    end
  end

  describe "opening on it" do
    test "a new chat says how to look round and how to leave", %{folder: folder} do
      s = on_chat(folder)
      assert drawn(s) =~ "Ask for anything"
      assert {"tab", "next screen"} in Draw.frame(s, {120, 30}).keys and {"^c", "quit"} in Draw.frame(s, {120, 30}).keys
    end

    test "with no models it says how to add some, not to ask", %{folder: folder} do
      none = drawn(on_chat(folder, %{large: [], default: nil, small: false}))
      assert none =~ "whittle setup"
      refute none =~ "Ask for anything"

      # One small model can answer something.
      assert drawn(on_chat(folder, %{large: [], small: true})) =~ "Ask for anything"
      # Nor before they're read.
      refute drawn(%State{screen: :chat}) =~ "whittle setup"
    end

    test "whittle on its own opens it, and Tab goes on to the models" do
      run = fn effect -> if effect == {:load, :chat}, do: {:chats, found("/tmp")}, else: {:ok, nil} end
      session = Breeze.Test.start!(View, size: {120, 24}, start_opts: [async: false, run: run])
      on_exit(fn -> Breeze.Test.stop(session) end)
      assert Breeze.Test.render_text!(session) =~ "Chats here"
      # As the terminal sends it, through Breeze, which would keep it for itself.
      Breeze.Test.input(session, "\t")
      refute Breeze.Test.render_text!(session) =~ "Chats here"
      Breeze.Test.input(session, "ShiftTab")
      assert Breeze.Test.render_text!(session) =~ "Chats here"
    end
  end

  test "Tab goes from field to field in a dialog, and Shift+Tab back" do
    run = fn effect -> if effect == {:load, :jobs}, do: {:jobs, []}, else: {:ok, nil} end
    session = Breeze.Test.start!(View, size: {120, 24}, start_opts: [screen: :jobs, async: false, run: run])
    on_exit(fn -> Breeze.Test.stop(session) end)

    Breeze.Test.input(session, "n")
    # Drawn before Tab, as Breeze does when it's running.
    assert Breeze.Test.render_text!(session) =~ "A new job"
    Breeze.Test.input(session, "w")
    for k <- ["\t", "z"], do: Breeze.Test.input(session, k)
    refute Breeze.Test.render_text!(session) =~ "wz"
    for k <- ["ShiftTab", "z"], do: Breeze.Test.input(session, k)
    assert Breeze.Test.render_text!(session) =~ "wz"
    Breeze.Test.input(session, "Escape")
    refute Breeze.Test.render_text!(session) =~ "A new job"
  end

  describe "asking" do
    setup %{folder: folder} do
      s = folder |> on_chat() |> typed("go")
      {s, _} = State.key(s, "Enter")
      {:ok, s: got(s, [{:opened, :new, "id1", %{}}, {:ask, "id1", ask()}])}
    end

    test "nothing typed agrees to anything: an answer is picked first", %{s: s} do
      assert drawn(s) =~ "Run rm notes.txt"
      assert Draw.frame(s, {120, 30}).busy == "Waiting for you"
      for k <- ["y", "a", "1", " ", {:text, "y\n"}], do: assert({%{chat: %{}}, []} = State.key(s, k))

      {s, []} = State.key(s, "Enter")
      assert [_] = talk(s).asks
      assert s.flash =~ "arrows"

      {yes, [{:chat, {:answer, "a1", "allow_once"}}]} = keys(s, ["ArrowDown", "Enter"])
      assert talk(yes).asks == []
      assert drawn(yes) =~ "You said: Allow, to: Run rm notes.txt"

      assert {_, [{:chat, {:answer, "a1", "reject_once"}}]} = keys(s, ["ArrowDown", "ArrowDown", "Enter"])
      assert {no, [{:chat, {:answer, "a1", nil}}]} = State.key(s, "Escape")
      assert talk(no).asks == []
    end

    test "all of a change can be read before answering", %{s: s} do
      new = Enum.map_join(1..80, "\n", &"row #{&1}")
      diff = %{"type" => "diff", "path" => "/x/notes.txt", "oldText" => "old", "newText" => new}
      s = got(s, [{:unask, "a1"}, {:ask, "id1", ask("a2", [diff])}])
      text = drawn(s)
      assert text =~ "- old" and text =~ "+ row 1" and text =~ ~r/lines 1-\d+ of 82/
      assert text =~ "Don't allow"

      {_, seen} =
        Enum.reduce(1..12, {s, text}, fn _, {s, seen} ->
          {s, []} = State.key(s, "PageDown")
          {s, seen <> drawn(s)}
        end)

      for n <- 1..80, do: assert(seen =~ ~r/\+ row #{n}\b/)
    end

    test "the next is picked afresh, so one Enter never answers two", %{s: s} do
      s = got(s, [{:ask, "id1", ask("a2")}])
      assert drawn(s) =~ "and 1 more to answer"
      {s, [{:chat, {:answer, "a1", "allow_once"}}]} = keys(s, ["ArrowDown", "Enter"])
      assert {%{flash: "Pick" <> _}, []} = State.key(s, "Enter")
    end

    test "quitting with an answer going asks first", %{s: s} do
      s = got(s, [{:unask, "a1"}])
      {s, []} = State.key(s, "Tab" |> then(fn _ -> "\t" end))
      {s, []} = State.key(s, "q")
      assert {:confirm, %{effect: :quit}} = s.mode
      assert {_, [:quit]} = State.key(s, "y")
    end
  end

  describe "the chats" do
    test "are this folder's, then every one, and opening one carries on where it was", %{folder: folder} do
      now = DateTime.to_iso8601(DateTime.utc_now())
      kept = [%{id: "k1", title: "Mine", cwd: folder, at: now}, %{id: "k2", title: "Other", cwd: "/else", at: now}]
      s = on_chat(folder, %{kept: kept})
      text = drawn(s)
      assert text =~ "New chat" and text =~ "Mine" and text =~ "1 more in other folders"
      refute text =~ "Other"

      {s, []} = keys(s, ["Escape", "f", "ArrowDown", "ArrowDown"])
      assert drawn(s) =~ "Other"
      {s, [{:chat, {:open, "k2", "/else"}}]} = State.key(s, "Enter")
      assert s.chat.focus == :write

      user = %{"sessionUpdate" => "user_message_chunk", "content" => %{"text" => "before"}}
      call = %{"sessionUpdate" => "tool_call", "toolCallId" => "c", "title" => "search", "status" => "completed"}

      gave = %{
        "sessionUpdate" => "tool_call_update",
        "toolCallId" => "c",
        "status" => "completed",
        "content" => [%{"content" => %{"text" => "it gave this"}}]
      }

      s = got(s, [{:said, "k2", [user, call, gave, text("and after")]}, {:opened, "k2", "k2", %{"model" => "bigger"}}])
      text = drawn(s)
      assert text =~ "before" and text =~ "✓ search" and text =~ "and after" and text =~ "bigger"
      refute text =~ "it gave this"
      {s, []} = State.key(s, "^g")
      assert drawn(s) =~ "it gave this"
      # From the chats, the numbers are the screens again.
      assert {%State{screen: :models}, _} = keys(s, ["Escape", "2"])
    end

    test "one left while it's answering carries on, and the list says when it asks", %{folder: folder} do
      {s, _} = folder |> on_chat() |> typed("first") |> State.key("Enter")
      s = got(s, [{:opened, :new, "id1", %{}}])
      # Esc would stop it, so the screen's left with Tab.
      {s, []} = keys(%{s | chat: %{s.chat | focus: :list}}, ["n"])
      assert s.chat.shown == :new and talk(s).said == []
      assert drawn(s) =~ ~r/first +going/
      s = got(s, [{:ask, "id1", ask()}])
      assert drawn(s) =~ ~r/first +asks you/
      assert talk(s).asks == []
    end

    test "which large model, and how much it thinks, are picked for the chat", %{folder: folder} do
      {s, []} = folder |> on_chat() |> keys(["Escape", "m", "ArrowDown", "Enter"])
      assert drawn(s) =~ "bigger"
      {s, []} = keys(s, ["Escape", "e", "ArrowDown", "Enter"])
      assert drawn(s) =~ "thinking low"
      assert {_, [{:chat, {:new, _, "hi", %{"model" => "bigger", "effort" => "low"}}}]} = s |> typed("hi") |> State.key("Enter")
    end

    test "nothing's cut without saying, at any size", %{folder: folder} do
      long = Enum.map_join(1..200, "\n", &"line #{&1}")
      {s, _} = folder |> on_chat() |> typed("go") |> State.key("Enter")
      s = got(s, [{:opened, :new, "id1", %{}}, {:said, "id1", [text(long)]}])
      assert drawn(s) =~ "line 200"

      up = s |> keys(List.duplicate("PageUp", 60)) |> elem(0)
      assert drawn(up) =~ "line 1 "
      # It holds still as more is said, which it says, and isn't scrolled past the top.
      more = got(up, [{:said, "id1", [text("\nand more")]}])
      assert drawn(more) =~ "line 1 " and drawn(more) =~ "more was said below"
      down = more |> keys(List.duplicate("PageDown", 25)) |> elem(0)
      assert drawn(down) =~ "and more"

      for {w, h} = size <- [{40, 10}, {60, 14}, {80, 24}, {96, 30}, {200, 60}],
          s <- [s, up, %{s | chat: %{s.chat | focus: :list}}] do
        frame = Draw.frame(s, size)
        lines = Draw.screen_lines(frame.rows)
        assert length(lines) == h - 3
        for l <- [frame.tabs, frame.rule | lines], do: assert(l |> Enum.map_join(&elem(&1, 0)) |> Draw.width() == w)
      end
    end

    test "a large model that's on hold says what it waits for, and what one thinks isn't shown" do
      thought = %{"sessionUpdate" => "agent_thought_chunk", "content" => %{"type" => "text", "text" => "hmm, let me see"}}
      held = put_in(thought, ["content", "text"], "qwen is on hold. glimmer is in use by an ACP turn.\n")
      t = %{turn: "Working…", said: []}
      held = Map.put(held, "_meta", %{"whittle" => %{"on_hold" => true}})

      assert {%{open: %{"k" => t}}, []} = ChatState.got(%{open: %{"k" => t}}, {:said, "k", [held]})
      assert t == %{turn: "On hold…", said: [{:note, "qwen is on hold. glimmer is in use by an ACP turn."}]}

      assert {%{open: %{"k" => %{turn: "Thinking…", said: [_]}}}, []} =
               ChatState.got(%{open: %{"k" => t}}, {:said, "k", [thought]})
    end

    test "a picture a step gave says what it is, and ctrl+p or /picture opens the latest", %{folder: folder} do
      {s, _} = folder |> on_chat() |> typed("go") |> State.key("Enter")
      s = got(s, [{:opened, :new, "id1", %{}}])
      assert {%{flash: "No step has given a picture" <> _}, []} = State.key(s, "^p")

      png = <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", 640::32, 480::32>>
      call = %{"sessionUpdate" => "tool_call", "toolCallId" => "c", "title" => "vitro: screenshot", "status" => "pending"}

      gave = %{
        "sessionUpdate" => "tool_call_update",
        "toolCallId" => "c",
        "status" => "completed",
        "content" => [
          %{"type" => "content", "content" => %{"type" => "image", "mimeType" => "image/png", "data" => Base.encode64(png)}}
        ]
      }

      s = got(s, [{:said, "id1", [call, gave]}])
      assert drawn(s) =~ "✓ vitro: screenshot" and drawn(s) =~ "Picture, 640×480, 1 KB"
      assert {_, [{:open_picture, %{type: "image/png", data: data}}]} = State.key(s, "^p")
      assert Base.decode64!(data) == png
      assert {_, [{:open_picture, _}]} = s |> typed("/picture") |> State.key("Enter")
    end

    test "paths are from the chat's folder, and a list's lines line up", %{folder: folder} do
      step = %{"sessionUpdate" => "tool_call", "toolCallId" => "c", "title" => "Read #{folder}/a/b.txt", "status" => "completed"}
      all = %{step | "toolCallId" => "d", "title" => "List #{folder}"}
      item = "- one two three four five six seven eight nine ten eleven twelve thirteen **fourteen fifteen sixteen seventeen**"
      {s, _} = folder |> on_chat() |> typed("go") |> State.key("Enter")
      text = s |> got([{:opened, :new, "id1", %{}}, {:said, "id1", [step, all, text(item)]}]) |> drawn()
      assert text =~ "✓ Read a/b.txt" and text =~ "✓ List this folder"
      assert text =~ ~r/│ - one .*\n.*│   \w/u
      refute text =~ "**"
      # The line under it all says what's being done the same way.
      {s, _} = folder |> on_chat() |> typed("go") |> State.key("Enter")
      s = got(s, [{:opened, :new, "id1", %{}}, {:said, "id1", [%{step | "status" => "in_progress"}]}])
      refute s |> Draw.frame({110, 30}) |> inspect(limit: :infinity, printable_limit: :infinity) =~ "Read #{folder}"
    end

    test "how long ago" do
      now = ~U[2026-12-27 12:00:00Z]

      for {at, said} <- [
            {"2026-12-27T11:59:30Z", "now"},
            {"2026-12-27T11:15:00Z", "45m"},
            {"2026-12-26T13:00:00Z", "23h"},
            {"2026-12-20T12:00:00Z", "7d"}
          ],
          do: assert(ChatDraw.ago(at, now) == said)
    end
  end

  describe "with Whittle behind it" do
    defp start(large) do
      pid = Chat.start(self(), large: large, sort: fn _ -> nil end)
      on_exit(fn -> Process.exit(pid, :kill) end)
      pid
    end

    # Each event until the one that ends what was asked.
    defp events(acc \\ []) do
      receive do
        {:tui, {:chat, event}} when elem(event, 0) in [:done, :failed, :ask] -> Enum.reverse([event | acc])
        {:tui, {:chat, event}} -> events([event | acc])
      after
        10_000 -> flunk("nothing more came after #{inspect(Enum.reverse(acc))}")
      end
    end

    defp say(main, words), do: send(main, {:update, self(), ACP.text(words)})

    test "a chat is asked, kept, listed, and opened again", %{folder: folder} do
      pid = start(fn work, main -> say(main, "You said #{work.message}, after #{length(work.history)}.") end)
      Chat.tell(pid, {:new, folder, "/large hello", %{}})
      assert [{:opened, :new, id, _} | rest] = events()
      assert {:done, ^id, "end_turn"} = List.last(rest)

      assert [%{"content" => %{"text" => "You said hello, after 0."}}] =
               for({:said, ^id, us} <- rest, u <- us, u["sessionUpdate"] =~ "agent", do: u)

      assert %{kept: [%{id: ^id, title: "hello", cwd: ^folder}], small: small} = Data.chats(folder)
      assert small == (Whittle.Models.all() != [])

      # The skills in a folder are found without a chat being kept for it.
      skill = Path.join(folder, ".claude/skills/demo")
      File.mkdir_p!(skill)
      File.write!(Path.join(skill, "SKILL.md"), "---\nname: demo\ndescription: Shows how.\n---\nDo it.")
      Chat.tell(pid, {:skills, folder})
      assert_receive {:tui, {:chat, {:skills, ^folder, skills}}}, 10_000
      assert %{name: "demo", about: "Shows how.", kind: :skill} in skills
      assert %{kept: [_]} = Data.chats(folder)

      # Another, as after a restart, opens it first, and shows nothing twice.
      again = start(fn work, main -> say(main, "After #{length(work.history)}.") end)
      Chat.tell(again, {:prompt, id, folder, "/large more"})
      said = for {:said, ^id, us} <- events(), %{"content" => %{"text" => t}} <- us, do: t
      assert said == ["After 2."]

      Chat.tell(again, {:open, id, folder})
      Chat.tell(again, {:open, "whittle-0000000000000000", folder})
      events = events()
      replayed = for {:said, ^id, us} <- events, %{"content" => %{"text" => t}} <- us, do: t
      assert replayed == ["hello", "You said hello, after 0.", "more", "After 2."]
      assert {:failed, "whittle-0000000000000000", "There's no session" <> _} = List.last(events)
    end

    test "a command runs in the chat's folder only once it's agreed to, and what it printed is shown", %{folder: folder} do
      large = fn work, main ->
        t = Tools.new(work.tools, main)
        call = %{name: "run_command", arguments: JSON.encode!(%{command: "pwd; rm -f gone.txt; exit 3", why: "to look"})}
        {_said, _} = Tools.run(call, t)
        say(main, "Finished.")
      end

      File.write!(Path.join(folder, "gone.txt"), "x")
      pid = start(large)
      Chat.tell(pid, {:new, folder, "/large go", %{}})
      assert {:ask, id, ask} = List.last(events())
      assert File.exists?(Path.join(folder, "gone.txt"))
      Chat.tell(pid, {:answer, ask.id, nil})
      refute Enum.any?(events(), &(elem(&1, 0) == :ran))
      assert File.exists?(Path.join(folder, "gone.txt"))

      Chat.tell(pid, {:prompt, id, folder, "/large again"})
      assert {:ask, ^id, ask} = List.last(events())
      yes = Enum.find(ask.options, &(&1["kind"] == "allow_once"))
      Chat.tell(pid, {:answer, ask.id, yes["optionId"]})
      after_yes = events()
      assert {:ran, ^id, _, %{"exitCode" => 3}, out, false} = Enum.find(after_yes, &(elem(&1, 0) == :ran))
      assert Whittle.ACP.Folders.real(String.trim(out)) == Whittle.ACP.Folders.real(folder)
      refute File.exists?(Path.join(folder, "gone.txt"))
    end

    test "Esc stops the answer, and the program it was running", %{folder: folder} do
      large = fn work, main ->
        Tools.terminal(Tools.new(work.tools, main), "/bin/sh", ["-c", "echo $$ > pid; sleep 60"], nil)
        say(main, "never")
      end

      pid = start(large)
      Chat.tell(pid, {:new, folder, "/large go", %{}})
      file = Path.join(folder, "pid")
      program = wait_for(fn -> with {:ok, p} when p != "" <- File.read(file), do: String.trim(p), else: (_ -> nil) end)
      assert_received {:tui, {:chat, {:opened, :new, id, _}}}
      Chat.tell(pid, {:stop, id})
      assert {:done, ^id, "cancelled"} = List.last(events())
      wait_for(fn -> elem(System.cmd("ps", ["-p", program]), 1) != 0 end)
    end

    test "it ends with the screen, and one that breaks says so", %{folder: folder} do
      view = spawn(fn -> receive(do: (:end -> :ok)) end)
      pid = Chat.start(view, large: fn _, _ -> :ok end, sort: fn _ -> nil end)
      ref = Process.monitor(pid)
      send(view, :end)
      assert_receive {:DOWN, ^ref, _, _, :shutdown}, 2_000

      {s, _} = folder |> on_chat() |> typed("go") |> State.key("Enter")
      s = got(s, [{:broke, "x"}])
      assert talk(s).turn == nil and drawn(s) =~ "wasn't finished"
    end

    test "it's all drawn and answered through the screen itself", %{folder: folder} do
      run = fn
        {:load, :chat} -> {:chats, found(folder)}
        {:load, :installed} -> {:installed, []}
        _ -> :nothing
      end

      large = fn _, main -> say(main, "Hello **there**.") end

      session =
        Breeze.Test.start!(View,
          size: {110, 24},
          start_opts: [screen: :chat, async: false, run: run, chat: [large: large, sort: fn _ -> nil end]]
        )

      on_exit(fn -> Breeze.Test.stop(session) end)
      for c <- String.graphemes("/large q"), do: Breeze.Test.input(session, c)
      Breeze.Test.input(session, "Enter")
      wait_for(fn -> Breeze.Test.render_text!(session) =~ "Hello there." end)
      text = Breeze.Test.render_text!(session)
      assert text =~ "▸ /large q" and text =~ "1 Chat"
      assert [_] = Models.home() |> Path.join("acp/sessions/*.json") |> Path.wildcard()
    end

    defp wait_for(found, tries \\ 200) do
      cond do
        it = found.() -> it
        tries == 0 -> flunk("it never happened")
        true -> Process.sleep(25) && wait_for(found, tries - 1)
      end
    end
  end
end
