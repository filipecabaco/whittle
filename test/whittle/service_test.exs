defmodule Whittle.ServiceTest do
  use ExUnit.Case
  alias Whittle.Service

  defp get(path, headers \\ [{"x-whittle-key", Service.key()}], host \\ "localhost") do
    conn = Plug.Test.conn(:get, path) |> Map.put(:host, host)
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
    Service.call(conn, [])
  end

  defp post(path, body, headers, opts) do
    conn = %{Plug.Test.conn(:post, path, body) | host: "localhost"}
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
    Service.call(conn, opts)
  end

  test "lists the models" do
    assert %{status: 200, resp_body: body} = get("/models")
    names = for m <- JSON.decode!(body)["models"], do: m["name"]
    assert "shell-helper" in names
    refute "leak-guard" in names
  end

  test "refuses web pages" do
    key = {"x-whittle-key", Service.key()}
    assert get("/models", [key, {"origin", "https://example.com"}]).status == 403
    assert get("/models", [key], "evil.example").status == 403
  end

  test "asks for JSON" do
    assert post("/ask", "hi", [{"x-whittle-key", Service.key()}], []).status == 400
  end

  test "answers nobody without the key, which only you can read" do
    for headers <- [[], [{"x-whittle-key", "wrong"}], [{"x-whittle-key", String.duplicate("0", 48)}]] do
      assert get("/models", headers).status == 401
      assert post("/ask", ~s({"request": "what time is it"}), headers, []).status == 401
    end

    file = Path.join(Whittle.Models.home(), "serve-key")
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    assert Service.key() == File.read!(file)
  end
end
