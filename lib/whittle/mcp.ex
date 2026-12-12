defmodule Whittle.MCP do
  @moduledoc """
  Lets any agent that speaks the Model Context Protocol use the small models:
  https://modelcontextprotocol.io. It starts `whittle mcp`, and they exchange
  lines of JSON.

  Whoever's asking is another model, so `small_model` only ever looks. It's
  refused whatever changes something, goes online, or uses your accounts: those
  are for a person to ask for. See `Whittle.Desk`.

  `local_agent` takes a whole task, as `whittle acp` does: see
  `Whittle.MCP.Agent`. What a small model would change is put to the person,
  through the client, and refused if the client can't ask them.
  """
  alias Whittle.{ACP, Capabilities, Decide, Desk, MCP.Agent, MCP.Memory, Models, Runner, Teacher}

  @versions ~w(2025-11-25 2025-06-18 2025-03-26 2024-11-05)
  @most 200_000

  @doc "Serves until the other end goes away."
  def serve do
    ACP.listen()
    # Small models share the Runner's model process, so one needn't load again each time.
    Runner.started()
    loop()
  end

  defp loop do
    receive do
      {kind, line} when kind in [:line, :later] ->
        with %{} = reply <- handle(line), do: write(reply)
        loop()

      :done ->
        :ok

      _ ->
        loop()
    end
  end

  defp write(message), do: IO.write([JSON.encode!(message), "\n"])

  @doc "The reply to one line, or nil if it needs none. `ask` is for tests."
  def handle(line, ask \\ &ask/1) do
    case JSON.decode(line) do
      {:ok, %{"method" => method, "id" => id} = m} when is_binary(method) ->
        # The request's own id goes along, so a stop for it can be told apart.
        params = Map.put(map(m["params"]), "_id", id)

        case reply(method, params, ask) do
          {:error, code, why} -> error(id, code, why)
          result -> %{jsonrpc: "2.0", id: id, result: result}
        end

      # A notice, or an answer to something never asked.
      {:ok, %{}} ->
        nil

      {:ok, _} ->
        error(nil, -32600, "That isn't a request.")

      _ ->
        if String.trim(line) != "", do: error(nil, -32700, "That isn't JSON.")
    end
  end

  defp error(id, code, why), do: %{jsonrpc: "2.0", id: id, error: %{code: code, message: why}}
  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}

  defp reply("initialize", params, _) do
    # Whether the client can put a question to its person.
    Process.put({__MODULE__, :elicit}, is_map(params["capabilities"]) and is_map(params["capabilities"]["elicitation"]))
    # Who's asking, so what it remembers says so.
    with %{"name" => name} when is_binary(name) <- params["clientInfo"], do: Process.put({__MODULE__, :client}, name)

    %{
      protocolVersion: if(params["protocolVersion"] in @versions, do: params["protocolVersion"], else: hd(@versions)),
      capabilities: %{tools: %{}},
      serverInfo: %{name: "whittle", version: to_string(Application.spec(:whittle, :vsn))},
      instructions:
        "Small models on this Mac, which cost nothing to ask and send nothing anywhere. Before working out something they do, such as a time in another place, this Mac's battery or disk, what Docker is running, or turning text into JSON, ask with small_model. If it can't, do it yourself. For a whole self-contained task (draft a doc, explain some code you paste, answer a question), local_agent hands it to a small model or Whittle's large model on this Mac, so it costs you only the answer.\n\n" <>
          Whittle.Memory.guidance()
    }
  end

  defp reply("ping", _, _), do: %{}
  defp reply("tools/list", _, _), do: %{tools: tools()}

  defp reply("tools/call", %{"name" => "local_agent"} = params, _) do
    if Process.get({__MODULE__, :busy}),
      do: wrong("The local agent is busy with another task."),
      else: agent(params)
  end

  defp reply("tools/call", %{"name" => name} = params, ask) do
    call(name, map(params["arguments"]), ask)
  rescue
    _ -> wrong("Whittle couldn't do that.")
  catch
    :exit, _ -> wrong("The model took too long, or stopped.")
  end

  defp reply(method, _, _), do: {:error, -32601, "Whittle doesn't do #{String.slice(method, 0, 50)}."}

  # Only the call that took it lets it go, not one turned away meanwhile.
  defp agent(params) do
    Process.put({__MODULE__, :busy}, true)
    token = get_in(params, ["_meta", "progressToken"])
    io = %{elicit: &elicit/1, progress: &progress(token, &1), line: &meanwhile(&1, params)}

    case Agent.run(map(params["arguments"]), io) do
      {:ok, text, data} -> right(if(text == "", do: "Done.", else: text), data)
      {:error, why} -> wrong(why)
    end
  rescue
    _ -> wrong("Whittle couldn't do that.")
  after
    Process.delete({__MODULE__, :busy})
  end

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
            data: %{
              type: "string",
              description:
                "What it's about, such as JSON to pick from, text to rewrite, or what another small_model call answered, to have one model work on another's answer."
            }
          },
          required: ["request"]
        },
        annotations: safe
      },
      %{
        name: "local_agent",
        title: "Hand a task to the local agent",
        description:
          "Hands a whole, self-contained task to Whittle on this Mac, so you spend no tokens on it beyond the answer: a small model if one does it, working in `folder`, or else Whittle's large model. The large model only answers in words: it's given `task` and nothing else, reads no files and changes nothing. A small model asks the person you're working for before it changes anything, goes online or runs Git. Good for: drafting a doc, explaining code you paste in, a question you'd otherwise spend tokens on. Not for work that needs what you know from this conversation: say all it needs in `task`. Returns what it said and what it did.",
        inputSchema: %{
          type: "object",
          properties: %{
            task: %{type: "string", description: "The whole task, with everything it needs to know."},
            folder: %{type: "string", description: "The full path of the folder to work in, usually the project."},
            model: %{
              type: "string",
              enum: Enum.uniq(["large" | Map.keys(Teacher.all())]) ++ names(),
              description:
                "A small model to use, large for the default large model, or a large model by name. Leave out to have Whittle pick."
            }
          },
          required: ["task", "folder"]
        },
        annotations: %{readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false}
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
    ] ++ Memory.tools()
  end

  # Puts a question to the client's person, if it can. Whatever else it says meanwhile waits.
  defp elicit(message) do
    if Process.get({__MODULE__, :elicit}) do
      id = "whittle-ask-#{System.unique_integer([:positive])}"
      go = %{type: "boolean", title: "Go ahead", default: false}

      write(%{
        jsonrpc: "2.0",
        id: id,
        method: "elicitation/create",
        params: %{message: plain_words(message), requestedSchema: %{type: "object", properties: %{go: go}, required: ["go"]}}
      })

      answered(id, [])
    else
      false
    end
  end

  # Part of it may be a model's, so nothing in it can hide or redraw what the person reads.
  defp plain_words(message),
    do: message |> String.replace(~r/\p{Cf}|(?![\n\t])\p{Cc}/u, "") |> String.replace(~r/\n{3,}/, "\n\n") |> String.slice(0, 2000)

  defp answered(id, kept) do
    receive do
      {:line, line} ->
        case JSON.decode(line) do
          {:ok, %{"id" => ^id} = m} when not is_map_key(m, "method") ->
            for l <- Enum.reverse(kept), do: send(self(), {:later, l})
            match?(%{"result" => %{"action" => "accept", "content" => %{"go" => true}}}, m)

          _ ->
            answered(id, [line | kept])
        end

      :done ->
        for l <- Enum.reverse(kept), do: send(self(), {:later, l})
        send(self(), :done)
        false
    end
  end

  defp progress(nil, _), do: :ok

  defp progress(token, said) do
    n = Process.put({__MODULE__, :step}, (Process.get({__MODULE__, :step}) || 0) + 1) || 0
    write(%{jsonrpc: "2.0", method: "notifications/progress", params: %{progressToken: token, progress: n + 1, message: said}})
  end

  # While the agent works: a stop for this call cancels it, and anything else is answered.
  defp meanwhile(line, call) do
    case JSON.decode(line) do
      {:ok, %{"method" => "notifications/cancelled", "params" => %{"requestId" => _} = p}} ->
        if p["requestId"] == call["_id"], do: :cancel, else: :ok

      _ ->
        with %{} = reply <- handle(line), do: write(reply)
        :ok
    end
  end

  # Those only Whittle asks, such as for widgets, aren't offered.
  defp names do
    inside = for m <- Models.all(), Capabilities.internal?(m), do: m["name"]
    for g <- Decide.all(), m <- g.models, m.name not in inside, do: m.name
  end

  defp call("list_models", _, _), do: right(Decide.said(), %{groups: Decide.all()})

  defp call("pick_model", %{"request" => request}, _) when is_binary(request) do
    d = pick(request)
    right("#{d.model || "none"}: #{d.why}", d)
  end

  defp call("small_model", %{"request" => request} = a, ask) when is_binary(request) do
    case small(request, if(is_binary(a["model"]), do: a["model"]), if(is_binary(a["data"]), do: a["data"]), ask) do
      {:ok, text, model} -> right(text, %{model: model, needs: Decide.of(model).needs, answer: text})
      {:error, why} -> wrong(why)
    end
  end

  defp call("memory_" <> _ = name, args, _), do: Memory.call(name, args, Process.get({__MODULE__, :client}))
  defp call(name, _, _) when name in ~w(small_model pick_model), do: wrong("Say what's wanted, in request.")
  defp call(_, _, _), do: {:error, -32602, "Whittle has no tool called that."}

  defp pick(request), do: Decide.pick(request, sort: &Runner.sort/1)

  @doc """
  A small model's answer, as `small_model` gives it: `{:ok, text, model}` or
  `{:error, why}`. It only looks: whatever would change something, or go
  online, is refused. `model` nil has Whittle pick. Also the ACP agent's
  `small_model` tool.
  """
  def small(request, model, data, ask \\ &ask/1) do
    model = model || pick(request).model

    cond do
      byte_size(request) + byte_size(data || "") > @most -> {:error, "That's too much for a small model."}
      model == nil -> {:error, "No small model does that, so do it yourself."}
      model not in names() -> {:error, "There's no small model called #{String.slice(model, 0, 50)}."}
      true -> {ask.(said(request, model, data)), model} |> done()
    end
  end

  # These take something apart, or pass it on, and the rest are told it.
  defp said(request, model, data) do
    if data == nil or model in [Capabilities.name("jq"), Capabilities.name("clean")] or chain?(model),
      do: {request, model, data},
      else: {"#{request}\n\n#{data}", model, nil}
  end

  defp chain?(name), do: match?({:ok, %{"kind" => "chain"}}, Models.find(name))

  defp ask({text, model, data}), do: Desk.look(text, model, data)

  defp done({{:ok, text}, model}), do: {:ok, text, model}
  defp done({{:error, why}, _}), do: {:error, if(why in [nil, ""], do: "It couldn't answer that.", else: why)}

  defp right(text, data), do: %{content: [%{type: "text", text: text}], structuredContent: data, isError: false}
  defp wrong(why), do: %{content: [%{type: "text", text: why}], isError: true}

  @doc "How to add it to an agent. It's theirs to run."
  def attach(program) do
    "To add Whittle to Claude Code:\n  claude mcp add --scope user whittle -- #{program} mcp\n\nFor anything else that takes MCP servers:\n  " <>
      JSON.encode!(%{mcpServers: %{whittle: %{command: program, args: ["mcp"]}}}) <> "\n\nModels are kept in #{Models.home()}."
  end
end
