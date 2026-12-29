defmodule Whittle.PracticeTest do
  use ExUnit.Case
  alias Whittle.{Host, Models, Practice}
  alias Whittle.Shell.Practice, as: Batch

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

  test "leaves out one that's nearly a test question, from either set", %{name: name} do
    for {test, i} <- Enum.with_index([hd(Whittle.Shell.tests()), hd(Whittle.Shell.fresh())]) do
      near = String.trim_trailing(test.request, ".") <> ", please."
      write("#{name}-#{i}", 1, fn _, n -> {[%{example(n) | request: near}, example(n)], []} end)
      assert ["request" <> _] = Enum.map(Practice.load("#{name}-#{i}"), & &1["request"])
    end
  end

  test "every kind gets every shape of data it can, whatever its turn" do
    for {kind, offsets} <- [{"jq", [0, 2, 4]}, {"both", [3]}] do
      seen = for turn <- 0..499, rem(turn, 5) in offsets, uniq: true, do: Batch.shape(kind, turn)
      wanted = if kind == "jq", do: ~w(columns csv keyed lines list tree wrapped), else: ~w(columns keyed list wrapped)
      assert Enum.sort(seen) == wanted
      for shape <- wanted, do: assert(kind |> Batch.skills(shape) |> Enum.uniq() |> length() == 5)
    end
  end

  test "data is written as its shape's file has it, and refused in another shape" do
    assert {:ok, ~s({"a":1}\n{"a":2}\n)} = Batch.written("lines", [%{"a" => 1}, %{"a" => 2}])
    assert {:ok, ~s({"a":1}\n{"a":2}\n)} = Batch.written("lines", ~s({"a": 1}\n{"a": 2}))
    assert :error = Batch.written("lines", "a\nb")
    assert {:ok, "a,b\n1,2\n3,4\n5,6\n"} = Batch.written("csv", "a,b\n1,2\n3,4\n5,6")
    assert {:ok, ~s({"a":{}})} = Batch.written("keyed", %{"a" => %{}})
    assert :error = Batch.written("keyed", [1])
    assert :error = Batch.written("csv", [["a"]])
    assert :error = Batch.written("list", %{"a" => 1})
  end

  test "a reply with jq's own backslash left as it is can still be read" do
    assert {:ok, %{"command" => ~S|jq -r '"\(.a)\t"' x.json|}} = Batch.decoded(~S|{"command": "jq -r '\"\(.a)\\t\"' x.json"}|)
    assert {:ok, %{"a" => "b\n\\("}} = Batch.decoded(~S|{"a": "b\n\\("}|)
    assert {:error, _} = Batch.decoded("sorry")
  end

  test "JSON over many lines isn't one on each line" do
    assert Batch.spread?("print each on its own line", "{\n  \"a\": 1\n}\n{\n  \"a\": 2\n}\n")
    refute Batch.spread?("print each on its own line", ~s({"a":1}\n{"a":2}\n))
    refute Batch.spread?("print them as a JSON array", "[\n  1\n]\n")
    # What it reads has one on each line, and it prints a single array.
    refute Batch.spread?("the file has one on each line, print one JSON array", "[\n  1\n]\n")
  end

  test "part of the data keeps its shape" do
    assert [4, 2] = Batch.part("list", [1, 2, 3, 4])
    assert "a,b\n7,8\n3,4" = Batch.part("csv", "a,b\n1,2\n3,4\n5,6\n7,8\n")
    assert %{"b" => 2, "d" => 4} == Batch.part("keyed", %{"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    # Side by side lists still go together.
    assert %{"at" => "x", "by" => %{"n" => [4, 2], "of" => ["d", "b"]}} ==
             Batch.part("columns", %{"at" => "x", "by" => %{"n" => [1, 2, 3, 4], "of" => ["a", "b", "c", "d"]}})

    assert nil == Batch.part("tree", %{"name" => "a", "in" => []})
    assert nil == Batch.part("wrapped", %{"items" => [1, 2]})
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
