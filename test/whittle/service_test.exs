defmodule Whittle.ServiceTest do
  use ExUnit.Case
  alias Whittle.Service

  defp get(path, headers \\ [], host \\ "localhost") do
    conn = Plug.Test.conn(:get, path) |> Map.put(:host, host)
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
    Service.call(conn, [])
  end

  test "lists the models" do
    assert %{status: 200, resp_body: body} = get("/models")
    names = for m <- JSON.decode!(body)["models"], do: m["name"]
    assert "shell-helper" in names
    refute "leak-guard" in names
  end

  test "refuses web pages" do
    assert get("/models", [{"origin", "https://example.com"}]).status == 403
    assert get("/models", [], "evil.example").status == 403
  end

  test "asks for JSON" do
    assert Service.call(%{Plug.Test.conn(:post, "/ask", "hi") | host: "localhost"}, []).status == 400
  end

  test "deciding for Pi is only there when it's asked for" do
    for path <- ["/turn", "/here"] do
      conn = %{Plug.Test.conn(:post, path, ~s({"text": "git status", "pid": 99})) | host: "localhost"}
      assert Service.call(conn, []).status == 404
      assert Service.call(conn, program: "x").status == 404
    end
  end
end
