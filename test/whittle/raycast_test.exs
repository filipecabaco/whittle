defmodule Whittle.RaycastTest do
  use ExUnit.Case
  alias Whittle.Raycast

  setup do: {:ok, dir: Path.join(Whittle.TestEnv.home("raycast"), "raycast")}

  test "writes everything the extension names, and clears the old commands", %{dir: dir} do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "whittle.sh"), "")
    Raycast.write()

    manifest = dir |> Path.join("package.json") |> File.read!() |> JSON.decode!()
    for c <- manifest["commands"], do: assert(File.exists?(Path.join(dir, "#{c["name"]}.js")))
    for w <- manifest["widgets"], do: assert(File.exists?(Path.join(dir, "widgets/#{w["name"]}.js")))
    assert File.exists?(Path.join([dir, "assets", manifest["icon"]]))
    refute File.exists?(Path.join(dir, "whittle.sh"))
  end

  test "says whether what Raycast imported is this Whittle's", %{dir: dir} do
    File.rm_rf!(dir)
    assert Raycast.state() == :none
    Raycast.write()
    assert Raycast.state() == :current
    # As an older Whittle left it.
    File.write!(Path.join(dir, "assets/icon.png"), "old")
    assert Raycast.state() == :stale
    assert Enum.find(Whittle.Preflight.parts(), &(&1.id == :raycast)).next == "whittle attach raycast"
  end

  test "the link carries the folder", %{dir: dir} do
    uri = URI.parse(Raycast.link())
    assert {uri.scheme, uri.host} == {"raycast", "extensions"}
    refute uri.query =~ "+"
    assert %{"path" => ^dir} = uri.query |> URI.decode_query() |> Map.fetch!("launchContext") |> JSON.decode!()
  end
end
