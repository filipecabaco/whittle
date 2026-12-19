defmodule Whittle.ACP.Sessions do
  @moduledoc """
  ACP sessions kept so they can be opened again: what was said (tool calls
  too), the folders, a title, when it last changed, the large model chosen and how
  much it thinks first.
  Each is a file in `~/.whittle/acp/sessions/` that only you can read, with the
  latest #{200} messages, and what was said before a chat was handed
  over to Whittle. Only what was said is kept: never the app's MCP
  servers, their headers, or a search key.
  """
  alias Whittle.Models

  @most 200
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
          title: here[:title] || title(here.history),
          updated: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
          model: here[:model],
          # How much the large model thinks first, if it was picked.
          effort: here[:effort],
          # What was said before Whittle took the chat over, if it was handed over.
          earlier: here[:earlier],
          turns: turns
        },
        private: true
      )

      File.chmod(dir(), 0o700)
      :ok
    end
  rescue
    # A session that can't be kept carries on all the same.
    _ in File.Error -> :error
  end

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

  @doc "Those kept, in `cwd` if it's given, latest first, as ACP lists them. Files that aren't one are left out."
  def list(cwd) do
    for file <- Path.wildcard(Path.join(dir(), "whittle-*.json")),
        id = Path.basename(file, ".json"),
        id =~ @id,
        %{"id" => ^id, "cwd" => "/" <> _ = at} = kept <- [Models.read_json(file, %{})],
        cwd in [nil, at] do
      %{
        sessionId: id,
        cwd: at,
        additionalDirectories: for(d <- List.wrap(kept["folders"]), is_binary(d), d != at, do: d),
        title: if(is_binary(kept["title"]), do: kept["title"]),
        updatedAt: if(is_binary(kept["updated"]), do: kept["updated"])
      }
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
        %{sessionUpdate: "tool_call", toolCallId: id, title: name, kind: "other", status: "completed", rawInput: input}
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

  defp dir, do: Path.join([Models.home(), "acp", "sessions"])
  defp file(id), do: Path.join(dir(), id <> ".json")
end
