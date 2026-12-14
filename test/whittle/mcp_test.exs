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

  test "calculate works a sum out with bc, and turns down anything else before it runs" do
    assert %{isError: true, content: [%{text: "Whittle doesn't know" <> _}]} = call("calculate", %{expression: "read()"})
    assert %{isError: true} = call("calculate", %{})
    assert send_to("tools/list").result.tools |> Enum.any?(&(&1.name == "calculate" and &1.annotations.readOnlyHint))
    assert MCP.instructions() =~ "calculate works the sum out exactly"
  end

  @tag :macos
  test "calculate gives the exact answer" do
    assert %{isError: false, structuredContent: %{exact: "391", rounded: "391"}} = call("calculate", %{expression: "17*23"})
  end

  test "the model that takes the least work answers" do
    ask = fn {"what time is 12pm in san francisco in UTC", "timezone", nil} -> {:ok, "UTC 20:00"} end

    r = call("small_model", %{request: "what time is 12pm in san francisco in UTC"}, ask)
    assert %{isError: false, structuredContent: %{model: "timezone", needs: "none", answer: "UTC 20:00"}} = r
  end

  test "data is passed to what takes it apart, and told to the rest" do
    call("small_model", %{request: "how many", model: "jq", data: "[1]"}, fn {"how many", "jq", "[1]"} -> {:ok, "1"} end)

    call("small_model", %{request: "name and age", model: "to-json", data: "Ana, 30"}, fn {"name and age\n\nAna, 30", _, nil} ->
      {:ok, "{}"}
    end)
  end

  test "it's told to do the rest itself" do
    assert call("small_model", %{request: "refactor the parser in lib/a.ex"}).isError
    assert call("small_model", %{request: "x", model: "nope"}).isError
    assert call("small_model", %{request: String.duplicate("a", 200_001), model: "plain"}).isError
    assert call("pick_model", %{request: "refactor the parser"}).structuredContent.needs == "large"
  end

  test "nothing that needs a yes gets one" do
    assert %{isError: true, content: [%{text: "no"}]} =
             call("small_model", %{request: "x", model: "docker"}, fn _ -> {:error, "no"} end)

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

  test "each small model that can answer here has a tool of its own, led by what it's for" do
    tools = send_to("tools/list").result.tools
    names = Enum.map(tools, & &1.name)

    for name <- ~w(timezone mac docker jq leak-guard plain to-json namer), do: assert(name in names, name)
    # It always fetches, only Whittle asks them, or it's off until the person says.
    for name <- ~w(curl screen-maker widget-maker web_fetch), do: refute(name in names, name)
    assert ~w(small_model local_agent pick_model list_models) -- names == []

    timezone = Enum.find(tools, &(&1.name == "timezone"))
    assert timezone.description =~ ~r/\AThe time now, here or somewhere else.*e\.g\. "what time is it in tokyo"/
    assert timezone.annotations.readOnlyHint
    refute Map.has_key?(timezone.inputSchema.properties, :data)

    jq = Enum.find(tools, &(&1.name == "jq"))
    assert jq.inputSchema.required == ["request", "data"]
    assert jq.description =~ ~r/\APicks things out of JSON/

    for t <- tools, do: assert(t.name =~ ~r/\A[A-Za-z0-9_-]{1,64}\z/, t.name)
  end

  test "a model's own tool asks that model, and every answer says which model gave it and how long it took" do
    r =
      call("timezone", %{request: "current time in Helsinki"}, fn {"current time in Helsinki", "timezone", nil} ->
        {:ok, "14:02"}
      end)

    assert %{isError: false, structuredContent: %{model: "timezone", ms: ms, answer: "14:02"}} = r
    assert is_integer(ms)
    assert [%{text: text}] = r.content
    assert text =~ ~r/\A14:02\n\n\(timezone, on this Mac, \d+ ms\)\z/

    assert call("jq", %{request: "how many", data: "[1]"}, fn {"how many", "jq", "[1]"} -> {:ok, "1"} end).structuredContent.model ==
             "jq"

    assert call("small_model", %{request: "x", model: "plain"}, fn _ -> {:ok, "y"} end).structuredContent.model == "plain"
    assert call("timezone", %{}).isError
  end

  test "a model's own tool refuses what small_model does" do
    for {tool, said} <- [{"docker", "delete every container"}, {"schedule", "remind me at noon to eat"}] do
      line = JSON.encode!(%{id: 1, method: "tools/call", params: %{name: tool, arguments: %{request: said}}})
      assert %{result: %{isError: true}} = MCP.handle(line), "#{tool}: #{said}"
    end
  end

  test "the instructions and the config to paste list the models, each with a request" do
    said = send_to("initialize", %{protocolVersion: "2025-06-18"}).result.instructions
    assert said =~ ~s(- timezone: "what time is it in tokyo")
    assert said =~ ~s(- mac: "how much battery is left")

    attach = MCP.attach("/bin/whittle")
    [json] = Regex.run(~r/\{"mcpServers".*\}/, attach)
    server = JSON.decode!(json)["mcpServers"]["whittle"]
    assert server["command"] == "/bin/whittle" and server["args"] == ["mcp"]
    assert server["description"] =~ "timezone (what time is it in tokyo)"
    assert attach =~ ~r/timezone +what time is it in tokyo/
  end
end
