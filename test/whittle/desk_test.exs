defmodule Whittle.DeskTest do
  use ExUnit.Case, async: true
  alias Whittle.{Desk, Kit, Models}

  defp picking(name),
    do: fn request, opts -> Kit.plan(request, Keyword.merge([pick: fn _, _ -> name end, run: fn _, _ -> {"", 1} end], opts)) end

  # Beside a sandbox, from Pi itself, with nothing allowed unless a test says so.
  defp turn(said, opts \\ []) do
    me = self()
    allow = fn what, how -> tap(:ok, fn _ -> send(me, {:allowed, what, how}) end) end

    Desk.turn(
      Map.merge(%{"folder" => "/work"}, said),
      Keyword.merge(
        [
          guarded: true,
          trusted: true,
          get: fn name -> if name in ~w(git github supabase linear), do: {:ok, %{"kind" => "cli"}}, else: Models.get(name) end,
          claim: fn _ -> nil end,
          go: fn _ -> flunk("ran #{inspect(said)}") end,
          allowed?: fn _ -> false end,
          allow: allow,
          needed: fn name -> if name == "linear", do: "api.linear.app" end,
          connected?: fn _ -> false end,
          connect: fn _ -> flunk("connected") end,
          status: fn -> %{state: :up, can_start: true} end
        ],
        opts
      )
    )
  end

  test "short look-ups are for a small model, and work is for a large one" do
    for said <- [
          "which docker containers are running",
          "how much battery is left",
          "git status",
          "any PRs waiting for my review?"
        ],
        do: assert(Desk.quick?(said), said)

    for said <- ["fix the docker container", "why is my battery draining", "add a timezone column", "hi", "git status\nthen that"],
        do: refute(Desk.quick?(said), said)

    assert %{do: "pass", text: "fix the docker container"} =
             turn(%{"text" => "fix the docker container"}, claim: fn _ -> flunk("asked") end)
  end

  describe "the large model" do
    test "is only started once that's agreed to" do
      off = fn -> %{state: :off, can_start: true} end
      starting = fn -> %{state: :starting, can_start: true} end
      assert %{do: "confirm", again: again} = turn(%{"text" => "fix it"}, status: off, start: fn -> flunk("started") end)
      assert %{do: "wait", again: again} = turn(again, start: starting)
      assert %{do: "wait", again: again} = turn(again, status: starting, start: fn -> flunk("started again") end)
      assert %{do: "pass", text: "fix it"} = turn(again)
    end

    test "that won't start says why, and can be tried again" do
      failed = fn -> %{state: :failed, can_start: true, why: "no memory"} end
      assert %{do: "stop", text: text} = turn(%{"text" => "fix it", "want" => "large", "started" => true}, status: failed)
      assert text =~ "no memory"
      assert %{do: "confirm"} = turn(%{"text" => "fix it", "want" => "large"}, status: failed)
    end

    test "isn't waited for where nobody can agree to it" do
      assert %{do: "stop"} = turn(%{"text" => "fix it", "ui" => false}, status: fn -> %{state: :off, can_start: true} end)
    end
  end

  describe "beside a sandbox" do
    @docker %{
      kit: %{"name" => "docker"},
      command: %{"name" => "stop", "about" => "x", "change" => true},
      target: "web",
      repo: nil,
      count: nil
    }
    @stop %{"text" => "stop web", "want" => "small", "model" => "docker"}
    @site %{"text" => "get https://example.com/a", "want" => "small", "model" => "curl"}

    defp done, do: fn _ -> {:ok, "done"} end

    test "a change is asked first, and only Pi can answer" do
      plan = fn _, _ -> {:ask, @docker} end
      assert %{do: "confirm", again: %{"yes" => true, "target" => "web"} = again} = turn(@stop, plan: plan)
      assert %{do: "stop"} = turn(again, plan: plan, trusted: false)
      assert %{do: "show", text: "done"} = turn(again, plan: plan, go: done())
      assert %{do: "stop"} = turn(Map.put(@stop, "ui", false), plan: plan)
    end

    test "what only shows something isn't asked" do
      for {model, command, said} <- [
            {"timezone", "save", "keep track of the time in tokyo"},
            {"schedule", "remind", "remind me to stretch in 20 minutes"}
          ] do
        assert %{do: "show"} = turn(%{"text" => said, "want" => "small", "model" => model}, plan: picking(command), go: done())
      end
    end

    test "a model can't have anything changed or fetched, or go online, or even ask" do
      for {model, command, said} <- [
            {"docker", "stop", "stop the container web"},
            {"curl", "get", "get https://example.com"},
            {"schedule", "remind", "remind me to stretch in 20 minutes"},
            {"github", "prs", "my open prs"},
            {"linear", "mine", "my issues"},
            {"widget-maker", nil, "widget battery"}
          ],
          more <- [%{}, %{"yes" => true, "allow" => "Just once", "online" => "Always", "connect" => "api.linear.app"}] do
        said = Map.merge(%{"text" => said, "want" => "small", "model" => model, "from" => "model"}, more)
        allowed? = &(&1 == "online" and model == "linear")
        assert %{do: "stop"} = turn(said, plan: picking(command), allowed?: allowed?)
      end

      refute_received {:allowed, _, _}
    end

    test "an address is shown before it's fetched, and a site can be always allowed" do
      plan = picking("get")

      assert %{do: "choose", text: "Fetch https://example.com/a?", names: names, key: "allow", again: again} =
               turn(@site, plan: plan)

      assert names == ["Just once", "Always for example.com", "Not now"]
      assert %{do: "stop"} = turn(Map.put(again, "allow", "Not now"), plan: plan)
      assert %{do: "stop"} = turn(Map.put(again, "allow", "Always for evil.example"), plan: plan)
      assert %{do: "stop"} = turn(Map.put(again, "allow", "Just once"), plan: plan, trusted: false)
      assert %{do: "show"} = turn(Map.put(again, "allow", "Just once"), plan: plan, go: done())
      refute_received {:allowed, _, _}

      assert %{do: "show"} = turn(Map.put(again, "allow", "Always for example.com"), plan: plan, go: done())
      assert_received {:allowed, "example.com", :always}
      assert %{do: "show"} = turn(@site, plan: plan, go: done(), allowed?: &(&1 == "example.com"))
    end

    test "sending something is asked each time" do
      said = %{"text" => "post {\"a\": 1} to https://example.com/a", "want" => "small", "model" => "curl"}
      assert %{do: "confirm"} = turn(said, plan: picking("send"), allowed?: fn _ -> true end)
    end

    test "going online is asked before anything is worked out" do
      said = %{"text" => "my open prs"}
      opts = [claim: fn _ -> "github" end, plan: fn _, _ -> flunk("planned") end]
      assert %{do: "choose", key: "online", again: again} = turn(said, opts)
      assert %{do: "stop"} = turn(Map.put(again, "online", "Not now"), opts)
      assert %{do: "stop"} = turn(Map.put(again, "online", "Always"), opts ++ [trusted: false])
      refute_received {:allowed, _, _}

      found = [
        claim: fn _ -> "github" end,
        plan: fn _, _ -> {:ok, %{command: %{"search" => "prs"}, kit: %{"name" => "github"}}} end,
        go: done()
      ]

      assert %{do: "show"} = turn(Map.put(again, "online", "Until Pi closes"), found)
      assert_received {:allowed, "online", :now}
      assert %{do: "show"} = turn(Map.put(again, "online", "Always"), found)
      assert_received {:allowed, "online", :always}
      assert %{do: "show"} = turn(said, found ++ [allowed?: &(&1 == "online")])
    end

    test "a site that isn't connected is, and then it carries on" do
      said = %{"text" => "my issues", "want" => "small", "model" => "linear"}
      opts = [allowed?: &(&1 == "online"), plan: fn _, _ -> {:ok, %{command: %{"search" => "x"}, kit: %{"name" => "linear"}}} end]
      assert %{do: "confirm", title: "Connect Linear?", again: again} = turn(said, opts)
      assert %{do: "stop"} = turn(again, opts ++ [trusted: false])
      assert %{do: "stop", text: "too late"} = turn(again, opts ++ [connect: fn "api.linear.app" -> {:error, "too late"} end])
      assert %{do: "show", text: "done"} = turn(again, Keyword.merge(opts, connect: fn "api.linear.app" -> :ok end, go: done()))
      assert %{do: "show"} = turn(said, Keyword.merge(opts, connected?: fn _ -> true end, go: done()))
    end

    test "Git is chosen here, but only run by Pi" do
      plan = fn _, opts ->
        assert {"/work", 0} = opts[:run].("/usr/bin/git", ["-C", "/work", "rev-parse", "--show-toplevel"])
        assert {"", 1} = opts[:run].("/usr/bin/find", ["/work"])
        {:ok, %{argv: ["git", "-C", "/work", "status"], command: %{"run" => ["git"]}, kit: %{"name" => "git"}}}
      end

      assert %{do: "run", argv: ["git" | args]} = turn(%{"text" => "git status"}, claim: fn _ -> "git" end, plan: plan)
      assert args == Whittle.Share.git(["-C", "/work", "status"])
      assert "core.fsmonitor=false" in args and "core.hooksPath=/dev/null" in args
    end

    test "a folder Pi can write to is never handed to a program unasked" do
      plan = %{command: %{"run" => ["supabase", "--workdir", "{repo}", "status"], "about" => "x"}, kit: %{"name" => "supabase"}}

      assert %{do: "confirm"} =
               turn(%{"text" => "local status", "want" => "small", "model" => "supabase"}, plan: fn _, _ -> {:ok, plan} end)
    end

    test "files are read by Pi, not here" do
      assert %{do: "read", file: "/etc/x.json", again: again} = turn(%{"text" => "how many in /etc/x.json"})
      assert %{do: "show", text: "2"} = turn(Map.put(again, "data", "[1,2]"))
      assert %{do: "read", file: "notes.txt"} = turn(%{"text" => "hide private things in notes.txt"})
    end
  end

  describe "in an ordinary Pi" do
    defp plain(said, opts), do: turn(said, [guarded: false] ++ opts)

    test "Pi asks before a change, and agreeing only agrees to that" do
      plan =
        {:ask, %{kit: %{"name" => "docker"}, command: %{"name" => "stop", "about" => "x"}, target: "web", repo: nil, count: nil}}

      said = %{"text" => "stop web", "want" => "small", "model" => "docker"}
      assert %{do: "confirm", again: again} = plain(said, plan: fn _, _ -> plan end)
      assert %{"yes" => true, "command" => "stop", "target" => "web"} = again

      assert %{do: "stop"} = plain(Map.put(said, "ui", false), plan: fn _, _ -> plan end)
    end

    test "that's how it is unless it's said otherwise" do
      plan = fn _, _ -> {:ok, %{kit: %{"name" => "mac"}, command: %{"read" => ["battery"]}}} end
      said = %{"text" => "battery", "want" => "small", "model" => "mac"}
      assert %{do: "show", text: "Battery: 1%"} = Desk.turn(said, plan: plan, go: fn _ -> {:ok, "Battery: 1%"} end)
    end

    test "what isn't for a small model is left to Pi's own" do
      assert %{do: "stop"} =
               plain(%{"text" => "tell me a joke about nothing", "want" => "small"}, ask: fn _, _ -> {:error, "no"} end)

      assert %{do: "pass"} = plain(%{"text" => "fix it"}, [])
    end
  end
end
