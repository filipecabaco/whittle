for app <- [:req, :bandit], do: {:ok, _} = Application.ensure_all_started(app)
# No test starts a real model server.
Application.put_env(:whittle, :serve_sh, "/usr/bin/false")
System.put_env("WHITTLE_HOME", Path.join(System.tmp_dir!(), "whittle_test_#{System.pid()}"))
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

ExUnit.start()
