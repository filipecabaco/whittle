defmodule Whittle.Shell.ScoreTest do
  use ExUnit.Case, async: true
  alias Whittle.{Models, Share, Shell}

  test "a shared model, which only says its size, is scored on what that size is made from" do
    {:ok, model} = Models.get("shell-helper")
    assert model["base"] == nil
    tests = Shell.tests()
    base = Models.base(%{"size" => "tiny"})
    assert %{model: ^base, inputs: inputs} = Shell.Score.fields(model, tests)
    assert length(inputs) == length(tests)
    assert %{model: "org/own"} = Shell.Score.fields(Map.put(model, "base", "org/own"), tests)
  end

  test "a shared model may be medium, and is asked as that" do
    {:ok, text} = Share.export("shell-helper")
    sized = fn size -> text |> JSON.decode!() |> Map.put("size", size) |> JSON.encode!() |> Share.check() end

    assert {:ok, %{"size" => "medium"} = model} = sized.("medium")
    assert Shell.Score.fields(model, []).model == Models.base(%{"size" => "medium"})
    assert {:error, "The shell-helper model should be tiny or medium."} = sized.("large")
    assert {:error, _} = sized.(4)
  end
end
