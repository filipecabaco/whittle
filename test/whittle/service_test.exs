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

defmodule Whittle.ServiceOpenAITest do
  use ExUnit.Case
  alias Whittle.{Service, TestEnv}

  # A large model's server: it tells the test what it was asked, and answers
  # with one word, streamed when that's asked for.
  defmodule Fake do
    import Plug.Conn

    def init(test), do: test

    def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

    def call(conn, test) do
      {:ok, body, conn} = read_body(conn)
      asked = JSON.decode!(body)
      send(test, {:large, asked, get_req_header(conn, "authorization")})

      cond do
        asked["messages"] |> List.last() |> Map.get("content") == "fail" ->
          send_resp(conn, 400, ~s({"error":{"message":"no"}}))

        asked["stream"] ->
          conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

          for part <- ["Hel", "lo"] do
            {:ok, _} = chunk(conn, "data: #{JSON.encode!(%{choices: [%{delta: %{content: part}}]})}\n\n")
          end

          {:ok, conn} = chunk(conn, "data: [DONE]\n\n")
          conn

        true ->
          reply = %{choices: [%{message: %{role: "assistant", content: "Hello", tool_calls: [%{id: "1", type: "function"}]}}]}
          conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(reply))
      end
    end
  end

  setup do
    TestEnv.home("serve openai", models: [])
    server = start_supervised!({Bandit, plug: {Fake, self()}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "served-big")
    {:ok, _} = Whittle.Teacher.add("other", "openai", at: "http://127.0.0.1:#{port}/v1", model: "served-other")
    :ok
  end

  defp request(method, path, body \\ "", key \\ Service.key()) do
    conn = %{Plug.Test.conn(method, path, body) | host: "127.0.0.1"}
    conn = if key, do: Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> key), else: conn
    Service.call(conn, [])
  end

  test "lists the large models, and whittle, the default, with the key as a bearer token" do
    assert %{status: 200, resp_body: body} = request(:get, "/v1/models")
    assert for(m <- JSON.decode!(body)["data"], do: m["id"]) == ["whittle", "big", "other"]
  end

  test "turns away a wrong or missing bearer token, as OpenAI says so" do
    for key <- [nil, "wrong", String.duplicate("0", 48)] do
      assert %{status: 401, resp_body: body} = request(:get, "/v1/models", "", key)
      assert %{"error" => %{"message" => _}} = JSON.decode!(body)
    end

    conn =
      %{Plug.Test.conn(:get, "/v1/models") | host: "127.0.0.1"}
      |> Plug.Conn.put_req_header("authorization", "Basic " <> Service.key())

    assert Service.call(conn, []).status == 401
  end

  test "what's passed on is noted in the client's session, without what its tools gave back" do
    Whittle.Stats.flush()
    Application.put_env(:whittle, :stats, true)
    :persistent_term.erase({Whittle.Stats, :quiet})

    on_exit(fn ->
      Whittle.Stats.flush()
      Application.put_env(:whittle, :stats, false)
    end)

    ask = fn messages, headers ->
      conn = %{
        Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(%{model: "big", messages: messages}))
        | host: "127.0.0.1"
      }

      [{"authorization", "Bearer " <> Service.key()} | headers]
      |> Enum.reduce(conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
      |> Service.call([])
    end

    in_chat = [{"x-session-id", "code-1"}]
    assert %{status: 200} = ask.([%{role: "user", content: "write a poem about rivers"}], in_chat)
    assert %{status: 200} = ask.([%{role: "user", content: "x"}, %{role: "tool", content: "a private file"}], in_chat)
    # The same connection may be asked by another client next.
    assert %{status: 200} = ask.([%{role: "user", content: "write a poem about hills"}], [])
    Whittle.Stats.flush()

    assert %{asked: 2, calls: 2, requests: [%{text: "write a poem about rivers"}, %{text: ""}]} =
             Whittle.Stats.Query.session("code-1")

    assert [%{title: "write a poem about hills", asked: 1}, _] = Whittle.Stats.Query.sessions()
  end

  test "passes an answer on, from the default, with tools, its key, and without thinking" do
    tools = [%{type: "function", function: %{name: "time", parameters: %{}}}]
    body = JSON.encode!(%{model: "whittle", messages: [%{role: "user", content: "hi"}], tools: tools})
    assert %{status: 200, resp_body: said} = request(:post, "/v1/chat/completions", body)
    assert %{"choices" => [%{"message" => %{"content" => "Hello", "tool_calls" => [_]}}]} = JSON.decode!(said)

    assert_received {:large, asked, auth}
    assert asked["model"] == "served-big"
    # The client's tools as they were, with expand after them (see Whittle.Service.Kept).
    assert [theirs, %{"function" => %{"name" => "expand"}}] = asked["tools"]
    assert [theirs] == JSON.decode!(JSON.encode!(tools))
    assert asked["chat_template_kwargs"] == %{"enable_thinking" => false}
    # Whittle's key is its own, never passed on to a server you run.
    assert auth == []
  end

  test "streams an answer as it comes, from the model asked for" do
    body = JSON.encode!(%{model: "other", stream: true, messages: [%{role: "user", content: "hi"}]})
    conn = request(:post, "/v1/chat/completions", body)
    assert conn.status == 200
    assert conn.state == :chunked
    assert ["text/event-stream" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    assert conn.resp_body =~ ~s("content":"Hel")
    assert conn.resp_body =~ "data: [DONE]"
    assert_received {:large, %{"model" => "served-other", "stream" => true}, _}
  end

  test "says what the model's server said when it turns a request away" do
    body = JSON.encode!(%{model: "big", stream: true, messages: [%{role: "user", content: "fail"}]})
    assert %{status: 400, resp_body: said} = request(:post, "/v1/chat/completions", body)
    assert said =~ "no"
  end

  test "says when there's no such model, or no messages" do
    body = JSON.encode!(%{model: "nope", messages: [%{role: "user", content: "hi"}]})
    assert %{status: 404, resp_body: said} = request(:post, "/v1/chat/completions", body)
    assert JSON.decode!(said)["error"]["message"] =~ "no large model called nope"
    assert request(:post, "/v1/chat/completions", ~s({"model":"big"})).status == 400
    refute_received {:large, _, _}
  end

  test "lets a client that asks for thinking have it" do
    # A server you run: as Whittle has always sent it.
    e = %{"kind" => "openai"}
    thinking = fn body -> body |> Service.thinking(e) |> elem(0) end
    assert thinking.(%{})["chat_template_kwargs"] == %{"enable_thinking" => false}

    assert thinking.(%{"chat_template_kwargs" => %{"enable_thinking" => true}})["chat_template_kwargs"] == %{
             "enable_thinking" => true
           }

    assert thinking.(%{"reasoning_effort" => "high"})["chat_template_kwargs"] == %{"enable_thinking" => true}
    assert thinking.(%{"enable_thinking" => true}) == %{"enable_thinking" => true}
    assert thinking.(%{"reasoning_effort" => "none"})["chat_template_kwargs"] == %{"enable_thinking" => false}
  end
end
