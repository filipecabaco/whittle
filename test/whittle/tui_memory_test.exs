defmodule Whittle.TUIMemoryTest do
  # It keeps memory.db in WHITTLE_HOME.
  use ExUnit.Case
  alias Whittle.Memory
  alias Whittle.TUI.{Draw, Effects, State}

  setup do: Whittle.TestEnv.home("tui memory", models: []) && :ok

  defp on_memory do
    {:memory, memories} = Effects.run({:load, :memory})
    {s, _} = State.got(%State{screen: :memory}, {:memory, memories})
    s
  end

  defp drawn(s, size \\ {100, 30}),
    do: Draw.frame(s, size).rows |> Draw.screen_lines() |> Enum.map_join("\n", fn line -> Enum.map_join(line, &elem(&1, 0)) end)

  test "nothing kept: it says so, and memory.db isn't made" do
    assert drawn(on_memory()) =~ "Nothing is kept yet"
    refute File.exists?(Memory.file())
  end

  test "memories are shown by effort and kind, filtered, read with their links and forgotten" do
    {:ok, first, _} = Memory.save(%{"text" => "Use SQLite.", "kind" => "decision", "efforts" => "whittle"})
    {:ok, _, _} = Memory.save(%{"text" => "Schema is done.", "kind" => "progress", "efforts" => "whittle", "link" => first.id})
    {:ok, _, _} = Memory.save(%{"text" => "The logo is chalk blue.", "efforts" => "site"})

    s = on_memory()
    text = drawn(s)
    assert text =~ "3 memories"
    assert text =~ "decision 1"
    assert text =~ "↳ Schema is done."

    {s, []} = State.key(s, "f")
    assert s.effort == "whittle"
    assert ["Schema is done.", "Use SQLite."] = Enum.map(State.memories(s), & &1.text)

    {reading, []} = State.key(s, "Enter")
    assert {:details, %{lines: lines}} = reading.mode
    assert "Follows on from #{first.id}: Use SQLite." in lines

    {asking, []} = State.key(s, "x")
    assert {%{mode: {:busy, _}} = s, [{:forget_memory, id} = effect]} = State.key(asking, "y")
    assert {:done, _, {:ok, "Forgotten."}, [:memory]} = Effects.run(effect)
    assert Memory.get(id) == nil

    assert {%{mode: :list}, []} = State.key(asking, "n")
    assert s.screen == :memory
  end
end
