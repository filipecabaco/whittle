for app <- [:req, :bandit], do: {:ok, _} = Application.ensure_all_started(app)
# No test starts a real model server.
Application.put_env(:whittle, :serve_sh, "/usr/bin/false")
System.put_env("WHITTLE_HOME", Path.join(System.tmp_dir!(), "whittle_test_#{System.pid()}"))
# Nor looks a name up, finds a model you've downloaded, or your skills.
Application.put_env(:whittle, :resolve, fn _ -> [] end)
Application.put_env(:whittle, :home, Path.join(System.get_env("WHITTLE_HOME"), "home"))
System.put_env("HF_HOME", Path.join(System.get_env("WHITTLE_HOME"), "hf"))
ExUnit.after_suite(fn _ -> File.rm_rf!(System.get_env("WHITTLE_HOME")) end)

defmodule Whittle.TestEnv do
  @moduledoc "What a test changes in the environment, put back once it's over."
  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc "A WHITTLE_HOME of the test's own, in a fresh folder that's removed after."
  def home(name) do
    dir = Path.join(System.tmp_dir!(), "#{name} test #{System.unique_integer([:positive])}")
    put(%{"WHITTLE_HOME" => dir})
    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  @doc "Sets environment variables until the test is over."
  def put(env) do
    old = Map.new(env, fn {k, _} -> {k, System.get_env(k)} end)
    System.put_env(env)
    on_exit(fn -> for {k, v} <- old, do: if(v, do: System.put_env(k, v), else: System.delete_env(k)) end)
  end
end

defmodule Whittle.FakeLarge do
  @moduledoc """
  The large model, as a server that streams its answer, "Hello". It tells the
  test what it was asked, as `{:large, body}`, and `:gone` once whoever asked
  has gone. Asked to wait, it keeps writing until then.
  """
  import Plug.Conn

  @doc "Starts it, and has it be the large model, until the test is over."
  def start do
    server = ExUnit.Callbacks.start_supervised!({Bandit, plug: {__MODULE__, self()}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "big")
  end

  def init(test), do: test

  def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

  def call(conn, test) do
    {:ok, body, conn} = read_body(conn)
    asked = JSON.decode!(body)
    send(test, {:large, asked})
    conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
    wait? = List.last(asked["messages"])["content"] =~ "wait"
    write(conn, test, wait?, ["Hel", "lo"])
  end

  defp write(conn, _, _, []), do: conn

  defp write(conn, test, wait?, [part | rest]) do
    case chunk(conn, "data: #{JSON.encode!(%{choices: [%{delta: %{content: part}}]})}\n\n") do
      {:ok, conn} ->
        if wait?, do: Process.sleep(50)
        write(conn, test, wait?, if(wait?, do: rest ++ [part], else: rest))

      {:error, _} ->
        send(test, :gone)
        conn
    end
  end
end

ExUnit.start()
