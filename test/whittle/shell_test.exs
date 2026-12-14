defmodule Whittle.ShellTest do
  use ExUnit.Case
  alias Whittle.Shell
  alias Whittle.Shell.{Command, Server}

  setup_all do
    start_supervised!(%{id: :server, start: {Server, :start, []}})
    :ok
  end

  defp find(text), do: Enum.find(Shell.tests(), &(&1.request =~ text))

  @tag :macos
  test "there are 100 tests, and each one's own answer passes" do
    tests = Shell.tests()
    assert Enum.frequencies_by(tests, & &1.kind) == %{"jq" => 60, "curl" => 25, "both" => 15}
    assert for(t <- tests, Shell.mark(t, t.answer) != :pass, do: t.id) == []
  end

  @tag :macos
  test "a different command with the same result passes" do
    assert Shell.mark(find("How many issues are there"), "jq '[.[]] | length' issues.json") == :pass
    assert Shell.mark(find("sorted by created_at"), "jq -c 'sort_by(.created_at)' issues.json") == :pass

    assert Shell.mark(
             find("posting the JSON"),
             ~S(curl -X POST http://localhost:4747/users -H "Content-Type: application/json" -d '{"role":"viewer","name":"Fay"}')
           ) == :pass

    assert Shell.mark(find("Post an empty body"), "curl -s -X POST -d '' http://localhost:4747/users/3/activate") == :pass
  end

  @tag :macos
  test "wrong results fail" do
    assert {:fail, _} = Shell.mark(find("How many issues are there"), "jq '.[0]' issues.json")

    assert {:fail, _} =
             Shell.mark(find("titles of all open issues"), "jq '.[] | select(.state == \"open\") | .title' issues.json")

    assert {:fail, _} = Shell.mark(find("Delete the user"), "curl -s http://localhost:4747/users/3")
    assert {:fail, _} = Shell.mark(find("Cities" |> String.downcase()), "jq -r '.[].address.city // \"unknown\"' users.json")
  end

  test "only plain jq and curl pipelines are accepted" do
    for bad <- [
          "rm -rf x",
          "jq . a; ls",
          "jq . a && ls",
          "jq . a > b",
          "jq $(ls) a",
          "jq `ls`",
          ~S(jq "$HOME" a),
          "jq . a | sh",
          "jq '.",
          "",
          "jq . |",
          "jq .\nls"
        ] do
      assert {:error, _} = Command.parse(bad), bad
    end

    assert Command.parse(~S(curl -s "http://x/?a=1" | jq '.a | "b"')) ==
             {:ok, [["curl", "-s", "http://x/?a=1"], ["jq", ~S(.a | "b")]]}
  end

  @tag :macos
  test "the sandbox blocks the internet, private files and writing elsewhere" do
    outside = "/private/tmp/whittle-should-not-exist"
    File.rm(outside)
    refute match?({:ok, _}, Shell.observe("curl -s http://1.1.1.1").result)
    refute match?({:ok, _}, Shell.observe("curl -s http://127.0.0.1:4000").result)
    refute match?({:ok, _}, Shell.observe("jq -R . #{Path.expand("mix.exs")}").result)
    refute match?({:ok, _}, Shell.observe("curl -s file://#{Path.expand("mix.exs")}").result)
    Shell.observe("curl -s -o #{outside} http://localhost:4747/health")
    refute File.exists?(outside)
  end

  test "the model is asked about the data, and its reply tidied" do
    assert Shell.prompt(hd(Shell.tests())) =~ "Login button"
    assert Shell.extract("```bash\njq . a\n```") == "jq . a"
    assert Shell.extract("`jq . a`") == "jq . a"
  end
end
