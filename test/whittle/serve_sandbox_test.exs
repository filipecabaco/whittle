defmodule Whittle.ServeSandboxTest do
  @moduledoc """
  `priv/engine/serve.sh`, which every model server Whittle starts runs in: it
  keeps them offline, and away from your secrets and your environment. A
  shell stands in for the server, and tries.
  """
  use ExUnit.Case, async: false
  alias Whittle.{Engine, Models}

  @serve Path.join(Models.priv(), "engine/serve.sh")

  setup do
    home = Path.join(System.tmp_dir!(), "serve sandbox #{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(home) end)
    whittle = Path.join(home, ".whittle")

    files = %{
      "project/.env" => "SECRET=1",
      "project/.env.local" => "SECRET=2",
      "project/notes.txt" => "fine",
      ".ssh/id_ed25519" => "key",
      ".aws/credentials" => "key",
      ".config/gh/hosts.yml" => "token",
      ".netrc" => "machine x password y",
      ".zshrc" => "export GITHUB_TOKEN=ghp_x",
      "certs/server.pem" => "key",
      ".whittle/engine-key" => "k",
      ".whittle/serve-key" => "k",
      ".whittle/decider/key" => "k",
      ".whittle/memory.db" => "what you said",
      ".whittle/engines.json" => "{}",
      ".whittle/large/m/model.gguf" => "weights",
      ".whittle/decider/rules.json" => "{}",
      ".whittle/splash/1/release.json" => "{}"
    }

    for {path, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(home, path)))
      File.write!(Path.join(home, path), text)
    end

    {:ok, home: home, whittle: whittle}
  end

  # Runs `script` in /bin/sh as the server, with your environment plus `env`.
  defp served(home, whittle, script, env \\ []) do
    System.cmd("/bin/sh", [@serve, "9999", "/bin/sh", "-c", script],
      env: [{"HOME", home}, {"WHITTLE_HOME", whittle} | env],
      stderr_to_stdout: true
    )
  end

  @tag :macos
  test "a server can't read your secrets, or Whittle's, and reads what it runs", %{home: home, whittle: w} do
    readable = fn path ->
      {out, 0} = served(home, w, ~s(set -- "#{path}"; cat "$1" >/dev/null 2>&1 && echo yes || echo no))
      String.trim(out) == "yes"
    end

    for secret <-
          ~w(project/.env project/.env.local .ssh/id_ed25519 .aws/credentials .config/gh/hosts.yml .netrc .zshrc certs/server.pem
             .whittle/engine-key .whittle/serve-key .whittle/decider/key .whittle/memory.db .whittle/engines.json) do
      refute readable.(Path.join(home, secret)), "#{secret} could be read"
    end

    for runs <- ~w(project/notes.txt .whittle/large/m/model.gguf .whittle/decider/rules.json .whittle/splash/1/release.json) do
      assert readable.(Path.join(home, runs)), "#{runs} couldn't be read"
    end
  end

  @tag :macos
  test "a server can't write to Whittle's folder, your shell's startup or what runs at login", %{home: home, whittle: w} do
    for path <- [".whittle/x", ".zshrc", ".ssh/authorized_keys", "Library/LaunchAgents/x.plist"] do
      File.mkdir_p!(Path.dirname(Path.join(home, path)))
      {out, 0} = served(home, w, ~s(set -- "#{Path.join(home, path)}"; { echo x >>"$1"; } 2>/dev/null && echo yes || echo no))
      assert String.trim(out) == "no", "#{path} could be written"
    end

    assert File.read!(Path.join(home, ".zshrc")) == "export GITHUB_TOKEN=ghp_x"
    # Its own temporary files are fine.
    assert {"yes\n", 0} = served(home, w, ~s(f="$TMPDIR/served-$$"; echo x >"$f" && rm "$f" && echo yes))
  end

  @tag :macos
  test "a server gets only its key and Whittle's settings, not your environment", %{home: home, whittle: w} do
    {out, 0} =
      served(home, w, "env | cut -d= -f1 | sort", [
        {"GITHUB_TOKEN", "ghp_x"},
        {"OPENAI_API_KEY", "sk-x"},
        {"AWS_SECRET_ACCESS_KEY", "x"},
        {"SPLASH_API_KEY", "k"}
      ])

    names = String.split(out)
    assert "SPLASH_API_KEY" in names and "HF_HUB_OFFLINE" in names and "HOME" in names
    refute Enum.any?(~w(GITHUB_TOKEN OPENAI_API_KEY AWS_SECRET_ACCESS_KEY WHITTLE_HOME), &(&1 in names))
  end

  @tag :macos
  test "a server can't go online", %{home: home, whittle: w} do
    assert {"no\n", 0} = served(home, w, "/usr/bin/curl -s -m 3 https://example.com >/dev/null && echo yes || echo no")
  end

  test "every variable Whittle gives a server is one serve.sh passes on" do
    [_, pass] = Regex.run(~r/^pass="([^"]*)"/m, File.read!(@serve))
    passed = String.split(pass)

    engines = [
      %{"kind" => "llama.cpp"},
      %{"kind" => "splash", "runtime" => "/x"},
      %{"kind" => "laya", "model" => "/x", "port" => 1},
      %{"kind" => "mlx", "model" => "m", "hub" => System.tmp_dir!()}
    ]

    for e <- engines, {name, _} <- Engine.env(e) do
      assert to_string(name) in passed, "#{name}, given to #{e["kind"]}, isn't passed on"
    end
  end
end
