defmodule Whittle.ACP.SearchesTest do
  # Its searches are counted in WHITTLE_HOME.
  use ExUnit.Case
  alias Whittle.ACP.{Searches, Web}
  alias Whittle.{Models, SQLite}

  @ips [{52, 1, 2, 3}]

  setup do
    {:ok, home: Whittle.TestEnv.home("searches", models: [])}
  end

  defp found(title \\ "A"),
    do:
      JSON.encode!(%{
        result: %{
          content: [
            %{type: "text", text: JSON.encode!(%{results: [%{url: "https://a.example/", title: title, excerpts: ["x"]}]})}
          ]
        }
      }) <> "\n[whittle] 200 application/json "

  # Gives each answer in turn, and says when it's asked.
  defp search(query, answers) do
    me = self()
    {:ok, left} = Agent.start_link(fn -> answers end)

    run = fn _, _ ->
      send(me, :sent)
      Agent.get_and_update(left, fn [a | rest] -> {a, rest} end)
    end

    Web.search(query, run: run, resolve: fn _ -> @ips end)
  end

  defp sent(n \\ 0) do
    receive do
      :sent -> sent(n + 1)
    after
      0 -> n
    end
  end

  # As if `n` searches had been made `ago` milliseconds ago.
  defp made(n, ago) do
    :ok = Searches.keep("x", nil, "x")
    at = System.os_time(:millisecond) - ago

    SQLite.open(Path.join(Models.home(), "searches.db"), [{1, ""}], fn db ->
      for _ <- 1..n, do: SQLite.all(db, "insert into asked (at) values (?1)", [at])
    end)
  end

  test "one that fails for a passing reason is tried twice more, and one that's refused isn't" do
    busy = {"\n[whittle] 503 text/html ", 0}
    assert {:ok, "1. A" <> _} = search("a", [{"curl: (35)", 35}, busy, {found(), 0}])
    assert sent() == 3

    assert {:error, why} = search("b", [busy, busy, busy])
    assert why =~ "said 503" and why =~ "tried 3 times"
    assert sent() == 3

    # Each of these can take 25 seconds.
    assert {:error, why} = search("c", [{"curl: (28)", 28}, {"curl: (28)", 28}])
    assert why =~ "tried 2 times"
    assert sent() == 2

    for refused <- [{"\n[whittle] 403 text/html ", 0}, {"curl: (60)", 60}] do
      assert {:error, _} = search("d", [refused])
      assert sent() == 1
    end
  end

  test "once the service has had enough, nobody asks for a moment" do
    limited = {"\n[whittle] 429 text/html ", 0}
    assert {:error, why} = search("a", [limited, limited, limited])
    assert why =~ ~r/enough for now\. It's back in \d+ seconds/
    assert sent() == 3
    assert {:error, "Web search is unavailable" <> _} = search("b", [])
    assert sent() == 0
  end

  test "the same search is answered from what it found, for its own engine, until 15 minutes are up", %{home: home} do
    {:ok, said} = search("Rope  history", [{found(), 0}])
    assert {:ok, ^said} = search(" rope HISTORY ", [])
    assert sent() == 1
    assert Searches.kept("rope history", "https://searx.example") == nil

    SQLite.open(Path.join(home, "searches.db"), [{1, ""}], fn db ->
      SQLite.all(db, "update kept set at = at - 900001")
      # What was searched for isn't written down.
      assert [[key]] = SQLite.all(db, "select key from kept")
      refute key =~ "rope"
    end)

    assert {:ok, "1. B" <> _} = search("rope history", [{found("B"), 0}])
    assert Bitwise.band(File.stat!(Path.join(home, "searches.db")).mode, 0o077) == 0
  end

  test "there's a most for a minute and for a day, and it says when it's back" do
    made(29, 20_000)
    assert {:ok, _} = search("a", [{found(), 0}])
    assert {:error, why} = search("b", [])
    assert why =~ "30 searches in a minute" and why =~ ~r/back in (39|40) seconds/ and why =~ "Answer from what you've found"
    # What it has already is still given.
    assert {:ok, _} = search("a", [])

    Whittle.TestEnv.home("searches day", models: [])
    made(300, 3 * 3_600_000)
    assert {:error, why} = search("b", [])
    assert why =~ "300 searches in a day" and why =~ "about 21 hours"

    # Yesterday's don't count, nor do those a clock put right says are still to come.
    Whittle.TestEnv.home("searches old", models: [])
    made(300, 86_400_001)
    made(300, -7_200_000)
    assert {:ok, _} = search("b", [{found(), 0}])
  end

  test "trying again counts for the Mac, and stops at its most" do
    made(29, 20_000)
    assert {:error, why} = search("a", [{"curl: (56)", 56}])
    assert why =~ "30 searches in a minute"
    assert sent() == 1
  end

  test "many at once don't go over it, and each waits for its turn" do
    Application.put_env(:whittle, :search_gap, 20)
    on_exit(fn -> Application.put_env(:whittle, :search_gap, 0) end)
    made(20, 1_000)
    started = System.monotonic_time(:millisecond)
    took = 1..20 |> Enum.map(fn _ -> Task.async(fn -> Searches.take(nil) end) end) |> Task.await_many()
    assert Enum.count(took, &(&1 == :ok)) == 10
    assert System.monotonic_time(:millisecond) - started >= 150
  end
end
