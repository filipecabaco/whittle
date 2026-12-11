defmodule Whittle.LargeTest do
  use ExUnit.Case, async: true
  alias Whittle.Large

  @minute 60_000

  defp state(changes, opts) do
    me = self()
    opts = Keyword.merge([up: fn _ -> true end, close: &send(me, {:closed, &1}), gone: fn -> send(me, :gone) end], opts)
    Map.merge(%{opts: opts, port: nil, said: "", failed: nil, started: 0, seen: 0, busy: 0, pids: MapSet.new()}, changes)
  end

  defp at(minutes), do: [now: fn -> minutes * @minute end]

  test "an idle model's memory is freed" do
    assert %{port: nil} = Large.check(state(%{port: :it, seen: 20 * @minute}, at(20)))
    assert_received {:closed, :it}
    refute_received :gone
  end

  test "one that's being used is left alone" do
    s = state(%{port: :it, seen: 20 * @minute, busy: 10 * @minute}, at(20))
    assert Large.check(s) == s
  end

  test "everything stops once nobody's here" do
    Large.check(state(%{port: :it, busy: 3 * @minute}, at(4)))
    assert_received {:closed, :it}
    assert_received :gone
  end

  test "both stop as soon as the last one closes" do
    s = state(%{port: :it}, at(0) ++ [alive: fn _ -> true end])
    {:noreply, s} = Large.handle_cast({:here, 1, false}, s)
    {:noreply, s} = Large.handle_cast({:here, 2, false}, s)
    s = Large.check(put_in(s.opts[:alive], &(&1 == 2)))
    assert s.pids == MapSet.new([2])
    refute_received :gone
    Large.check(put_in(s.opts[:alive], fn _ -> false end))
    assert_received {:closed, :it}
    assert_received :gone
  end

  test "one that's killed counts as closing" do
    Large.check(state(%{port: :it, pids: MapSet.new([1])}, at(0) ++ [alive: fn _ -> false end]))
    assert_received {:closed, :it}
    assert_received :gone
  end

  test "one that never loads is given up on" do
    s = Large.check(state(%{port: :it, seen: 11 * @minute, busy: 11 * @minute}, at(11) ++ [up: fn _ -> false end]))
    assert s.failed =~ "too long"
  end

  test "starting it once is enough, and one someone else runs is never touched" do
    me = self()

    s =
      state(%{}, at(0) ++ [program: "big", open: fn p -> tap(:it, fn _ -> send(me, {:opened, p}) end) end, up: fn _ -> false end])

    {:reply, %{state: :starting, ours: true}, s} = Large.handle_call(:start, nil, s)
    {:reply, _, _} = Large.handle_call(:start, nil, s)
    assert_received {:opened, "big"}
    refute_received {:opened, _}

    other = state(%{}, at(0) ++ [program: "big", open: fn _ -> flunk("started") end])
    assert {:reply, %{state: :up, ours: false}, _} = Large.handle_call(:start, nil, other)
  end

  test "with nothing to start, it says so" do
    assert {:reply, %{state: :off, can_start: false}, _} =
             Large.handle_call(:start, nil, state(%{}, at(0) ++ [up: fn _ -> false end]))
  end

  test "why it stopped is kept" do
    s = state(%{port: :it, said: "Loading\nno memory\n"}, at(0) ++ [up: fn _ -> false end])
    {:noreply, s} = Large.handle_info({:it, {:exit_status, 1}}, s)
    assert {:reply, %{state: :failed, why: "Loading\nno memory"}, _} = Large.handle_call(:status, nil, s)
  end
end
