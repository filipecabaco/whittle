defmodule Whittle.Connectors do
  @moduledoc """
  What Whittle knows about each site a model gets into: its name, and the ways
  in it offers. A connector is data, so a new site needs no new code. How each
  way works is code, written once and tested: `Whittle.Login` signs in with
  OAuth, and `Whittle.Connect` takes a key the person makes.

  Whittle chooses the way, not the model: signing in where the site offers it,
  otherwise a key. A model only says which site it calls.

  Some come with Whittle, in `priv/connectors`. Others are added by the person,
  with `whittle connector add`, into `~/.whittle/connectors`. One can't change
  one that comes with Whittle.

  A connector never holds a secret. Signing in uses either an app Whittle has
  registered with the site (`client`), or one Whittle registers on this Mac the
  first time it's used (`register`, RFC 7591). Either way it's an app that can't
  keep a secret, so a site that insists on one can only be connected with a key.
  """
  alias Whittle.Models

  # Asking for more than reading.
  @more ~r/write|create|admin|delete|manage|full|\*|\brepo\b/i

  @top ~w(host name short header program oauth key)
  @oauth ~w(client register authorize token revoke scope port path)
  @key ~w(make how check)
  @check ~w(url graphql has)

  @doc "Where the person's own are kept."
  def dir, do: Path.join(Models.home(), "connectors")

  @doc "Those that come with Whittle, by site."
  def builtin, do: from(Path.join(Models.priv(), "connectors"))

  @doc "Every one, by site. One that comes with Whittle can't be changed."
  def all, do: Map.merge(from(dir()), builtin())

  @doc "A site's, or nil."
  def get(host) when is_binary(host), do: all()[host]
  def get(_), do: nil

  defp from(folder) do
    for file <- Path.wildcard(Path.join(folder, "*.json")),
        %{"host" => host} = c <- [Models.read_json(file, %{})],
        is_binary(host) and Path.basename(file, ".json") == host and problems(c) == [],
        into: %{},
        do: {host, c}
  end

  @doc "How Whittle gets in, in the order it tries them: a signed-in `:program`, `:oauth`, then a `:key`."
  def ways(host) do
    case get(host) do
      nil -> [:key]
      c -> for {k, way} <- [{"program", :program}, {"oauth", :oauth}, {"key", :key}], c[k] || way == :key, do: way
    end
  end

  ## In a model

  @doc """
  The site whose connector a model uses, or nil. A model names it in
  `"connector"`, by its host, so it's the same on every Mac. One written
  before that has a `"key"` header instead, and goes to one site.
  """
  def of(%{"connector" => host}) when is_binary(host), do: host
  def of(%{"key" => key} = m) when is_binary(key), do: m |> web_hosts() |> List.first()
  def of(_), do: nil

  @doc "How what gets in is sent, for a model's own address: its connector's header, or its own."
  def header(%{"connector" => host}) when is_binary(host), do: (get(host) || %{})["header"] || "Authorization: "
  def header(m), do: m["key"]

  @doc "The sites a model's curl commands call."
  def web_hosts(m) do
    lists = for {_, %{} = c} <- m["lists"] || %{}, do: c

    for %{"run" => ["curl", url | _]} <- (m["commands"] || []) ++ lists, uniq: true, do: URI.parse(url).host
  end

  @doc "What's wrong with how a model names its connector, or nil."
  def wrong(m) do
    host = m["connector"]

    cond do
      m["access"] != nil and m["access"] != access(m) ->
        "says its access is #{inspect(m["access"])}, but what it runs makes it #{inspect(access(m))}"

      host == nil ->
        nil

      problems(%{"host" => host, "name" => "x", "short" => "x"}) != [] ->
        "names a connector that isn't a site, such as api.linear.app"

      m["key"] != nil ->
        "has a connector, so it doesn't say how a key is sent: its connector does"

      bad = Enum.find(web_hosts(m), &(&1 != host)) ->
        "calls #{bad}, but its connector is #{host}"

      true ->
        nil
    end
  end

  @doc """
  What a model needs to get in, from what it runs: `"none"`, as most need
  nothing; `"program"`, when it runs a program that's signed in already, such
  as `gh`, so Whittle keeps nothing; or `"connector"`, when Whittle signs in or
  sends a key for it. Every model says it, in `"access"`, and it must be this.
  """
  def access(m) do
    runs = for c <- m["commands"] || [], is_map(c), do: if(c["search"], do: "gh", else: List.first(c["run"] || []))

    cond do
      web_hosts(m) != [] and of(m) != nil -> "connector"
      Enum.any?(runs, &(&1 in signed_in())) -> "program"
      true -> "none"
    end
  end

  # The programs connectors say are signed in already.
  defp signed_in, do: for({_, %{"program" => %{"run" => run}}} <- all(), do: run)

  @doc "What a model needs to get in, for the person."
  def said(m) do
    case access(m) do
      "none" -> "Needs no account: Whittle signs in to nothing for it."
      "program" -> "Uses #{program(m)}, which is signed in already: Whittle keeps nothing for it."
      "connector" -> gets_in(of(m))
    end
  end

  defp program(m) do
    runs = for c <- m["commands"] || [], is_map(c), do: if(c["search"], do: "gh", else: List.first(c["run"] || []))
    runs |> Enum.filter(&(&1 in signed_in())) |> Enum.uniq() |> Enum.join(" and ")
  end

  @doc "How a model gets into a site, for the person."
  def gets_in(host) do
    c = get(host)

    case ways(host) do
      [:program | _] -> "Uses #{c["program"]["run"]}, signed in as you#{if s = c["program"]["signin"], do: " (#{s})"}."
      [:oauth | _] -> "You sign in to #{c["name"]} in your browser."
      _ when c != nil -> "Uses the key you've saved for #{c["name"]}."
      _ -> "Uses the key you've saved for #{host}. There's no connector for it yet: whittle connector draft #{host}"
    end
  end

  @doc """
  How to sign in, with atom keys, or nil. `client` is nil until Whittle has
  registered itself, where the site lets it.
  """
  def oauth(host) do
    with %{"oauth" => o} <- get(host) do
      %{
        client: o["client"] || clients()[host],
        register: o["register"],
        authorize: o["authorize"],
        token: o["token"],
        revoke: o["revoke"],
        scope: o["scope"],
        port: o["port"],
        path: o["path"]
      }
    else
      _ -> nil
    end
  end

  @doc "Asked for: each scope, from `scope`."
  def scopes(scope) when is_binary(scope), do: String.split(scope, ~r/[ ,]+/, trim: true)
  def scopes(scope) when is_list(scope), do: scope
  def scopes(_), do: []

  ## Checking one

  @doc "What's wrong with one, as sentences. None is right."
  def problems(c) when is_map(c) do
    host = c["host"]

    cond do
      not (is_binary(host) and host =~ ~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z/) ->
        ["Its host isn't a site's name, such as api.example.com."]

      true ->
        List.flatten([
          extra(c, @top, "it"),
          unless(text?(c["name"], 40), do: "Its name should be what people call the site, in a few words."),
          unless(is_binary(c["short"]) and c["short"] =~ ~r/\A[a-z0-9][a-z0-9-]{0,30}\z/,
            do: "Its short name should be a word people type, such as linear."
          ),
          unless(c["header"] == nil or header?(c["header"]),
            do: "Its header should be how the site wants it sent, such as \"Authorization: Bearer \"."
          ),
          program_problems(c["program"]),
          oauth_problems(c["oauth"], host),
          key_problems(c["key"], host)
        ])
        |> Enum.reject(&is_nil/1)
    end
  end

  def problems(_), do: ["It isn't a connector."]

  @doc false
  def header?(h), do: is_binary(h) and h =~ ~r/\A[A-Za-z][A-Za-z-]{0,40}: ?([A-Za-z]{1,20} )?\z/

  defp program_problems(nil), do: nil

  defp program_problems(%{"run" => run} = p) when is_binary(run) do
    [
      extra(p, ~w(run signin), "program"),
      unless(run =~ ~r/\A[a-z][a-z0-9-]{0,30}\z/, do: "Its program should be a program's name, such as gh."),
      unless(p["signin"] == nil or (text?(p["signin"], 80) and String.starts_with?(p["signin"], run <> " ")),
        do: "How to sign in should be that program's own command, such as gh auth login."
      )
    ]
  end

  defp program_problems(_), do: "program should say which program, such as {\"run\": \"gh\"}."

  defp oauth_problems(nil, _), do: []

  defp oauth_problems(o, host) when is_map(o) do
    urls = for k <- ~w(authorize token revoke register), is_binary(o[k]), do: o[k]

    [
      extra(o, @oauth, "oauth"),
      unless(is_binary(o["authorize"]) and is_binary(o["token"]), do: "Signing in needs authorize and token."),
      case {o["client"], o["register"]} do
        {c, nil} when is_binary(c) -> unless(c =~ ~r/\A[!-~]{1,200}\z/, do: "Its client isn't an app's id.")
        {nil, r} when is_binary(r) -> nil
        _ -> "Signing in needs either the client Whittle registered, or where Whittle registers itself, not both."
      end,
      for(u <- urls, not https?(u), do: "#{u} isn't https."),
      for(
        u <- urls,
        https?(u) and not same_site?(u, host),
        do: "#{URI.parse(u).host} isn't #{parent(host)}, so Whittle won't sign in there."
      ),
      cond do
        not text?(o["scope"], 300) or scopes(o["scope"]) == [] -> "It should ask for a scope, the least that reads."
        bad = Enum.find(scopes(o["scope"]), &(&1 =~ @more or not (&1 =~ ~r/read/i))) -> "#{bad} isn't only reading."
        true -> nil
      end,
      unless(o["port"] in 1024..65_535, do: "It needs a fixed port to come back to, from 1024 to 65535."),
      unless(is_binary(o["path"]) and o["path"] =~ ~r"\A/[a-z0-9/_-]{1,80}\z",
        do: "It needs a path to come back to, such as /oauth/callback/linear."
      )
    ]
  end

  defp oauth_problems(_, _), do: "oauth should be an object."

  defp key_problems(nil, _), do: []

  defp key_problems(k, host) when is_map(k) do
    check = k["check"]

    [
      extra(k, @key, "key"),
      if(k["make"] && not (https?(k["make"]) and same_site?(k["make"], host)),
        do: "Where to make a key should be an https page of #{parent(host)}."
      ),
      if(k["how"] && not text?(k["how"], 300), do: "How to make one should be a sentence or two."),
      cond do
        check == nil ->
          nil

        not is_map(check) ->
          "Its check should be an object."

        true ->
          [
            extra(check, @check, "check"),
            unless(https?(check["url"]) and URI.parse(check["url"]).host == host,
              do: "Its check should be an https address of #{host}, as that's the only place the key goes."
            ),
            if(check["graphql"] && not (text?(check["graphql"], 300) and check["graphql"] =~ ~r/\A\s*(query\b|\{)/),
              do: "Its check's graphql should be a query."
            ),
            if(check["has"] && not text?(check["has"], 100), do: "Its check's has should be a little text.")
          ]
      end
    ]
  end

  defp key_problems(_, _), do: "key should be an object."

  defp extra(map, allowed, what) do
    case Map.keys(map) -- allowed do
      [] -> nil
      more -> "#{Enum.join(more, ", ")} can't be in #{what}. Nothing secret is ever kept in a connector."
    end
  end

  defp text?(t, most), do: is_binary(t) and String.trim(t) != "" and String.length(t) <= most

  defp https?(u),
    do: is_binary(u) and match?(%URI{scheme: "https", host: h, userinfo: nil} when is_binary(h) and h != "", URI.parse(u))

  @doc false
  def same_site?(url, host) do
    to = URI.parse(url).host || ""
    p = parent(host)
    to == host or to == p or String.ends_with?(to, "." <> p)
  end

  @doc false
  def parent(host), do: host |> String.split(".") |> Enum.take(-2) |> Enum.join(".")

  ## Keeping them

  @doc "Adds one the person agreed to. It replaces theirs for that site."
  def add(c) do
    host = c["host"]

    cond do
      (why = problems(c)) != [] ->
        {:error, Enum.join(why, "\n")}

      Map.has_key?(builtin(), host) ->
        {:error, "#{c["name"]} comes with Whittle, so it can't be changed."}

      clash = Enum.find(Map.values(all()), &(&1["short"] == c["short"] and &1["host"] != host)) ->
        {:error, "#{clash["name"]} is called #{c["short"]} already. Give it another short name."}

      true ->
        Models.private_dir!(dir())
        File.write!(Path.join(dir(), host <> ".json"), JSON.encode!(c))
        forget_client(host)
        {:ok, "#{c["name"]} is added. Connect it with: whittle connect #{c["short"]}"}
    end
  end

  @doc "Removes one the person added."
  def remove(host) do
    file = Path.join(dir(), host <> ".json")

    cond do
      Map.has_key?(builtin(), host) -> {:error, "#{get(host)["name"]} comes with Whittle, so it can't be removed."}
      not File.exists?(file) -> {:error, "There's no connector for #{host}."}
      true -> removed(file, host)
    end
  end

  defp removed(file, host) do
    File.rm!(file)
    forget_client(host)
    {:ok, "#{host} is removed."}
  end

  ## Apps Whittle registered itself as

  defp clients_file, do: Path.join(dir(), "clients.json")

  @doc false
  def clients, do: Models.read_json(clients_file(), %{})

  @doc false
  def keep_client(host, id) do
    Models.private_dir!(dir())
    File.write!(clients_file(), JSON.encode!(Map.put(clients(), host, id)))
  end

  defp forget_client(host) do
    if Map.has_key?(clients(), host), do: File.write!(clients_file(), JSON.encode!(Map.delete(clients(), host)))
    true
  end

  @doc """
  Registers Whittle with a site as an app that can't keep a secret (RFC 7591),
  coming back to `back`. Returns `{:ok, id}` or `{:error, why}`. `post` is for tests.
  """
  def register(host, back, post \\ &post_json/2) do
    o = oauth(host)
    name = get(host)["name"]
    or_key = "Connect it with a key instead: whittle connect #{get(host)["short"]} key"

    case registered(o.register, o.scope, back, post) do
      {:ok, id} ->
        keep_client(host, id)
        {:ok, id}

      {:error, :secret} ->
        {:error, "#{name} gave Whittle a secret, which it doesn't keep. #{or_key}"}

      {:error, :odd} ->
        {:error, "#{name} gave Whittle an odd id, so it wasn't kept."}

      {:error, :no} ->
        {:error, "#{name} wouldn't let Whittle register. #{or_key}"}

      {:error, :unreachable} ->
        {:error, "Couldn't reach #{name}. Try again."}
    end
  end

  @doc "Registers at `url`, asking for `scope`, or nil for none named: `{:ok, id}`, or `{:error, :secret | :odd | :no | :unreachable}`."
  def registered(url, scope, back, post \\ &post_json/2) do
    body = %{
      client_name: "Whittle",
      redirect_uris: [back],
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"],
      token_endpoint_auth_method: "none"
    }

    case post.(url, if(scope, do: Map.put(body, :scope, scope), else: body)) do
      {:ok, status, %{"client_id" => id} = got} when status in [200, 201] and is_binary(id) ->
        cond do
          is_binary(got["client_secret"]) and got["client_secret"] != "" -> {:error, :secret}
          not (id =~ ~r/\A[!-~]{1,200}\z/) -> {:error, :odd}
          true -> {:ok, id}
        end

      {:ok, _, _} ->
        {:error, :no}

      _ ->
        {:error, :unreachable}
    end
  end

  defp post_json(url, body) do
    case Req.post(url, json: body, redirect: false, retry: false, receive_timeout: 15_000) do
      {:ok, %{status: status, body: body}} -> {:ok, status, decoded(body)}
      _ -> :unreachable
    end
  end

  defp decoded(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, m} -> m
      _ -> body
    end
  end

  defp decoded(body), do: body

  ## Finding out how to get in

  @doc """
  What a site publishes about signing in: RFC 9728's protected resource, then
  RFC 8414's authorization server. Only https, no redirects followed, and
  nothing of the person's is sent. Returns a map of what was found, with
  `notes` for the person. `get` is for tests.
  """
  def discover(host, get \\ &get_json/1) do
    resource = well_known(get, "https://#{host}", "oauth-protected-resource")

    servers =
      case resource do
        %{"authorization_servers" => [_ | _] = s} -> Enum.filter(s, &https?/1)
        _ -> ["https://#{host}", "https://#{parent(host)}"]
      end

    meta =
      Enum.find_value(Enum.take(Enum.uniq(servers), 3), fn s ->
        Enum.find_value(["oauth-authorization-server", "openid-configuration"], fn kind ->
          case well_known(get, s, kind) do
            %{"authorization_endpoint" => a, "token_endpoint" => t} = m when is_binary(a) and is_binary(t) -> m
            _ -> nil
          end
        end)
      end)

    facts(host, resource, meta)
  end

  defp facts(host, resource, nil) do
    %{
      host: host,
      resource: resource != nil,
      oauth: nil,
      scopes: list(resource && resource["scopes_supported"]),
      notes: [
        "#{host} doesn't publish how apps sign in, so it's connected with a key unless someone registers Whittle as its app."
      ]
    }
  end

  defp facts(host, resource, m) do
    o = %{
      "authorize" => m["authorization_endpoint"],
      "token" => m["token_endpoint"],
      "revoke" => m["revocation_endpoint"],
      "register" => m["registration_endpoint"]
    }

    o = for {k, v} <- o, is_binary(v), into: %{}, do: {k, v}
    s256 = "S256" in list(m["code_challenge_methods_supported"])
    code = list(m["response_types_supported"]) == [] or "code" in list(m["response_types_supported"])
    # RFC 8414: with none said, a client needs a secret.
    public = "none" in list(m["token_endpoint_auth_methods_supported"])
    elsewhere = for {_, u} <- o, not (https?(u) and same_site?(u, host)), uniq: true, do: URI.parse(u).host || u

    notes =
      [
        unless(s256, do: "It doesn't offer PKCE with S256, which Whittle needs."),
        unless(code, do: "It doesn't offer the authorization code flow."),
        unless(public, do: "It only signs in apps that keep a secret, which Whittle can't."),
        if(elsewhere != [], do: "It signs in at #{Enum.join(elsewhere, ", ")}, which isn't #{parent(host)}."),
        if(s256 and code and public and o["register"] == nil,
          do: "Apps can't register themselves, so someone has to register Whittle as one and put its id in client."
        )
      ]
      |> Enum.reject(&is_nil/1)

    %{
      host: host,
      resource: resource != nil,
      oauth: if(s256 and code and public and elsewhere == [], do: o),
      scopes: Enum.uniq(list(m["scopes_supported"]) ++ list(resource && resource["scopes_supported"])),
      notes: notes
    }
  end

  defp list(l) when is_list(l), do: Enum.filter(l, &is_binary/1)
  defp list(_), do: []

  # RFC 8414: an issuer with a path has it after the well-known part.
  defp well_known(get, base, kind) do
    %URI{scheme: "https", host: h, path: p} = URI.parse(base)
    p = if p in [nil, "/"], do: "", else: String.trim_trailing(p, "/")

    case get.("https://#{h}/.well-known/#{kind}#{p}") do
      {:ok, 200, %{} = m} -> m
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc false
  def get_json(url) do
    case Req.get(url, redirect: false, retry: false, receive_timeout: 10_000) do
      {:ok, %{status: status, body: body}} -> {:ok, status, decoded(body)}
      _ -> :unreachable
    end
  end

  ## Drafting one

  @doc """
  Drafts a connector for a site: what it publishes, then a larger model for
  what it doesn't, such as its name and where to make a key. Every part is
  checked, and what doesn't pass is left out. Nothing is added: the person adds
  it with `whittle connector add`. `:get`, `:ask` and `:save` are for tests.
  """
  def draft(host, opts \\ []) do
    found = discover(host, opts[:get] || (&get_json/1))
    said = asked(found, opts[:ask] || (&Whittle.Teacher.ask(&1, most: 600, wait: 120_000)))

    oauth =
      with %{"register" => _} = o <- found.oauth,
           [_ | _] = picked <- picked(said["scope"], found.scopes) do
        o
        |> Map.take(~w(authorize token revoke register))
        |> Map.merge(%{"scope" => Enum.join(picked, " "), "port" => port(host), "path" => "/oauth/callback/#{short(said, host)}"})
      else
        _ -> nil
      end

    key = for {k, v} <- %{"make" => said["make"], "how" => said["how"]}, is_binary(v), into: %{}, do: {k, v}

    c =
      %{"host" => host, "name" => name(said, host), "short" => short(said, host), "oauth" => oauth, "key" => key}
      |> Enum.reject(fn {_, v} -> v in [nil, %{}] end)
      |> Map.new()

    {c, dropped} = passing(c)
    asks = scopes(get_in(c, ["oauth", "scope"]))
    many = if length(asks) > 3, do: ["It asks for #{length(asks)} scopes. Take out any it doesn't need."], else: []

    notes =
      found.notes ++
        cond do
          found.oauth == nil or oauth != nil or found.oauth["register"] == nil ->
            []

          found.scopes == [] ->
            ["It doesn't say which scopes it has, so it's connected with a key until someone sets one."]

          true ->
            ["No scope that only reads was chosen, so it's connected with a key. Put the scopes it needs under oauth.scope."]
        end ++
        dropped ++ many

    file = (opts[:save] || (&save_draft/1)).(c)
    {:ok, %{connector: c, notes: notes, saved: file}}
  end

  defp asked(found, ask) do
    prompt = """
    An app needs to call the API at https://#{found.host} for a person. About the company or
    product that runs that API, answer with only a JSON object:
    {"name": the product's name, as people call it (for api.github.com: GitHub),
     "short": that name as one lowercase word to type,
     "scope": the fewest scopes below that let it read the person's main things there, as a list,
     "make": the https page of that service where a person makes an API key, if you know it, else null,
     "how": one plain sentence on making a key there that only reads, else null}
    Scopes that only read: #{if (r = reading(found.scopes)) == [], do: "none", else: Enum.join(r, ", ")}
    """

    with text when is_binary(text) <- ask.([%{role: "user", content: prompt}]),
         [json] <- Regex.run(~r/\{.*\}/s, text),
         {:ok, %{} = m} <- JSON.decode(json) do
      m
    else
      _ -> %{}
    end
  rescue
    _ -> %{}
  catch
    :exit, _ -> %{}
  end

  # Only scopes the site said it has, and only those that read.
  defp reading(scopes), do: Enum.filter(scopes, &(&1 =~ ~r/read/i and not (&1 =~ @more)))

  defp picked(said, scopes) do
    said = if is_list(said), do: said, else: scopes(said)
    from = reading(scopes)

    # With none chosen, all that read, if they're few.
    case Enum.filter(said, &(&1 in from)) do
      [] when length(from) <= 3 -> from
      [] -> []
      p -> p
    end
  end

  defp name(said, host),
    do:
      if(text?(said["name"], 40),
        do: String.trim(said["name"]),
        else: host |> parent() |> String.split(".") |> hd() |> String.capitalize()
      )

  defp short(said, host) do
    s = if is_binary(said["short"]), do: String.downcase(said["short"]), else: ""
    if s =~ ~r/\A[a-z0-9][a-z0-9-]{0,30}\z/, do: s, else: host |> parent() |> String.split(".") |> hd()
  end

  # A fixed port for each site, so what's registered stays right.
  defp port(host), do: 43_200 + :erlang.phash2(host, 700)

  # Drops a way in that doesn't pass, and says why.
  defp passing(c) do
    Enum.reduce(["oauth", "key"], {c, []}, fn part, {c, notes} ->
      case Map.has_key?(c, part) && problems(Map.drop(c, ["oauth", "key"] -- [part])) do
        [_ | _] = why -> {Map.delete(c, part), notes ++ ["Left out #{part}: " <> Enum.join(why, " ")]}
        _ -> {c, notes}
      end
    end)
  end

  defp save_draft(c) do
    folder = Path.join(dir(), "drafts")
    Models.private_dir!(folder)
    file = Path.join(folder, c["host"] <> ".json")
    File.write!(file, JSON.encode!(c))
    file
  end

  ## Saying it

  @doc "What it is and how Whittle gets in, for the person."
  def shown(c) do
    o = c["oauth"]
    k = c["key"] || %{}

    [
      "#{c["name"]} (#{c["host"]}), connected with: whittle connect #{c["short"]}",
      if(p = c["program"], do: "  Its programs use #{p["run"]}, signed in as you#{if p["signin"], do: ": " <> p["signin"]}"),
      if(o, do: "  You sign in at #{URI.parse(o["authorize"]).host}, in your browser. It asks for: #{o["scope"]}"),
      if(o && o["register"], do: "  The first time, Whittle registers itself with #{c["name"]} as an app, at #{o["register"]}"),
      if(o && o["client"], do: "  As the app #{o["client"]}"),
      if(o, do: "  Or with a key you make: whittle connect #{c["short"]} key", else: "  With a key you make."),
      if(k["make"], do: "  Make one at #{k["make"]}#{if k["how"], do: ". " <> k["how"]}"),
      if(k["check"], do: "  The key is tried at #{k["check"]["url"]} before it's kept.")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end
end
