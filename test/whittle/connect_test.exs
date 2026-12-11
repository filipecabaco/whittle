defmodule Whittle.ConnectTest do
  use ExUnit.Case, async: true
  alias Whittle.Connect

  @key "lin_api_abcdefgh12345678"

  # Opens the page, and does something there.
  defp visit(fun, opts \\ []) do
    me = self()
    open = fn url -> spawn_link(fn -> send(me, {:came, fun.(url)}) end) end
    save = fn host, key -> tap(:ok, fn _ -> send(me, {:saved, host, key}) end) end

    result =
      Connect.open(
        "api.linear.app",
        Keyword.merge([key: true, open: open, save: save, check: fn _, _ -> :ok end, wait: 1500], opts)
      )

    assert_receive {:came, came}, 1000
    {result, came}
  end

  defp origin(url), do: URI.parse(url) |> then(&"http://127.0.0.1:#{&1.port}")
  defp post(url, form, headers \\ nil), do: Req.post!(url, form: form, headers: headers || [origin: origin(url)], retry: false)

  test "a key that's pasted is saved for that site" do
    assert {:ok, %{status: 200, body: body}} = visit(&post(&1, key: " #{@key} "))
    assert body =~ "Linear is connected"
    refute body =~ @key
    assert_received {:saved, "api.linear.app", @key}
  end

  test "the page says where to make one" do
    {_, page} = visit(fn url -> Req.get!(url) end, wait: 300)
    assert page.body =~ "https://linear.app/settings"
    assert page.headers["content-security-policy"] |> hd() =~ "default-src 'none'"
  end

  test "one the site won't take can be tried again" do
    check = fn _, key -> if key == @key, do: :ok, else: {:error, "Linear didn't accept that key."} end

    {:ok, _} =
      visit(
        fn url ->
          assert post(url, key: "wrong_key_entirely").body =~ "accept that key"
          post(url, key: @key)
        end,
        check: check
      )
  end

  test "nothing but a key is taken" do
    for bad <- ["", "short", ~s(abcdefgh" -T "x), "abcdefgh\nadd-generic-password", "abcdefgh\\"] do
      assert {{:error, _}, %{body: body}} = visit(&post(&1, key: bad), wait: 200)
      assert body =~ "look like a key"
    end

    refute_received {:saved, _, _}
  end

  test "another site can't send one, or find the page" do
    {{:error, _}, _} =
      visit(
        fn url ->
          assert post(url, [key: @key], origin: "https://evil.example").status == 403
          assert post(url, [key: @key], []).status == 403
          assert post(origin(url) <> "/guess", key: @key).status == 404
          assert Req.get!(url, headers: [host: "evil.example"], retry: false).status == 404
        end,
        wait: 800
      )

    refute_received {:saved, _, _}
  end

  test "it can be cancelled, or run out of time" do
    assert {{:error, why}, _} = visit(&post(&1, cancel: "1"))
    assert why =~ "wasn't connected"
    assert {{:error, why}, _} = visit(fn _ -> :left end, wait: 50)
    assert why =~ "in time"
  end

  test "sites by name" do
    assert Connect.host("Linear") == "api.linear.app"
    assert Connect.host("api.example.com") == "api.example.com"
    assert Connect.host("localhost:8080") == "localhost:8080"
    for bad <- ["", "something", "a b.com", "a.com; rm", "a.com\n", "-x.com"], do: refute(Connect.host(bad), bad)
  end
end
