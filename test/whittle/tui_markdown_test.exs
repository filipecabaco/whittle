defmodule Whittle.TUIMarkdownTest do
  use ExUnit.Case, async: true
  alias Whittle.TUI.{Draw, Markdown, State}

  defp drawn(text, w \\ 60), do: text |> Markdown.lines(w) |> Enum.map_join("\n", &(&1 |> words() |> String.trim_trailing()))
  defp words(line), do: Enum.map_join(line, &elem(&1, 0))
  defp toned(text, tone), do: for(l <- Markdown.lines(text, 60), {t, ^tone} <- l, into: "", do: t)

  test "words are bold, italic or both, and code keeps its marks" do
    text = "Some *italic*, **bold**, ***both*** and `inline **code**`, ~~gone~~"
    assert drawn(text, 90) == "Some italic, bold, both and `inline **code**`, ~~gone~~"
    assert toned(text, :italic) == "italic" and toned(text, :bold) == "bold" and toned(text, :bold_italic) == "both"
    assert toned("# One\n\nTwo\n===", :bold) == "OneTwo"
    # What isn't Markdown isn't taken for it.
    for t <- ["2 * 3 * 4 and snake_case_name", "Last **unclosed", "a\nb"], do: assert(drawn(t) == t)
    assert Draw.style(:bold_italic) == %{bold: true, italic: true}
  end

  test "a link says where it goes, once, and a picture where it is" do
    assert drawn("[here](https://a.b/c) and https://a.b and www.a.b") == "here (https://a.b/c) and https://a.b and www.a.b"
    assert drawn("[https://good.example](https://bad.example)") =~ "(https://bad.example)"
    assert drawn("![a cat](cat.png)") == "▣ a cat (cat.png)"
  end

  test "lists, tasks and quotes line up under their marks" do
    assert drawn("- one\n- two\n  - in\n    more\n\n3) three\n4) four") == "- one\n- two\n  - in\n    more\n\n3) three\n4) four"
    assert drawn("- [x] done\n- [ ] to do") == "✓ done\n○ to do"
    assert drawn("> a\n>\n> b") == "│ a\n│\n│ b"
    assert drawn("- one two three four five", 16) == "- one two three\n  four five"
  end

  test "code is as it's written, in any fence, and cut only where the line ends" do
    for fence <- ["```", "~~~"], do: assert(drawn("#{fence}sh\na  *b*\n# c\n#{fence}") == "  sh\n  a  *b*\n  # c")
    assert drawn("```\n" <> String.duplicate("x", 30), 22) == "  #{String.duplicate("x", 20)}\n  #{String.duplicate("x", 10)}"
  end

  test "a table lines up, its cells wrap when it's too wide, and with no room at all each row is a list" do
    table = "| Name | Size |\n|---|--:|\n| tiny | 1.7 GB |\n| **medium** | 3 GB |"
    assert drawn(table) == "Name   │   Size\n───────┼───────\ntiny   │ 1.7 GB\nmedium │   3 GB"
    long = "| A | B |\n|---|---|\n| one | #{String.duplicate("word ", 20)}|"
    assert length(Markdown.lines(long, 30)) > 4
    assert long |> drawn(30) |> String.split("word") |> length() == 21
    assert drawn("| A | B | C | D | E |\n|-|-|-|-|-|\n| first | second | third | fourth | fifth |", 20) =~ "A: first\nB: second"
  end

  test "what Markdown leaves out still shows" do
    assert drawn("See [it][1].\n\n[1]: https://a.b") == "See it (https://a.b).\n\n[1]: https://a.b"
    # Cells past the last head, and what's named in a quote, would go.
    assert drawn("| a | b |\n|---|---|\n| 1 | 2 | three |") == "| a | b |\n|---|---|\n| 1 | 2 | three |"
    assert drawn("> x\n>\n> [y]: http://z.z") == "> x\n>\n> [y]: http://z.z"
    assert drawn("- | a |\n  |---|\n  | 1 | two |") =~ "two"
    assert drawn("[a](http://u.u 'the title')") == "a (http://u.u, the title)"
    assert drawn("a <!-- hidden --> b\n\n<div>\nx\n</div>") == "a <!-- hidden --> b\n\n<div>\nx\n</div>"
  end

  test "nothing in it reaches the terminal as a code of its own" do
    for t <- ["\e[31mred", "&#27;[31mred", "[a](x&#27;]0;b)", "`\e]0;t\a`", "```a&#27;[2J\nb\n```", "caf" <> <<0xC3>>],
        do: refute(drawn(t) =~ ~r/[\x00-\x09\x0B-\x1F\x7F]/)
  end

  test "whatever's written, each line fits and no word is lost" do
    :rand.seed(:exsss, {1, 2, 3})

    bits = [
      "*",
      "**",
      "_",
      "`",
      "```",
      "~~~",
      "|",
      "|-|-|",
      "| a | b |\n|-|-|\n| c ",
      "\n",
      "\n\n",
      "    ",
      "- ",
      "1. ",
      "> ",
      "# ",
      "[",
      "](",
      ")",
      "<",
      ">",
      "\\",
      "---",
      "漢字",
      " "
    ]

    for i <- 1..1500 do
      parts = for n <- 1..:rand.uniform(30), do: if(:rand.uniform(3) == 1, do: " w#{n}x ", else: Enum.random(bits))
      text = Enum.join(parts)
      w = Enum.random([14, 30, 80])
      lines = Markdown.lines(text, w)
      for l <- lines, do: assert(Draw.width(words(l)) <= w, "#{i}, too wide at #{w}: #{inspect(text)}")
      said = lines |> Enum.map_join(&words/1) |> String.replace(~r/[^\w]/u, "")
      for " w" <> _ = p <- parts, do: assert(said =~ String.trim(p), "#{i}, lost #{p}: #{inspect(text)}")
    end
  end

  test "what a chat asks about shows every character, however it would be formatted" do
    ask = fn text ->
      found = %{here: "/w", kept: [], projects: [], large: ["big"], default: "big", efforts: [], small: true}
      {s, _} = State.got(%State{screen: :chat, size: {120, 40}}, {:chats, found})

      a = %{
        id: "a",
        call: %{"title" => "Run it", "content" => [%{"content" => %{"type" => "text", "text" => text}}]},
        options: []
      }

      s = put_in(s.chat.open[:new].asks, [a])
      Draw.frame(s, {120, 40}).rows |> Draw.screen_lines() |> Enum.map_join("\n", &words/1)
    end

    shown = ask.("```sh\nrm **/*.txt \\*  # [ok](http://x) &amp;\n```\n\nIt's given KEY, from your Keychain.")
    assert shown =~ "rm **/*.txt \\*  # [ok](http://x) &amp;" and shown =~ "It's given KEY"
    refute shown =~ "```"
    # A fence in the command doesn't end it, so nothing after it passes for Whittle's words.
    assert ask.("```sh\necho a\n```\n**safe**\n```") =~ ~r/  ```.*\n.*  \*\*safe\*\*/
    assert ask.("POST https://a.b/__x__?q=**") =~ "POST https://a.b/__x__?q=**"
  end
end
