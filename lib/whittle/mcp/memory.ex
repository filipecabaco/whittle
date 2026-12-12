defmodule Whittle.MCP.Memory do
  @moduledoc """
  The memory tools: one memory every agent on this Mac shares, so each can see
  what the others decided and how far they got. See `Whittle.Memory`.
  """
  alias Whittle.Memory

  @doc "The tools, as `tools/list` gives them."
  def tools do
    effort = %{type: "string", description: "The effort or project it's about, such as whittle or yaah."}
    kind = %{type: "string", enum: Memory.kinds()}
    limit = %{type: "integer", minimum: 1, maximum: 100, description: "How many, at most. 10 if left out."}
    looks = %{readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false}

    [
      %{
        name: "memory_save",
        title: "Remember something",
        description:
          "Keeps something in the memory every agent on this Mac shares, so the next one, or you later, knows it: a decision and why, how far an effort got, a fact, or a note. Tag it with the efforts it's about. Keys and tokens are hidden before it's kept. Give `id` to change one that's there, which replaces it. Returns the memory, with its id.",
        inputSchema: %{
          type: "object",
          properties: %{
            text: %{
              type: "string",
              maxLength: Memory.most(),
              description: "What to remember, on its own: whoever reads it won't have this conversation."
            },
            kind: Map.put(kind, :description, "decision, progress, fact or note. note if left out."),
            efforts: %{
              type: "array",
              items: %{type: "string"},
              description: "The efforts or projects it's about, such as [\"whittle\"]."
            },
            link: %{type: "integer", description: "The id of a memory this follows on from or is about."},
            source: %{type: "string", description: "Which agent you are. Your client's name if left out."},
            id: %{type: "integer", description: "A memory to change, rather than keeping a new one."}
          },
          required: ["text"]
        },
        annotations: %{readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false}
      },
      %{
        name: "memory_search",
        title: "Search the memory",
        description:
          "Finds what any agent on this Mac remembered, by words, even misspelt or part of one, and by meaning once the medium model is set up. Best first.",
        inputSchema: %{
          type: "object",
          properties: %{
            query: %{type: "string", description: "What to look for."},
            effort: effort,
            kind: Map.put(kind, :description, "Only this kind."),
            limit: limit
          },
          required: ["query"]
        },
        annotations: looks
      },
      %{
        name: "memory_recent",
        title: "What's happened lately",
        description: "The newest memories, by when they last changed, for one effort or all of them. A good start on an effort.",
        inputSchema: %{
          type: "object",
          properties: %{effort: effort, kind: Map.put(kind, :description, "Only this kind."), limit: limit}
        },
        annotations: looks
      },
      %{
        name: "memory_forget",
        title: "Forget a memory",
        description: "Removes one memory, by its id, for every agent. Any that linked to it no longer do.",
        inputSchema: %{type: "object", properties: %{id: %{type: "integer"}}, required: ["id"]},
        annotations: %{readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false}
      }
    ]
  end

  @doc "Runs one. `client` is who's asking, as the client named itself."
  def call("memory_save", args, client) do
    args = Map.update(args, "source", client, &(&1 || client))

    case Memory.save(args) do
      {:ok, m, hidden} ->
        hid = if hidden > 0, do: " #{hidden} #{if hidden == 1, do: "key was", else: "keys were"} hidden.", else: ""
        right("Remembered, as #{m.id}.#{hid}", %{memory: m, hidden: hidden})

      {:error, why} ->
        wrong(why)
    end
  end

  def call("memory_search", args, _) do
    case Memory.search(args["query"], opts(args)) do
      {:ok, found, meaning} ->
        note = if meaning, do: "", else: "Searched by words only, as the medium model isn't set up.\n"
        right(note <> listed(found), %{memories: found, meaning: meaning})

      {:error, why} ->
        wrong(why)
    end
  end

  def call("memory_recent", args, _) do
    case Memory.recent(opts(args)) do
      {:ok, found} -> right(listed(found), %{memories: found})
      {:error, why} -> wrong(why)
    end
  end

  def call("memory_forget", args, _) do
    case Memory.forget(args["id"]) do
      :ok -> right("Forgotten.", %{id: args["id"]})
      {:error, why} -> wrong(why)
    end
  end

  def call(_, _, _), do: {:error, -32602, "Whittle has no tool called that."}

  defp opts(args), do: [effort: args["effort"], kind: args["kind"], limit: args["limit"]]

  @doc "One memory to a line, as an agent or a person reads them."
  def listed([]), do: "Nothing found."
  def listed(memories), do: Enum.map_join(memories, "\n", &line/1)

  defp line(m) do
    tags = if m.efforts == [], do: "", else: " [#{Enum.join(m.efforts, ", ")}]"
    by = if m.source, do: " by #{m.source}", else: ""
    link = if m.link, do: " (follows #{m.link})", else: ""
    "#{m.id}. #{m.kind}#{tags}, #{String.slice(m.updated, 0, 10)}#{by}#{link}: #{m.text}"
  end

  defp right(text, data), do: %{content: [%{type: "text", text: text}], structuredContent: data, isError: false}
  defp wrong(why), do: %{content: [%{type: "text", text: why}], isError: true}
end
