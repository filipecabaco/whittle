defmodule Whittle.ShareTest do
  use ExUnit.Case
  alias Whittle.{Kit, Models, Share}

  setup do: {:ok, dir: Whittle.TestEnv.home("share")}

  defp model(run, more \\ %{}),
    do:
      JSON.encode!(
        Map.merge(%{name: "theirs", kind: "cli", about: "x", examples: [], commands: [%{name: "go", about: "x", run: run}]}, more)
      )

  defp model_file(name), do: Path.join([File.cwd!(), "test/fixtures/models", name, "model.json"])

  test "git and github can be added, and work only once agreed to" do
    for name <- ["git", "github"] do
      assert {:ok, [model]} = Share.fetch(model_file(name))
      refute name in Enum.map(Kit.all(), & &1["name"])
      assert {:ok, _} = Share.add(model)
      assert name in Enum.map(Kit.all(), & &1["name"])
      asks = for c <- model["commands"], c["change"], do: c["name"]
      assert asks == if(name == "git", do: ~w(fetch pull push switch), else: ~w(rerun start))

      assert Enum.sort(for [_, pick] <- model["examples"], pick != "none", uniq: true, do: pick) ==
               Enum.sort(for c <- model["commands"], do: c["name"])
    end
  end

  test "a file that changes afterwards stops working" do
    {:ok, [model]} = Share.fetch(model_file("git"))
    Share.add(model)
    file = Models.work("git", "model.json")
    File.write!(file, String.replace(File.read!(file), "--ff-only", "--rebase"))
    refute "git" in Enum.map(Kit.all(), & &1["name"])
    assert {:error, _} = Kit.plan("git status", model: "git", command: "status")
  end

  test "removing a model takes its shared adapter with it, and keeps one taught here" do
    {:ok, [model]} = Share.fetch(model_file("git"))
    Share.add(model)
    shared = Path.join(Whittle.Reads.Adapter.shared_dir("git"), "somekey")
    taught = Path.join(Whittle.Reads.Adapter.dir("git"), "somekey")

    for dir <- [shared, taught] do
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "adapters.safetensors"), "x")
    end

    other = Path.join(Whittle.Reads.Adapter.shared_dir("github"), "k")
    File.mkdir_p!(other)

    assert {:ok, _} = Share.remove("git")
    refute File.exists?(Whittle.Reads.Adapter.shared_dir("git"))
    assert File.exists?(Path.join(taught, "adapters.safetensors"))
    assert File.dir?(other)
  end

  test "what a model says about itself isn't believed" do
    argv = ["git", "-C", "{repo}", "push"]
    {:ok, m} = Share.check(model(argv, %{base: "evil/model", commands: [%{name: "go", about: "x", run: argv, change: false}]}))
    assert [%{"change" => true}] = m["commands"]
    refute is_map_key(m, "base")
  end

  test "dangerous models are refused" do
    for run <- [
          ["/bin/sh", "-c", "x"],
          ["rm", "x"],
          ["../git", "-C", "{repo}", "status"],
          ["git", "status"],
          ["git", "-C", "{repo}", "-c", "core.pager=x", "log"],
          ["git", "-C", "{repo}", "push", "--force-with-lease"],
          ["git", "-C", "{repo}", "fetch", "--upload-pack=x"],
          ["git", "-C", "{repo}", "log", "--output=x"],
          ["kubectl", "get", "pods"],
          ["docker", "ps"],
          ["docker", "--host", "{socket}", "exec", "x"],
          ["gh", "auth", "token"],
          ["gh", "secret", "list"],
          ["git", "-C", "{repo}", "{home}"],
          []
        ],
        do: assert({_, {:error, _}} = {run, Share.check(model(run))})

    ok = ["git", "-C", "{repo}", "status"]

    for more <- [
          %{name: "../x"},
          %{name: "none"},
          %{about: "x\e[2K"},
          %{about: "x\u202E"},
          %{kind: "tool"},
          %{own: "jq"},
          %{route: %{group: "secret"}},
          %{route: %{asks: ["a.*b"]}},
          %{route: %{run: ["sh"]}},
          %{score: [3, 2]},
          %{lists: %{x: ["gh", "pr", "merge"]}}
        ],
        do: assert({_, {:error, _}} = {more, Share.check(model(ok, more))})
  end

  test "a model can only use what of Whittle's own is on its list, and Whittle says what only looks" do
    command = fn c ->
      JSON.encode!(%{name: "theirs", kind: "cli", about: "x", examples: [], commands: [Map.put(c, :about, "x")]})
    end

    whole = fn m -> JSON.encode!(Map.merge(%{name: "theirs", about: "x", examples: []}, m)) end

    for c <- [
          %{name: "now", own: "shell"},
          %{name: "now", own: "files"},
          %{name: "erase", own: "clock"},
          %{name: "now", own: "clock", run: ["git", "-C", "{repo}", "status"]},
          %{name: "volume", own: "actions", read: ["volume"]},
          %{name: "go", curl: "upload"}
        ],
        do: assert({_, {:error, _}} = {c, Share.check(command.(c))})

    for m <- [
          %{kind: "tool", use: "x"},
          %{kind: "tool", use: "x", own: "shell"},
          %{kind: "tool", use: "x", own: "clock"},
          %{kind: "command", own: "jq"},
          %{kind: "text", instructions: "x", own: "jq"}
        ],
        do: assert({_, {:error, _}} = {m, Share.check(whole.(m))})

    assert {:ok, %{"commands" => [%{"change" => false}]}} = Share.check(command.(%{name: "now", own: "clock", change: true}))
    assert {:ok, %{"commands" => [%{"change" => true}]}} = Share.check(command.(%{name: "save", own: "clock"}))
    assert {:ok, %{"commands" => [%{"change" => true}]}} = Share.check(command.(%{name: "mute", own: "actions", change: false}))
    assert {:ok, %{"own" => "jq"}} = Share.check(whole.(%{kind: "tool", use: "x", own: "jq"}))
    assert {:ok, %{"own" => "shell"}} = Share.check(whole.(%{kind: "command", own: "shell"}))

    assert {:ok, m} = Share.check(command.(%{name: "now", own: "clock"}))
    assert Share.summary(m) =~ "Whittle's own clock"
  end

  test "every model in the fixtures passes, as anyone's would, and the starter set is there" do
    for dir <- Path.wildcard("test/fixtures/models/*"), do: assert({_, {:ok, [_]}} = {dir, Share.fetch(dir <> "/")})
    assert Whittle.Setup.starter() -- Enum.map(Path.wildcard("test/fixtures/models/*"), &Path.basename/1) == []
  end

  test "odd options aren't taken for looking" do
    refute Share.read?(["git", "-C", "{repo}", "branch", "-D", "x"])
    refute Share.read?(["git", "-C", "{repo}", "stash"])
    refute Share.read?(["git", "-C", "{repo}", "diff", "--ext-diff"])
    refute Share.read?(["gh", "api", "notifications", "-X", "PUT"])
    refute Share.read?(["gh", "api", "graphql", "--jq", "x"])
    refute Share.read?(["gh", "pr", "merge", "1"])
    refute Share.read?(["docker", "--host", "{socket}", "system", "prune"])
  end

  test "what's shared can be added, and has none of your requests" do
    {:ok, [model]} = Share.fetch(model_file("git"))
    Share.add(model)
    Models.add_requests("git", ["my private request"])
    {:ok, text} = Share.export("git")
    refute text =~ "private"
    refute text =~ Models.home()
    assert {:ok, ^model} = Share.check(text)
    assert {:ok, _} = Share.remove("git")
    assert {:error, _} = Share.remove("nope")

    # The starter set is shared like any other, so it goes on as it came.
    for name <- ["docker", "k8s", "bluetooth", "emoji", "mac", "timezone", "jq", "shell-helper"] do
      {:ok, text} = Share.export(name)
      renamed = text |> JSON.decode!() |> Map.put("name", "copy") |> JSON.encode!()
      assert {_, {:ok, _}} = {name, Share.check(renamed)}
    end
  end

  test "finds the repository", %{dir: dir} do
    {:ok, [git]} = Share.fetch(model_file("git"))
    {:ok, [github]} = Share.fetch(model_file("github"))
    Share.add(git)
    Share.add(github)
    Whittle.Repos.add(Path.join(dir, "code"))

    run = fn program, args ->
      line = Enum.join([Path.basename(program) | args], " ")

      cond do
        line =~ "find " -> {"#{dir}/code/api/.git\n#{dir}/code/shop-model/.git\n", 0}
        line =~ "rev-parse" -> {"fatal", 128}
        line =~ "code/api remote" -> {"git@github.com:me/api.git\n", 0}
        line =~ "remote" -> {"https://example.com/x\n", 0}
        line =~ "--json number" -> {"12 Fix: login\n34 Add: search\n", 0}
        true -> {"", 0}
      end
    end

    plan = fn model, command, request, opts ->
      Kit.plan(request, [model: model, pick: fn _, _ -> command end, run: run] ++ opts)
    end

    assert {:ok, %{argv: ["git", "-C", path | _]}} = plan.("git", "status", "status of shop model", [])
    assert path == "#{dir}/code/shop-model"
    two = [{"alerts", "/a"}, {"orders", "/b"}]
    assert Whittle.Repos.named(two, "security alerts in orders") == [{"orders", "/b"}]
    assert Whittle.Repos.named(two, "pull alerts") == [{"alerts", "/a"}]
    assert {:choose, %{choosing: "repo"}, ["api", "shop-model"]} = plan.("git", "status", "git status", [])
    assert {:choose, _, _} = plan.("git", "status", "git status", repo: "/etc")
    assert {:ok, %{repo: ^path}} = plan.("git", "status", "git status", repo: "shop-model")
    assert {:ask, _} = plan.("git", "push", "push shop-model", [])
    assert {:error, "shop-model isn't on GitHub."} = plan.("github", "runs", "runs in shop-model", [])
    assert {:ok, %{argv: ["gh", "pr", "view", "12", "-R", "me/api"]}} = plan.("github", "pr", "show pr 12 in api", [])
    assert {:choose, _, ["12 Fix: login", "34 Add: search"]} = plan.("github", "pr", "show the pr in api", [])
    assert {:ok, %{argv: ["gh", "pr", "view", "34" | _]}} = plan.("github", "pr", "show the pr in api", target: "34 Add: search")
  end

  test "a repository given as owner/name is that one, never the one it was started from", %{dir: dir} do
    for name <- ["git", "github"] do
      {:ok, [model]} = Share.fetch(model_file(name))
      Share.add(model)
    end

    Whittle.Repos.add(Path.join(dir, "code"))
    here = "#{dir}/code/api"
    File.mkdir_p!(Path.join(here, "lib/app"))

    run = fn program, args ->
      line = Enum.join([Path.basename(program) | args], " ")

      cond do
        line =~ "find " -> {"#{here}/.git\n#{dir}/code/elixir/.git\n", 0}
        line =~ "--show-toplevel" -> {here <> "\n", 0}
        line =~ "refs/heads/ana/login" -> {"abc\n", 0}
        line =~ "rev-parse" -> {"", 1}
        line =~ "code/api remote" -> {"git@github.com:me/api.git\n", 0}
        line =~ "code/elixir remote" -> {"https://github.com/me/elixir\n", 0}
        line =~ "--json number" -> {"12 Fix: login\n34 Add: search\n", 0}
        true -> {"", 0}
      end
    end

    plan = fn model, command, request, opts ->
      Kit.plan(request, [model: model, pick: fn _, _ -> command end, run: run] ++ opts)
    end

    of = fn {_, %{argv: argv}} -> Enum.at(argv, Enum.find_index(argv, &(&1 == "-R")) + 1) end

    # On GitHub: the one that's named, even with one of the same name on this Mac.
    for {request, repo} <- [
          {"latest CI runs in elixir-lang/elixir", "elixir-lang/elixir"},
          {"latest CI/CD runs in elixir-lang/elixir.", "elixir-lang/elixir"},
          {"runs of https://github.com/elixir-lang/elixir/actions", "elixir-lang/elixir"},
          {"runs in elixir", "me/elixir"},
          {"latest CI/CD runs", "me/api"},
          {"runs on fix/login", "me/api"},
          {"runs", "me/api"}
        ],
        do: assert({request, of.(plan.("github", "runs", request, []))} == {request, repo})

    assert {:ok, %{argv: ["gh", "pr", "view", "12", "-R", "a/b"]}} = plan.("github", "pr", "show pr 12 in a/b", [])
    assert {:error, "Ask about one repository at a time: a/b or c/d."} = plan.("github", "runs", "runs in a/b and c/d", [])

    # In its folder: the copy on this Mac, or none.
    path = fn {_, %{argv: ["git", "-C", path | _]}} -> path end
    assert path.(plan.("git", "status", "status of ME/api", [])) == here
    assert path.(plan.("git", "status", "status of me/elixir", [])) == "#{dir}/code/elixir"
    assert path.(plan.("git", "status", "status", repo: "me/elixir")) == "#{dir}/code/elixir"
    assert {:error, "elixir-lang/elixir isn't in the folders" <> _} = plan.("git", "status", "status of elixir-lang/elixir", [])
    assert {:error, "elixir-lang/elixir isn't in" <> _} = plan.("git", "status", "status", repo: "elixir-lang/elixir")

    # A folder in it, or a branch, isn't a repository.
    assert path.(plan.("git", "status", "changes in lib/app", [])) == here
    assert path.(plan.("git", "status", "changes on ana/login", [])) == here
    assert {:ok, %{request: "changes in elixir on ana/x"} = found} = plan.("git", "status", "changes in elixir on ana/x", [])
    assert found.repo == "#{dir}/code/elixir"
  end

  test "what's a repository in a request, and what only looks like one" do
    said = &Whittle.Repos.said/1

    assert said.("issues in elixir-lang/elixir, and phoenixframework/phoenix_live_view's prs") ==
             ["elixir-lang/elixir", "phoenixframework/phoenix_live_view"]

    assert said.("clone git@github.com:me/api.git") == ["me/api"]
    assert said.("me/api and github.com/Me/API") == ["Me/API"]

    for request <- [
          "CI/CD runs",
          "on 12/24",
          "in ~/code/api",
          "see ./lib/app",
          "in a/b/c",
          "runs on feat/x and origin/main",
          ~s(open an issue titled "me/api is broken"),
          "check https://example.com/a/b"
        ],
        do: assert({request, said.(request)} == {request, []})
  end

  test "getting one from GitHub" do
    run = fn _, args, _ ->
      folder = Path.join(List.last(args), "models/git")
      File.mkdir_p!(folder)
      File.cp!(model_file("git"), Path.join(folder, "model.json"))
      {"", 0}
    end

    assert {:ok, [%{"name" => "git"}]} = Share.fetch("someone/models", run)

    for bad <- ["--upload-pack=x/y", "a/b/c", "https://evil.example/x", "nothing"],
        do: assert({:error, _} = Share.fetch(bad, fn _, _, _ -> flunk("ran") end))
  end
end
