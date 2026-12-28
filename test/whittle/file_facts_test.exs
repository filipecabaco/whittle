defmodule Whittle.FileFactsTest do
  # It changes what reads a film, for the whole app, and the large model.
  use ExUnit.Case
  import ExUnit.CaptureIO
  alias Whittle.{ACP, CLI, Engine, FakeLarge, FileFacts, Router, Scan}
  alias Whittle.ACP.Attached

  setup do
    Whittle.TestEnv.home("file facts")
    on_exit(fn -> Application.put_env(:whittle, :scan, false) end)
    file = Path.join(System.tmp_dir!(), "whittle-facts-#{System.unique_integer([:positive])}")
    on_exit(fn -> for ext <- ~w(.mov .zip .txt .bin), do: File.rm(file <> ext) end)
    {:ok, at: file}
  end

  @film %{
    media: %{seconds: 136.4, size: [4096, 2268], sound: true},
    count: 2,
    pages: [%{text: "Lunch picker", hard: [], at: 17.0, picture: "QUJD"}, %{text: "", hard: [], at: 51.0, picture: "REVG"}]
  }

  defp films(film \\ @film),
    do: Application.put_env(:whittle, :scan, fn "media", _ -> "WHITTLE:" <> Base.encode64(JSON.encode!(film)) end)

  defp sees, do: Engine.store(put_in(Engine.stored(), ["large", "big", "vision"], "/m/mmproj.gguf"))

  defp run(argv) do
    me = self()
    capture_io(:stderr, fn -> send(me, {:out, CLI.command(["run" | argv])}) end)
    receive(do: ({:out, out} -> out))
  end

  test "a film is its length, its size and the words in some frames, and what wasn't seen or heard is said" do
    films()
    assert {:ok, scan} = Scan.file("media", "/a/b.mov")
    assert Scan.media_said(scan) == "a film, 02:16 long, 4096×2268, with sound"
    assert scan.frames == ["data:image/jpeg;base64,QUJD", "data:image/jpeg;base64,REVG"]
    said = Scan.said(scan)
    assert said =~ "Whittle read the words in 2 frames of it, not the rest. What's said in it wasn't heard."
    assert said =~ "[At 00:17]\nLunch picker"
    refute said =~ "00:51"

    films(%{media: %{seconds: 3725, size: nil, sound: true}, pages: [], count: 0})
    assert {:ok, scan} = Scan.file("media", "/a/b.m4a")
    assert Scan.media_said(scan) == "a sound recording, 01:02:05 long"
    assert Scan.kind("video/mp2t") == nil
    assert Scan.kind("video/quicktime") == "media"
  end

  test "what isn't text is known by how it starts, and an archive by the files in it" do
    {:ok, {_, zip}} = :zip.create(~c"a.zip", [{~c"notes/a.txt", "x"}, {~c"b.txt", "y"}], [:memory])
    assert {:ok, %{kind: "other", said: "a zip archive of 2 files, " <> _, text: text}} = FileFacts.of("a.zip", zip)
    assert text == "The files in it:\nnotes/a.txt\nb.txt"

    assert {:ok, %{said: "a SQLite database, 20 bytes", text: "[Whittle can't read" <> _}} =
             FileFacts.of("a.db", "SQLite format 3\0" <> <<1, 2, 3, 4>>)

    assert {:ok, %{kind: "other", said: "not text, 4 bytes"}} = FileFacts.of("a", <<"caf", 0xE9>>)
    assert {:ok, %{kind: "text", said: "text, 5 bytes, 2 lines", text: "é\nb\n"}} = FileFacts.of("a", "é\nb\n")
    assert {:ok, %{said: "empty", text: ""}} = FileFacts.of("a", "")
  end

  test "with no large model, nothing's sent to one" do
    films()
    {:ok, film} = FileFacts.of("a.bin", <<0, 1>>)
    assert FileFacts.larger(film, nil) == nil
  end

  describe "with a large model" do
    setup do
      FakeLarge.start()
      :ok
    end

    test "a film goes to it at once, with what's known of it, and its frames if it sees", %{at: file} do
      films()
      File.write!(file <> ".mov", <<0, 0, 0, 20, "ftypqt  ">>)
      argv = ["--json", "--file", file <> ".mov", "--", "what is this about?"]

      assert {:ok, json} = run(argv)
      assert %{"model" => "large", "answer" => _} = JSON.decode!(json)
      assert_received {:large, %{"messages" => [_, %{"content" => words}]}}
      assert words =~ "what is this about?\n\n#{file}.mov (a film, 02:16 long, 4096×2268, with sound, 12 bytes):"
      assert words =~ "Lunch picker"

      sees()
      assert {:ok, _} = run(argv)
      assert_received {:large, %{"messages" => [_, %{"content" => [%{"text" => _}, one, two]}]}}
      assert one["image_url"]["url"] == "data:image/jpeg;base64,QUJD"
      assert two["image_url"]["url"] == "data:image/jpeg;base64,REVG"

      # --why says the same, and asks nobody.
      assert {:ok, json} = run(["--why" | argv])
      assert %{"model" => nil, "needs" => "large", "why" => why} = JSON.decode!(json)
      assert why =~ "is a film"
      refute_received {:large, _}
    end

    test "bytes nobody can read don't reach a small model, nor cost more than a look", %{at: file} do
      File.write!(file <> ".bin", :binary.copy(<<0xFF, 0xD8, 0, 1>>, 5_000_000))
      {us, {:ok, _}} = :timer.tc(fn -> run(["--json", "--file", file <> ".bin", "--", "what is this about?"]) end)
      assert_received {:large, %{"messages" => [_, %{"content" => words}]}}
      assert words =~ "(not text, 20.0 MB):\n```\n[Whittle can't read what's in it.]"
      assert us < 5_000_000
    end

    test "text goes to it only when it's more than the small model reads" do
      {:ok, short} = FileFacts.of("a.txt", "hello")
      {:ok, long} = FileFacts.of("a.txt", String.duplicate("hello there. ", 100_000))
      assert FileFacts.larger(short, "triage") == nil
      assert FileFacts.larger(long, "triage") =~ "longer than a small model reads: text, 1.3 MB, 1 line."
      # One that writes it again takes it in parts, and a file with no small model picked goes on as before.
      assert FileFacts.larger(long, "plain") == nil
      assert FileFacts.larger(long, nil) == nil
    end

    test "linked in a chat, what's known goes along, and its frames only to a model that sees" do
      films()
      {:ok, scan} = Scan.file("media", "/w/a.mov")
      facts = FileFacts.scanned("a.mov", "media", nil, scan)
      link = %{"type" => "resource_link", "uri" => "file:///w/a.mov"}
      {words, files} = ACP.prompt([link, %{"type" => "text", "text" => "what is this"}])
      message = ACP.message(words, files)
      attached = %{links: ["file:///w/a.mov"], given: %{}}

      work = %{
        prompt: [link],
        message: message,
        attached: attached,
        escalate: {:large, %{message: message, images: [], model: nil}}
      }

      filled = Attached.fill(work, self(), fn _ -> facts end)
      assert filled.facts == %{"a.mov" => facts}
      assert {:large, %{message: told, images: []}} = filled.escalate
      assert told =~ "[This is a film, 02:16 long"

      sees()
      assert %{escalate: {:large, %{images: [_, _]}}} = Attached.fill(work, self(), fn _ -> facts end)
    end
  end

  test "a request is routed by the file's name, not by what's known of it" do
    assert Router.text("count them", "users.json (text, 3 KB, 2 lines) contains: [1]") == "count them users.json"
  end

  # Only on a Mac: what macOS really says of a recording made here.
  @tag :macos
  test "macOS reads a recording from its file, and says what isn't one", %{at: file} do
    Application.put_env(:whittle, :scan, true)
    # A second of silence, as WAV.
    data = :binary.copy(<<0, 0>>, 8000)
    header = <<"RIFF", 36 + byte_size(data)::little-32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16, 8000::little-32>>
    wav = file <> ".wav"
    on_exit(fn -> File.rm(wav) end)
    File.write!(wav, [header, <<16000::little-32, 2::little-16, 16::little-16, "data", byte_size(data)::little-32>>, data])
    assert {:ok, %{kind: "media", said: "a sound recording, 00:01 long, 16 KB"}} = FileFacts.read(wav, wav)

    File.write!(wav, "hello")
    assert {:error, "it isn't a film or a recording macOS can open"} = FileFacts.read(wav, wav)
    assert {:error, :unread} = FileFacts.read(wav <> ".mov", "gone.mov")
  end
end
