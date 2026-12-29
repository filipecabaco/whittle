defmodule Whittle.Shell.ScoreTest do
  use ExUnit.Case, async: true
  alias Whittle.{Models, Shell}

  test "a shared model, which only says its size, is scored on what that size is made from" do
    {:ok, model} = Models.get("shell-helper")
    assert model["base"] == nil
    tests = Shell.tests()
    base = Models.base(%{"size" => "tiny"})
    assert %{model: ^base, inputs: inputs} = Shell.Score.fields(model, tests)
    assert length(inputs) == length(tests)
    assert %{model: "org/own"} = Shell.Score.fields(Map.put(model, "base", "org/own"), tests)
  end
end
