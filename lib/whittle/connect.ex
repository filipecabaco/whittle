defmodule Whittle.Connect do
  @moduledoc """
  Connects a site, in the browser. Where the site lets apps sign in, that's all
  there is to it: see `Whittle.Login`. Otherwise there's a page for a key: where
  to make one, and a place to put it. It goes straight to the Keychain.

  The page is only there while it's wanted, and only for whoever Whittle opened
  it for, as its address can't be guessed. No model ever sees the key.
  """
  import Plug.Conn

  # A person has to make a key meanwhile.
  @wait 220_000

  # What's known of each site is in its connector: see `Whittle.Connectors`.
  alias Whittle.Connectors

  @doc "What people call a site."
  def name(host), do: if(c = Connectors.get(host), do: c["name"], else: host)

  @doc "A site, from what someone typed, or nil."
  def host(text) do
    text = String.downcase(text)

    Enum.find_value(Connectors.all(), fn {host, c} -> if text in [host, c["short"]], do: host end) ||
      if(text =~ ~r/\A[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:\d{1,5})?\z/ and text =~ ~r/[.:]|\Alocalhost/, do: text)
  end

  @doc "The command that does this, to tell someone."
  def command(host), do: "whittle connect #{if c = Connectors.get(host), do: c["short"], else: host}"

  def connected?(host), do: Whittle.Login.in?(host) or key?(host)

  defp key?(host) do
    match?(
      {_, 0},
      System.cmd("/usr/bin/security", ["find-generic-password", "-s", "whittle", "-a", host], stderr_to_stdout: true)
    )
  rescue
    _ -> false
  end

  @doc "The site a model's own addresses need signing in to or a key for, or nil. Its programs sign in themselves."
  def needed(m) do
    if Connectors.web_hosts(m) != [], do: Connectors.of(m)
  end

  @doc "Connects a site, and waits. Returns `:ok` or `{:error, why}`. `key: true` is for a key, even where there's signing in."
  def open(host, opts \\ []) do
    if Whittle.Login.offered?(host) and not Keyword.get(opts, :key, false), do: Whittle.Login.open(host), else: page(host, opts)
  end

  @doc "Forgets a site."
  def close(host) do
    out = Whittle.Login.out(host)

    key =
      System.cmd("/usr/bin/security", ["delete-generic-password", "-s", "whittle", "-a", host], stderr_to_stdout: true)

    case {out, key} do
      {:only_here, _} ->
        {:ok, "#{name(host)} is forgotten here, but couldn't be told. You can remove Whittle's access on its site."}

      {:none, {_, code}} when code != 0 ->
        {:error, "#{name(host)} isn't connected."}

      _ ->
        {:ok, "#{name(host)} is disconnected."}
    end
  end

  @doc "Asks for a token to save, as `Whittle.Secrets` keeps them, on a page of its own: `:ok` or `{:error, why}`. `open` is for tests."
  def token(s, open \\ nil) do
    save = fn _, value -> Whittle.Secrets.save(Map.put(s, :value, value)) end
    page(s.name, token: s, save: save, check: fn _, value -> Whittle.Secrets.value(value) end, open: open)
  end

  # `:open`, `:save`, `:check` and `:wait` are for tests.
  defp page(host, opts) do
    ref = make_ref()

    page = %{
      host: host,
      token: opts[:token],
      secret: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false),
      to: self(),
      ref: ref,
      save: opts[:save] || (&save/2),
      check: opts[:check] || (&check/2)
    }

    {:ok, server} =
      Bandit.start_link(
        plug: {__MODULE__, page},
        port: 0,
        ip: :loopback,
        startup_log: false,
        thousand_island_options: [shutdown_timeout: 500]
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    try do
      (opts[:open] || (&browser/1)).("http://127.0.0.1:#{port}/#{page.secret}")

      receive do
        {^ref, :saved} -> :ok
        {^ref, :cancelled} -> {:error, "#{name(host)} wasn't #{did(opts[:token])}."}
      after
        opts[:wait] || @wait -> {:error, "#{name(host)} wasn't #{did(opts[:token])} in time. Try again."}
      end
    after
      # So what's said last gets there.
      Process.sleep(if(opts[:open], do: 0, else: 500))
      Process.unlink(server)
      Supervisor.stop(server, :normal, 2000)
    end
  catch
    :exit, _ -> if(connected?(host), do: :ok, else: {:error, "#{name(host)} wasn't connected."})
  end

  defp browser(url), do: System.cmd("open", [url], stderr_to_stdout: true)

  ## The page

  def init(page), do: page

  def call(conn, page) do
    conn = fetch_cookies(conn) |> headers()

    cond do
      conn.host != "127.0.0.1" or not Plug.Crypto.secure_compare(Enum.join(conn.path_info, "/"), page.secret) ->
        send_resp(conn, 404, "Not found.")

      conn.method == "GET" ->
        html(conn, 200, form(page, nil))

      conn.method == "POST" and own?(conn) ->
        post(conn, page)

      true ->
        send_resp(conn, 403, "Not allowed.")
    end
  end

  defp own?(conn), do: get_req_header(conn, "origin") == ["http://127.0.0.1:#{conn.port}"]

  defp post(conn, page) do
    {:ok, body, conn} = read_body(conn, length: 10_000)
    said = URI.decode_query(body)
    key = String.trim(said["key"] || "")

    cond do
      said["cancel"] ->
        conn = html(conn, 200, done(if(page.token, do: "Not saved", else: "Not connected"), "You can close this page."))
        send(page.to, {page.ref, :cancelled})
        conn

      # Nothing that could be taken for more than a key where it's saved.
      not (key =~ ~r/\A[!#-\[\]-~]{8,1000}\z/) ->
        html(conn, 200, form(page, "That doesn't look like a key."))

      true ->
        with :ok <- page.check.(page.host, key), :ok <- page.save.(page.host, key) do
          conn = html(conn, 200, done("#{name(page.host)} is #{did(page.token)}", "You can close this page and go back."))
          send(page.to, {page.ref, :saved})
          conn
        else
          {:error, why} -> html(conn, 200, form(page, why))
        end
    end
  rescue
    _ -> html(conn, 200, form(page, "That didn't work. Try again."))
  end

  @doc false
  def headers(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
    )
  end

  @doc false
  def say(conn, status, title, words), do: html(conn, status, done(title, words))

  defp html(conn, status, body), do: conn |> put_resp_content_type("text/html") |> send_resp(status, body)

  defp did(token), do: if(token, do: "saved", else: "connected")

  defp form(%{token: %{} = s}, wrong) do
    layout("Save #{text(s.name)}", """
    <h1>Save #{text(s.name)}</h1>
    <form method="post" autocomplete="off">
      <label for="key">Paste the token here</label>
      <input id="key" name="key" type="password" autofocus autocomplete="off" spellcheck="false">
      #{if wrong, do: ~s(<p class="wrong" role="alert">#{text(wrong)}</p>), else: ""}
      <div class="row"><button>Save</button><button class="plain" name="cancel" value="1">Cancel</button></div>
    </form>
    <p class="small">It's saved in your Mac's Keychain. Without asking you, it can be #{text(Whittle.Secrets.for_what(s))}. For anything else, Whittle asks first. Models only ever see its name.</p>
    """)
  end

  defp form(page, wrong) do
    known = (Connectors.get(page.host) || %{})["key"] || %{}
    site = text(name(page.host))

    layout("Connect #{site}", """
    <h1>Connect #{site}</h1>
    <ol>
      <li>#{if known["make"], do: ~s(<a class="button" href="#{text(known["make"])}" target="_blank" rel="noopener noreferrer">Make a key in #{site}</a><p>#{text(known["how"] || "")}</p>), else: "<p>Make a key at #{site}. #{text(known["how"] || "")}</p>"}</li>
      <li>
        <form method="post" autocomplete="off">
          <label for="key">Paste it here</label>
          <input id="key" name="key" type="password" autofocus autocomplete="off" spellcheck="false">
          #{if wrong, do: ~s(<p class="wrong" role="alert">#{text(wrong)}</p>), else: ""}
          <div class="row"><button>Connect</button><button class="plain" name="cancel" value="1">Cancel</button></div>
        </form>
      </li>
    </ol>
    <p class="small">It's saved in your Mac's Keychain and only ever sent to #{text(page.host)}.</p>
    """)
  end

  defp done(title, words), do: layout(title, "<h1>#{text(title)}</h1><p>#{text(words)}</p>")

  defp layout(title, body) do
    """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
    <title>#{title} · Whittle</title><style>
    :root{color-scheme:light dark;--bg:#f6f6f7;--card:#fff;--ink:#17181a;--soft:#6a6d73;--line:#dcdde0;--go:#5b5bd6;--on:#fff;--wrong:#b42318}
    @media(prefers-color-scheme:dark){:root{--bg:#0f1012;--card:#18191c;--ink:#ededef;--soft:#9b9ea6;--line:#303238;--go:#8f8ff5;--on:#101114;--wrong:#ff9b8f}}
    *{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--ink);font:15px/1.5 -apple-system,system-ui,sans-serif;padding:24px}
    main{width:100%;max-width:420px;background:var(--card);border:1px solid var(--line);border-radius:14px;padding:32px}
    h1{font-size:22px;line-height:1.25;margin:0 0 20px;letter-spacing:-.01em}main>h1:nth-last-child(2){margin-bottom:8px}
    ol{list-style:none;margin:0;padding:0}li+li{border-top:1px solid var(--line);margin-top:20px;padding-top:20px}
    p{margin:10px 0 0;color:var(--soft)}h1+p{margin:0}label{display:block;font-weight:600;margin-bottom:8px}
    input{width:100%;font:inherit;padding:10px 12px;border:1px solid var(--line);border-radius:8px;background:var(--bg);color:inherit}
    .row{display:flex;gap:8px;margin-top:14px}button,.button{display:inline-block;font:inherit;font-weight:600;padding:9px 16px;border-radius:8px;border:1px solid var(--go);background:var(--go);color:var(--on);text-decoration:none;cursor:pointer}
    .plain{background:none;border-color:var(--line);color:inherit}.button{background:none;color:var(--go)}
    :focus-visible{outline:2px solid var(--go);outline-offset:2px}.wrong{color:var(--wrong)}.small{font-size:13px;margin-top:24px}
    </style></head><body><main>#{body}</main></body></html>
    """
  end

  defp text(words), do: Plug.HTML.html_escape(words)

  ## The key

  # Whether the site takes it, where its connector says how. Only ever to that site.
  defp check(host, key) do
    case (Connectors.get(host) || %{})["key"] do
      %{"check" => %{"url" => url} = c} ->
        args = [
          "-sS",
          "-m",
          "15",
          "--proto",
          "=https",
          "--max-redirs",
          "0",
          "--variable",
          "%WHITTLE_KEY",
          "--expand-header",
          "Authorization: {{WHITTLE_KEY}}"
        ]

        args = args ++ if(q = c["graphql"], do: ["--json", JSON.encode!(%{query: q})], else: ["-f"]) ++ [url]

        case System.cmd("/usr/bin/curl", args, env: [{"WHITTLE_KEY", key}], stderr_to_stdout: true) do
          {out, 0} -> if out =~ (c["has"] || ""), do: :ok, else: {:error, "#{name(host)} didn't accept that key."}
          {_, 22} -> {:error, "#{name(host)} didn't accept that key."}
          _ -> {:error, "Couldn't reach #{name(host)}. Try again."}
        end

      _ ->
        :ok
    end
  end

  # What a program's started with can be seen by others, so it's told the key once it's running.
  @saving ~S"""
  my $key = <STDIN>; chomp $key;
  open(my $to, "|-", "/usr/bin/security", "-i") or exit 1;
  print $to qq(add-generic-password -U -s "$ARGV[1]" -a "$ARGV[0]" -w "$key"\n);
  close $to; exit($? >> 8);
  """

  @doc false
  def save(host, key, service \\ "whittle") do
    port =
      Port.open({:spawn_executable, "/usr/bin/perl"}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["-e", @saving, host, service]
      ])

    Port.command(port, key <> "\n")
    saved(port)

    case System.cmd("/usr/bin/security", ["find-generic-password", "-s", service, "-a", host, "-w"], stderr_to_stdout: true) do
      {out, 0} -> if String.trim(out) == key, do: :ok, else: {:error, "The Keychain didn't keep it. Try again."}
      _ -> {:error, "The Keychain wouldn't keep it. Is it locked?"}
    end
  end

  defp saved(port) do
    receive do
      {^port, {:exit_status, _}} -> :ok
      {^port, _} -> saved(port)
    after
      30_000 -> Port.close(port)
    end
  end
end
