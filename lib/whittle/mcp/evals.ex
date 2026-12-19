defmodule Whittle.MCP.Evals do
  @moduledoc """
  The tools for writing eval suites: `eval_brief`, what a suite is and what
  the checks refuse, and `eval_check`, which checks one. Nothing here adds a
  suite: that's the person's, with `whittle eval add`. See `Whittle.Eval.Added`.
  """
  alias Whittle.Eval.Added

  @doc "The tools, as `tools/list` gives them."
  def tools do
    [
      %{
        name: "eval_brief",
        title: "How to write an eval suite",
        description:
          "How to write an eval suite for Whittle: its format, each rule and way of matching, what the checks refuse and why, and an example. Read it before writing one.",
        inputSchema: %{type: "object", properties: %{}},
        annotations: %{readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false}
      },
      %{
        name: "eval_check",
        title: "Check an eval suite",
        description:
          "Checks an eval suite you wrote with Whittle's checks, and says what to put right: each problem's case, check and why. " <>
            "It doesn't add it: the person does, with whittle eval add FILE.",
        inputSchema: %{
          type: "object",
          properties: %{
            suite: %{type: "string", description: "The suite's JSON."},
            name: %{type: "string", description: "What it's called: lowercase letters, digits and dashes."},
            with_models: %{
              type: "boolean",
              description:
                "Also ask the large models each case, to see which can't be done and which every model passes. It loads a large model and takes minutes. False if left out."
            }
          },
          required: ["suite"]
        },
        annotations: %{readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false}
      }
    ]
  end

  @doc "Runs one."
  def call("eval_brief", _), do: right(Added.brief(), %{})

  def call("eval_check", %{"suite" => suite} = args) when is_binary(suite) or is_map(suite) do
    text = if is_binary(suite), do: suite, else: JSON.encode!(suite)
    name = if is_binary(args["name"]), do: args["name"]
    r = Added.draft_checks(text, name: name, models: args["with_models"] == true)
    right(Added.said(r), r)
  end

  def call("eval_check", _), do: wrong("Give the suite's JSON, in suite.")
  def call(_, _), do: {:error, -32602, "Whittle has no tool called that."}

  defp right(text, data), do: %{content: [%{type: "text", text: text}], structuredContent: data, isError: false}
  defp wrong(why), do: %{content: [%{type: "text", text: why}], isError: true}
end
