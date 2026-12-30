defmodule Whittle.PictureTest do
  use ExUnit.Case, async: false

  alias Whittle.ACP.Picture
  alias Whittle.Large.Fit

  @png <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", 1440::32, 900::32>> <> String.duplicate("x", 42_000)
  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0, 4::16, 0, 0, 0xFF, 0xC0, 17::16, 8, 600::16, 800::16, 3>>

  defp picture(bytes, type \\ "image/png"), do: %{type: type, data: Base.encode64(bytes)}

  test "what's a picture in what a tool gave" do
    data = Base.encode64(@png)

    assert {:ok, %{type: "image/png", data: ^data}} =
             Picture.read(%{"type" => "image", "mimeType" => "image/png", "data" => data})

    blob = %{"type" => "resource", "resource" => %{"uri" => "shot://1", "mimeType" => "image/jpeg", "blob" => data}}
    assert {:ok, %{type: "image/jpeg"}} = Picture.read(blob)

    # One that can't be shown says why. An SVG can hold a program.
    assert {:error, "of a kind" <> _} = Picture.read(%{"type" => "image", "mimeType" => "image/svg+xml", "data" => data})
    assert {:error, "that can't be read"} = Picture.read(%{"type" => "image", "mimeType" => "image/png", "data" => "not it"})

    assert {:error, "over 10 MB"} =
             Picture.read(%{"type" => "image", "mimeType" => "image/png", "data" => String.duplicate("A", 14_000_000)})

    assert {:error, _} = Picture.read(%{"type" => "image"})
    assert Picture.read(%{"type" => "text", "text" => "hi"}) == nil
  end

  test "it says what it is" do
    assert Picture.about(picture(@png)) == "Picture, 1440×900, 42 KB"
    assert Picture.about(picture(@jpeg, "image/jpeg")) == "Picture, 800×600, 1 KB"
    assert Picture.about(picture("what's this")) == "Picture, 1 KB"
  end

  test "only the latest are shown to the model, and the others say so" do
    new = for n <- 1..9, do: Picture.message([picture("#{n}")])
    assert Picture.latest(Enum.take(new, 7)) == Enum.take(new, 7)
    {gone, kept} = new |> Picture.latest() |> Enum.split(4)
    assert kept == Enum.drop(new, 4)
    assert Enum.all?(gone, &match?([%{type: "text", text: _}], &1.content))
    assert hd(gone).content |> hd() |> Map.get(:text) =~ "left out here"
  end

  test "in a chat's turns, those left out stay out, and the turns stay as they were" do
    turn = fn n ->
      [%{role: "user", content: "look #{n}"}, Picture.message([picture("#{n}")]), %{role: "assistant", content: "ok"}]
    end

    turns = Enum.map(1..8, turn)
    left = Picture.latest_of(turns)
    assert Enum.map(left, &length/1) == List.duplicate(3, 8)
    assert Enum.drop(left, 4) == Enum.drop(turns, 4)
    refute hd(left) == hd(turns)
    # Three more, and nothing changes in what was sent already.
    assert Picture.latest_of(left ++ Enum.map(9..11, turn)) == left ++ Enum.map(9..11, turn)
  end

  test "the person's own are counted apart, so a tool's never push out what they just sent" do
    sent = fn n ->
      %{role: "user", content: [%{type: "text", text: "like this #{n}"}, %{type: "image_url", image_url: %{url: "u#{n}"}}]}
    end

    shots = for n <- 1..9, do: Picture.message([picture("#{n}")])
    assert hd(Picture.latest([sent.(1) | shots])) == sent.(1)

    left = 1..8 |> Enum.map(sent) |> Picture.latest()
    assert [%{content: [%{text: "like this 1"}, %{text: "[The pictures that came with this" <> _}]} | _] = left
    assert Enum.drop(left, 4) == Enum.map(5..8, sent)
    assert Picture.latest(left ++ Enum.map(9..11, sent)) == left ++ Enum.map(9..11, sent)

    assert [%{content: "like this 1\n\n[An image came with this" <> _}, %{content: "ok"}] =
             Picture.unseen([sent.(1), hd(shots), %{role: "assistant", content: "ok"}])
  end

  test "making room never takes what was asked for a turn that's over" do
    asked = %{role: "user", content: "ASKED NOW"}
    result = %{role: "tool", tool_call_id: "1", content: String.duplicate("word ", 4_000)}
    old = [%{role: "user", content: "before"}, %{role: "assistant", content: String.duplicate("old ", 3_000)}]
    messages = [%{role: "system", content: "s"}] ++ old ++ [asked, result, Picture.message([picture("a")])]
    {fitted, said} = Fit.fit(messages, [], 6_000, 500, keep: false)
    assert said != nil
    assert asked in fitted
  end

  test "it opens from a file only this user can read, and old ones go" do
    home = Whittle.TestEnv.home("pictures", models: [])
    me = self()
    old = Path.join(home, "shown/old.png")
    File.mkdir_p!(Path.dirname(old))
    File.write!(old, "x")
    File.touch!(old, System.os_time(:second) - 100_000)

    assert :ok =
             Picture.open(picture(@png), fn "open", [file] ->
               send(me, {:opened, file})
               {"", 0}
             end)

    assert_received {:opened, file}
    assert File.read!(file) == @png and Path.extname(file) == ".png"
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    refute File.exists?(old)
    assert {:error, "Couldn't open it: no" <> _} = Picture.open(picture(@png), fn _, _ -> {"no app\n", 1} end)
  end
end
