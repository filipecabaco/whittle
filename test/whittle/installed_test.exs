defmodule Whittle.InstalledTest do
  use ExUnit.Case, async: true
  alias Whittle.Installed

  setup do
    dir = Path.join(System.tmp_dir!(), "whittle-installed-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, noted: Path.join(dir, "version")}
  end

  test "a packed Whittle notes its version, never going back", %{noted: file} do
    Installed.note(own: "0.1.82", file: file, packed: true)
    assert File.read!(file) == "0.1.82"
    Installed.note(own: "0.1.104", file: file, packed: true)
    assert File.read!(file) == "0.1.104"
    Installed.note(own: "0.1.82", file: file, packed: true)
    assert File.read!(file) == "0.1.104"
  end

  test "one that started before a newer one was installed sees it", %{noted: file} do
    assert Installed.newer(own: "0.1.82", file: file, packed: true) == nil
    Installed.note(own: "0.1.104", file: file, packed: true)
    assert Installed.newer(own: "0.1.82", file: file, packed: true) == "0.1.104"
    assert Installed.newer(own: "0.1.104", file: file, packed: true) == nil
    assert Installed.newer(own: "0.1.105", file: file, packed: true) == nil
  end

  test "run from the source, it notes and sees nothing", %{noted: file} do
    Installed.note(own: "0.1.0", file: file, packed: false)
    refute File.exists?(file)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, "0.1.104")
    assert Installed.newer(own: "0.1.0", file: file, packed: false) == nil
  end

  test "what's noted that isn't a version is never newer, and is replaced", %{noted: file} do
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, "nonsense")
    assert Installed.newer(own: "0.1.82", file: file, packed: true) == nil
    Installed.note(own: "0.1.82", file: file, packed: true)
    assert File.read!(file) == "0.1.82"
  end
end
