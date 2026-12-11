for app <- [:req, :bandit], do: {:ok, _} = Application.ensure_all_started(app)
System.put_env("WHITTLE_HOME", Path.join(System.tmp_dir!(), "whittle_test_#{System.pid()}"))
ExUnit.after_suite(fn _ -> File.rm_rf!(System.get_env("WHITTLE_HOME")) end)
ExUnit.start()
