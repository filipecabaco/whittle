defmodule Whittle.MCPRefsTest do
  # It keeps refs.db in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{MCP, Refs}

  setup do
    Whittle.TestEnv.home("mcp refs", models: ~w(timezone))
    :ok
  end

  defp send_to(method, params) do
    %{jsonrpc: "2.0", id: 1, method: method, params: params} |> JSON.encode!() |> MCP.handle()
  end

  @big Enum.map_join(1..120, "\n", &"## Part #{&1}\n\nPart #{&1} says the answer is #{&1 * 7}.")

  test "expand is offered, and the agent's told what a ref is" do
    assert "expand" in Enum.map(send_to("tools/list", %{}).result.tools, & &1.name)
    assert MCP.instructions("whittle_") =~ "whittle_expand reads more of it"
  end

  test "a big result becomes a ref, with only what's small kept beside it, and expand reads it again" do
    result = %{
      content: [%{type: "text", text: @big}],
      structuredContent: %{model: "timezone", text: @big, ms: 12},
      isError: false
    }

    r = MCP.referred(result, "timezone")
    [%{text: said}] = r.content
    assert said =~ ~r/\A\[ref (r[0-9a-f]{10}) · text from timezone/
    assert %{model: "timezone", ms: 12, ref: id} = r.structuredContent
    refute Map.has_key?(r.structuredContent, :text)

    got = send_to("tools/call", %{name: "expand", arguments: %{ref: id, question: "part 42"}}).result
    refute got.isError
    assert hd(got.content).text =~ "Part 42 says the answer is 294."

    got = send_to("tools/call", %{name: "expand", arguments: %{ref: id, section: "Part 7"}}).result
    assert hd(got.content).text =~ "Part 7 says the answer is 49."

    # Small results, errors and expand's own answers are left as they are.
    small = %{content: [%{type: "text", text: "hi"}], isError: false}
    assert MCP.referred(small, "timezone") == small
    failed = %{content: [%{type: "text", text: @big}], isError: true}
    assert MCP.referred(failed, "timezone") == failed
    assert MCP.referred(result, "expand") == result

    assert send_to("tools/call", %{name: "expand", arguments: %{}}).result.isError

    assert hd(send_to("tools/call", %{name: "expand", arguments: %{ref: "rmissing00", lines: "1-3"}}).result.content).text =~
             "There's no ref"

    assert Refs.expand(id, %{"lines" => "1-1"}) == {:ok, "## Part 1"}
  end
end
