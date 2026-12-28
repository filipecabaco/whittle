defmodule Whittle.MCPSignInTest do
  # Its servers, and the Keychain, are kept in one place.
  use ExUnit.Case, async: false
  alias Whittle.{ACP.MCPClient, CLI, Login, MCPServers, Secrets}
  alias Whittle.MCPServers.SignIn

  # An MCP server that signs people in itself. `box` has what it says otherwise, and the tokens that work.
  defmodule Site do
    import Plug.Conn
    def init(box), do: box

    def call(conn, box) do
      conn = fetch_query_params(conn)
      {:ok, body, conn} = read_body(conn)
      base = "http://127.0.0.1:#{conn.port}"
      s = Agent.get(box, & &1)
      Agent.update(box, &Map.update!(&1, :seen, fn seen -> [{conn.request_path, body, conn.req_headers} | seen] end))

      case conn.request_path do
        "/mcp" ->
          mcp(conn, body, base, s)

        "/.well-known/oauth-protected-resource/mcp" ->
          page = %{resource: base <> "/mcp", authorization_servers: [base], scopes_supported: ["issues:read", "issues:write"]}
          json(conn, 200, Map.merge(page, s.page))

        "/.well-known/oauth-authorization-server" ->
          json(
            conn,
            200,
            Map.merge(
              %{
                issuer: base,
                authorization_endpoint: base <> "/authorize",
                token_endpoint: base <> "/token",
                registration_endpoint: base <> "/register",
                code_challenge_methods_supported: ["S256"],
                token_endpoint_auth_methods_supported: ["none"]
              },
              s.site
            )
          )

        "/register" ->
          json(conn, 201, Map.merge(%{client_id: "fresh"}, s.registers))

        "/token" ->
          json(conn, 200, %{access_token: s.gives, refresh_token: "again", expires_in: s.lasts, scope: "issues:read"})

        _ ->
          send_resp(conn, 404, "")
      end
    end

    defp mcp(conn, body, base, s) do
      if get_req_header(conn, "authorization") == ["Bearer #{s.takes}"] do
        m = JSON.decode!(body)

        result =
          case m["method"] do
            "initialize" -> %{protocolVersion: "2025-06-18", serverInfo: %{name: "x"}, instructions: "Issues."}
            "tools/list" -> %{tools: [%{name: "look"}]}
            "tools/call" -> %{content: [%{type: "text", text: "it had #{s.takes}"}]}
            _ -> nil
          end

        json(conn, 200, %{jsonrpc: "2.0", id: m["id"], result: result})
      else
        conn
        |> put_resp_header(
          "www-authenticate",
          ~s(Bearer error="invalid_token", resource_metadata="#{base}/.well-known/oauth-protected-resource/mcp"#{s.needs})
        )
        |> send_resp(401, "")
      end
    end

    defp json(conn, status, m), do: conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(m))
  end

  setup do
    Whittle.TestEnv.home("mcp sign in", models: [])

    for key <- [:login_keychain, :secrets_keychain] do
      {:ok, kept} = Agent.start_link(fn -> %{} end)

      Application.put_env(:whittle, key, fn
        {:get, name} when key == :login_keychain -> Agent.get(kept, &with(%{^name => v} <- &1, do: {v, 0}, else: (_ -> {"", 44})))
        {:get, name} -> Agent.get(kept, &Map.fetch(&1, name))
        {:put, name, v} -> Agent.update(kept, &Map.put(&1, name, v))
        {:delete, name} -> Agent.update(kept, &Map.delete(&1, name)) && {"", 0}
      end)

      on_exit(fn -> Application.delete_env(:whittle, key) end)
    end

    first = %{
      page: %{},
      site: %{},
      registers: %{},
      needs: "",
      gives: "first-token-1",
      takes: "first-token-1",
      lasts: 3600,
      seen: []
    }

    box = start_supervised!({Agent, fn -> first end})
    server = start_supervised!({Bandit, plug: {Site, box}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/mcp"
    :ok = MCPServers.add("tracker", %{"url" => url})
    {:ok, box: box, url: url}
  end

  defp set(box, more), do: Agent.update(box, &Map.merge(&1, Map.new(more)))
  defp seen(box, path), do: for({^path, body, _} <- Agent.get(box, & &1.seen), do: body)

  # Signs in, with a browser that says yes, or `iss`, that another site answered.
  defp sign_in(url, opts \\ []) do
    me = self()

    open = fn at ->
      q = at |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      send(me, {:asked, q})
      back = [code: "c0de", state: q["state"]] ++ Keyword.take(opts, [:iss])
      spawn_link(fn -> Req.get!("#{q["redirect_uri"]}?#{URI.encode_query(back)}", retry: false) end)
    end

    SignIn.open("tracker", url, &send(me, {:said, &1}), [open: open, wait: 3000] ++ opts)
  end

  defp connect, do: MCPClient.connect(MCPServers.given("tracker", MCPServers.all()["tracker"]))

  test "it's signed in to with proof, only to read, and with a token for that server alone", %{box: box, url: url} do
    assert {:error, why} = connect()
    assert why =~ "whittle servers login tracker"

    assert {:ok, "Signed in to tracker" <> _} = sign_in(url)

    assert_received {:asked,
                     %{"scope" => "issues:read", "resource" => ^url, "code_challenge_method" => "S256", "client_id" => "fresh"} =
                       q}

    assert_received {:said, said}
    assert said =~ "asks for: issues:read." and said =~ "Not asked for, as they look like more than reading: issues:write."

    assert [form] = seen(box, "/token")
    form = URI.decode_query(form)
    assert %{"resource" => ^url, "grant_type" => "authorization_code"} = form
    assert Base.url_encode64(:crypto.hash(:sha256, form["code_verifier"]), padding: false) == q["code_challenge"]

    assert {:ok, %{tools: [%{"name" => "look"}], about: "Issues."} = server} = connect()
    assert {:ok, "it had " <> _, []} = MCPClient.call(server, "look", %{})
    assert {:ok, listed} = CLI.command(["servers"])
    assert listed =~ "(signed in)"

    # Nothing of it is in Whittle's folder.
    for file <- Path.wildcard(Whittle.Models.home() <> "/**", match_dot: true), File.regular?(file) do
      text = File.read!(file)
      refute text =~ "first-token" or text =~ "again"
    end
  end

  test "one that's over is changed for the next, and one that's refused is forgotten", %{box: box, url: url} do
    set(box, lasts: 1)
    assert {:ok, _} = sign_in(url)
    set(box, gives: "second-token", takes: "second-token", lasts: 3600)
    assert {:ok, _} = connect()

    assert %{"grant_type" => "refresh_token", "refresh_token" => "again", "resource" => ^url} =
             box |> seen("/token") |> hd() |> URI.decode_query()

    set(box, takes: "another-one")
    assert {:error, why} = connect()
    assert why =~ "sign in" and not (why =~ "second-token")
    refute Login.in?(url)
  end

  test "removing it signs out", %{url: url} do
    assert {:ok, _} = sign_in(url)
    assert Login.in?(url)
    assert {:ok, _} = CLI.command(["servers", "remove", "tracker"])
    refute Login.in?(url)
  end

  test "what the server says it needs is asked for, or all it offers", %{box: box, url: url} do
    assert {:ok, %{scope: "issues:read issues:write"}, []} = SignIn.find(url, true)
    set(box, needs: ~s(, scope="issues:all"))
    assert {:ok, %{scope: "issues:all"}, []} = SignIn.find(url)
    # With no telling them apart, all of them, and with none offered, none is named.
    set(box, needs: "", page: %{scopes_supported: ["write"]})
    assert {:ok, %{scope: "write"}, []} = SignIn.find(url)
    set(box, page: %{scopes_supported: []}, site: %{scopes_supported: ["offline_access"]})
    assert {:ok, %{scope: nil}, []} = SignIn.find(url)
    set(box, page: %{})
    assert {:ok, %{scope: "issues:read offline_access"}, _} = SignIn.find(url)
  end

  test "one that isn't safe to sign in to isn't", %{box: box, url: url} do
    for {more, why} <- [
          {[page: %{resource: "https://elsewhere.example.com/mcp"}], "another server"},
          {[page: %{resource: String.replace(url, "/mcp", "/other")}], "another server"},
          {[page: %{authorization_servers: ["http://192.168.1.1", "https://10.0.0.1", "https://localhost"]}], "where to sign in"},
          {[site: %{issuer: "https://elsewhere.example.com"}], "where to sign in"},
          {[site: %{code_challenge_methods_supported: ["plain"]}], "PKCE"},
          {[site: %{token_endpoint_auth_methods_supported: ["client_secret_basic"]}], "keep a secret"},
          {[site: %{registration_endpoint: nil}], "register themselves"},
          {[site: %{token_endpoint: "http://example.com/token"}], "public https"}
        ] do
      set(box, page: %{}, site: %{})
      set(box, more)
      assert {:error, said} = SignIn.find(url)
      assert said =~ why
    end

    set(box, page: %{}, site: %{}, registers: %{client_secret: "s"})
    assert {:error, said} = sign_in(url)
    assert said =~ "wouldn't register"
    refute_received {:asked, _}
  end

  test "an answer from another site isn't taken", %{box: box, url: url} do
    assert {:error, why} = sign_in(url, iss: "https://elsewhere.example.com")
    assert why =~ "Another site"
    assert seen(box, "/token") == []
    refute Login.in?(url)
  end

  test "a saved token is given only to the server it was agreed for, as it was then", %{box: box, url: url} do
    value = "made-up-Value+0123456789"
    set(box, takes: value)
    :ok = Secrets.save(%{name: "TRACKER_TOKEN", value: value, sites: ["example.com"], programs: [], header: nil})

    # Named in the file alone, it isn't given.
    MCPServers.use_secret("tracker", "TRACKER_TOKEN")
    assert {:error, why} = connect()
    assert why =~ "isn't for it as it is now"
    assert seen(box, "/mcp") == []

    assert {:error, _} = CLI.command(["secret", "allow", "TRACKER_TOKEN", "--server", "tracker"])
    assert {:error, _} = CLI.command(["secret", "allow", "TRACKER_TOKEN", "--server", "nope", "--yes"])
    assert {:ok, said} = CLI.command(["secret", "allow", "TRACKER_TOKEN", "--server", "tracker", "--yes"])
    assert said =~ "given to the MCP server tracker"
    assert {:ok, server} = connect()
    # Changing its sites, as an app may, doesn't take it from the server.
    assert {:ok, said} = CLI.command(["secret", "allow", "TRACKER_TOKEN", "--only", "--yes", "--site", "api.example.com"])
    assert said =~ "sent to api.example.com, and given to the MCP server tracker"
    # Said back, it's hidden.
    assert {:ok, back, []} = MCPClient.call(server, "look", %{})
    assert back =~ "hidden by Whittle" and not (back =~ value)

    # Pointed at another address, it isn't given there.
    file = Path.join(Whittle.Models.home(), "mcp-servers.json")
    File.write!(file, String.replace(File.read!(file), url, String.replace(url, "/mcp", "/token")))
    assert {:error, _} = connect()
    assert seen(box, "/token") == []
  end

  test "an app can't have a server signed in to for it", %{url: url} do
    assert {:ok, _} = sign_in(url)

    assert {:error, "mine said 401."} =
             MCPClient.connect(JSON.decode!(JSON.encode!(%{type: "http", name: "mine", url: url, own: %{url: url}})))
  end

  test "who it asks is read from what it says" do
    assert SignIn.challenge(~s(Bearer realm="x", scope="a b", resource_metadata=https://e.com/m)) ==
             %{"scope" => "a b", "resource_metadata" => "https://e.com/m"}

    assert SignIn.challenge("Basic") == %{}
  end
end
