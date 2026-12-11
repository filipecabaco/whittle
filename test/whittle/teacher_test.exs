defmodule Whittle.TeacherTest do
  use ExUnit.Case
  alias Whittle.{Preflight, Teacher}

  setup do
    dir = Path.join(System.tmp_dir!(), "teacher test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)
  end

  defmodule Server do
    import Plug.Conn
    def init(opts), do: opts

    def call(%{path_info: ["v1", "models"]} = conn, _),
      do: send_resp(conn |> put_resp_content_type("application/json"), 200, ~s({"data":[{"id":"big"}]}))

    def call(conn, _) do
      {:ok, body, conn} = read_body(conn)
      %{"model" => "big", "messages" => [%{"content" => said}]} = JSON.decode!(body)

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, JSON.encode!(%{choices: [%{message: %{content: "got #{said}"}}]}))
    end
  end

  test "any model on this Mac will do" do
    assert {:error, "This needs a larger model" <> _} = Teacher.ready()
    server = start_supervised!({Bandit, plug: Server, port: 0, ip: :loopback, startup_log: false}, id: :server)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    assert {:ok, _} = Teacher.use("http://127.0.0.1:#{port}/v1/")
    assert :ok = Teacher.ready()
    assert Teacher.ask([%{role: "user", content: "hi"}]) == "got hi"
    stop_supervised!(:server)
    assert {:error, "The larger model isn't running" <> _} = Teacher.ready()
  end

  test "but nowhere else" do
    for url <- ["https://api.example.com/v1", "http://127.0.0.1.example.com/v1", "http://a@127.0.0.1/v1", "file:///x", "x"] do
      assert {_, {:error, "Give an address on this Mac" <> _}} = {url, Teacher.use(url)}
      assert Teacher.url() == nil
    end
  end

  test "notices another large model" do
    assert Preflight.large("  102400 /sbin/launchd\n 400000 /usr/bin/llama-server\n 900000 /Applications/Some App.app/Some App\n") ==
             nil

    assert Preflight.large(" 102400 /sbin/launchd\n 4194304 /opt/homebrew/bin/llama-server\n") == "llama-server"
    assert Preflight.large("20971520 /x/anything\n") == "anything"
  end

  test "a model that needs a larger one asks it" do
    alias Whittle.{Harness, Models, Writer}
    m = %{"name" => "r", "kind" => "writer", "size" => "large", "instructions" => "x"}
    assert Models.base(m) == Models.larger()
    assert {:error, "This needs a larger model" <> _} = Writer.write(nil, m, "hi")

    server = start_supervised!({Bandit, plug: Server.Echo, port: 0, ip: :loopback, startup_log: false}, id: :echo)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    Teacher.use("http://127.0.0.1:#{port}/v1")

    assert {:ok, text} =
             Harness.asking(nil, %{model: Models.larger(), instructions: "be brief", examples: [["a", "b"]]}).("hi", nil)

    assert text == "system:be brief|user:a|assistant:b|user:hi"
    stop_supervised!(:echo)
    assert {:error, "The larger model isn't running" <> _} = Writer.write(nil, m, "hi")
  end

  defmodule Server.Echo do
    import Plug.Conn
    def init(opts), do: opts
    def call(%{path_info: ["v1", "models"]} = conn, opts), do: Whittle.TeacherTest.Server.call(conn, opts)

    def call(conn, _) do
      {:ok, body, conn} = read_body(conn)
      said = Enum.map_join(JSON.decode!(body)["messages"], "|", &"#{&1["role"]}:#{&1["content"]}")

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, JSON.encode!(%{choices: [%{message: %{content: said}}]}))
    end
  end
end
