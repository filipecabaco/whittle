defmodule Whittle.ScreenTest do
  use ExUnit.Case
  alias Whittle.Screen

  setup do
    dir = Path.join(System.tmp_dir!(), "screen test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)
  end

  @prs %{
    "name" => "prs",
    "run" => ["gh", "pr", "list", "--json", "number,title,isDraft,updatedAt,url"],
    "rows" => ["pr"],
    "key" => ["number"]
  }
  @kit %{
    "name" => "x",
    "commands" => [
      @prs,
      %{"name" => "my-view", "target" => "pr"},
      %{"name" => "stop", "target" => "pr", "change" => true},
      %{"name" => "scale", "target" => "pr", "count" => true}
    ]
  }
  @out ~s([{"isDraft":true,"number":7,"title":"One","updatedAt":"2026-01-01T10:00:00Z","url":"https://github.com/a/b/pull/7"},{"isDraft":false,"number":8,"title":"Two","updatedAt":"2026-01-02T10:00:00Z","url":"javascript:x"}])

  defp view(command, out, line), do: Screen.view(%{kit: @kit, command: command}, out, fn _, _ -> Screen.read(line) end)

  test "the model places fields, and the values are the command's" do
    view = view(@prs, @out, "title=number subtitle=number tag=isDraft date=updatedAt group=number")
    assert [one, two] = view.rows

    assert %{
             title: "One",
             subtitle: "7",
             tag: "Draft",
             date: "2026-01-01T10:00:00Z",
             group: nil,
             target: "7",
             url: "https://" <> _
           } = one

    assert %{title: "Two", tag: nil, url: nil} = two
    assert ["Updated at", "2026-01-01T10:00:00Z"] in one.fields
    assert [%{command: "my-view", change: false}, %{command: "stop", change: true}] = view.actions
  end

  test "nonsense from the model still gives a screen" do
    for line <- ["", "hello", "title=made up subtitle=title", "date=title tag=url group=isDraft"] do
      assert [%{title: "One"}, %{title: "Two"}] = view(@prs, @out, line).rows
      File.rm(Path.join(Whittle.Models.home(), "screens.json"))
    end
  end

  test "the model is asked once for each sort of answer" do
    plan = %{kit: @kit, command: @prs}
    Screen.view(plan, @out, fn _, _ -> %{"title" => "title", "tag" => "number"} end)
    assert [%{tag: "7"} | _] = Screen.view(plan, @out, fn _, _ -> flunk("asked again") end).rows
  end

  test "reads columns, even with gaps" do
    out = "NAMES       STATUS          PORTS\napi         Up 2 hours      \nweb-1       Exited (1)      80/tcp, 81/tcp"

    assert {["NAMES", "STATUS", "PORTS"],
            [%{"NAMES" => "api", "PORTS" => ""}, %{"STATUS" => "Exited (1)", "PORTS" => "80/tcp, 81/tcp"}]} =
             Screen.table(%{"run" => []}, out)
  end

  test "prose stays prose" do
    for out <- ["Running", "## main\n M lib/a.ex", "Volume is fine\nAll good", "[]", "[not json"],
        do: assert(Screen.table(%{"run" => ["x"]}, out) == nil)

    assert Screen.table(%{"read" => ["battery"]}, "Nothing to show.") == nil
  end

  test "readings and tabs" do
    assert {_, [%{"name" => "Battery", "value" => "81%"}]} = Screen.table(%{"read" => ["battery"]}, "Battery: 81%")
    assert {["a", "b"], [%{"a" => "1", "b" => "2"}]} = Screen.table(%{"columns" => ["a", "b"]}, "1\t2")
    assert Screen.table(%{"columns" => ["a", "b"]}, "1\t2\tx") == nil
    assert Screen.text(%{"run" => [], "columns" => ["a", "b"]}, "1\t2") == "A  B\n1  2"
    assert Screen.text(%{"run" => []}, "[]") == "Nothing to show."
  end
end
