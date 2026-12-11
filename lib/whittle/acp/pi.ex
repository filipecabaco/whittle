defmodule Whittle.ACP.Pi do
  @moduledoc """
  Pi, behind `whittle acp`, for what no small model does. It runs in RPC mode,
  in the session's folder: https://pi.dev. What it says is turned into what the
  Agent Client Protocol expects.

  The session's MCP servers and extra folders go to Pi's own MCP support,
  through a copy of `priv/acp/whittle-acp.ts` for each session that only this
  user can read, removed once Pi has started.
  """
  alias Whittle.Models

  @doc "Whether there's a Pi to start."
  def ready? do
    match?({_, 0}, System.cmd(Path.join(Models.priv(), "acp/pi.sh"), ["--ready"], stderr_to_stdout: true))
  rescue
    _ -> false
  end

  @doc "Starts Pi for a session, as `{port, extension}`. `file` is a Pi session to carry on, if any."
  def open(cwd, servers, folders, file \\ nil) do
    ext = extension(%{mcpServers: servers || [], directories: folders || []})
    script = Path.join(Models.priv(), "acp/pi.sh")
    # Pi's own MCP support is a built-in extension, which a wrapper may have turned off with the rest.
    mcp = if servers in [nil, []], do: [], else: ["--extension", "builtin:mcp"]
    args = [cwd, ext] ++ mcp ++ if(file, do: ["--session", file], else: [])

    try do
      {Port.open({:spawn_executable, script}, [:binary, :exit_status, :use_stdio, {:line, 1_000_000}, args: args]), ext}
    rescue
      e ->
        File.rm(ext)
        reraise e, __STACKTRACE__
    end
  end

  @doc """
  Where each session's copy of the extension goes: outside the home folder, so
  a sandbox that hides that (as pi-local's does) still lets Pi read it.
  """
  def folder, do: System.get_env("WHITTLE_ACP_TMP") || "/private/tmp/whittle/acp"

  # Writes the session's copy of the extension, with what it was given filled in.
  defp extension(given) do
    # Anyone can make /private/tmp/whittle, so it's only used if it's ours.
    dir = Models.private_dir!(folder())
    tag = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    path = Path.join(dir, "#{tag}.ts")

    source =
      Path.join(Models.priv(), "acp/whittle-acp.ts")
      |> File.read!()
      |> String.replace("= null; // GIVEN", "= #{JSON.encode!(given)};", global: false)
      |> String.replace(~s|= ""; // SELF|, "= #{JSON.encode!(path)};", global: false)

    File.write!(path, "", [:exclusive])
    File.chmod!(path, 0o600)
    File.write!(path, source)
    path
  end

  @doc "Sends Pi a command."
  def send_to(port, command), do: Port.command(port, [JSON.encode!(command), "\n"])

  @doc "Asks it to stop: it finishes what it's doing first."
  def close(port) do
    Port.close(port)
  rescue
    _ -> :ok
  end

  ## What Pi says, as ACP

  @doc """
  What to tell the client about one of Pi's records, as a list of updates, and
  whether the turn is over: `{updates, :more | {:done, stop_reason}}`.
  """
  def updates(%{"type" => "message_update", "assistantMessageEvent" => e}) do
    case e do
      %{"type" => "text_delta", "delta" => d} when is_binary(d) -> {[chunk("agent_message_chunk", d)], :more}
      %{"type" => "thinking_delta", "delta" => d} when is_binary(d) -> {[chunk("agent_thought_chunk", d)], :more}
      _ -> {[], :more}
    end
  end

  def updates(%{"type" => "tool_execution_start", "toolCallId" => id, "toolName" => name} = r) do
    args = if is_map(r["args"]), do: r["args"], else: %{}

    {[
       %{
         sessionUpdate: "tool_call",
         toolCallId: id,
         title: title(name, args),
         kind: kind(name),
         status: "in_progress",
         rawInput: args,
         locations: locations(args)
       }
     ], :more}
  end

  def updates(%{"type" => "tool_execution_end", "toolCallId" => id} = r) do
    {[
       %{
         sessionUpdate: "tool_call_update",
         toolCallId: id,
         status: if(r["isError"], do: "failed", else: "completed"),
         content: content(r["result"])
       }
     ], :more}
  end

  def updates(%{"type" => "session_info_changed"} = r), do: {[%{sessionUpdate: "session_info_update", title: r["name"]}], :more}

  def updates(%{"type" => "auto_retry_start"} = r),
    do: {[chunk("agent_thought_chunk", "\n(Trying again: #{r["errorMessage"]})\n")], :more}

  def updates(%{"type" => "extension_error"} = r),
    do: {[chunk("agent_thought_chunk", "\n(An extension failed: #{r["error"]})\n")], :more}

  # An answer that failed says why, as nothing else will.
  def updates(%{"type" => "message_end", "message" => %{"role" => "assistant", "stopReason" => "error"} = m}),
    do: {[chunk("agent_message_chunk", "\n\n#{m["errorMessage"] || "The model stopped with an error."}")], :more}

  def updates(%{"type" => "agent_settled"} = r), do: {[], {:done, if(r["aborted"], do: "cancelled", else: "end_turn")}}
  def updates(_), do: {[], :more}

  defp chunk(kind, text), do: %{sessionUpdate: kind, content: %{type: "text", text: text}}

  @doc "A tool's title, from what it was given."
  def title("bash", %{"command" => c}) when is_binary(c), do: "Run #{c |> String.split("\n") |> hd() |> String.slice(0, 120)}"
  def title(name, %{"path" => p}) when name in ~w(read edit write ls) and is_binary(p), do: "#{String.capitalize(name)} #{p}"
  def title(name, %{"pattern" => p}) when name in ~w(grep find) and is_binary(p), do: "#{String.capitalize(name)} #{p}"

  def title("mcp__" <> rest, _) do
    case String.split(rest, "__", parts: 2) do
      [server, tool] -> "#{server}: #{tool}"
      _ -> rest
    end
  end

  def title(name, _), do: name

  defp kind("bash"), do: "execute"
  defp kind("read"), do: "read"
  defp kind(name) when name in ~w(edit write), do: "edit"
  defp kind(name) when name in ~w(grep find ls), do: "search"
  defp kind(_), do: "other"

  defp locations(%{"path" => p}) when is_binary(p), do: [%{path: p}]
  defp locations(_), do: []

  @most 20_000

  defp content(%{"content" => blocks}) when is_list(blocks) do
    text = for(%{"type" => "text", "text" => t} when is_binary(t) <- blocks, do: t) |> Enum.join("\n")
    if text == "", do: [], else: [%{type: "content", content: %{type: "text", text: String.slice(text, 0, @most)}}]
  end

  defp content(_), do: []

  ## Earlier sessions

  @doc "A session's messages, as updates, to show it again."
  def replay(messages) when is_list(messages), do: Enum.flat_map(messages, &replay_one/1)
  def replay(_), do: []

  defp replay_one(%{"role" => "user", "content" => c}), do: for(t <- texts(c), do: chunk("user_message_chunk", t))

  defp replay_one(%{"role" => "assistant", "content" => blocks}) when is_list(blocks) do
    Enum.flat_map(blocks, fn
      %{"type" => "text", "text" => t} when is_binary(t) ->
        [chunk("agent_message_chunk", t)]

      %{"type" => "thinking", "thinking" => t} when is_binary(t) ->
        [chunk("agent_thought_chunk", t)]

      %{"type" => "toolCall", "id" => id, "name" => name} = c ->
        args = if is_map(c["arguments"]), do: c["arguments"], else: %{}

        [
          %{
            sessionUpdate: "tool_call",
            toolCallId: id,
            title: title(name, args),
            kind: kind(name),
            status: "completed",
            rawInput: args
          }
        ]

      _ ->
        []
    end)
  end

  defp replay_one(_), do: []

  defp texts(c) when is_binary(c), do: [c]
  defp texts(c) when is_list(c), do: for(%{"type" => "text", "text" => t} when is_binary(t) <- c, do: t)
  defp texts(_), do: []

  ## Models

  @doc "The model to choose, as an ACP config option, or nil."
  def models(%{"models" => [_ | _] = list}, current) do
    options = for m <- list, do: %{value: "#{m["provider"]}/#{m["id"]}", name: m["name"] || m["id"]}
    now = if current, do: "#{current["provider"]}/#{current["id"]}", else: hd(options).value
    %{id: "model", name: "Model", category: "model", type: "select", currentValue: now, options: options}
  end

  def models(_, _), do: nil

  ## What's asked

  @doc "What was typed, the files attached, and any images, from an ACP prompt."
  def prompt(blocks) when is_list(blocks) do
    words = for %{"type" => "text", "text" => t} when is_binary(t) <- blocks, do: t

    files =
      for b <- blocks, file = file(b), do: file

    images =
      for %{"type" => "image", "data" => d, "mimeType" => m} when is_binary(d) and is_binary(m) <- blocks,
          do: %{type: "image", data: d, mimeType: m}

    {Enum.join(words, "\n"), files, images}
  end

  def prompt(_), do: {"", [], []}

  defp file(%{"type" => "resource", "resource" => %{"text" => t} = r}) when is_binary(t), do: {r["uri"] || "file", t}
  defp file(%{"type" => "resource_link", "uri" => uri}) when is_binary(uri), do: {uri, nil}
  defp file(_), do: nil

  @doc "The message Pi's given: what was typed, then what was attached."
  def message(words, files) do
    attached =
      Enum.map(files, fn
        {uri, nil} -> "Attached: #{uri}"
        {uri, text} -> "Attached #{uri}:\n```\n#{text}\n```"
      end)

    Enum.join([words | attached], "\n\n") |> String.trim()
  end
end
