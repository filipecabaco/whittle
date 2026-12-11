defmodule Whittle.Login do
  @moduledoc """
  Signs in to a site with OAuth, in the browser, so there's no key to make or paste.

  It's the flow for apps that can't keep a secret (RFC 8252): the site comes back
  to this Mac with a code, which is worth nothing without a proof only this
  process has (PKCE). What it's given can only read, lasts a day, and is kept in
  the Keychain, along with what gets the next one.
  """
  import Plug.Conn
  alias Whittle.Connect

  # A client's id isn't a secret. The site only comes back to the address it was registered with.
  @sites %{
    "api.linear.app" => %{
      client: "17a8b9b39ebdd14c9c2e600f1ac51141",
      authorize: "https://linear.app/oauth/authorize",
      token: "https://api.linear.app/oauth/token",
      revoke: "https://api.linear.app/oauth/revoke",
      scope: "read",
      port: 43_117,
      path: "/oauth/callback/linear"
    }
  }

  @wait 220_000
  # One that's nearly over is changed for the next.
  @nearly 120

  @doc false
  def sites, do: @sites

  @doc "Whether a site has one."
  def offered?(host), do: is_map_key(@sites, host)

  @doc "Whether someone's signed in."
  def in?(host, run \\ &run/2), do: offered?(host) and kept(host, run) != nil

  @doc """
  Signs in. Returns `:ok` or `{:error, why}`. `:open`, `:post`, `:save`, `:port`
  and `:wait` are for tests.
  """
  def open(host, opts \\ []) do
    site = @sites[host]
    port = opts[:port] || site.port
    ref = make_ref()
    verifier = random(48)

    page = %{
      host: host,
      site: site,
      state: random(32),
      verifier: verifier,
      back: "http://127.0.0.1:#{port}#{site.path}",
      once: :atomics.new(1, []),
      to: self(),
      ref: ref,
      post: opts[:post] || (&post/2),
      save: opts[:save] || (&save/2)
    }

    with :ok <- free(port) do
      {:ok, server} =
        Bandit.start_link(
          plug: {__MODULE__, page},
          port: port,
          ip: :loopback,
          startup_log: false,
          thousand_island_options: [shutdown_timeout: 500]
        )

      try do
        (opts[:open] || (&browser/1)).(address(page))

        receive do
          {^ref, result} -> result
        after
          opts[:wait] || @wait -> {:error, "#{Connect.name(host)} wasn't connected in time. Try again."}
        end
      after
        # So what's said last gets there.
        Process.sleep(if(opts[:open], do: 0, else: 500))
        Process.unlink(server)
        Supervisor.stop(server, :normal, 2000)
      end
    end
  catch
    :exit, _ -> if(in?(host), do: :ok, else: {:error, "#{Connect.name(host)} wasn't connected."})
  end

  @doc "What gets in, as `{:ok, token}`, `:none` or `{:error, why}`. `:run`, `:post` and `:save` are for tests."
  def token(host, opts \\ []) do
    run = opts[:run] || (&run/2)

    case offered?(host) && kept(host, run) do
      %{} = had ->
        if fresh?(had),
          do: {:ok, had["access"]},
          else: :global.trans({{__MODULE__, host}, self()}, fn -> renewed(host, run, opts) end)

      _ ->
        :none
    end
  end

  @doc "Forgets one that was refused, unless there's a newer one already."
  def refused(host, token, run \\ &run/2) do
    case kept(host, run) do
      %{"access" => ^token} -> drop(host, run)
      _ -> :ok
    end
  end

  @doc "Signs out, here and on the site. `:run` and `:post` are for tests."
  def out(host, opts \\ []) do
    run = opts[:run] || (&run/2)

    with true <- offered?(host), %{} = had <- kept(host, run) do
      token = had["refresh"] || had["access"]
      told = (opts[:post] || (&post/2)).(@sites[host].revoke, token: token, client_id: @sites[host].client)
      drop(host, run)
      if match?({:ok, 200, _}, told), do: :ok, else: :only_here
    else
      _ -> :none
    end
  end

  ## Signing in

  defp address(page) do
    site = page.site

    "#{site.authorize}?" <>
      URI.encode_query(
        response_type: "code",
        client_id: site.client,
        redirect_uri: page.back,
        scope: site.scope,
        state: page.state,
        code_challenge: Base.url_encode64(:crypto.hash(:sha256, page.verifier), padding: false),
        code_challenge_method: "S256",
        # Always shown what they're agreeing to.
        prompt: "consent"
      )
  end

  defp random(n), do: Base.url_encode64(:crypto.strong_rand_bytes(n), padding: false)
  defp browser(url), do: System.cmd("open", [url], stderr_to_stdout: true)

  defp free(port) do
    case :gen_tcp.listen(port, ip: {127, 0, 0, 1}, reuseaddr: true) do
      {:ok, socket} -> :gen_tcp.close(socket)
      _ -> {:error, "Another sign-in is open, perhaps in another app. Finish that one first."}
    end
  end

  def init(page), do: page

  def call(conn, page) do
    conn = conn |> Connect.headers() |> fetch_query_params()
    said = conn.query_params

    cond do
      conn.host != "127.0.0.1" or conn.method != "GET" or conn.request_path != page.site.path ->
        send_resp(conn, 404, "Not found.")

      # Anyone could have sent the browser here, so it keeps waiting.
      not Plug.Crypto.secure_compare(text(said["state"]), page.state) ->
        Connect.say(conn, 400, "That wasn't Whittle's", "Go back and try again.")

      :atomics.add_get(page.once, 1, 1) > 1 ->
        Connect.say(conn, 400, "That's been used", "You can close this page.")

      true ->
        result = came(said, page)
        name = Connect.name(page.host)

        conn =
          case result do
            :ok -> Connect.say(conn, 200, "#{name} is connected", "You can close this page and go back.")
            {:error, why} -> Connect.say(conn, 200, "Not connected", why)
          end

        send(page.to, {page.ref, result})
        conn
    end
  end

  defp text(t) when is_binary(t), do: t
  defp text(_), do: ""

  defp came(%{"code" => code}, page) when is_binary(code) and code != "" do
    form = [
      grant_type: "authorization_code",
      code: code,
      redirect_uri: page.back,
      client_id: page.site.client,
      code_verifier: page.verifier
    ]

    with {:ok, got} <- got(page.post.(page.site.token, form), page.host), do: page.save.(page.host, got)
  rescue
    # Said no more of, as it could hold a secret.
    _ -> {:error, "That didn't work. Try again."}
  end

  defp came(_, page), do: {:error, "#{Connect.name(page.host)} wasn't connected."}

  ## Keeping it

  defp renewed(host, run, opts) do
    site = @sites[host]
    had = kept(host, run)

    cond do
      had == nil ->
        :none

      # Someone else just did.
      fresh?(had) ->
        {:ok, had["access"]}

      had["refresh"] == nil ->
        drop(host, run)
        :none

      true ->
        form = [grant_type: "refresh_token", refresh_token: had["refresh"], client_id: site.client]

        case got((opts[:post] || (&post/2)).(site.token, form), host) do
          {:ok, got} ->
            (opts[:save] || (&save/2)).(host, Map.update!(got, "refresh", &(&1 || had["refresh"])))
            {:ok, got["access"]}

          {:error, :over} ->
            refused(host, had["access"], run)
            :none

          error ->
            error
        end
    end
  end

  defp got({:ok, 200, %{"access_token" => access} = b}, host) when is_binary(access) do
    if Enum.all?(scopes(b["scope"]), &(&1 == @sites[host].scope)) do
      lasts = if is_integer(b["expires_in"]), do: b["expires_in"], else: 3600
      {:ok, %{"access" => access, "refresh" => b["refresh_token"], "until" => now() + lasts}}
    else
      {:error, "#{Connect.name(host)} gave more than Whittle asked for, so it wasn't kept."}
    end
  end

  defp got({:ok, _, %{"error" => "invalid_grant"}}, _), do: {:error, :over}
  defp got({:ok, _, _}, host), do: {:error, "#{Connect.name(host)} said no. Try again."}
  defp got(_, host), do: {:error, "Couldn't reach #{Connect.name(host)}. Try again."}

  defp scopes(scope) when is_binary(scope), do: String.split(scope, ~r/[ ,]+/, trim: true)
  defp scopes(scope) when is_list(scope), do: scope
  defp scopes(_), do: []

  defp fresh?(had), do: had["until"] > now() + @nearly
  defp now, do: System.system_time(:second)

  defp post(url, form) do
    case Req.post(url, form: form, redirect: false, retry: false, receive_timeout: 15_000) do
      {:ok, %{status: status, body: body}} -> {:ok, status, body}
      _ -> :unreachable
    end
  end

  @service "whittle-login"

  # One that's over, with nothing to get the next, is as good as none.
  defp kept(host, run) do
    with {out, 0} <- run.("/usr/bin/security", ["find-generic-password", "-s", @service, "-a", host, "-w"]),
         {:ok, json} <- out |> String.trim() |> Base.decode64(),
         {:ok, %{"access" => a, "until" => u} = had} when is_binary(a) and is_integer(u) <- JSON.decode(json),
         true <- is_binary(had["refresh"]) or fresh?(had),
         do: had,
         else: (_ -> nil)
  end

  defp save(host, had), do: Connect.save(host, had |> JSON.encode!() |> Base.encode64(), @service)

  defp drop(host, run) do
    run.("/usr/bin/security", ["delete-generic-password", "-s", @service, "-a", host])
    :ok
  end

  defp run(program, args), do: System.cmd(program, args, stderr_to_stdout: true)
end
