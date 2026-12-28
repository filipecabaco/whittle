defmodule Whittle.AutoTest do
  use ExUnit.Case, async: false

  alias Whittle.Auto

  setup do
    Whittle.TestEnv.home("auto", models: [])
    :ok
  end

  defp plan(more), do: Map.merge(%{command: %{"name" => "start", "about" => "start it"}, kit: %{"name" => "docker"}}, more)

  test "it's on until it's turned off, and stays as it was set" do
    File.rm!(Path.join(Whittle.Models.home(), "auto.json"))
    assert Auto.on?()
    assert {:ok, "Auto mode is on" <> _} = Auto.set(true)
    assert Auto.on?() and Whittle.Settings.all().auto
    assert {:ok, "Auto mode is off" <> _} = Auto.set(false)
    refute Auto.on?()
  end

  test "a small model's change goes ahead only when it's on and loses nothing" do
    start = plan(%{argv: ["docker", "start", "web"]})
    refute Auto.goes?(start)
    Auto.set(true)
    assert Auto.goes?(start)
    refute Auto.goes?(plan(%{argv: ["docker", "rm", "web"]}))
    refute Auto.goes?(plan(%{argv: ["curl", "-X", "DELETE", "https://example.com/1"], web: true}))
    assert Auto.goes?(plan(%{action: {:volume, 20}}))
    refute Auto.goes?(plan(%{own: Whittle.Jobs, data: %{}, command: %{"name" => "cancel"}}))
    refute Auto.goes?(plan(%{}))
  end

  test "a tool from elsewhere goes ahead only if it says it's safe, and what isn't known asks" do
    tool = %{do: {:mcp, %{}, "x", %{}}, ask: "x"}
    assert Auto.why(tool, "/") =~ "doesn't say"
    assert Auto.why(Map.put(tool, :safe, nil), "/") =~ "doesn't say"
    assert Auto.why(Map.put(tool, :safe, false), "/") =~ "may delete or overwrite"
    refute Auto.why(Map.put(tool, :safe, true), "/")
    assert Auto.why(%{do: {:memory, "memory_forget", %{}}, ask: "memory_forget"}, "/")
    assert Auto.why(%{do: {:new, 1}, ask: "new"}, "/")
    refute Auto.why(%{do: {:exec, 1, 2}, ask: "web_search"}, "/")
  end
end
