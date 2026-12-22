defmodule Whittle.ACP.MCPClient do
  @moduledoc """
  MCP servers, as the large model's tools in an ACP session. An app's are
  Streamable HTTP only (`type: "http"`): an app can't have Whittle run a
  program. The person's own (`Whittle.MCPServers`) may also be programs,
  spoken to through `Whittle.ACP.MCPStdio`. SSE and the unstable `acp` kind
  are left out.
  """

  alias Whittle.ACP.MCPStdio

  @version "2025-06-18"

  @doc """
  Connects to one, and lists its tools: `{:ok, server}`, or `{:error, why}`.
  The server keeps its address, headers, session and tools.
  """
  def connect(%{"name" => name, "url" => url} = given) when is_binary(name) and is_binary(url) do
    headers = for %{"name" => k, "value" => v} <- List.wrap(given["headers"]), is_binary(k) and is_binary(v), do: {k, v}
    hello(%{name: name, pid: nil, url: url, headers: headers, session: nil, version: @version, tools: []}, 30_000)
  end

  def connect(%{"type" => "stdio", "name" => name, "command" => [_ | _] = command} = given) do
    with {:ok, pid} <- MCPStdio.start(command, given["path"]) do
      server = %{name: name, pid: pid, url: nil, headers: [], session: nil, version: @version, tools: []}

      # A program may be fetched the first time it runs, so it's given longer.
      with {:ok, server} <- hello(server, 60_000) do
        {:ok, server}
      else
        error ->
          MCPStdio.stop(pid)
          error
      end
    end
  end

  def connect(_), do: {:error, "That server has no name or address."}

  defp hello(server, wait) do
    hello = %{
      protocolVersion: @version,
      capabilities: %{},
      clientInfo: %{name: "whittle", version: to_string(Application.spec(:whittle, :vsn))}
    }

    with {:ok, said, session} <- post(server, "initialize", hello, wait) do
      server = %{server | session: session, version: said["protocolVersion"] || @version}
      post(server, "notifications/initialized", nil)

      with {:ok, tools} <- tools(server, nil, [], 10), do: {:ok, %{server | tools: tools}}
    end
  end

  defp tools(_, _, got, 0), do: {:ok, got}

  defp tools(server, cursor, got, pages) do
    case post(server, "tools/list", if(cursor, do: %{cursor: cursor}, else: %{})) do
      {:ok, %{"tools" => tools} = said, _} when is_list(tools) ->
        got = got ++ for(%{"name" => n} = t <- tools, is_binary(n), do: t)
        if is_binary(said["nextCursor"]), do: tools(server, said["nextCursor"], got, pages - 1), else: {:ok, got}

      {:ok, _, _} ->
        {:error, "#{server.name} didn't list its tools."}

      error ->
        error
    end
  end

  @doc "Calls one of its tools: `{:ok, text}`, or `{:error, why}`."
  def call(server, tool, args) do
    case post(server, "tools/call", %{name: tool, arguments: args}, 300_000) do
      {:ok, %{} = said, _} -> if said["isError"], do: {:error, text(said)}, else: {:ok, text(said)}
      {:error, _} = error -> error
    end
  end

  defp text(%{"content" => [_ | _] = content}) do
    Enum.map_join(content, "\n", fn
      %{"type" => "text", "text" => t} -> t
      %{"type" => "resource", "resource" => %{"text" => t}} -> t
      %{"type" => type} -> "[#{type}]"
      _ -> ""
    end)
  end

  defp text(%{"structuredContent" => s}) when s != nil, do: JSON.encode!(s)
  defp text(_), do: ""

  @doc "Ends its session, if it has one."
  def close(%{pid: pid}) when is_pid(pid), do: MCPStdio.stop(pid)
  def close(%{session: nil}), do: :ok

  def close(server) do
    Req.delete(server.url, headers: headers(server), retry: false, redirect: false, receive_timeout: 2000)
    :ok
  end

  defp headers(server) do
    session = if server.session, do: [{"mcp-session-id", server.session}], else: []
    [{"accept", "application/json, text/event-stream"}, {"mcp-protocol-version", server.version}] ++ session ++ server.headers
  end

  # A request, or with no params a notice. It can be answered in JSON, or as events.
  defp post(server, method, params, wait \\ 30_000)

  defp post(%{pid: pid} = server, method, params, wait) when is_pid(pid) do
    if params do
      case MCPStdio.request(pid, %{jsonrpc: "2.0", id: System.unique_integer([:positive]), method: method, params: params}, wait) do
        {:ok, %{"result" => result}} -> {:ok, result, nil}
        {:ok, %{"error" => %{"message" => m}}} -> {:error, "#{server.name} said: #{m}"}
        {:ok, _} -> {:error, "#{server.name}'s answer made no sense."}
        {:error, why} -> {:error, "#{server.name}: #{why}"}
      end
    else
      MCPStdio.notify(pid, %{jsonrpc: "2.0", method: method})
      {:ok, nil, nil}
    end
  end

  defp post(server, method, params, wait) do
    id = System.unique_integer([:positive])
    body = if params, do: %{jsonrpc: "2.0", id: id, method: method, params: params}, else: %{jsonrpc: "2.0", method: method}
    opts = [json: body, headers: headers(server), decode_body: false, retry: false, redirect: false, receive_timeout: wait]

    case Req.post(server.url, opts) do
      {:ok, %{status: status} = resp} when status in 200..299 ->
        session = List.first(Req.Response.get_header(resp, "mcp-session-id")) || server.session

        case params && answer(resp.body, id) do
          nil -> {:ok, nil, session}
          %{"result" => result} -> {:ok, result, session}
          %{"error" => %{"message" => m}} -> {:error, "#{server.name} said: #{m}"}
          _ -> {:error, "#{server.name}'s answer made no sense."}
        end

      {:ok, %{status: status}} ->
        {:error, "#{server.name} said #{status}."}

      {:error, _} ->
        {:error, "#{server.name} didn't answer."}
    end
  end

  defp answer(body, id) do
    case JSON.decode(body) do
      {:ok, %{} = m} -> m
      _ -> Enum.find(events(body), &match?(%{"id" => ^id}, &1))
    end
  end

  defp events(body) do
    for event <- String.split(String.replace(body, "\r\n", "\n"), "\n\n"),
        data = for("data:" <> d <- String.split(event, "\n"), do: String.trim_leading(d, " ")),
        data != [],
        {:ok, %{} = m} <- [JSON.decode(Enum.join(data, "\n"))],
        do: m
  end
end
