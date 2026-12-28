defmodule Whittle.ACP.MCPClient do
  @moduledoc """
  MCP servers, as the large model's tools in an ACP session. An app's are
  Streamable HTTP only (`type: "http"`): an app can't have Whittle run a
  program. The person's own (`Whittle.MCPServers`) may also be programs,
  spoken to through `Whittle.ACP.MCPStdio`. SSE and the unstable `acp` kind
  are left out.

  Only the person's own are signed in to, or given a token they saved, and
  only as `Whittle.MCPServers` says. It's looked up for each request, as one that's
  over is changed for the next, and it's hidden in all a server says back.
  """

  alias Whittle.{ACP.MCPStdio, ACP.Picture, Login, MCPServers, Secrets}

  @version "2025-06-18"

  @doc """
  Connects to one, and lists its tools: `{:ok, server}`, or `{:error, why}`.
  The server keeps its address, headers, session and tools, and what it says it's for (`about`).
  """
  def connect(%{"name" => name, "url" => url} = given) when is_binary(name) and is_binary(url) do
    headers = for %{"name" => k, "value" => v} <- List.wrap(given["headers"]), is_binary(k) and is_binary(v), do: {k, v}

    with {:ok, secrets} <- secrets(given) do
      hello(Map.merge(new(name, given, secrets), %{url: url, headers: headers}), 30_000)
    end
  end

  def connect(%{"type" => "stdio", "name" => name, "command" => [_ | _] = command} = given) do
    with {:ok, secrets} <- secrets(given),
         {:ok, pid} <- MCPStdio.start(command, given["path"], for(s <- secrets, do: {s.name, s.value})) do
      server = Map.put(new(name, given, secrets), :pid, pid)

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

  # `own` is set only by `Whittle.MCPServers.given/2`: an app can't give it, as its keys are all text.
  defp secrets(%{"name" => name, own: own}), do: MCPServers.secrets(name, own)
  defp secrets(_), do: {:ok, []}

  defp new(name, given, secrets) do
    %{
      name: name,
      pid: nil,
      url: nil,
      headers: [],
      own: is_map_key(given, :own),
      secrets: secrets,
      session: nil,
      version: @version,
      tools: [],
      about: nil
    }
  end

  defp hello(server, wait) do
    hello = %{
      protocolVersion: @version,
      capabilities: %{},
      clientInfo: %{name: "whittle", version: to_string(Application.spec(:whittle, :vsn))}
    }

    with {:ok, said, session} <- post(server, "initialize", hello, wait) do
      server = %{server | session: session, version: said["protocolVersion"] || @version, about: about(said)}
      post(server, "notifications/initialized", nil)

      with {:ok, tools} <- tools(server, nil, [], 10), do: {:ok, %{server | tools: tools}}
    end
  end

  defp about(said) do
    info = if is_map(said["serverInfo"]), do: said["serverInfo"], else: %{}
    Enum.find([said["instructions"], info["description"], info["title"]], &(is_binary(&1) and String.trim(&1) != ""))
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

  @doc "Calls one of its tools: `{:ok, text, pictures}` (see `Whittle.ACP.Picture`), or `{:error, why}`."
  def call(server, tool, args) do
    case post(server, "tools/call", %{name: tool, arguments: args}, 300_000) do
      {:ok, %{"isError" => true} = said, _} -> {:error, Secrets.hide(text(said), server.secrets)}
      {:ok, %{} = said, _} -> {:ok, Secrets.hide(text(said), server.secrets), pictures(said)}
      {:error, _} = error -> error
    end
  end

  defp text(%{"content" => [_ | _] = content}) do
    Enum.map_join(content, "\n", fn
      %{"type" => "text", "text" => t} -> t
      %{"type" => "resource", "resource" => %{"text" => t}} -> t
      %{"type" => type} = block -> pictured(Picture.read(block)) || "[#{type}]"
      _ -> ""
    end)
  end

  defp text(%{"structuredContent" => s}) when s != nil, do: JSON.encode!(s)
  defp text(_), do: ""

  defp pictured({:ok, _}), do: "[A picture, which the person sees too]"
  defp pictured({:error, why}), do: "[A picture #{why}, so it's left out]"
  defp pictured(nil), do: nil

  defp pictures(said), do: for(block <- List.wrap(said["content"]), {:ok, picture} <- [Picture.read(block)], do: picture)

  @doc "Ends its session, if it has one."
  def close(%{pid: pid}) when is_pid(pid), do: MCPStdio.stop(pid)
  def close(%{session: nil}), do: :ok

  def close(server) do
    Req.delete(server.url, headers: headers(server) ++ way_in(server), retry: false, redirect: false, receive_timeout: 2000)
    :ok
  end

  defp headers(server) do
    session = if server.session, do: [{"mcp-session-id", server.session}], else: []
    [{"accept", "application/json, text/event-stream"}, {"mcp-protocol-version", server.version}] ++ session ++ server.headers
  end

  # A token the person saved for it, or what signing in gave. Another's headers are its app's own.
  defp way_in(%{secrets: [%{header: header} = s | _]}) when is_binary(header), do: [{String.downcase(header), s.value}]
  defp way_in(%{secrets: [s | _]}), do: [{"authorization", "Bearer #{s.value}"}]

  defp way_in(%{own: true, url: url}) do
    case Login.token(url) do
      {:ok, token} -> [{"authorization", "Bearer #{token}"}]
      _ -> []
    end
  end

  defp way_in(_), do: []

  # A request, or with no params a notice. It can be answered in JSON, or as events.
  defp post(server, method, params, wait \\ 30_000)

  defp post(%{pid: pid} = server, method, params, wait) when is_pid(pid) do
    if params do
      case MCPStdio.request(pid, %{jsonrpc: "2.0", id: System.unique_integer([:positive]), method: method, params: params}, wait) do
        {:ok, %{"result" => result}} -> {:ok, result, nil}
        {:ok, %{"error" => %{"message" => m}}} -> {:error, "#{server.name} said: #{Secrets.hide(to_string(m), server.secrets)}"}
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
    way_in = way_in(server)

    opts = [
      json: body,
      headers: headers(server) ++ way_in,
      decode_body: false,
      retry: false,
      redirect: false,
      receive_timeout: wait
    ]

    case Req.post(server.url, opts) do
      {:ok, %{status: status} = resp} when status in 200..299 ->
        session = List.first(Req.Response.get_header(resp, "mcp-session-id")) || server.session

        case params && answer(resp.body, id) do
          nil -> {:ok, nil, session}
          %{"result" => result} -> {:ok, result, session}
          %{"error" => %{"message" => m}} -> {:error, "#{server.name} said: #{Secrets.hide(to_string(m), server.secrets)}"}
          _ -> {:error, "#{server.name}'s answer made no sense."}
        end

      {:ok, %{status: 401}} when server.own ->
        {:error, unwelcome(server, way_in)}

      {:ok, %{status: status}} ->
        {:error, "#{server.name} said #{status}."}

      {:error, _} ->
        {:error, "#{server.name} didn't answer."}
    end
  end

  defp unwelcome(%{secrets: [s | _]} = server, _),
    do: "#{server.name} didn't take #{s.name}. The person may have to make a new one."

  defp unwelcome(server, way_in) do
    # What's refused is no good for the next request either.
    for {_, "Bearer " <> token} <- way_in, do: Login.refused(server.url, token)
    "#{server.name} needs the person to sign in: whittle servers login #{server.name}"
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
