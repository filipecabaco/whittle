defmodule Whittle.ServiceTest do
  use ExUnit.Case
  alias Whittle.{Consent, Service}

  @token String.duplicate("a", 48)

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

    assert get("/status", []).status == 200
    file = Path.join(Whittle.Models.home(), "serve-key")
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    assert Service.key() == File.read!(file)
  end

  test "deciding for Pi is only there when it's asked for" do
    for path <- ["/turn", "/here"] do
      body = ~s({"text": "git status", "pid": 99})
      assert post(path, body, [{"x-whittle-key", Service.key()}], []).status == 404
      assert post(path, body, [{"x-whittle-key", Service.key()}], program: "x").status == 404
    end
  end

  @tag :tmp_dir
  test "beside Pi, Pi's token is its key once whoever started it has said so", %{tmp_dir: dir} do
    start_supervised!({Consent, file: Path.join(dir, "allowed.json"), key_file: Path.join(dir, "pi-key")})
    pi_key = File.read!(Path.join(dir, "pi-key"))
    # No text, so it stops before anything's decided.
    said = ~s({"token": "#{@token}"})

    assert post("/turn", said, [], pi: true).status == 401
    assert post("/here", ~s({"busy": true, "token": "#{@token}"}), [], pi: true).status == 401
    assert post("/here", ~s({"pid": 99, "token": "#{@token}"}), [{"x-whittle-key", "wrong"}], pi: true).status == 401

    assert post("/here", ~s({"pid": 99, "token": "#{@token}"}), [{"x-whittle-key", pi_key}], pi: true).status == 200
    assert post("/turn", said, [], pi: true).status == 400
    assert post("/here", ~s({"busy": true, "token": "#{@token}"}), [], pi: true).status == 200
    assert post("/turn", ~s({"token": "#{String.duplicate("b", 48)}"}), [], pi: true).status == 401
    # Pi's token doesn't open the rest.
    assert get("/models", [{"x-whittle-key", @token}]).status == 401
  end
end
