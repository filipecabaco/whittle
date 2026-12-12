defmodule Whittle.DeskTest do
  use ExUnit.Case, async: true
  alias Whittle.{Desk, Kit, Models}

  defp picking(name),
    do: fn request, opts -> Kit.plan(request, Keyword.merge([pick: fn _, _ -> name end, run: fn _, _ -> {"", 1} end], opts)) end

  # Nothing runs unless a test says so.
  defp look(text, model, opts \\ []) do
    Desk.look(
      text,
      model,
      nil,
      Keyword.merge(
        [
          get: fn name -> if name in ~w(git github supabase linear), do: shared(name), else: Models.get(name) end,
          go: fn _ -> flunk("ran #{text}") end,
          needed: fn name -> if name == "linear", do: "api.linear.app" end
        ],
        opts
      )
    )
  end

  # As it'd be once added, without adding it.
  defp shared(name), do: with({:ok, [m]} <- Whittle.Share.fetch("models/#{name}/"), do: {:ok, m})

  defp done, do: fn _ -> {:ok, "done"} end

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
  end

  test "what only looks at this Mac is answered" do
    plan = fn _, opts ->
      assert opts[:look]
      {:ok, %{kit: %{"name" => "mac"}, command: %{"read" => ["battery"]}}}
    end

    assert {:ok, "done"} = look("battery", "mac", plan: plan, go: done())
  end

  test "nothing is changed, fetched, run in a folder, or looked up online or with an account" do
    docker = %{kit: %{"name" => "docker"}, command: %{"name" => "stop", "about" => "x", "change" => true}}

    for {model, plan, said} <- [
          {"docker", fn _, _ -> {:ask, docker} end, "stop the container web"},
          {"docker", fn _, _ -> {:ok, docker} end, "stop the container web"},
          {"curl", picking("get"), "get https://example.com"},
          {"schedule", picking("remind"), "remind me to stretch in 20 minutes"},
          {"github", picking("prs"), "my open prs"},
          {"linear", picking("mine"), "my issues"},
          {"git", picking("status"), "git status"},
          {"supabase", fn _, _ -> {:ok, %{command: %{"run" => ["supabase", "--workdir", "{repo}", "status"]}}} end,
           "local status"}
        ] do
      assert {:error, why} = look(said, model, plan: plan), model
      # Only looking, schedule has no command for that at all.
      assert why =~ "They can run: whittle run #{inspect(said)}" or model == "schedule", model
    end
  end

  test "what could be any of several says so" do
    plan = fn _, _ -> {:choose, %{}, ["web", "db"]} end
    assert {:error, "It could be any of these, so say which: web, db"} = look("logs", "docker", plan: plan)
  end

  test "data is taken apart, and words are written" do
    assert {:ok, "2"} = Desk.look("how many", "jq", "[1,2]")
    assert {:ok, cleaned} = Desk.look("clean this", "leak-guard", "mail ada@example.com")
    refute cleaned =~ "ada@example.com"
    assert {:ok, "hi"} = look("say hi", "plain", ask: fn "say hi", "plain" -> {:ok, %{answer: "hi"}} end)
    assert {:error, "no"} = look("say hi", "plain", ask: fn _, _ -> {:error, "no"} end)
    assert {:error, "No small model does that."} = look("x", "nope")
  end
end
