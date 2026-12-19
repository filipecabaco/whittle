defmodule Whittle.WriterTest do
  use ExUnit.Case, async: true
  alias Whittle.Writer

  @notes [
    %{"title" => "Clean up an interval", "words" => "timer, useEffect", "text" => "Return a function that clears it."},
    %{"title" => "Keys for lists", "words" => "map, key, list", "text" => "Give each one a stable key."},
    %{"title" => "Portals", "words" => "modal, dialog", "text" => "createPortal puts it elsewhere."}
  ]
  @model %{"name" => "x", "base" => "b", "instructions" => "Write React.", "dir" => "/nowhere"}

  test "only the notes that suit are given" do
    assert [%{"title" => "Clean up an interval"} | _] = Writer.suited(@notes, "a timer that ticks in useEffect")
    assert [%{"title" => "Portals"} | _] = Writer.suited(@notes, "a modal dialog")
    assert Writer.suited(@notes, "qqqq zzzz") == []
    assert length(Writer.suited(List.duplicate(hd(@notes), 2) ++ @notes ++ @notes, "timer list modal")) <= 4
  end

  test "a skill with one note gives it when it suits, and not when it doesn't" do
    one = [hd(@notes)]
    assert Writer.suited(one, "a timer that ticks in useEffect") == one
    assert Writer.suited(one, "qqqq zzzz") == []
  end

  test "what the model's asked" do
    asked = Writer.fields(@model, "show a list", @notes)
    assert asked.instructions =~ "stable key"
    assert asked.inputs == ["show a list"]
    assert asked.most > 1000
    assert Writer.fields(@model, "show a list", []).instructions == "Write React."
  end

  test "one without notes is fine" do
    assert Writer.notes(@model) == []
  end
end
