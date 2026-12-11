defmodule Whittle.LoginTest do
  use ExUnit.Case, async: true
  alias Whittle.{Curl, Login}

  @host "api.linear.app"
  @given %{"access_token" => "acc", "refresh_token" => "ref", "expires_in" => 86_399, "scope" => "read"}

  # Signs in, with `fun` as the browser, and `answer` as the site.
  defp sign_in(fun, opts \\ []) do
    me = self()
    port = Enum.random(20_000..40_000)
    open = fn url -> spawn_link(fn -> send(me, {:came, fun.(URI.parse(url).query |> URI.decode_query())}) end) end
    post = fn url, form -> tap(opts[:answer] || {:ok, 200, @given}, fn _ -> send(me, {:post, url, Map.new(form)}) end) end
    save = fn host, had -> tap(:ok, fn _ -> send(me, {:saved, host, had}) end) end
    result = Login.open(@host, open: open, post: post, save: save, port: port, wait: opts[:wait] || 1500)
    assert_receive {:came, came}, 1000
    {result, came}
  end

  defp back(q, said, headers \\ []),
    do: Req.get!("#{q["redirect_uri"]}?#{URI.encode_query(said)}", headers: headers, retry: false)

  # The Keychain.
  defp keeping(had) do
    me = self()
    {:ok, box} = Agent.start_link(fn -> had end)

    run = fn
      "/usr/bin/security", ["find-generic-password", "-s", "whittle-login" | _] ->
        case Agent.get(box, & &1),
          do: (
            nil -> {"", 44}
            had -> {had |> JSON.encode!() |> Base.encode64(), 0}
          )

      "/usr/bin/security", ["find-generic-password" | _] ->
        {"akey\n", 0}

      "/usr/bin/security", ["delete-generic-password" | _] = args ->
        send(me, {:dropped, args})
        Agent.update(box, fn _ -> nil end)
        {"", 0}

      {curl, env}, args ->
        send(me, {:curl, curl, env, args})
        Process.get(:answer, {"{}", 0})
    end

    save = fn _, had -> Agent.update(box, fn _ -> had end) end
    {run, save, box}
  end

  defp in_secs(n), do: System.system_time(:second) + n
  defp had(secs, more \\ %{}), do: Map.merge(%{"access" => "old", "refresh" => "ref", "until" => in_secs(secs)}, more)

  test "signing in, with proof" do
    {result, {q, page}} = sign_in(fn q -> {q, back(q, code: "c0de", state: q["state"])} end)
    assert result == :ok
    assert %{"scope" => "read", "code_challenge_method" => "S256", "prompt" => "consent"} = q
    assert page.body =~ "Linear is connected"
    refute page.body =~ "acc"
    assert_received {:post, "https://api.linear.app/oauth/token", form}
    assert form.code == "c0de" and form.redirect_uri == q["redirect_uri"]
    refute Map.has_key?(form, :client_secret)
    assert Base.url_encode64(:crypto.hash(:sha256, form.code_verifier), padding: false) == q["code_challenge"]
    refute inspect(q) =~ form.code_verifier
    assert_received {:saved, @host, %{"access" => "acc", "refresh" => "ref", "until" => until}}
    assert_in_delta until, in_secs(86_399), 3
  end

  test "another page can't finish or stop it" do
    {result, _} =
      sign_in(fn q ->
        assert back(q, code: "evil", state: "guess").status == 400
        assert back(q, code: "evil").status == 400
        assert back(q, error: "access_denied").status == 400
        assert back(q, "state[]": q["state"], code: "evil").status == 400
        assert back(q, [code: "evil", state: q["state"]], host: "evil.example").status == 404
        assert Req.post!(q["redirect_uri"], form: [code: "evil", state: q["state"]], retry: false).status == 404
        back(q, code: "good", state: q["state"])
      end)

    assert result == :ok
    assert_received {:post, _, %{code: "good"}}
    refute_received {:post, _, _}
  end

  test "a code counts once" do
    sign_in(fn q ->
      ask = fn -> back(q, code: "c", state: q["state"]).status end
      [Task.async(ask), Task.async(ask)] |> Task.await_many() |> Enum.sort() |> then(&assert(&1 == [200, 400]))
    end)

    assert_received {:post, _, _}
    refute_received {:post, _, _}
  end

  test "said no to, refused, too much, or too late" do
    finish = fn q -> back(q, code: "c", state: q["state"]) end
    assert {{:error, _}, _} = sign_in(fn q -> back(q, error: "access_denied", state: q["state"]) end)
    assert {{:error, "Linear said no" <> _}, _} = sign_in(finish, answer: {:ok, 400, %{"error" => "invalid_request"}})
    assert {{:error, "Couldn't reach" <> _}, _} = sign_in(finish, answer: :unreachable)
    assert {{:error, why}, _} = sign_in(finish, answer: {:ok, 200, %{@given | "scope" => "read write"}})
    assert why =~ "more than"
    assert {{:error, _}, _} = sign_in(fn _ -> :left end, wait: 50)
    refute_received {:saved, _, _}
  end

  test "one that's nearly over is changed for the next" do
    {run, save, box} = keeping(had(10))
    me = self()
    post = fn _, form -> tap({:ok, 200, %{@given | "refresh_token" => "ref2"}}, fn _ -> send(me, {:post, Map.new(form)}) end) end

    # All at once, it's only changed once.
    1..5
    |> Enum.map(fn _ -> Task.async(fn -> Login.token(@host, run: run, save: save, post: post) end) end)
    |> Task.await_many()
    |> Enum.each(&assert(&1 == {:ok, "acc"}))

    assert_received {:post, %{grant_type: "refresh_token", refresh_token: "ref"}}
    refute_received {:post, _}
    assert Agent.get(box, & &1)["refresh"] == "ref2"
  end

  test "one that can't be changed is forgotten, but not for being offline" do
    {run, save, box} = keeping(had(10))
    assert {:error, "Couldn't reach" <> _} = Login.token(@host, run: run, save: save, post: fn _, _ -> :unreachable end)
    assert Agent.get(box, & &1)
    assert :none = Login.token(@host, run: run, save: save, post: fn _, _ -> {:ok, 400, %{"error" => "invalid_grant"}} end)
    refute Agent.get(box, & &1)
  end

  test "it's only sent to its own site, as it should be" do
    {run, _, _} = keeping(had(5000))
    Curl.run(["/curl", "--expand-header", "Authorization: {{WHITTLE_KEY}}"], @host, run)
    assert_received {:curl, "/curl", [{"WHITTLE_KEY", "Bearer old"}], args}
    refute inspect(args) =~ "old"
    Curl.run(["/curl", "--expand-header", "Authorization: Bearer {{WHITTLE_KEY}}"], @host, run)
    assert_received {:curl, _, [{"WHITTLE_KEY", "old"}], _}
    Curl.run(["/curl"], "api.acme.com", run)
    assert_received {:curl, _, [{"WHITTLE_KEY", "akey"}], _}
  end

  test "a key still works where nobody's signed in" do
    {run, _, _} = keeping(nil)
    Curl.run(["/curl"], @host, run)
    assert_received {:curl, _, [{"WHITTLE_KEY", "akey"}], _}
    refute Login.in?(@host, run)
  end

  test "one the site stops taking is forgotten" do
    {run, _, _} = keeping(had(5000))
    Process.put(:answer, {~s({"data":{"title":"AUTHENTICATION_ERROR"}}), 0})
    Curl.run(["/curl"], @host, run)
    Process.put(:answer, {"curl: (6) Could not resolve host", 6})
    Curl.run(["/curl"], @host, run)
    assert Login.in?(@host, run)
    Process.put(:answer, {~s({"errors":[{"extensions":{"code":"AUTHENTICATION_ERROR"}}]}), 22})
    Curl.run(["/curl"], @host, run)
    refute Login.in?(@host, run)
  end

  test "signing out tells the site" do
    {run, _, _} = keeping(had(5000))
    me = self()
    post = fn url, form -> tap({:ok, 200, ""}, fn _ -> send(me, {:post, url, form[:token]}) end) end
    assert :ok = Login.out(@host, run: run, post: post)
    assert_received {:post, "https://api.linear.app/oauth/revoke", "ref"}
    assert :none = Login.out(@host, run: run, post: post)
  end
end
