defmodule Whittle.RefsTest do
  # It keeps refs.db in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.Refs

  setup do
    Whittle.TestEnv.home("refs", models: [])
    :ok
  end

  defp page do
    sections =
      for {h, n} <- [{"Install", 1}, {"Configure", 2}, {"Deploy", 3}, {"Troubleshooting", 4}] do
        body = Enum.map_join(1..30, "\n", &"#{h} step #{&1}: run the #{String.downcase(h)} command number #{n * 100 + &1}.")
        "## #{h}\n\n#{body}"
      end

    "# Elixir guide\n\nAn intro line.\n\n" <> Enum.join(sections, "\n\n")
  end

  test "a short result is left as it is, and a long one kept and described the same way each time" do
    assert Refs.maybe("short") == "short"

    said = Refs.maybe(page(), source: "web_fetch")
    assert said =~ ~r/\A\[ref r[0-9a-f]{10} · text "Elixir guide" from web_fetch · \d+ characters, \d+ lines/
    assert said =~ "Sections: Elixir guide · Install · Configure · Deploy · Troubleshooting"
    assert said =~ "How it starts:\n# Elixir guide"
    assert said =~ ~s{call expand with ref "r}
    assert String.length(said) < 1500

    # Byte for byte the same, so a prompt cache still matches, and kept once.
    assert Refs.maybe(page(), source: "web_fetch") == said
    [[1]] = Whittle.SQLite.open(Refs.file(), [{0, ""}], &Whittle.SQLite.all(&1, "select count(*) from refs"))
  end

  test "expand gives back the parts about a question, a section or some lines, in their own words" do
    {:ok, ref} = Refs.keep(page())

    assert {:ok, text} = Refs.expand(ref.id, %{"question" => "how do I deploy?"})
    assert text =~ "## Deploy" and text =~ "Deploy step 7: run the deploy command number 307."
    refute text =~ "Install step"

    assert {:ok, text} = Refs.expand(ref.id, %{"section" => "trouble"})
    assert text =~ "Troubleshooting step 30" and not (text =~ "Deploy step")

    assert {:ok, "An intro line.\n\n## Install"} = Refs.expand(ref.id, %{"lines" => "3-5"})

    assert {:error, "No section is called that. Its sections: Elixir guide · Install" <> _} =
             Refs.expand(ref.id, %{"section" => "zebra"})

    assert {:ok, "Nothing in " <> _} = Refs.expand(ref.id, %{"question" => "zebra migration"})
    assert {:error, "Give lines as a range" <> _} = Refs.expand(ref.id, %{"lines" => "lots"})
    assert {:error, "Say what to read" <> _} = Refs.expand(ref.id, %{})
    assert {:error, "There's no ref rnope" <> _} = Refs.expand("rnope", %{"question" => "deploy"})
  end

  test "JSON is described by its shape and read with jq, which may only pick things out" do
    items = for n <- 1..200, do: %{id: n, name: "item #{n}", open: rem(n, 2) == 0}
    json = JSON.encode!(%{items: items, total: 200})
    {:ok, ref} = Refs.keep(json)

    assert ref.kind == "json"
    assert Refs.described(ref) =~ "Shape: {items: 200 × {id: number, name: text, open: true/false}, total: number}"
    assert Refs.described(ref) =~ ~s{jq: ".items[] | select(.id == 42)"}
    assert {:ok, "100"} = Refs.expand(ref.id, %{"jq" => "[.items[] | select(.open)] | length"})
    assert {:error, "That jq filter does more" <> _} = Refs.expand(ref.id, %{"jq" => "env"})

    {:ok, text} = Refs.keep(page())
    assert {:error, "jq only reads JSON" <> _} = Refs.expand(text.id, %{"jq" => "."})
  end

  test "a log is described by the lines that say something failed" do
    log =
      Enum.map_join(1..300, "\n", fn n ->
        level = if n in [42, 250], do: "ERROR", else: "INFO"
        "2026-12-18 10:00:#{String.pad_leading("#{rem(n, 60)}", 2, "0")} [#{level}] request #{n} done"
      end)

    {:ok, ref} = Refs.keep(log)
    assert ref.kind == "log"
    assert Refs.described(ref) =~ "2 lines say error or failed:\n42: 2026-12-18 10:00:42 [ERROR] request 42 done\n250:"
    assert {:ok, "2026-12-18 10:00:42 [ERROR] request 42 done"} = Refs.expand(ref.id, %{"lines" => "42-42"})
  end

  test "a description stays short, whatever it describes" do
    wide = for n <- 1..30, into: %{}, do: {"key_with_a_long_name_#{n}", %{"inner_#{n}" => [%{"a" => 1, "b" => "x"}]}}
    errors = Enum.map_join(1..300, "\n", &"2026-12-18 10:00:00 [ERROR] #{String.duplicate("failed thing #{&1} ", 30)}")

    for text <- [JSON.encode!(wide) <> String.duplicate(" ", 4000), errors] do
      {:ok, ref} = Refs.keep(text, source: "web_fetch https://example.com/" <> String.duplicate("a", 500))
      assert String.length(Refs.described(ref)) < 2_500
    end
  end

  test "keys are hidden before anything is kept, and old refs are dropped" do
    key = "sk-ant-api03-" <> String.duplicate("a1B2", 20)
    {:ok, ref} = Refs.keep(page() <> "\n\nkey: #{key}\n")
    {:ok, text} = Refs.expand(ref.id, %{"question" => "key"})
    refute text =~ key

    Whittle.SQLite.open(Refs.file(), [{0, ""}], &Whittle.SQLite.all(&1, "update refs set used = 0"))
    {:ok, _} = Refs.keep(String.duplicate("fresh line of text\n", 400))
    assert {:error, "There's no ref" <> _} = Refs.expand(ref.id, %{"lines" => "1-2"})
  end
end
