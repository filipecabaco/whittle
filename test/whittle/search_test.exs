defmodule Whittle.SearchTest do
  use ExUnit.Case
  alias Whittle.{Kit, Screen, Search, Share}

  setup do
    dir = Path.join(System.tmp_dir!(), "search test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)
    Whittle.Repos.add(Path.join(dir, "code"))

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)

    run = fn program, args ->
      line = Enum.join([Path.basename(program) | args], " ")

      cond do
        line =~ "user/orgs" -> {"supabase\nacme\n", 0}
        line =~ "find " -> {"#{dir}/code/supabase/.git\n#{dir}/code/orders/.git\n", 0}
        line =~ "rev-parse" -> {"fatal", 128}
        line =~ "code/supabase remote" -> {"git@github.com:supabase/supabase.git\n", 0}
        line =~ "code/orders remote" -> {"git@github.com:me/orders.git\n", 0}
        true -> {"7\n", 0}
      end
    end

    {:ok, run: run}
  end

  defp q(kind, request, run),
    do: Search.build(kind, request, run, today: ~D[2026-12-11]).count |> Enum.find(&String.starts_with?(&1, "q="))

  test "the parts of a request combine", %{run: run} do
    for {request, want} <- [
          {"number of PRs I have open in the supabase organization that I authored", "q=is:pr is:open author:@me org:supabase"},
          {"number of PRs I have open in the supabase repositories", "q=is:pr is:open author:@me org:supabase"},
          {"number of open PRs in the supabase org", "q=is:pr is:open org:supabase"},
          {"open prs in the supabase repo", "q=is:pr is:open repo:supabase/supabase"},
          {"open prs in orders", "q=is:pr is:open repo:me/orders"},
          {"prs in elixir-lang/elixir", "q=is:pr is:open repo:elixir-lang/elixir"},
          {"prs in the elixir-lang organisation", "q=is:pr is:open org:elixir-lang"},
          {"prs waiting for my review in acme", "q=is:pr is:open review-requested:@me org:acme"},
          {"how many prs did I merge this week", "q=is:pr is:merged author:@me merged:>=2026-12-07"},
          {"my draft prs", "q=is:pr is:open draft:true author:@me"},
          {"open prs", "q=is:pr is:open author:@me"}
        ],
        do: assert({request, q("prs", request, run)} == {request, want})

    assert q("issues", "issues assigned to me in acme", run) == "q=is:issue is:open assignee:@me org:acme"
    assert q("commits", "what did I commit today in supabase", run) == "q=author:@me org:supabase author-date:>=2026-12-11"
  end

  test "lists are asked the same thing", %{run: run} do
    found = Search.build("prs", "my merged prs in acme since last week", run, today: ~D[2026-12-11])
    assert ["gh", "search", "prs", "--author=@me", "--owner=acme", "--merged", "--merged-at=>=2026-12-04" | _] = found.run
    assert found.says == "Merged pull requests by you in acme since 4 Dec"
    assert ["gh", "repo", "list", "acme" | _] = Search.build("repos", "repos in acme", run).run
  end

  test "a name can't become an option", %{run: run} do
    for request <- ["prs in the --web org", "prs in -x/y", "prs in the $(id) organization"] do
      for word <- Search.build("prs", request, run).run, do: refute(word =~ ~r/\A(--web|-x)|[$()]/)
    end
  end

  test "counts only when asked how many", %{run: run} do
    {:ok, [model]} = Share.fetch(Path.join(File.cwd!(), "models/github/model.json"))
    Share.add(model)
    plan = fn request -> Kit.plan(request, model: "github", pick: fn _, _ -> "prs" end, run: run) end
    {:ok, plan1} = plan.("how many prs do I have in acme")
    {:ok, out} = Kit.go(plan1, run)
    assert Screen.text(plan1.command, out) == "Open pull requests by you in acme: 7"
    assert [%{title: "Open pull requests by you in acme", tag: "7"}] = Screen.view(plan1, out).rows
    assert {:ok, %{counted: false, argv: ["gh", "search", "prs" | _]}} = plan.("prs I have in acme")
  end

  test "a row can be followed up, wherever it's from", %{run: run} do
    {:ok, [model]} = Share.fetch(Path.join(File.cwd!(), "models/github/model.json"))
    Share.add(model)
    plan = Kit.plan("my open prs", model: "github", command: "checks", target: "12", repo: "acme/web", run: run)
    assert {:ok, %{argv: ["gh", "pr", "checks", "12" | rest]}} = plan
    assert Enum.take(rest, -2) == ["-R", "acme/web"]
    assert {:choose, _, _} = Kit.plan("failed runs", model: "github", command: "rerun", target: "999", repo: "acme/web", run: run)
  end

  test "commits and single things make rows" do
    out =
      ~s([{"commit":{"message":"Fix it\\n\\nLong","author":{"date":"2026-01-01T00:00:00Z"}},"repository":{"fullName":"a/b"},"sha":"abcdef123","url":"https://github.com/a/b/commit/x"}])

    assert {_, [%{"title" => "Fix it", "repository" => "a/b", "commit" => "abcdef1"}]} = Screen.table(%{"run" => []}, out)
    assert {["name", "value"], rows} = Screen.table(%{"run" => []}, ~s({"stargazerCount":7,"nameWithOwner":"a/b"}))
    assert %{"name" => "Stargazer count", "value" => "7"} in rows
  end
end
