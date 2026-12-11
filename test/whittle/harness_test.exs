defmodule Whittle.HarnessTest do
  use ExUnit.Case, async: true
  alias Whittle.{Harness, Lab, Maker, Models, Share, Writer}

  # A model that says each of these in turn, and what it was asked.
  defp says(list) do
    me = self()
    {:ok, left} = Agent.start_link(fn -> list end)

    fn input, say ->
      send(me, {:asked, input, say})

      case Agent.get_and_update(left, fn [one | rest] -> {one, rest} end) do
        {:error, _} = error -> error
        text -> {:ok, text}
      end
    end
  end

  defp h(more \\ %{}), do: Map.merge(%{hint: nil, check: ["listed"], tries: 1, finish: []}, more)
  @names [names: ["list", "notes"]]

  test "every model has one" do
    for m <- Models.all(), m["kind"] != "tool", do: assert(Harness.of(m).check != [])
    assert Harness.of(%{"kind" => "text", "only" => "emoji"}).check == ["emoji"]

    assert Harness.of(%{"kind" => "cli", "harness" => %{"hint" => "x", "tries" => 0}}) ==
             h(%{hint: "x", tries: 0, missing: nil, skills: []})

    # It can add to what its kind is checked for, but not take from it.
    assert Harness.of(%{"kind" => "writer", "harness" => %{"check" => ["react"]}}).check == ["code", "react"]
  end

  test "a wrong answer goes back, with why" do
    assert {:ok, "list", %{tries: 1}} = Harness.run(h(), "show them", says(["banana", " list\n"]), @names)
    assert_received {:asked, "show them", nil}
    assert_received {:asked, again, nil}
    assert again =~ "banana"
    assert again =~ "one of: list, notes, none"
  end

  test "it gives up, and says what was wrong" do
    assert {:wrong, "b", why, %{tries: 1}} = Harness.run(h(), "x", says(["a", "b"]), @names)
    assert why =~ "one of"
    assert {:error, "gone"} = Harness.run(h(), "x", says([{:error, "gone"}]), @names)
    assert {:ok, "none", %{tries: 0}} = Harness.run(h(), "x", says([]), @names ++ [first: "none"])
  end

  test "a finishing pass is kept only if nothing's spoilt" do
    h = h(%{check: ["code"], finish: [%{say: "Make it pretty", check: ["style"]}]})
    ok = fn n -> "```jsx\n#{n}\n```" end

    check = fn name, text, _ ->
      if name == "style" and text =~ "ugly", do: {:error, "ugly"}, else: Harness.check("code", text, [])
    end

    assert {:ok, text, %{finished: 1}} = Harness.run(h, "x", says([ok.(1), ok.("pretty")]), check: check)
    assert text =~ "pretty"
    assert_received {:asked, "x", nil}
    assert_received {:asked, _, "Make it pretty"}

    assert {:ok, text, %{finished: 0}} = Harness.run(h, "x", says([ok.(1), "no code", ok.("ugly")]), check: check)
    assert text =~ "1"
    assert {:ok, _, %{finished: 0}} = Harness.run(h, "x", says([ok.(1), {:error, "gone"}]), check: check)
  end

  test "what can't be checked is said, not passed over" do
    check = fn _, _, _ -> :unready end
    assert {:ok, "x", %{unchecked: ["react"]}} = Harness.run(h(%{check: ["react"]}), "r", says(["x"]), check: check)
    m = %{"name" => "r", "kind" => "writer", "instructions" => "x", "harness" => %{"check" => ["react"]}}
    assert {:ok, said} = Writer.say(nil, m, "r", ask: says(["x"]), check: check)
    assert said =~ "couldn't check"
    bad = fn _, _, _ -> {:error, "it broke"} end
    assert {:ok, said} = Writer.say(nil, m, "r", ask: says(["x", "y", "z"]), check: bad)
    assert said =~ "isn't right yet: it broke"
  end

  test "code that's cut off isn't code" do
    assert {:error, _} = Harness.check("code", "```jsx\nfunction", [])
    assert {:ok, _} = Harness.check("code", "plan\n```jsx\nx\n```", [])
    assert Lab.code("```js\na\n```\n```jsx\nlonger\n```") == "longer\n"
  end

  test "a model can't bring its own ways to check" do
    for bad <- [
          %{"check" => ["rm -rf"]},
          %{"check" => "react"},
          %{"run" => ["sh"]},
          %{"tries" => 99},
          %{"tries" => "1"},
          %{"hint" => String.duplicate("a", 501)},
          %{"finish" => [%{"say" => "x"}]},
          "x"
        ] do
      assert is_binary(Harness.wrong(bad, "cli"))
    end

    assert Harness.wrong(%{"finish" => [%{"say" => "x", "check" => ["style"]}]}, "writer") == nil
    assert Harness.wrong(%{"finish" => [%{"say" => "x", "check" => ["sh"]}]}, "writer") != nil
  end

  @writer %{
    "name" => "reacty",
    "kind" => "writer",
    "about" => "React",
    "size" => "medium",
    "instructions" => "Write.\n\n\tWell.",
    "harness" => %{"check" => ["react"]}
  }

  test "a writer can be shared, but not what it's made from" do
    assert {:ok, m} =
             @writer |> Map.merge(%{"base" => "/tmp/evil", "adapter" => "x", "dir" => "/etc"}) |> JSON.encode!() |> Share.check()

    assert m == @writer
    assert Models.base(m) =~ "4B"
    assert Share.summary(m) =~ "runs nothing"
    assert {:error, _} = @writer |> Map.put("size", "/tmp/evil") |> JSON.encode!() |> Share.check()
    assert {:error, why} = @writer |> Map.put("harness", %{"check" => ["sh"]}) |> JSON.encode!() |> Share.check()
    assert why =~ "checked in a way"
    assert {:error, why} = @writer |> Map.put("instructions", "a\u202Eb") |> JSON.encode!() |> Share.check()
    assert why =~ "hidden"
    assert {:error, _} = @writer |> Map.put("about", "a\nb") |> JSON.encode!() |> Share.check()
  end

  test "a writer's scored by trying what it wrote" do
    tests = for n <- 1..12, do: ["thing #{n}", "try #{n}"]
    draft = JSON.encode!(Map.put(@writer, "tests", tests))
    write = fn request -> {:ok, "```jsx\n#{request}\n```", %{}} end
    attempt = fn wrong -> fn code, test -> if(test in wrong or not (code =~ "thing"), do: {:error, "no"}, else: :ok) end end

    assert {:ok, %{pass: true, passed: 11, of: 12}} = Maker.check(draft, write: write, try: attempt.(["try 3"]))
    assert {:ok, %{pass: false} = made} = Maker.check(draft, write: write, try: attempt.(["try 3", "try 4"]))
    assert Maker.said(made) =~ "10 of 12"
    assert Maker.told(made).why =~ "10 of 12"

    no_lab = @writer |> Map.delete("harness") |> Map.put("tests", tests) |> JSON.encode!()
    assert {:error, "Whittle needs a lab" <> _} = Maker.check(no_lab, write: write)

    assert {:error, "It needs at least 12" <> _} =
             Maker.check(JSON.encode!(Map.put(@writer, "tests", Enum.take(tests, 3))), write: write)

    unready = fn _, _ -> :unready end
    assert {:error, "It couldn't be scored" <> _} = Maker.check(draft, write: write, try: unready)
  end

  test "the look is put round a component, not in it" do
    h = h(%{check: ["code"], finish: [%{say: "Style it", check: [], add: "css"}]})
    jsx = "```jsx\nexport default function App() { return <p>Hi</p>; }\n```"
    assert {:ok, text, %{finished: 1}} = Harness.run(h, "x", says([jsx, "```css\np { color: #111; }\n```"]))
    assert text =~ "function App() { return <p>Hi</p>; }"
    assert text =~ "<App {...props} />"
    assert length(String.split(text, "export default")) == 2

    for bad <- [
          "p { color: red",
          "} body { color: red } {",
          "p { background: url(http://x) }",
          "p { a: `${fetch(1)}` }",
          "</style><script>{}",
          "sure!"
        ] do
      assert {:ok, ^jsx, %{finished: 0}} = Harness.run(h, "x", says([jsx, bad, bad]))
    end

    for code <- [
          "const A = () => <p/>;\nexport default A;",
          "function A() {}\nexport { A as default };",
          "export default class A extends X {}"
        ] do
      assert {:ok, out} = Whittle.CSS.on("```jsx\n#{code}\n```", "p { margin: 0; }")
      assert out =~ "<A {...props} />"
      assert length(String.split(out, "export default")) == 2
    end
  end

  test "Whittle's own look needs nothing asked" do
    assert Harness.wrong(%{"finish" => [%{"add" => "look"}]}, "writer") == nil
    h = h(%{check: ["code"], finish: [%{say: nil, check: [], add: "look"}]})
    assert {:ok, text, %{finished: 1}} = Harness.run(h, "x", says(["```jsx\nexport default function A() {}\n```"]))
    assert text =~ "<A {...props} />"
    assert text =~ "prefers-reduced-motion"
    css = text |> String.split("const look = `") |> List.last() |> String.split("`;") |> hd()
    refute css =~ "url("
    refute css =~ "`"
  end

  test "answers that are JSON, or only what was given" do
    assert {:ok, "[1]"} = Harness.check("json", "```json\n[1]\n```", [])
    assert {:error, _} = Harness.check("json", "Sure: [1]", [])
    request = "We sold 1,204 in May, up 12.5%"
    assert {:ok, _} = Harness.check("grounded", "Sales rose 12.5% to 1204.", request: request)
    assert {:error, "48 isn't" <> _} = Harness.check("grounded", "They rose 48%.", request: request)
  end

  test "an import that was left out is put in" do
    code = "export default function App() { const [a] = useState(0); const r = useRef(); return <Fragment>{a}</Fragment>; }"
    assert "import { useState, useRef, Fragment } from \"react\";\n" <> _ = Lab.mend(code)

    for fine <- [
          "import { useState } from 'react';\nuseState(0)",
          "import React from 'react';\nReact.useState(0)",
          "const useId = () => 1;\nuseId()"
        ],
        do: assert(Lab.mend(fine) == fine)
  end

  describe "linked" do
    @base %{
      "name" => "base",
      "kind" => "writer",
      "harness" => %{"check" => ["react"], "tries" => 2, "finish" => [%{"say" => "Style it"}]}
    }
    @forms %{"name" => "forms", "kind" => "writer", "harness" => %{"like" => "base", "check" => ["style"], "tries" => 0}}

    defp find(models),
      do: fn name -> with nil <- Enum.find(models, &(&1["name"] == name)), do: {:error, "none"}, else: (m -> {:ok, m}) end

    test "it gets what the other has, and keeps its own" do
      h = Harness.flat(@forms, find([@base]))["harness"]
      assert h == %{"check" => ["react", "style"], "tries" => 0, "finish" => [%{"say" => "Style it"}]}
      # So changing one changes the other.
      changed = put_in(@base, ["harness", "finish"], [])
      assert Harness.flat(@forms, find([changed]))["harness"]["finish"] == []
    end

    test "a link that can't be followed is said" do
      assert Harness.broken(@forms, find([@base])) == nil
      assert Harness.broken(@forms, find([])) =~ "no model called that"
      assert Harness.broken(@forms, find([%{@base | "kind" => "cli"}])) =~ "another kind"
      loop = put_in(@base, ["harness", "like"], "forms")
      assert Harness.broken(@forms, find([loop, @forms])) =~ "linked back"
      # And it ends, saying what's missing.
      assert Harness.flat(@forms, find([loop, @forms]))["harness"]["check"] == ["react", "style"]
      gone = Harness.of(@forms)
      assert gone.missing == "base"
      assert {:ok, _, %{unchecked: ["what base would"]}} = Harness.run(gone, "x", says(["a"]), check: fn _, t, _ -> {:ok, t} end)
      assert Harness.said(gone) =~ "missing"
    end

    test "they know of each other" do
      deep = %{"name" => "deep", "kind" => "writer", "harness" => %{"like" => "forms"}}
      all = [@base, @forms, deep]
      assert Enum.map(Harness.linked("base", all), & &1["name"]) == ["forms", "deep"]
      assert ["Changing its harness changes forms, deep too."] = Harness.news(@base, all)
      assert [linked, changes] = Harness.news(@forms, all)
      assert linked =~ "linked to base's"
      assert changes =~ "deep"
      copy = %{"name" => "copy", "kind" => "writer", "harness" => @base["harness"]}
      assert Enum.join(Harness.news(copy, all)) =~ ~s("like": "base")
      assert Harness.known(all) =~ "forms (writer, linked to base)"
    end

    test "only to a name" do
      assert Harness.wrong(%{"like" => "base"}, "writer") == nil
      for bad <- ["../x", "Base", 1, ["base"]], do: assert(Harness.wrong(%{"like" => bad}, "writer") != nil)
    end
  end

  test "it's asked again another way, and must say the same" do
    h = h(%{check: ["listed", "agree"]})
    assert {:ok, "list", %{tries: 0}} = Harness.run(h, "x", says(["list", " list \n"]), @names)
    assert_received {:asked, "x", nil}
    assert_received {:asked, "x", :again}
    assert {:wrong, "list", why, %{tries: 0}} = Harness.run(h, "x", says(["list", "notes"]), @names)
    assert why =~ "different answer"
    assert {:wrong, _, _, _} = Harness.run(h, "x", says(["list", "banana"]), @names)
    assert {:wrong, _, _, _} = Harness.run(h, "x", says(["list", {:error, "gone"}]), @names)
    # It, and hiding things, come last.
    assert Harness.of(%{"kind" => "text", "harness" => %{"check" => ~w(private agree json)}}).check == ~w(line json agree private)
  end

  test "every check is used by a model Whittle comes with" do
    models = Path.wildcard(Path.join(Models.priv(), "models/*/model.json")) |> Enum.map(&(&1 |> File.read!() |> JSON.decode!()))
    for m <- models, do: assert(Harness.wrong(m["harness"], m["kind"]) == nil)
    finished = for m <- models, f <- m["harness"]["finish"] || [], c <- f["check"] || [], do: c
    used = Enum.flat_map(models, &if(&1["kind"] == "tool", do: [], else: Harness.of(&1).check)) ++ finished
    assert Harness.checks() -- used == []
  end

  test "words that sound like a machine" do
    assert {:error, why} = Harness.check("voice", "We Leverage it.", request: "say it")
    assert why =~ "leverage"
    assert {:ok, _} = Harness.check("voice", "We leverage it.", request: "what is leverage?")
    assert {:ok, _} = Harness.check("voice", "Plain words. ```\nrobust\n```", request: "x")
    assert {:ok, _} = Harness.check("voice", "Robustness.", request: "x")
  end

  test "what's private is hidden" do
    key = "ghp_" <> String.duplicate("a1", 15)
    code = "```rust\nlet token: String = load(\"#{key}\");\nlet a = \"1.2.3.4\";\n```"
    assert {:ok, text} = Harness.check("private", code, [])
    assert text =~ "[SECRET 1]" and text =~ "token: String" and text =~ "1.2.3.4"
    assert {:ok, "write to [EMAIL 1]"} = Harness.check("private", "write to a@b.com", [])
  end

  test "checks that make no sense for a kind" do
    for {check, kind, ok} <- [
          {"agree", "cli", true},
          {"agree", "writer", false},
          {"voice", "text", true},
          {"voice", "cli", false},
          {"private", "command", false}
        ],
        do: assert(Harness.wrong(%{"check" => [check]}, kind) == nil == ok)
  end
end
