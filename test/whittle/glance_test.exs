defmodule Whittle.GlanceTest do
  use ExUnit.Case
  alias Whittle.{Glance, Screen, Share, Widgets}

  setup do
    dir = Path.join(System.tmp_dir!(), "glance test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)
    {:ok, [model]} = Share.fetch(Path.join(File.cwd!(), "models/github/model.json"))
    Share.add(model)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)
  end

  defp made(request, command, out),
    do: Glance.make(request, model: "github", pick: fn _, _ -> command end, run: fn _, _ -> {out, 0} end)

  test "counts" do
    {:ok, widget, "Open pull requests by you"} = made("number of PRs that are open", "prs", "30\n")

    assert {:ok, %{items: [%{value: "30", title: "Open pull requests by you"}], template: "stats"}} =
             Glance.draw(widget, 1, 1000, run: fn _, _ -> {"30\n", 0} end)

    assert {:error, _} = Glance.draw(widget, 2, 1000, run: fn _, _ -> {"oops", 0} end)
  end

  test "lists" do
    File.mkdir_p!(Whittle.Models.home())
    widget = %{"request" => "x", "model" => "docker", "command" => "all", "target" => nil, "repo" => nil, "count" => false}
    assert {:ok, %{template: "list", items: []}} = Glance.draw(widget, 1, 0, run: fn _, _ -> {"NAMES   STATUS   IMAGE", 0} end)
    assert Screen.count(%{"run" => []}, "NAMES   STATUS   IMAGE") == 0
    assert Screen.count(%{"run" => []}, "Running") == nil
  end

  test "GitHub is asked once every few minutes, and after an error once a minute" do
    {:ok, widget, _} = made("how many prs are open", "prs", "2")
    asked = fn out, code -> [run: fn _, _ -> {out, code} end] end
    never = [run: fn _, _ -> flunk("asked too soon") end]
    assert {:ok, _} = Glance.draw(widget, 1, 1000, asked.("2", 0))
    assert {:ok, %{"items" => [%{"value" => "2"}]}} = Glance.draw(widget, 1, 1200, never)
    assert {:ok, %{items: [%{value: "3"}]}} = Glance.draw(widget, 1, 1301, asked.("3", 0))
    assert {:error, _} = Glance.draw(widget, 1, 1700, asked.("offline", 1))
    assert {:error, _} = Glance.draw(widget, 1, 1730, never)
  end

  test "a widget never changes anything" do
    run = fn _, _ -> flunk("ran") end

    for {model, command} <- [{"docker", "stop"}, {"docker", "open"}, {"mac", "volume"}, {"mac", "mute"}, {"github", "rerun"}] do
      assert Glance.make("volume 20", model: model, pick: fn _, _ -> command end, run: run) in [
               :none,
               {:error, "A widget only shows things. It can't change them."}
             ]

      widget = %{
        "request" => "volume 20",
        "model" => model,
        "command" => command,
        "target" => nil,
        "repo" => nil,
        "count" => false
      }

      assert {:error, _} = Glance.draw(widget, 1, 0, run: run)
    end
  end

  test "readings still come first for this Mac" do
    assert {:ok, 1, ["battery", "disk"]} = Widgets.make("battery and disk")
  end
end
