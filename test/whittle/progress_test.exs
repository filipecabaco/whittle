defmodule Whittle.ProgressTest do
  use ExUnit.Case, async: true
  alias Whittle.Progress

  defp read(lines), do: Enum.reduce(lines, %{}, &Progress.read(&2, %{line: &1}))

  test "teaching's lines say how far it's got: epochs, and the steps in one once the first is done" do
    p = read(["epoch 1/6 step 10 loss 0.5"])
    assert {p.done, p.total, Progress.said(p)} == {0, 6, "epoch 1 of 6"}

    p =
      read(["epoch 1/6 step 10 loss 0.5", "epoch 1/6 step 20 loss 0.4", "epoch 1/6 mean loss 0.4", "epoch 2/6 step 10 loss 0.3"])

    assert {p.done, p.total} == {30, 120}
    assert Progress.share(p) == 0.25

    # Only mean losses: an epoch at a time.
    assert %{done: 2, total: 6} = read(["epoch 1/6 mean loss 0.4", "epoch 2/6 mean loss 0.3"])

    # The orchestrator's, and a percentage.
    assert %{done: 40, total: 120, said: "step 40 of 120"} = read(["  step 40 of 120, loss 0.4, 3 min so far"])
    assert %{done: 42.5, total: 100} = read(["Downloading 42.5%"])

    # A line that says nothing of it leaves the bar as it was.
    p = read(["step 40 of 120", "Scoring it…"])
    assert p.done == 40 and p.line == "Scoring it…"
  end

  test "downloads say their bytes" do
    p = Progress.read(%{}, %{done: 12_300_000, total: 40_100_000, unit: :bytes})
    assert Progress.said(p) == "12.3 of 40.1 MB"
    assert Progress.pct(Progress.share(p)) == "30%"
  end

  test "a bar is filled to an eighth of a column, the rest a track" do
    assert Progress.bar(0.5, 4) == {"██", "░░"}
    assert Progress.bar(1 / 16, 2) == {"▏", "░"}
    assert Progress.bar(2, 3) == {"███", ""}
  end

  test "a command's lines are reported as they come, plain, and all it printed is kept" do
    me = self()

    {lines, 0} =
      Progress.with(&send(me, {:reported, &1}), fn ->
        System.cmd("/bin/sh", ["-c", "printf 'one\\n\\033[1mtwo\\033[0m\\r50%%\\nlast'"], into: Progress.lines())
      end)

    for line <- ["one", "two", "50%", "last"], do: assert_received({:reported, %{line: ^line}})
    assert Progress.text(lines) =~ "one\n"
    assert Progress.text(lines) =~ "last"

    # With nobody listening, it goes nowhere.
    assert Progress.report(%{done: 1}) == :ok
  end

  test "on a terminal, a line with a bar and how far; elsewhere nothing's drawn" do
    assert Progress.terminal(false) == nil
    line = Progress.drawn(%{done: 5, total: 10, line: "Getting jq's shared adapter…"}, 80)
    assert line =~ "████████████░░░░░░░░░░░░ 50%" and line =~ "Getting jq's"
    assert Progress.drawn(%{line: "npm warn"}, 80) == "  … npm warn"
    assert String.length(Progress.drawn(%{line: String.duplicate("x", 200)}, 40)) == 40
  end

  test "a shared adapter's download is reported as part of all its files" do
    me = self()

    pin = %{
      "files" => %{
        "adapter_config.json" => %{"url" => "a", "size" => 10},
        "adapters.safetensors" => %{"url" => "b", "size" => 30}
      }
    }

    download = fn url ->
      size = if url == "a", do: 10, else: 30
      Progress.report(%{done: 5})
      {:ok, :binary.copy("x", size)}
    end

    Progress.with(&send(me, {:reported, &1}), fn -> Whittle.Shared.downloaded(pin, download) end)
    assert_received {:reported, %{done: 5, total: 40, unit: :bytes}}
    assert_received {:reported, %{done: 15, total: 40, unit: :bytes}}
  end
end
