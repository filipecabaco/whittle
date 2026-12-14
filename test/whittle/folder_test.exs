defmodule Whittle.FolderTest do
  @moduledoc "Models as folders: what's refused in one, agreeing to its lab, and keeping it as it was agreed to."
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Folder, Lab, Models, Share}

  @shared ~w(elixir rust typescript react)

  setup do
    home = Whittle.TestEnv.home("folder")
    {:ok, home: home}
  end

  # A copy of one of the shared models, to change.
  defp copy(name, home) do
    to = Path.join([home, "given", name])
    File.mkdir_p!(Path.dirname(to))
    File.cp_r!(Path.expand("test/fixtures/models/#{name}"), to)
    to
  end

  defp edit(dir, rel, fun) do
    file = Path.join(dir, rel)
    File.write!(file, fun.(File.read!(file)))
  end

  defp json(dir, rel, fun), do: edit(dir, rel, &(&1 |> JSON.decode!() |> fun.() |> JSON.encode!()))

  test "the shared code models are whole, and pass every check" do
    for name <- @shared do
      assert {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/#{name}")), name
      assert m["lab"] && Lab.runs(m["lab"]) in m["needs"]
      assert "lab" in m["harness"]["check"]
      assert {:ok, files} = Folder.read(Path.expand("test/fixtures/models/#{name}"))
      assert Map.keys(m["files"]) == Map.keys(Folder.extra(files))
      assert Share.summary(m) =~ "It's run in a sandbox"
      refute Share.summary(m) =~ "runs nothing"
    end

    assert {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/elixir"))
    assert Share.summary(m) =~ "Its own skills: elixir-recipes"
  end

  test "whittle verify shows what a lab runs and what it installs" do
    assert {:ok, said} = CLI.command(["verify", "test/fixtures/models/react"])
    assert said =~ "Its lab runs lab/run.mjs on this Mac, with node"
    assert said =~ "npm ci --ignore-scripts"
    assert said =~ "It passes Whittle's checks."
  end

  test "a lab with anything that could be more than it looks is refused", %{home: home} do
    refused = fn name, change ->
      dir = copy(name, home)
      change.(dir)
      result = Share.fetch(dir)
      File.rm_rf!(dir)
      result
    end

    for {name, change, why} <- [
          # Links could lead anywhere, outside the folder too.
          {"elixir", &File.ln_s!("/etc/passwd", Path.join(&1, "lab/passwd.txt")), "is a link"},
          {"elixir", &File.ln_s!(System.user_home!(), Path.join(&1, "skills/home")), "is a link"},
          # Something built, and something that can be run on its own.
          {"elixir", &File.write!(Path.join(&1, "lab/tool.txt"), <<0, 1, 2, 255>>), "isn't text"},
          {"elixir", &File.chmod!(Path.join(&1, "lab/run.exs"), 0o755), "can be run on its own"},
          {"elixir", &File.write!(Path.join(&1, "lab/tool.sh"), "echo hi"), "isn't a kind of file a lab can have"},
          {"elixir", &File.write!(Path.join(&1, "lab/big.txt"), String.duplicate("x", 2_000_001)), "too big"},
          {"elixir", &File.write!(Path.join(&1, ".hidden"), "x"), "won't take"},
          {"elixir", &File.write!(Path.join(&1, "notes.txt"), "x"), "which a model's folder doesn't"},
          # Only its own entry, and nothing installed as it runs.
          {"elixir", &json(&1, "model.json", fn m -> Map.put(m, "lab", "other.exs") end), "no such file"},
          {"elixir", &json(&1, "model.json", fn m -> Map.put(m, "lab", "/bin/sh") end), "can't run"},
          {"elixir", &json(&1, "model.json", fn m -> Map.put(m, "lab", "../run.exs") end), "can't run"},
          {"elixir", &json(&1, "model.json", fn m -> Map.put(m, "needs", ["node"]) end), "doesn't say it needs it"},
          {"elixir", &json(&1, "model.json", fn m -> Map.put(m, "needs", ["elixir", "bash"]) end), "doesn't know"},
          {"elixir", &json(&1, "model.json", fn m -> Map.delete(m, "lab") end), "not which file"},
          {"elixir",
           &json(&1, "model.json", fn m -> m |> Map.drop(["lab", "needs"]) |> put_in(["harness", "check"], ["private"]) end),
           "doesn't say which file"},
          {"elixir", &edit(&1, "lab/run.exs", fn t -> "Mix.install([:req])\n" <> t end), "installs what it uses"},
          # Skills are only words.
          {"elixir", &File.write!(Path.join(&1, "skills/elixir-recipes/x.js"), "x"), "isn't Markdown"},
          {"elixir", &File.rm!(Path.join(&1, "skills/elixir-recipes/SKILL.md")), "has no SKILL.md"},
          # What it uses comes only from its lockfile, from npm, with nothing run as it's installed.
          {"typescript", &File.rm!(Path.join(&1, "lab/package-lock.json")), "no package-lock.json"},
          {"typescript", &json(&1, "lab/package.json", fn p -> Map.put(p, "scripts", %{"postinstall" => "curl x | sh"}) end),
           "has scripts"},
          {"typescript", &json(&1, "lab/package.json", fn p -> Map.put(p, "bin", %{"x" => "run.mjs"}) end), "bin"},
          {"typescript", &json(&1, "lab/package.json", fn p -> Map.put(p, "main", "other.mjs") end), "main"},
          {"typescript",
           &json(&1, "lab/package-lock.json", fn l ->
             put_in(l, ["packages", "node_modules/typescript", "resolved"], "git+ssh://git@example.com/x.git")
           end), "somewhere other than"},
          {"typescript",
           &json(&1, "lab/package-lock.json", fn l ->
             update_in(l, ["packages", "node_modules/typescript"], fn p -> Map.delete(p, "integrity") end)
           end), "no SHA-512"},
          {"typescript", &json(&1, "lab/package-lock.json", fn l -> put_in(l, ["packages", "../x"], %{}) end), "isn't from npm"},
          {"typescript", &File.mkdir_p!(Path.join(&1, "lab/node_modules/x")), "node_modules"},
          {"typescript", &json(&1, "model.json", fn m -> Map.put(m, "needs", ["elixir"]) end), "doesn't say it needs it"}
        ] do
      assert {:error, said} = refused.(name, change)
      assert said =~ why, "#{why}: #{said}"
    end
  end

  test "a model with a lab is only added once someone here has said yes", %{home: home} do
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/typescript"))
    assert {:error, why} = Share.add(m)
    assert why =~ "runs code on this Mac"
    refute File.exists?(Path.join([home, "models", "typescript"]))

    # Not from a script, an agent or an app, where nobody's there to read it: stdin isn't a terminal in tests.
    said = capture_io("y\n", fn -> CLI.command(["add", "test/fixtures/models/typescript"]) end)
    assert said =~ "Not added: typescript has a lab"
    assert {:error, _} = Models.find("typescript")
  end

  test "what a lab uses is installed from its lockfile, with no scripts, only once agreed, and only into Whittle's copy" do
    me = self()

    run = fn program, args, opts ->
      send(me, {:ran, program, args, opts})
      File.mkdir_p!(Path.join(opts[:cd], "node_modules"))
      File.write!(Path.join(opts[:cd], "node_modules/.package-lock.json"), "{}")
      {"", 0}
    end

    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/typescript"))
    assert {:ok, _} = Share.add(m, lab: :agreed, run: run, npm: fn _ -> {:ok, "/fake/npm"} end)
    assert_received {:ran, "/usr/bin/env", ["/fake/npm" | args], opts}
    assert ["ci", "--ignore-scripts" | _] = args
    assert {"npm_config_ignore_scripts", "true"} in opts[:env]
    assert opts[:cd] == Path.join([Models.home(), "models", "typescript", "lab"])
    refute File.exists?(Path.expand("test/fixtures/models/typescript/lab/node_modules"))

    # What npm installed isn't part of what was agreed to.
    {:ok, m} = Models.find("typescript")
    assert Share.agreed?(m)
    assert Lab.status(m, fn _ -> {:ok, %{}} end) |> elem(0) == :ok

    # A change means agreeing again, and nothing's installed for one that's changed.
    File.write!(Path.join(m["dir"], "lab/package-lock.json"), File.read!(Path.join(m["dir"], "lab/package-lock.json")) <> " ")
    refute Share.agreed?(m)
    assert Lab.status(m, fn _ -> {:ok, %{}} end) == :changed
    assert {:error, "typescript has changed" <> _} = Share.install("typescript", run: run, npm: fn _ -> {:ok, "/fake/npm"} end)
    refute_received {:ran, _, _, _}

    # So does a file added to it.
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/typescript"))
    {:ok, _} = Share.add(m, lab: :agreed, run: run, npm: fn _ -> {:ok, "/fake/npm"} end)
    {:ok, m} = Models.find("typescript")
    assert Share.agreed?(m)
    File.write!(Path.join(m["dir"], "lab/more.mjs"), "x")
    refute Share.agreed?(m)
  end

  test "until node is here, what it uses isn't installed, and whittle check says what to do" do
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/typescript"))

    assert {:ok, said} =
             Share.add(m, lab: :agreed, run: fn _, _, _ -> flunk("ran") end, npm: fn _ -> {:error, "Its lab needs node."} end)

    assert said =~ "Its lab needs node."

    {:ok, m} = Models.find("typescript")
    assert Lab.status(m, fn _ -> :missing end) == {:needs, "node"}
    assert {:unready, why} = Lab.ready(m, fn _ -> :missing end)
    assert why =~ "Install Node"
    assert why =~ "whittle setup typescript"
    assert Lab.status(m, fn _ -> {:ok, %{}} end) == :uninstalled

    assert [part] = Enum.filter(Whittle.Preflight.parts(), &(&1.name == "typescript's lab"))
    refute part.ok
    assert part.optional
    assert part.next =~ "whittle setup typescript"
  end

  test "whittle share gives its lab, skills and tests too, and they can be added from that", %{home: home} do
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/elixir"))
    {:ok, _} = Share.add(m, lab: :agreed)
    File.write!(Path.join([home, "models", "elixir", "tests.json"]), ~s|[["add one", "assert S.up(1) == 2"]]|)
    # Only what's agreed to is shared, so this one's added again.
    {:ok, [m]} = Share.fetch(Path.join([home, "models", "elixir"]))
    {:ok, _} = Share.add(m, lab: :agreed)

    run_exs = File.read!(Path.expand("test/fixtures/models/elixir/lab/run.exs"))

    File.cd!(home, fn ->
      assert {:ok, said} = CLI.command(["share", "elixir"])
      assert said =~ "whittle add ./elixir"
      assert File.read!("elixir/lab/run.exs") == run_exs
      assert File.exists?("elixir/skills/elixir-recipes/SKILL.md")
      assert File.exists?("elixir/tests.json")
      refute File.exists?("elixir/requests.txt")
      assert {:ok, [shared]} = Share.fetch("./elixir")
      assert shared["files"]["tests.json"]
    end)
  end
end
