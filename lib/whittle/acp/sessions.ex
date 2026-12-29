defmodule Whittle.ACP.Sessions do
  @moduledoc """
  ACP sessions kept so they can be opened again: what was said (tool calls
  too), the folders, the project it's in, a title, when it last changed, the large model chosen and how
  much it thinks first.
  Each is a file in `~/.whittle/acp/sessions/` that only you can read, with the
  latest #{200} messages, and what was said before a chat was handed
  over to Whittle. Only what was said is kept: never the app's MCP
  servers, their headers, or a search key. A saved token is hidden wherever it was
  written, such as by a model in what it gave a tool.
  """
  alias Whittle.{Models, Secrets}

  @most 2_000
  @id ~r/\Awhittle-[0-9a-f]{16}\z/

  @doc "Keeps a session. `turns` is a list of turns, each a list of messages."
  def save(id, here) do
    if is_binary(id) and id =~ @id do
      turns = latest(here.history, @most)

      Models.write_json(
        file(id),
        %{
          id: id,
          cwd: here.cwd,
          folders: here.folders,
          project: here[:project],
          title: here[:title] || title(here.history),
          listed: here[:listed] != false,
          updated: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
          model: here[:model],
          # How much the large model thinks first, if it was picked.
          effort: here[:effort],
          # What was said before Whittle took the chat over, if it was handed over.
          earlier: here[:earlier],
          turns: turns
        }
        |> said_without(Secrets.all()),
        private: true
      )

      File.chmod(dir(), 0o700)
      :ok
    end
  rescue
    # A session that can't be kept carries on all the same.
    _ in File.Error -> :error
  end

  # Only in what was said: its id and folders are how it's found again.
  defp said_without(kept, []), do: kept

  defp said_without(kept, secrets),
    do: Map.merge(kept, kept |> Map.take([:title, :earlier, :turns]) |> without(secrets))

  defp without(text, secrets) when is_binary(text), do: Secrets.hide(text, secrets)
  defp without(list, secrets) when is_list(list), do: Enum.map(list, &without(&1, secrets))
  defp without(%{} = map, secrets), do: Map.new(map, fn {k, v} -> {k, without(v, secrets)} end)
  defp without(other, _), do: other

  # Whole turns, the latest, as many as fit.
  defp latest(turns, most) do
    turns
    |> Enum.reverse()
    |> Enum.reduce_while({[], 0}, fn turn, {kept, n} ->
      if n + length(turn) > most and kept != [], do: {:halt, {kept, n}}, else: {:cont, {[turn | kept], n + length(turn)}}
    end)
    |> elem(0)
  end

  @doc "A session's title: the start of the first thing asked in it, or nil."
  def title([[%{content: c} | _] | _]) when is_binary(c), do: c |> String.replace(~r/\s+/u, " ") |> String.slice(0, 80)
  def title(_), do: nil

  @doc "A kept session, with its turns' messages as they were: `{:ok, map}` or `:error`."
  def load(id) do
    with true <- is_binary(id) and id =~ @id,
         %{"id" => ^id, "cwd" => "/" <> _, "turns" => turns} = kept when is_list(turns) <- Models.read_json(file(id), %{}) do
      turns = for turn <- turns, is_list(turn), do: for(m <- turn, is_map(m), do: message(m))
      {:ok, %{kept | "turns" => turns}}
    else
      _ -> :error
    end
  end

  # Only what a message has, so nothing read makes new atoms.
  defp message(m) do
    for {k, v} <- m, k in ~w(role content tool_calls tool_call_id), into: %{}, do: {String.to_existing_atom(k), v}
  end

  # How Whittle Assistant's own began before it could say not to list them.
  @apps_own ["You are Whittle Assistant, on someone's Mac.", "A widget on a Mac shows what a small model answers"]

  @doc """
  Those kept, in `cwd` if it's given, latest first, as ACP lists them. Files that
  aren't one are left out, and so are those an app said not to list.
  """
  def list(cwd) do
    for file <- Path.wildcard(Path.join(dir(), "whittle-*.json")),
        id = Path.basename(file, ".json"),
        id =~ @id,
        %{"id" => ^id, "cwd" => "/" <> _ = at} = kept <- [Models.read_json(file, %{})],
        kept["listed"] != false and not String.starts_with?(to_string(kept["title"]), @apps_own),
        cwd in [nil, at] do
      %{
        sessionId: id,
        cwd: at,
        additionalDirectories: for(d <- List.wrap(kept["folders"]), is_binary(d), d != at, do: d),
        title: if(is_binary(kept["title"]), do: kept["title"]),
        updatedAt: if(is_binary(kept["updated"]), do: kept["updated"])
      }
      |> Map.merge(if is_binary(kept["project"]), do: %{_meta: %{whittle: %{project: kept["project"]}}}, else: %{})
    end
    |> Enum.sort_by(&(&1.updatedAt || ""), :desc)
  end

  @doc """
  What the app is sent to show a kept session again: each message the person
  sent, what the model said, and each tool it used with what came of it.
  """
  def replay(turns) do
    for turn <- turns, m <- turn, update <- shown(m), do: update
  end

  defp shown(%{role: "user", content: c}) when is_binary(c),
    do: [%{sessionUpdate: "user_message_chunk", content: %{type: "text", text: c}}]

  defp shown(%{role: "assistant"} = m) do
    said =
      if is_binary(m[:content]) and m.content != "",
        do: [%{sessionUpdate: "agent_message_chunk", content: %{type: "text", text: m.content}}],
        else: []

    calls =
      for %{"id" => id, "function" => %{"name" => name} = f} <- List.wrap(m[:tool_calls]), is_binary(id) and is_binary(name) do
        input = with a when is_binary(a) <- f["arguments"], {:ok, %{} = a} <- JSON.decode(a), do: a, else: (_ -> %{})

        %{
          sessionUpdate: "tool_call",
          toolCallId: id,
          title: title(name, input),
          kind: "other",
          status: "completed",
          rawInput: input
        }
      end

    said ++ calls
  end

  defp shown(%{role: "tool", tool_call_id: id, content: c}) when is_binary(id) and is_binary(c),
    do: [
      %{
        sessionUpdate: "tool_call_update",
        toolCallId: id,
        status: "completed",
        content: [%{type: "content", content: %{type: "text", text: c}}]
      }
    ]

  defp shown(_), do: []

  # What a call did, much as it was said when it was made. One that isn't known by its input has its name.
  defp title("run_command", %{"command" => c}) when is_binary(c), do: "Run " <> String.slice(c, 0, 200)
  defp title("read_file", %{"path" => p}) when is_binary(p), do: "Read " <> p
  defp title("write_file", %{"path" => p}) when is_binary(p), do: "Write " <> p
  defp title("edit_file", %{"path" => p}) when is_binary(p), do: "Edit " <> p
  defp title("list_files", %{"path" => p}) when is_binary(p), do: "List " <> p

  defp title("search", %{"pattern" => p} = i) when is_binary(p),
    do: "Search #{if is_binary(i["path"]), do: i["path"] <> " "}for #{String.slice(p, 0, 100)}"

  defp title("web_search", %{"query" => q}) when is_binary(q), do: "Search the web: " <> String.slice(q, 0, 100)
  defp title("web_fetch", %{"url" => u}) when is_binary(u), do: "Fetch " <> String.slice(u, 0, 200)
  defp title("expand", %{"ref" => r}) when is_binary(r), do: "Read more of " <> String.slice(r, 0, 20)
  defp title("memory_search", %{"query" => q}) when is_binary(q), do: "Search memory: " <> String.slice(q, 0, 100)
  defp title("calculate", %{"expression" => e}) when is_binary(e), do: "Work out " <> String.slice(e, 0, 100)
  defp title("skill", %{"name" => n}) when is_binary(n), do: "Skill " <> n
  defp title("mcp_tools", %{"server" => s}) when is_binary(s), do: "What #{s} can do"
  defp title("mcp_call", %{"server" => s, "tool" => t}) when is_binary(s) and is_binary(t), do: "#{s}: #{t}"
  defp title(name, _), do: name

  defp dir, do: Path.join([Models.home(), "acp", "sessions"])
  defp file(id), do: Path.join(dir(), id <> ".json")
end
