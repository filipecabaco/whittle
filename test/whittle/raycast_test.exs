defmodule Whittle.RaycastTest do
  use ExUnit.Case
  alias Whittle.Raycast

  setup do
    dir = Path.join(System.tmp_dir!(), "raycast test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)

    {:ok, dir: Path.join(dir, "raycast")}
  end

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

  test "the link carries the folder", %{dir: dir} do
    uri = URI.parse(Raycast.link())
    assert {uri.scheme, uri.host} == {"raycast", "extensions"}
    refute uri.query =~ "+"
    assert %{"path" => ^dir} = uri.query |> URI.decode_query() |> Map.fetch!("launchContext") |> JSON.decode!()
  end
end
