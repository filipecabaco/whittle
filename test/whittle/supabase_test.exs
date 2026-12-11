defmodule Whittle.SupabaseTest do
  use ExUnit.Case
  alias Whittle.{Kit, Output, Repos, Screen, Share}

  setup do
    dir = Path.join(System.tmp_dir!(), "supabase test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)
    Repos.add(Path.join(dir, "code"))
    {:ok, [model]} = Share.fetch(Path.join(File.cwd!(), "models/supabase/model.json"))
    Share.add(model)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir, model: model}
  end

  @projects JSON.encode!([
              %{
                ref: "abcdefghijklmnopqrst",
                name: "shop",
                organization_slug: "acme",
                status: "ACTIVE_HEALTHY",
                region: "eu-west-1",
                database: %{host: "x"}
              },
              %{ref: "bbcdefghijklmnopqrst", name: "blog", organization_slug: "acme", status: "INACTIVE", region: "us-east-1"},
              %{ref: "cbcdefghijklmnopqrst", name: "wiki", organization_slug: "supabase", status: "INACTIVE", region: "us-east-1"}
            ]) <> "\nA new version of Supabase CLI is available: v9\nWe recommend updating regularly"

  defp run(dir) do
    fn program, args ->
      line = Enum.join([Path.basename(program) | args], " ")

      cond do
        line =~ "find " ->
          {"#{dir}/code/web/supabase/config.toml\n#{dir}/code/supabase/supabase/config.toml\n#{dir}/code/a/b/supabase/config.toml\n",
           0}

        line =~ "rev-parse" ->
          {"#{dir}/code/other", 0}

        line =~ "projects list" ->
          {@projects, 0}

        true ->
          {"", 0}
      end
    end
  end

  defp plan(command, request, dir, opts \\ []),
    do: Kit.plan(request, [model: "supabase", pick: fn _, _ -> command end, run: run(dir)] ++ opts)

  test "only looks without asking where it can do no harm", %{model: model} do
    asks = for c <- model["commands"], c["change"], do: c["name"]
    assert asks == ~w(start stop migrate test changes)

    assert Enum.sort(for [_, pick] <- model["examples"], pick != "none", uniq: true, do: pick) ==
             Enum.sort(for c <- model["commands"], do: c["name"])
  end

  test "a shared model can't reach a database online, or lose one here" do
    for args <- [
          ~w(db reset),
          ~w(stop --no-backup),
          ~w(inspect db locks --linked),
          ~w(db push --db-url x),
          ~w(secrets list),
          ~w(projects delete x),
          ~w(db advisors --linked)
        ] do
      m = %{
        name: "theirs",
        kind: "cli",
        about: "x",
        examples: [],
        commands: [%{name: "go", about: "x", run: ["supabase", "--agent", "no" | args]}]
      }

      assert {_, {:error, _}} = {args, Share.check(JSON.encode!(m))}
    end

    for args <- [~w(status), ~w(status -o json), ~w(projects api-keys), ~w(db push), ~w(functions deploy)],
        do: refute(Share.read?(["supabase", "--agent", "no", "--workdir", "{repo}" | args]))
  end

  test "tells this Mac from online", %{dir: dir} do
    offered = fn request ->
      Kit.plan(request,
        model: "supabase",
        run: run(dir),
        pick: fn kit, _ ->
          send(self(), {:offered, Enum.map(kit["commands"], & &1["name"])})
          "none"
        end
      )

      assert_received {:offered, names}
      names
    end

    here = ~w(status migrations lint advice health tables indexes slow running locks local)
    online = ~w(projects orgs functions previews backups)

    for request <- ["local supabase projects", "supabase projects running on my mac", "how many migrations are there locally"] do
      assert {request, online -- offered.(request)} == {request, online}
      assert {request, here -- offered.(request)} == {request, []}
    end

    for request <- ["hosted supabase projects", "which supabase projects are online", "supabase projects in the cloud"] do
      assert {request, here -- offered.(request)} == {request, here}
      assert {request, online -- offered.(request)} == {request, []}
    end

    assert (here ++ online) -- offered.("what supabase projects are there") == []
    assert {:none, why} = plan("none", "hosted supabase indexes", dir)
    assert why =~ "no command for that online"
    assert {:ok, %{argv: ["docker", "--host", "unix://" <> _ | _]}} = plan("local", "local supabase projects", dir)
  end

  test "keys are never shown" do
    out = """
    Stopped services: [x]
    API_URL="http://127.0.0.1:54321"
    ANON_KEY="eyJhbGci.one"
    SERVICE_ROLE_KEY="eyJhbGci.two"
    JWT_SECRET="super-secret"
    S3_PROTOCOL_ACCESS_KEY_ID="abc"
    DB_URL="postgresql://postgres:hunter2@127.0.0.1:54322/postgres"
    """

    clean = Output.tidy(out, "supabase", %{}, "x")
    refute clean =~ ~r/eyJ|super-secret|hunter2|abc/
    assert {_, rows} = Screen.table(%{"columns" => ["name", "value"]}, clean)

    assert rows == [
             %{"name" => "API_URL", "value" => "http://127.0.0.1:54321"},
             %{"name" => "DB_URL", "value" => "postgresql://127.0.0.1:54322/postgres"}
           ]
  end

  test "projects can be narrowed", %{dir: dir} do
    names = fn request ->
      {:ok, plan} = plan("projects", request, dir)
      {:ok, out} = Kit.go(plan, run(dir))
      {["name", "organization_slug" | _], rows} = Screen.table(plan.command, out)
      Enum.map(rows, & &1["name"])
    end

    assert names.("my supabase projects") == ["shop", "blog", "wiki"]
    assert names.("paused supabase projects") == ["blog", "wiki"]
    assert names.("active projects in acme") == ["shop"]
    assert names.("projects in the supabase org") == ["wiki"]
  end

  test "finds the project and the folder", %{dir: dir} do
    assert {:ok, %{argv: argv}} = plan("functions", "edge functions in shop", dir)
    assert "abcdefghijklmnopqrst" in argv
    assert {:choose, _, [_, _, _]} = plan("functions", "edge functions", dir)
    assert {:choose, _, [_, _, _]} = plan("backups", "supabase backups", dir)
    assert {:ok, %{repo: web}} = plan("status", "supabase status in web", dir)
    assert web == "#{dir}/code/web"
    assert {:choose, %{choosing: "repo"}, ["a/b", "supabase", "web"]} = plan("status", "supabase status", dir)
    assert {:ask, _} = plan("start", "start supabase in web", dir)
  end

  test "reads its tables" do
    out = "Connecting to local database...\n\n   NAME  | SIZE  \n  -------|-------\n   users | 12 kB \n   posts | 8 kB  \n"

    assert {["NAME", "SIZE"], [%{"NAME" => "users", "SIZE" => "12 kB"}, _]} =
             Screen.table(%{"run" => []}, Output.tidy(out, "supabase", %{}, "x"))
  end

  test "the right model is asked" do
    for name <- ~w(git github) do
      {:ok, [m]} = Share.fetch(Path.join(File.cwd!(), "models/#{name}/model.json"))
      Share.add(m)
    end

    for {request, name} <- [
          {"list my supabase projects", "supabase"},
          {"is supabase running", "supabase"},
          {"my supabase orgs", "supabase"},
          {"number of open PRs in the supabase org", "github"},
          {"prs in supabase", "github"},
          {"repos in supabase", "github"},
          {"recent commits in supabase", "git"}
        ],
        do: assert({request, Kit.claim(request)} == {request, name})
  end
end
