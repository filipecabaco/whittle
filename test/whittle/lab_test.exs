defmodule Whittle.LabTest do
  use ExUnit.Case, async: true
  alias Whittle.Lab

  test "JSON is tried with nothing set up" do
    assert Lab.ready?("json")
    assert Lab.check("json", ~s({"a": 1})) == :ok
    assert Lab.check("json", ~s({"a": 1}), ~s({"a": 1})) == :ok
    assert {:error, "It isn't the JSON that was asked for."} = Lab.check("json", ~s({"a": 1}), ~s({"a": 2}))
    assert {:error, "It isn't JSON."} = Lab.check("json", "nope")
  end

  test "a lab there isn't checks nothing" do
    refute Lab.ready?("react")
    assert Lab.check("react", "x") == :unready
  end

  test "the code is the longest finished block" do
    assert Lab.code("a\n```json\n{}\n```\n```\n[1, 2]\n```") == "[1, 2]\n"
    assert Lab.code("```json\n{") == nil
  end
end
