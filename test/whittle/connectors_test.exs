defmodule Whittle.ConnectorsTest do
  use ExUnit.Case, async: false
  alias Whittle.{Connect, Connectors, Login, TestEnv}

  setup do
    TestEnv.home("connectors", models: [])
    :ok
  end

  @example %{
    "host" => "api.example.com",
    "name" => "Example",
    "short" => "example",
    "oauth" => %{
      "register" => "https://example.com/oauth/register",
      "authorize" => "https://example.com/oauth/authorize",
      "token" => "https://api.example.com/oauth/token",
      "revoke" => "https://api.example.com/oauth/revoke",
      "scope" => "projects:read",
      "port" => 43_321,
      "path" => "/oauth/callback/example"
    },
    "key" => %{"make" => "https://example.com/settings/keys", "how" => "Choose New key, with read only."}
  }

  # As the person adding it would, once they'd agreed.
  defp added(c \\ @example) do
    assert {:ok, _} = Connectors.add(c)
    c
  end

  test "the ones that come with Whittle are found, and how it gets in" do
    assert Connect.name("api.linear.app") == "Linear"
    assert Connect.host("github") == "api.github.com"
    assert Connectors.ways("api.linear.app") == [:oauth, :key]
    assert Connectors.ways("api.github.com") == [:program, :key]
    assert Connectors.ways("api.nowhere.example") == [:key]
    assert Login.offered?("api.linear.app")
    refute Login.offered?("api.github.com")
  end

  test "one the person adds is used like the rest" do
    added()
    assert Connect.host("example") == "api.example.com"
    assert Connect.command("api.example.com") == "whittle connect example"
    assert Login.offered?("api.example.com")
    assert %{client: nil, register: "https://example.com/oauth/register"} = Connectors.oauth("api.example.com")
    assert Connectors.shown(@example) =~ "registers itself with Example"
    assert {:ok, _} = Connectors.remove("api.example.com")
    refute Login.offered?("api.example.com")
  end

  test "one that comes with Whittle can't be changed or removed" do
    linear = Connectors.get("api.linear.app")
    assert {:error, _} = Connectors.add(put_in(linear, ["oauth", "authorize"], "https://linear.app/elsewhere"))
    assert {:error, _} = Connectors.remove("api.linear.app")
    assert {:error, why} = Connectors.add(%{@example | "short" => "linear"})
    assert why =~ "called linear"
  end

  test "a connector never holds a secret, nor asks for more than reading" do
    o = @example["oauth"]

    for {bad, said} <- [
          {put_in(@example, ["oauth", "client_secret"], "s3cret"), "Nothing secret"},
          {put_in(@example, ["key", "token"], "abc"), "Nothing secret"},
          {Map.put(@example, "password", "x"), "Nothing secret"},
          {put_in(@example, ["oauth", "scope"], "projects:write"), "isn't only reading"},
          {put_in(@example, ["oauth", "scope"], "admin:read"), "isn't only reading"},
          {put_in(@example, ["oauth", "scope"], "profile"), "isn't only reading"},
          {put_in(@example, ["oauth", "token"], "http://api.example.com/oauth/token"), "isn't https"},
          {put_in(@example, ["oauth", "authorize"], "https://evil.example.net/authorize"), "evil.example.net isn't example.com"},
          {put_in(@example, ["oauth", "client"], "abc"), "not both"},
          {update_in(@example, ["oauth"], &Map.delete(&1, "register")), "either the client"},
          {put_in(@example, ["oauth", "port"], 80), "fixed port"},
          {put_in(@example, ["oauth", "path"], "https://elsewhere"), "path to come back"},
          {put_in(@example, ["key", "make"], "https://evil.example.net/keys"), "page of example.com"},
          {put_in(@example, ["key", "check"], %{"url" => "https://elsewhere.example.com/me"}), "only place the key goes"},
          {put_in(@example, ["key", "check"], %{"url" => "https://api.example.com/graphql", "graphql" => "mutation { x }"}),
           "should be a query"},
          {%{@example | "host" => "http://api.example.com"}, "isn't a site's name"}
        ] do
      why = Enum.join(Connectors.problems(bad), " ")
      assert why =~ said, "#{inspect(bad)}: #{why}"
      assert {:error, _} = Connectors.add(bad)
    end

    assert o["scope"] == "projects:read"
    assert Connectors.problems(@example) == []
  end

  test "a file that isn't right is never used" do
    File.mkdir_p!(Connectors.dir())
    bad = put_in(@example, ["oauth", "scope"], "projects:write")
    File.write!(Path.join(Connectors.dir(), "api.example.com.json"), JSON.encode!(bad))
    File.write!(Path.join(Connectors.dir(), "api.other.com.json"), JSON.encode!(@example))
    assert Connectors.get("api.example.com") == nil
    assert Connectors.all() |> Map.keys() |> Enum.sort() == ~w(api.github.com api.linear.app api.supabase.com)
  end

  ## Registering

  test "Whittle registers itself as an app without a secret, once" do
    added()
    me = self()

    post = fn url, body ->
      send(me, {:registered, url, body})
      {:ok, 201, %{"client_id" => "abc123"}}
    end

    assert {:ok, "abc123"} = Connectors.register("api.example.com", "http://127.0.0.1:43321/oauth/callback/example", post)
    assert_received {:registered, "https://example.com/oauth/register", body}
    assert body.token_endpoint_auth_method == "none"
    assert body.redirect_uris == ["http://127.0.0.1:43321/oauth/callback/example"]
    assert body.scope == "projects:read"
    assert Connectors.oauth("api.example.com").client == "abc123"

    # Added again, it's registered again.
    assert {:ok, _} = Connectors.remove("api.example.com")
    added()
    assert Connectors.oauth("api.example.com").client == nil
  end

  test "a site that gives a secret, or says no, isn't kept" do
    added()
    secret = fn _, _ -> {:ok, 201, %{"client_id" => "abc", "client_secret" => "shh"}} end
    assert {:error, why} = Connectors.register("api.example.com", "http://127.0.0.1:1/x", secret)
    assert why =~ "doesn't keep" and why =~ "whittle connect example key"
    refute why =~ "shh"
    assert Connectors.clients() == %{}

    assert {:error, _} = Connectors.register("api.example.com", "http://127.0.0.1:1/x", fn _, _ -> {:ok, 400, %{}} end)
    assert {:error, _} = Connectors.register("api.example.com", "http://127.0.0.1:1/x", fn _, _ -> :unreachable end)
    assert Connectors.clients() == %{}
  end

  test "signing in registers first, then signs in as that app" do
    added()
    me = self()
    port = Enum.random(20_000..40_000)
    register = fn _, body -> tap({:ok, 201, %{"client_id" => "fresh"}}, fn _ -> send(me, {:back, body.redirect_uris}) end) end

    post = fn url, form ->
      tap({:ok, 200, %{"access_token" => "acc", "scope" => "projects:read"}}, fn _ -> send(me, {:post, url, Map.new(form)}) end)
    end

    open = fn url ->
      q = URI.parse(url).query |> URI.decode_query()
      send(me, {:asked, URI.parse(url).host, q})
      spawn(fn -> Req.get!("#{q["redirect_uri"]}?#{URI.encode_query(code: "c", state: q["state"])}", retry: false) end)
    end

    save = fn _, _ -> :ok end
    assert :ok = Login.open("api.example.com", open: open, post: post, save: save, register: register, port: port, wait: 2000)
    assert_received {:back, [back]}
    assert_received {:asked, "example.com", %{"client_id" => "fresh", "redirect_uri" => ^back, "scope" => "projects:read"}}
    assert_received {:post, "https://api.example.com/oauth/token", %{client_id: "fresh"} = form}
    refute Map.has_key?(form, :client_secret)
  end

  test "a site that won't register Whittle isn't opened" do
    added()
    open = fn _ -> flunk("opened") end
    register = fn _, _ -> {:ok, 201, %{"client_id" => "x", "client_secret" => "y"}} end
    assert {:error, _} = Login.open("api.example.com", open: open, register: register, port: 43_999, wait: 100)
  end

  ## Finding out

  # What a site publishes, by address.
  defp site(pages), do: fn url -> if m = pages[url], do: {:ok, 200, m}, else: {:ok, 404, "Not found"} end

  @meta %{
    "issuer" => "https://api.example.com",
    "authorization_endpoint" => "https://api.example.com/oauth/authorize",
    "token_endpoint" => "https://api.example.com/oauth/token",
    "registration_endpoint" => "https://api.example.com/oauth/register",
    "response_types_supported" => ["code"],
    "code_challenge_methods_supported" => ["S256"],
    "token_endpoint_auth_methods_supported" => ["none"],
    "scopes_supported" => ["projects:read", "projects:write", "database:read", "admin:read"]
  }

  test "what a site publishes is found: resource first, then its sign-in server" do
    get =
      site(%{
        "https://api.example.com/.well-known/oauth-protected-resource" => %{
          "resource" => "https://api.example.com",
          "authorization_servers" => ["https://auth.example.com/tenant"]
        },
        "https://auth.example.com/.well-known/oauth-authorization-server/tenant" =>
          Map.merge(@meta, %{"authorization_endpoint" => "https://auth.example.com/authorize"})
      })

    found = Connectors.discover("api.example.com", get)
    assert found.resource
    assert found.oauth["authorize"] == "https://auth.example.com/authorize"
    assert found.oauth["register"] == "https://api.example.com/oauth/register"
    assert "projects:read" in found.scopes
    assert found.notes == []
  end

  test "a site that only signs in apps with a secret, or elsewhere, or without S256, is a key" do
    for {meta, said} <- [
          {Map.put(@meta, "token_endpoint_auth_methods_supported", ["client_secret_basic"]), "keep a secret"},
          {Map.delete(@meta, "token_endpoint_auth_methods_supported"), "keep a secret"},
          {Map.put(@meta, "code_challenge_methods_supported", ["plain"]), "S256"},
          {Map.put(@meta, "authorization_endpoint", "https://evil.example.net/authorize"), "evil.example.net"},
          {Map.put(@meta, "token_endpoint", "http://api.example.com/token"), "isn't example.com"}
        ] do
      found =
        Connectors.discover("api.example.com", site(%{"https://api.example.com/.well-known/oauth-authorization-server" => meta}))

      assert found.oauth == nil
      assert Enum.join(found.notes, " ") =~ said
    end

    found = Connectors.discover("api.example.com", site(%{}))
    assert found.oauth == nil and found.notes != []
    assert Connectors.discover("api.example.com", fn _ -> :unreachable end).oauth == nil
  end

  test "a draft takes only scopes the site has that read, and checks what the model said" do
    get = site(%{"https://api.example.com/.well-known/oauth-authorization-server" => @meta})
    ask = fn _ -> ~s(Sure: {"name": "Example", "short": "ex", "scope": ["projects:read", "projects:write", "made:read"],
      "make": "https://evil.example.net/keys", "how": "Choose New key."}) end

    {:ok, d} =
      Connectors.draft("api.example.com",
        get: get,
        ask: ask,
        save: fn c -> tap("/tmp/x.json", fn _ -> send(self(), {:saved, c}) end) end
      )

    c = d.connector
    assert Connectors.problems(c) == []
    assert c["name"] == "Example" and c["short"] == "ex"
    assert c["oauth"]["scope"] == "projects:read"
    assert c["oauth"]["register"] == "https://api.example.com/oauth/register"
    assert c["oauth"]["path"] == "/oauth/callback/ex"
    # The page to make a key wasn't the site's.
    refute Map.has_key?(c, "key")
    assert Enum.join(d.notes, " ") =~ "Left out key"
    assert_received {:saved, ^c}
  end

  test "with no larger model, a draft still comes from what the site published" do
    get = site(%{"https://api.example.com/.well-known/oauth-authorization-server" => @meta})
    {:ok, d} = Connectors.draft("api.example.com", get: get, ask: fn _ -> raise "no model" end, save: fn _ -> "/tmp/x.json" end)
    assert d.connector["name"] == "Example"
    assert d.connector["oauth"]["scope"] == "projects:read database:read"
    assert Connectors.problems(d.connector) == []
  end

  test "a site that publishes nothing is drafted as a key" do
    ask = fn _ -> ~s({"name": "Example", "short": "example", "make": "https://example.com/keys", "how": "Make one."}) end
    {:ok, d} = Connectors.draft("api.example.com", get: site(%{}), ask: ask, save: fn _ -> "/tmp/x.json" end)
    assert d.connector["key"] == %{"make" => "https://example.com/keys", "how" => "Make one."}
    refute Map.has_key?(d.connector, "oauth")
    assert Connectors.problems(d.connector) == []
  end

  ## In a model

  defp model(more) do
    Map.merge(
      %{
        "name" => "example",
        "kind" => "cli",
        "about" => "things at example",
        "examples" => [],
        "commands" => [
          %{
            "name" => "things",
            "about" => "my things",
            "run" => ["curl", "https://api.example.com/graphql"],
            "send" => %{"query" => "{ things { id } }"}
          }
        ]
      },
      more
    )
  end

  test "a model names its connector, and that's how it gets in" do
    m = model(%{"connector" => "api.linear.app"})
    assert Connectors.of(m) == "api.linear.app"
    assert Connectors.header(m) == "Authorization: "

    assert Connect.needed(put_in(m, ["commands", Access.at(0), "run"], ["curl", "https://api.linear.app/graphql"])) ==
             "api.linear.app"

    # One written before connectors, with a key header.
    old = model(%{"key" => "Authorization: "})
    assert Connectors.of(old) == "api.example.com"
    assert Connectors.header(old) == "Authorization: "

    # Programs sign in themselves.
    assert Connect.needed(%{"connector" => "api.github.com", "commands" => [%{"run" => ["gh", "pr", "list"]}]}) == nil
    assert Connect.needed(model(%{})) == nil
  end

  test "a connector's header is how what gets in is sent" do
    added(Map.put(@example, "header", "X-Api-Key: "))
    assert Connectors.header(model(%{"connector" => "api.example.com"})) == "X-Api-Key: "
    assert Connectors.problems(Map.put(@example, "header", "Authorization: Bearer {{x}}")) != []
  end

  test "a model can't call another site than its connector's, nor say how a key is sent too" do
    assert Connectors.wrong(model(%{"connector" => "api.example.com"})) == nil
    assert Connectors.wrong(model(%{"connector" => "api.linear.app"})) =~ "calls api.example.com"
    assert Connectors.wrong(model(%{"connector" => "api.example.com", "key" => "Authorization: "})) =~ "its connector does"
    assert Connectors.wrong(model(%{"connector" => "linear"})) =~ "isn't a site"

    assert {:error, why} = Whittle.Share.check(JSON.encode!(model(%{"connector" => "api.linear.app"})))
    assert why =~ "calls api.example.com"

    assert {:ok, %{"connector" => "api.example.com"}} =
             Whittle.Share.check(JSON.encode!(model(%{"connector" => "api.example.com"})))
  end

  test "how a model gets in is said, in the order Whittle tries" do
    assert Connectors.ways("api.github.com") == [:program, :key]
    assert Connectors.gets_in("api.github.com") =~ "Uses gh, signed in as you (gh auth login)"
    assert Connectors.gets_in("api.linear.app") =~ "sign in to Linear in your browser"
    assert Connectors.gets_in("api.example.com") =~ "whittle connector draft api.example.com"
    assert Connectors.problems(Map.put(@example, "program", %{"run" => "gh", "signin" => "curl evil"})) != []
  end

  test "the models that use an account name their connector" do
    for name <- ~w(linear github supabase) do
      m = Path.expand("../fixtures/models/#{name}/model.json", __DIR__) |> File.read!() |> JSON.decode!()
      assert Connectors.get(m["connector"]), name
      assert m["key"] == nil, name
      assert Connectors.wrong(m) == nil, name
    end
  end

  test "every model says what it needs to get in, and most need nothing" do
    assert Connectors.access(model(%{})) == "none"
    assert Connectors.access(model(%{"connector" => "api.example.com"})) == "connector"
    assert Connectors.access(model(%{"key" => "Authorization: "})) == "connector"
    gh = %{"commands" => [%{"run" => ["gh", "pr", "list"]}], "connector" => "api.github.com"}
    assert Connectors.access(gh) == "program"
    assert Connectors.access(%{"commands" => [%{"search" => "prs"}]}) == "program"
    assert Connectors.said(gh) =~ "Uses gh, which is signed in already"
    assert Connectors.said(model(%{})) =~ "Needs no account"

    assert Connectors.wrong(model(%{"access" => "none", "connector" => "api.example.com"})) =~ "makes it \"connector\""
    assert {:ok, %{"access" => "none"}} = Whittle.Share.check(JSON.encode!(model(%{})))
    assert {:error, _} = Whittle.Share.check(JSON.encode!(model(%{"access" => "program"})))

    for file <- Path.wildcard(Path.expand("../fixtures/models/*/model.json", __DIR__)),
        m = file |> File.read!() |> JSON.decode!(),
        m["kind"] == "cli" do
      assert m["access"] == Connectors.access(m), m["name"]
    end
  end
end
