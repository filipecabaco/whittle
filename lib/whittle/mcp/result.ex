defmodule Whittle.MCP.Result do
  @moduledoc "What a tool of `whittle mcp` gives back."

  @doc "An answer: its text, and the same as data."
  def right(text, data), do: %{content: [%{type: "text", text: text}], structuredContent: data, isError: false}

  @doc "Why there's no answer."
  def wrong(why), do: %{content: [%{type: "text", text: why}], isError: true}
end
