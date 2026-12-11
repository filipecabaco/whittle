defmodule Whittle.MCPTest do
  use ExUnit.Case, async: true
  alias Whittle.MCP

  defp send_to(method, params \\ %{}, ask \\ fn _ -> flunk("It wasn't to be asked.") end) do
    %{jsonrpc: "2.0", id: 1, method: method, params: params} |> JSON.encode!() |> MCP.handle(ask)
  end

  defp call(name, arguments, ask \\ fn _ -> flunk("It wasn't to be asked.") end),
    do: send_to("tools/call", %{name: name, arguments: arguments}, ask).result

  test "it says what it is, in a version the other end knows" do
    assert send_to("initialize", %{protocolVersion: "2025-06-18"}).result.protocolVersion == "2025-06-18"
    assert send_to("initialize", %{protocolVersion: "1999-01-01"}).result.protocolVersion == "2025-11-25"
    assert send_to("ping").result == %{}
    assert MCP.handle(~s({"jsonrpc":"2.0","method":"notifications/initialized"})) == nil
  end

  test "what isn't understood is said to be so" do
    assert MCP.handle("{nope").error.code == -32700
    assert MCP.handle("[1]").error.code == -32600
    assert MCP.handle("\n") == nil
    assert send_to("resources/list").error.code == -32601
    assert send_to("tools/call", %{name: "shell", arguments: %{}}).error.code == -32602
    assert call("small_model", %{}).isError
  end

  test "every reply is JSON" do
    for m <- ["initialize", "tools/list"], do: assert(send_to(m) |> JSON.encode!() |> JSON.decode!())
    assert call("list_models", %{}) |> JSON.encode!() |> JSON.decode!() |> get_in(["structuredContent", "groups"]) != []
  end

  test "the model that takes the least work answers" do
    ask = fn turn ->
      assert %{"model" => "timezone", "from" => "model", "ui" => false} = turn
      %{do: "show", text: "UTC 20:00"}
    end

    r = call("small_model", %{request: "what time is 12pm in san francisco in UTC"}, ask)
    assert %{isError: false, structuredContent: %{model: "timezone", needs: "none", answer: "UTC 20:00"}} = r
  end

  test "data is passed to what takes it apart, and told to the rest" do
    call("small_model", %{request: "how many", model: "jq", data: "[1]"}, fn t ->
      assert %{"data" => "[1]", "text" => "how many"} = t
      %{do: "show", text: "1"}
    end)

    call("small_model", %{request: "name and age", model: "to-json", data: "Ana, 30"}, fn t ->
      assert t["text"] == "name and age\n\nAna, 30"
      %{do: "show", text: "{}"}
    end)
  end

  test "it's told to do the rest itself" do
    assert call("small_model", %{request: "refactor the parser in lib/a.ex"}).isError
    assert call("small_model", %{request: "x", model: "nope"}).isError
    assert call("small_model", %{request: String.duplicate("a", 200_001), model: "plain"}).isError
    assert call("pick_model", %{request: "refactor the parser"}).structuredContent.needs == "large"
  end

  test "nothing that needs a yes gets one" do
    for step <- [%{do: "confirm", title: "Run this?", text: "x"}, %{do: "run", argv: ["git"]}, %{do: "pass", text: "x"}],
        do: assert(call("small_model", %{request: "x", model: "docker"}, fn _ -> step end).isError)

    # Whittle itself won't change anything, or look online, for a model.
    for {model, said} <- [
          {"docker", "delete every container"},
          {"github", "list my pull requests"},
          {"schedule", "remind me at noon to eat"}
        ] do
      line =
        JSON.encode!(%{id: 1, method: "tools/call", params: %{name: "small_model", arguments: %{request: said, model: model}}})

      assert %{result: %{isError: true}} = MCP.handle(line), "#{model}: #{said}"
    end
  end
end
