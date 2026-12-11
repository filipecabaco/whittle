defmodule Whittle.PracticeTest do
  use ExUnit.Case
  alias Whittle.{Host, Models, Practice}

  setup do
    %{name: "m#{System.unique_integer([:positive])}"}
  end

  defp example(n),
    do: %{
      kind: "jq",
      about: "/x",
      request: "request #{n}",
      answer: "jq . x",
      files: %{},
      data: "[]",
      sample: "[]",
      again: "jq . x"
    }

  defp write(name, count, batch, opts \\ []),
    do: Practice.write(name, count, &send(self(), &1), Keyword.merge([batch: batch, unsafe: fn -> nil end], opts))

  test "writes until it has enough, and carries on later", %{name: name} do
    batch = fn _, n -> {[example(n)], [{"empty result", nil}]} end
    assert {:ok, "Done: 3 examples."} = write(name, 3, batch)
    assert {:ok, _} = write(name, 5, batch)
    assert Enum.map(Practice.load(name), & &1["id"]) == [1, 2, 3, 4, 5]
  end

  test "leaves out repeats and test questions", %{name: name} do
    question = hd(Whittle.Shell.tests()).request
    write(name, 2, fn _, n -> {[example(n), example(n), %{example(n) | request: question}], []} end)
    assert Enum.map(Practice.load(name), & &1["request"]) == ["request 0", "request 1"]
  end

  test "gives up after errors in a row", %{name: name} do
    assert {:error, "stopped after 5 errors" <> _} = write(name, 2, fn _, _ -> raise "no" end)
  end

  test "stops when the Mac isn't safe, keeping what it has", %{name: name} do
    write(name, 1, fn _, n -> {[example(n)], []} end)

    assert {:error, "stopped to be safe: it's hot" <> _} =
             write(name, 9, fn _, n -> {[example(n)], []} end, unsafe: fn -> "it's hot" end)

    assert length(Practice.load(name)) == 1
  end

  test "remembers reviews", %{name: name} do
    write(name, 2, fn _, n -> {[example(n)], []} end)
    Practice.review(name, 1, "removed")
    assert name |> Practice.load() |> Practice.kept() |> Enum.map(& &1["id"]) == [2]
  end

  test "programs stop with their port" do
    for {input, n} <- [{"none", "9871"}, {"pipe", "9872"}] do
      port = Host.open("/bin/bash", ["-c", "sleep #{n} & echo up; wait"], input: input)
      assert_receive {^port, {:data, "up\n"}}, 2000
      Host.close(port)
      Process.sleep(2500)
      assert {_, 1} = System.cmd("pgrep", ["-f", "^sleep #{n}"])
    end
  end

  test "programs can be talked to" do
    port = Host.open("/bin/cat", [], input: "pipe")
    Port.command(port, "hello\n")
    assert_receive {^port, {:data, "hello\n"}}, 2000
    Host.close(port)
  end

  test "there is a shell helper" do
    assert {:ok, %{"kind" => "command"}} = Models.get("shell-helper")
    assert {:error, _} = Models.get("nope")
  end
end
