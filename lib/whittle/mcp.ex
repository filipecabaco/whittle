defmodule Whittle.MCP do
  @moduledoc """
  Lets any agent that speaks the Model Context Protocol use the small models:
  https://modelcontextprotocol.io. It starts `whittle mcp`, and they exchange
  lines of JSON.

  Whoever's asking is another model, so it only ever looks. It's refused
  whatever changes something, goes online, or uses your accounts: those are for
  a person to ask for. See `Whittle.Desk`.
  """
  alias Whittle.{Decide, Desk, Models, Runner}

  @versions ~w(2025-11-25 2025-06-18 2025-03-26 2024-11-05)
  @most 200_000

  @doc "Serves until the other end goes away."
  def serve do
    # Only the protocol may go to stdout.
    Logger.configure(level: :none)

    IO.stream(:stdio, :line)
    |> Enum.each(fn line ->
      with %{} = reply <- handle(line), do: IO.write([JSON.encode!(reply), "\n"])
    end)
  end

  @doc "The reply to one line, or nil if it needs none. `ask` is for tests."
  def handle(line, ask \\ &ask/1) do
    case JSON.decode(line) do
      {:ok, %{"method" => method, "id" => id} = m} when is_binary(method) ->
        case reply(method, if(is_map(m["params"]), do: m["params"], else: %{}), ask) do
          {:error, code, why} -> %{jsonrpc: "2.0", id: id, error: %{code: code, message: why}}
          result -> %{jsonrpc: "2.0", id: id, result: result}
        end

      # A notice, or an answer to something never asked.
      {:ok, %{}} ->
        nil

      {:ok, _} ->
        %{jsonrpc: "2.0", id: nil, error: %{code: -32600, message: "That isn't a request."}}

      _ ->
        if String.trim(line) != "", do: %{jsonrpc: "2.0", id: nil, error: %{code: -32700, message: "That isn't JSON."}}
    end
  end

  defp reply("initialize", params, _) do
    %{
      protocolVersion: if(params["protocolVersion"] in @versions, do: params["protocolVersion"], else: hd(@versions)),
      capabilities: %{tools: %{}},
      serverInfo: %{name: "whittle", version: to_string(Application.spec(:whittle, :vsn))},
      instructions:
        "Small models on this Mac, which cost nothing to ask and send nothing anywhere. Before working out something they do, such as a time in another place, this Mac's battery or disk, what Docker is running, or turning text into JSON, ask with small_model. If it can't, do it yourself."
    }
  end

  defp reply("ping", _, _), do: %{}
  defp reply("tools/list", _, _), do: %{tools: tools()}

  defp reply("tools/call", %{"name" => name} = params, ask) do
    call(name, if(is_map(params["arguments"]), do: params["arguments"], else: %{}), ask)
  rescue
    _ -> wrong("Whittle couldn't do that.")
  catch
    :exit, _ -> wrong("The model took too long, or stopped.")
  end

  defp reply(method, _, _), do: {:error, -32601, "Whittle doesn't do #{String.slice(method, 0, 50)}."}

  ## Tools

  defp tools do
    request = %{type: "string", description: "What's wanted, in plain words, such as: 3pm in tokyo in lisbon time"}
    safe = %{readOnlyHint: true, destructiveHint: false, openWorldHint: false}

    [
      %{
        name: "small_model",
        title: "Ask a small model",
        description:
          "Has a small model on this Mac answer, so you needn't. Whittle picks the one that takes the least work, unless you name one. It only looks: it changes nothing and goes nowhere online.\n\n#{Decide.said()}",
        inputSchema: %{
          type: "object",
          properties: %{
            request: request,
            model: %{type: "string", enum: names(), description: "Which one. Leave out to have Whittle pick."},
            data: %{type: "string", description: "What it's about, such as JSON to pick from, or text to rewrite."}
          },
          required: ["request"]
        },
        annotations: safe
      },
      %{
        name: "pick_model",
        title: "Which model would do",
        description:
          "Says which small model would take a request and how much work it'd be, without asking it. `large` means it's for you.",
        inputSchema: %{type: "object", properties: %{request: request}, required: ["request"]},
        annotations: safe
      },
      %{
        name: "list_models",
        title: "List the small models",
        description: "Every small model, by what it's for, what it needs, and how it scored.",
        inputSchema: %{type: "object", properties: %{}},
        annotations: safe
      }
    ]
  end

  defp names, do: for(g <- Decide.all(), m <- g.models, m.name not in ["widget-maker", "screen-maker"], do: m.name)

  defp call("list_models", _, _), do: right(Decide.said(), %{groups: Decide.all()})

  defp call("pick_model", %{"request" => request}, _) when is_binary(request) do
    d = pick(request)
    right("#{d.model || "none"}: #{d.why}", d)
  end

  defp call("small_model", %{"request" => request} = a, ask) when is_binary(request) do
    data = if is_binary(a["data"]), do: a["data"]
    model = if is_binary(a["model"]), do: a["model"], else: pick(request).model

    cond do
      byte_size(request) + byte_size(data || "") > @most -> wrong("That's too much for a small model.")
      model == nil -> wrong("No small model does that, so do it yourself.")
      model not in names() -> wrong("There's no small model called #{String.slice(model, 0, 50)}.")
      true -> request |> said(model, data) |> ask.() |> done(model)
    end
  end

  defp call(name, _, _) when name in ~w(small_model pick_model), do: wrong("Say what's wanted, in request.")
  defp call(_, _, _), do: {:error, -32602, "Whittle has no tool called that."}

  defp pick(request), do: Decide.pick(request, sort: &Runner.sort/1)

  # These take something apart, and the rest are told it.
  defp said(request, model, data) when model in ["jq", "leak-guard"],
    do: turn(request, model, %{"data" => data || "", "file" => "data"})

  defp said(request, model, nil), do: turn(request, model, %{})
  defp said(request, model, data), do: turn("#{request}\n\n#{data}", model, %{})

  defp turn(text, model, more),
    do: Map.merge(%{"text" => text, "model" => model, "want" => "small", "from" => "model", "ui" => false}, more)

  # As beside a sandboxed Pi, what's said may come from anywhere, and nobody can agree to anything.
  defp ask(turn) do
    Desk.turn(turn,
      guarded: true,
      trusted: false,
      allowed?: fn _ -> false end,
      allow: fn _, _ -> :no end,
      connected?: fn _ -> false end
    )
  end

  defp done(%{do: "show", text: text}, model), do: right(text, %{model: model, needs: Decide.of(model).needs, answer: text})
  defp done(%{do: "stop", text: text}, _), do: wrong(plain(text))
  defp done(_, _), do: wrong("That needs the person you're working for. They can ask Whittle themselves.")

  # What's said in Pi makes no sense elsewhere.
  defp plain(text) do
    text =
      text
      |> String.replace(~r{They can type: /small (.*)\z}s, "They can run: whittle run \"\\1\"")
      |> String.replace(~r{The user can connect it by typing: /small .*\z}s, "The user can run: whittle connect")
      |> String.replace(" Try /large.", "")

    if text == "", do: "It couldn't answer that.", else: text
  end

  defp right(text, data), do: %{content: [%{type: "text", text: text}], structuredContent: data, isError: false}
  defp wrong(why), do: %{content: [%{type: "text", text: why}], isError: true}

  @doc "How to add it to an agent. It's theirs to run."
  def attach(program) do
    "To add Whittle to Claude Code:\n  claude mcp add --scope user whittle -- #{program} mcp\n\nFor anything else that takes MCP servers:\n  " <>
      JSON.encode!(%{mcpServers: %{whittle: %{command: program, args: ["mcp"]}}}) <> "\n\nModels are kept in #{Models.home()}."
  end
end
