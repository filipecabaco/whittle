defmodule Whittle.AppTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Models}

  setup do
    Whittle.TestEnv.home("app")
    :ok
  end

  defp json(argv) do
    assert {:ok, out} = CLI.command(argv)
    JSON.decode!(out)
  end

  test "the commands apps read each give JSON with what they promise" do
    assert %{"version" => _, "sections" => [%{"items" => [%{"name" => _, "ok" => _} | _]} | _], "loaded" => _} =
             json(["check", "--json"])

    assert %{"rows" => rows, "orchestrator" => %{"on" => _}} = json(["settings", "--rows", "--json"])
    assert %{"kind" => "toggle", "about" => _, "on" => on} = Enum.find(rows, &(&1["key"] == "orchestrator"))
    assert is_boolean(on)
    assert %{"options" => [_, %{"value" => "url"}]} = Enum.find(rows, &(&1["key"] == "websearch"))

    assert %{"name" => "timezone", "needs" => _, "group" => group, "example" => <<_, _::binary>>} =
             Enum.find(json(["list", "--json"]), &(&1["name"] == "timezone"))

    assert is_binary(group)
    assert Enum.all?(json(["list", "--json"]), &is_boolean(&1["removable"]))
    assert [%{"added" => true} | _] = json(["search", "--json", "timezone"])
    assert %{"models" => _, "recipes" => _, "efforts" => ["none" | _]} = json(["large", "--json"])
    assert %{"rules" => []} = json(["rules", "--json"])
    assert %{"memories" => []} = json(["memory", "--json"])
    assert %{"memories" => []} = json(["memory", "search", "--json", "anything"])
  end

  test "add --json only shows, and --agree adds exactly what was shown" do
    capture_io(fn -> assert {:ok, _} = CLI.command(["remove", "jq"]) end)
    preview = json(["add", "jq", "--json"])
    assert %{"name" => "jq", "about" => about, "question" => question, "lab" => false, "added" => false} = preview
    assert about =~ "jq" and question =~ "Add jq?"
    assert {:error, _} = Models.find("jq")

    assert {:error, "jq has changed since you read it" <> _} = CLI.command(["add", "jq", "--agree", "0000"])
    assert {:error, _} = Models.find("jq")

    assert {:ok, "Added jq." <> _} = CLI.command(["add", "jq", "--agree", preview["agree"]])
    assert {:ok, _} = Models.find("jq")
  end
end
