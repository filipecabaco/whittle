defmodule Whittle.ScanTest do
  # It changes what reads a picture, for the whole app.
  use ExUnit.Case
  alias Whittle.{ACP, Scan}
  alias Whittle.ACP.{Answer, Attached}

  setup do
    Whittle.TestEnv.home("scan")
    on_exit(fn -> Application.put_env(:whittle, :scan, false) end)
  end

  # What scan.js prints, for pages of `{text, hard}`.
  defp printed(pages, count \\ nil) do
    pages = for {text, hard} <- pages, do: %{text: text, hard: hard, scanned: true}
    "WHITTLE:" <> Base.encode64(JSON.encode!(%{pages: pages, count: count || length(pages)}))
  end

  defp reads(pages), do: Application.put_env(:whittle, :scan, fn _, _ -> printed(pages) end)
  defp image(bytes \\ "a picture"), do: %{"type" => "image", "mimeType" => "image/png", "data" => Base.encode64(bytes)}
  defp text(words), do: %{"type" => "text", "text" => words}

  defp said do
    receive do
      {:update, _, %{content: %{text: text}}} -> text
    after
      0 -> nil
    end
  end

  test "which files, by their ending or type" do
    assert Scan.kind("file:///a/Bill.PDF") == "pdf"
    assert Scan.kind("application/pdf") == "pdf"
    assert Scan.kind("/a/b.heic") == "image"
    assert Scan.kind("image/jpeg") == "image"
    for other <- ["image/svg+xml", "/a/b.svg", "/a/pdf", "/a/b.pdf.txt", "text/plain", nil], do: assert(Scan.kind(other) == nil)
  end

  test "whether only the words are asked for" do
    for yes <- [
          "what does this say?",
          "What does this screenshot say",
          "read this",
          "copy the text",
          "please extract all the text from this image",
          "can you transcribe this for me",
          "what's written here?",
          "OCR"
        ],
        do: assert(Scan.only_words?(yes), yes)

    for no <- [
          "extract the text and translate it",
          "does this look right?",
          "what's wrong with this",
          "read this and tell me who's late",
          "what does this error mean",
          "what is this",
          ""
        ],
        do: refute(Scan.only_words?(no), no)
  end

  test "what was printed is read, however a terminal wrapped it" do
    wrapped = "noise\r\n" <> String.replace(printed([{"Total 318.40 €", []}]), ~r/(.{70})/, "\\1\r\n") <> "\r\n"
    assert {:ok, %{text: "Total 318.40 €", hard: [], pages: 1} = scan} = Scan.parse(wrapped)
    assert Scan.clear?(scan)

    assert {:ok, scan} = Scan.parse(printed([{"one", []}, {"tvvo", ["tvvo"]}], 9))
    refute Scan.clear?(scan)
    assert Scan.said(scan) =~ "[Page 2]\ntvvo"
    assert Scan.said(scan) =~ "Only the first 2 of 9 pages were read."
    assert Scan.said(scan) =~ ~s(wasn't sure of 1 of the lines, such as "tvvo")

    assert {:ok, none} = Scan.parse(printed([{"", []}]))
    refute Scan.clear?(none)
    assert Scan.said(none) =~ "No text was found"

    assert {:error, "it needs a password"} = Scan.parse("WHITTLE:" <> Base.encode64(~s({"error":"locked"})))
    assert {:error, _} = Scan.parse("osascript: no such file")
    assert {:error, _} = Scan.bytes("pdf", "")
  end

  test "an embedded PDF or picture is given as its words, and what can't be read says why" do
    pdf = %{"type" => "resource", "resource" => %{"uri" => "file:///w/bill.pdf", "blob" => Base.encode64("pdf")}}

    png = %{
      "type" => "resource",
      "resource" => %{"uri" => "file:///w/a", "mimeType" => "image/png", "blob" => Base.encode64("png")}
    }

    zip = %{"type" => "resource", "resource" => %{"uri" => "file:///w/a.zip", "blob" => Base.encode64("zip")}}
    prompt = [pdf, png, zip, text("what do I owe")]
    {words, files} = ACP.prompt(prompt)
    message = ACP.message(words, files)
    assert Attached.reader(prompt, %{}) == nil

    Application.put_env(:whittle, :scan, fn
      "pdf", "pdf" -> printed([{"Total 318.40", []}])
      "image", "png" -> "WHITTLE:" <> Base.encode64(~s({"error":"picture"}))
    end)

    attached = Attached.reader(prompt, %{})
    filled = Attached.fill(%{prompt: prompt, message: message, attached: attached}, self(), fn _ -> nil end)
    assert filled.message =~ "Attached file:///w/bill.pdf:\n```\nTotal 318.40\n```"
    assert filled.message =~ "Attached file:///w/a:\n```\n[Whittle couldn't read it: it isn't a picture macOS can open.]\n```"
    assert filled.message =~ "Attached file:///w/a.zip, which isn't text, so it wasn't read."
    assert [%{"resource" => %{"text" => "Total 318.40"} = r}, _, ^zip, _] = filled.prompt
    refute is_map_key(r, "blob")
  end

  describe "a picture" do
    setup do
      Whittle.FakeLarge.start()
      :ok
    end

    defp sees do
      stored = Whittle.Engine.stored()
      Whittle.Engine.store(put_in(stored, ["large", "big", "vision"], "/m/mmproj.gguf"))
    end

    defp words(work \\ %{}) do
      url = "data:image/png;base64," <> Base.encode64("a picture")
      test = self()
      Answer.words(Map.merge(%{images: [url], message: "read this"}, work), self(), fn _, _ -> send(test, :looked) end)
    end

    test "goes by what's asked of it" do
      s = %{sort: fn _ -> "timezone" end}
      reads([{"hello", []}])
      assert {:words, "what does this say", nil} = ACP.route([image(), text("what does this say")], s)
      assert {:large, _, nil} = ACP.route([image(), text("does this look right")], s)
      assert {:large, _, nil} = ACP.route([image(), text("/large what does this say")], s)
      assert {:small, _, _} = ACP.route([text("what does this say")], %{s | sort: fn _ -> "timezone" end})
    end

    test "is read by macOS alone when it's sure, even if a large model sees" do
      sees()
      reads([{"Battery 94%", []}])
      words()
      assert said() == "Battery 94%"
      refute_received :looked
    end

    test "macOS isn't sure of goes to a model that sees, or is given with what it wasn't sure of" do
      reads([{"U widers", ["U widers"]}])
      words()
      assert said() =~ ~s(U widers\n\n[macOS wasn't sure of 1 of the lines, such as "U widers".])
      refute_received :looked

      sees()
      words()
      assert_received :looked
      assert said() == nil
    end

    test "is told in words to a large model that can't see" do
      reads([{"Battery 94%", []}])
      Answer.large(%{message: "is this fine", images: ["data:image/png;base64," <> Base.encode64("x")]}, self())

      assert_received {:large,
                       %{"messages" => [_, %{"content" => "is this fine\n\n[These are only the words in a picture" <> rest}]}}

      assert rest =~ "Battery 94%"
    end
  end

  # Only on a Mac: what macOS really reads, from a PDF made here.
  if File.exists?("/usr/bin/osascript") do
    @pdf """
    %PDF-1.4
    1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
    2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
    3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 200]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>endobj
    4 0 obj<</Length 63>>stream
    BT /F1 24 Tf 40 100 Td (Total due 318.40 EUR by Friday) Tj ET
    endstream endobj
    5 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>endobj
    trailer<</Root 1 0 R>>
    """

    test "macOS reads a PDF, and says what isn't one" do
      Application.put_env(:whittle, :scan, true)
      assert {:ok, %{text: "Total due 318.40 EUR by Friday", pages: 1, scanned: false}} = Scan.bytes("pdf", @pdf)
      assert {:error, "it isn't a PDF macOS can open"} = Scan.bytes("pdf", "hello")
      assert {:error, "it isn't a picture macOS can open"} = Scan.bytes("image", "hello")
    end
  end
end
