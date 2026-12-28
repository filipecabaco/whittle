defmodule Whittle.MCPServers.SignIn do
  @moduledoc """
  Finds out how an MCP server the person added is signed in to, as the MCP
  authorization spec (2025-11-25) says, and has `Whittle.Login` do it.

  The server is asked something without a token. Its 401 names a page about
  itself (RFC 9728), which names who signs people in, whose own page (RFC 8414,
  or OpenID's) says where. Whittle registers there as an app that can't keep a
  secret (RFC 7591), and asks for a token that's only good at this server (RFC 8707).

  Only an https address with a site's name in it is asked, unless the server
  itself is on this Mac, which may sign in there; no redirect is followed; and
  a server that needs a secret, or has no PKCE, isn't signed in to.
  """
  alias Whittle.{Connectors, Login, Secrets}

  # Scopes that aren't for looking.
  @changes ~r/(?:^|[^a-z])(?:write|admin|delete|manage|create|update|edit|modify|send|publish|full)(?:$|[^a-z])/i

  @doc """
  Signs in to the server called `name`, at `url`: `{:ok, what to say}` or
  `{:error, why}`. `say` is told where and what for, before the browser opens.
  `opts`: `:all`, to ask for all the server offers and not only to read, and,
  for tests, what `Whittle.Login.open/2` takes.
  """
  def open(name, url, say, opts \\ []) do
    with {:ok, site, left} <- find(url, opts[:all] == true),
         port = opts[:port] || free(),
         {:ok, id} <- register(site, "http://127.0.0.1:#{port}#{site.path}") do
      say.(asks(name, site, left))
      site = Map.merge(site, %{client: id, port: port})

      with :ok <- Login.open(url, [site: site, port: port] ++ Keyword.take(opts, [:open, :save, :wait])),
           do: {:ok, "Signed in to #{name}. New chats have its tools."}
    end
  end

  defp asks(name, site, left) do
    what =
      if site.scope,
        do: "asks for: #{Enum.join(Connectors.scopes(site.scope), ", ")}",
        else: "is given what #{name} chooses, as it names nothing to ask for"

    more =
      if left != [],
        do:
          "\nNot asked for, as they look like more than reading: #{Enum.join(left, ", ")}. To ask for those too: whittle servers login #{name} --all",
        else: ""

    "#{name} signs in at #{URI.parse(site.authorize).host}. Whittle #{what}.#{more}\nYour browser opens for it now."
  end

  # Any will do, as it's registered with it each time.
  defp free do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  defp register(site, back) do
    case Connectors.registered(site.register, site.scope, back) do
      {:ok, id} -> {:ok, id}
      {:error, :unreachable} -> {:error, "Couldn't reach #{URI.parse(site.register).host}. Try again."}
      {:error, _} -> {:error, "#{URI.parse(site.register).host} wouldn't register Whittle as an app without a secret. #{token()}"}
    end
  end

  @doc "How `url` is signed in to, as `Whittle.Login` takes it, with the scopes left out: `{:ok, site, left}` or `{:error, why}`."
  def find(url, all? \\ false) do
    with {:ok, challenge} <- asked(url),
         {:ok, page} <- about(url, challenge),
         {:ok, m, issuer} <- signs_in(url, page) do
      {scope, left} = scope(challenge["scope"], page["scopes_supported"], list(m["scopes_supported"]), all?)
      ends = for k <- ~w(authorization_endpoint token_endpoint registration_endpoint), do: m[k]

      cond do
        "S256" not in list(m["code_challenge_methods_supported"]) ->
          {:error, "It has no PKCE with S256, which Whittle needs to sign in safely. #{token()}"}

        "none" not in list(m["token_endpoint_auth_methods_supported"]) ->
          {:error, "It only signs in apps that keep a secret, which Whittle doesn't. #{token()}"}

        m["registration_endpoint"] == nil ->
          {:error, "Apps can't register themselves with it. #{token()}"}

        not Enum.all?(ends, &fine?(&1, url)) ->
          {:error, "It signs in somewhere that isn't a public https address, so Whittle won't."}

        true ->
          [authorize, token, register] = ends

          site = %{
            client: nil,
            register: register,
            authorize: authorize,
            token: token,
            revoke: if(fine?(m["revocation_endpoint"], url), do: m["revocation_endpoint"]),
            scope: scope,
            path: "/oauth/callback/mcp",
            resource: page["resource"] || url
          }

          {:ok, if(issuer, do: Map.put(site, :issuer, issuer), else: site), left}
      end
    end
  end

  defp token, do: "If it takes a token instead, save one for it: whittle secret add NAME --server SERVER"

  # What it says to someone who isn't signed in.
  defp asked(url) do
    hello = %{
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: %{protocolVersion: "2025-06-18", capabilities: %{}, clientInfo: %{name: "whittle", version: "0"}}
    }

    opts = [
      json: hello,
      headers: [{"accept", "application/json, text/event-stream"}],
      redirect: false,
      retry: false,
      receive_timeout: 15_000,
      decode_body: false
    ]

    case Req.post(url, opts) do
      {:ok, %{status: 401} = r} -> {:ok, r |> Req.Response.get_header("www-authenticate") |> Enum.join(", ") |> challenge()}
      {:ok, %{status: status}} when status in 200..299 -> {:error, "#{url} answers without signing in, so there's nothing to do."}
      {:ok, %{status: status}} -> {:error, "#{url} said #{status}, and not how to sign in."}
      _ -> {:error, "#{url} didn't answer."}
    end
  end

  @doc false
  def challenge(header) do
    for [_, key, quoted | bare] <- Regex.scan(~r/\b(resource_metadata|scope)=(?:"([^"]*)"|([^\s,]+))/i, header),
        into: %{},
        do: {String.downcase(key), if(quoted != "", do: quoted, else: List.first(bare) || "")}
  end

  # The server's page about itself. One from before the spec asked for it has none, and signs in at its own site.
  defp about(url, challenge) do
    uri = URI.parse(url)
    base = base(uri)
    path = String.trim_trailing(uri.path || "", "/")

    at =
      case challenge["resource_metadata"] do
        at when at in [nil, ""] ->
          Enum.uniq(["#{base}/.well-known/oauth-protected-resource#{path}", "#{base}/.well-known/oauth-protected-resource"])

        at ->
          [at]
      end

    page = Enum.find_value(at, &if(fine?(&1, url), do: got(&1)))

    cond do
      page == nil and challenge["resource_metadata"] in [nil, ""] ->
        {:ok, %{"authorization_servers" => [base], "old" => true}}

      page == nil ->
        {:error, "It didn't say how to sign in."}

      page["resource"] != nil and not covers?(page["resource"], uri) ->
        {:error, "Its page about signing in is for another server, so Whittle won't use it."}

      true ->
        {:ok, page}
    end
  end

  # The same site, and the server's address or one above it.
  defp covers?(resource, uri) when is_binary(resource) do
    r = URI.parse(resource)
    above = String.trim_trailing(r.path || "", "/")
    path = String.trim_trailing(uri.path || "", "/")
    base(r) == base(uri) and (path == above or String.starts_with?(path, above <> "/"))
  end

  defp covers?(_, _), do: false

  defp signs_in(url, page) do
    page["authorization_servers"]
    |> list()
    |> Enum.filter(&fine?(&1, url))
    |> Enum.take(3)
    |> Enum.find_value({:error, "It didn't say where to sign in."}, fn issuer ->
      uri = URI.parse(issuer)
      base = base(uri)
      path = String.trim_trailing(uri.path || "", "/")

      at =
        ["#{base}/.well-known/oauth-authorization-server#{path}", "#{base}/.well-known/openid-configuration#{path}"] ++
          if(path != "", do: ["#{base}#{path}/.well-known/openid-configuration"], else: [])

      Enum.find_value(at, fn at ->
        case got(at) do
          %{"authorization_endpoint" => a, "token_endpoint" => t, "issuer" => said} = m when is_binary(a) and is_binary(t) ->
            if page["old"] || same?(said, issuer), do: {:ok, m, said}

          _ ->
            nil
        end
      end)
    end)
  end

  defp same?(a, b), do: is_binary(a) and String.trim_trailing(a, "/") == String.trim_trailing(b, "/")

  # What the server says this needs, or else what it offers, but only to read. With neither, none is named.
  defp scope(needed, offered, gives, all?) do
    {asks, left} =
      case Connectors.scopes(needed) do
        [_ | _] = needed ->
          {needed, []}

        [] ->
          offered = list(offered)
          if all?, do: {offered, []}, else: offered |> Enum.split_with(&(not (&1 =~ @changes))) |> some(offered)
      end

    # Without this, some give nothing to get the next token with.
    stays = if asks != [] and "offline_access" in gives, do: ["offline_access"], else: []
    {if(asks != [], do: Enum.join(Enum.uniq(asks ++ stays), " ")), left}
  end

  # When all of them look like more than reading, there's no telling them apart.
  defp some({[], _}, offered), do: {offered, []}
  defp some(split, _), do: split

  defp got(url) do
    case Connectors.get_json(url) do
      {:ok, 200, %{} = m} -> m
      _ -> nil
    end
  end

  defp list(l) when is_list(l), do: Enum.filter(l, &is_binary/1)
  defp list(_), do: []

  # Whether it may be asked: public and https, or, for a server on this Mac, that server's own site.
  defp fine?(at, url) when is_binary(at) do
    uri = URI.parse(at)
    server = URI.parse(url)

    uri.userinfo == nil and
      ((uri.scheme == "https" and Secrets.site?(String.downcase(uri.host || ""))) or
         (server.host in ["127.0.0.1", "localhost", "::1"] and base(uri) == base(server)))
  end

  defp fine?(_, _), do: false

  defp base(%URI{} = u), do: "#{u.scheme}://#{u.host}#{if u.port not in [nil, 80, 443], do: ":#{u.port}"}"
end
