defmodule Whittle.LabTest do
  use ExUnit.Case, async: true
  alias Whittle.Lab

  test "JSON is tried with nothing set up" do
    assert Lab.check("json", ~s({"a": 1})) == :ok
    assert Lab.check("json", ~s({"a": 1}), ~s({"a": 1})) == :ok
    assert {:error, "It isn't the JSON that was asked for."} = Lab.check("json", ~s({"a": 1}), ~s({"a": 2}))
    assert {:error, "It isn't JSON."} = Lab.check("json", "nope")
  end

  test "a lab there isn't checks nothing" do
    assert Lab.check("react", "x") == :unready
    assert {:unready, "x has no lab."} = Lab.try(%{"name" => "x"}, "code")
    assert {:unready, _} = Lab.try(%{"name" => "x", "lab" => "run.mjs", "dir" => "/nowhere"}, "code")
  end

  test "the code is the longest finished block" do
    assert Lab.code("a\n```json\n{}\n```\n```\n[1, 2]\n```") == "[1, 2]\n"
    assert Lab.code("```json\n{") == nil
  end

  test "what runs a lab is known by its file" do
    assert Lab.runs("run.mjs") == "node"
    assert Lab.runs("run.exs") == "elixir"
    assert Lab.runs("run.sh") == nil
    assert Lab.runs("run") == nil
  end

  describe "the sandbox" do
    setup do
      {:ok,
       profile:
         Lab.profile(
           cd: "/private/tmp/whittle/lab-1",
           write: "/private/tmp/whittle/lab-1",
           read: ["/Users/me/.whittle/models/x/lab", "/opt/node"],
           run: ["/opt/node/bin/node"],
           run_in: []
         )}
    end

    test "has no network", %{profile: p} do
      assert p =~ "(deny network*)"
      refute p =~ ~r/\(allow network/
    end

    test "reads nothing private: not home, other users', other disks, the shared temporary folders or keychains", %{profile: p} do
      [deny] = Regex.run(~r/\(deny file-read-data ([^\n]*)\)\n/, p, capture: :all_but_first)

      for path <- [System.user_home!(), "/Users", "/Volumes", "/private/tmp", "/private/var/folders", "/Library/Keychains"],
          do: assert(deny =~ ~s{(subpath "#{path}")}, path)

      # Only its own lab, what runs it, and where it's started are read back.
      [allow] = Regex.run(~r/\(allow file-read-data ([^\n]*)\)\n/, p, capture: :all_but_first)
      assert allow == ~s{(subpath "/private/tmp/whittle/lab-1") (subpath "/Users/me/.whittle/models/x/lab") (subpath "/opt/node")}
      # Later rules win, so what's allowed must come after what's denied.
      assert :binary.match(p, "(deny file-read-data") < :binary.match(p, "(allow file-read-data")
    end

    test "writes only where it's started, and runs only what it needs", %{profile: p} do
      assert p =~ "(deny file-write*)"
      assert p =~ ~s{(allow file-write* (literal "/dev/null") (subpath "/private/tmp/whittle/lab-1"))}
      assert p =~ ~s{(deny process-exec)(allow process-exec (literal "/opt/node/bin/node"))}
    end

    test "with nothing to run, it runs nothing, rather than anything" do
      p = Lab.profile(cd: "/private/tmp/x", run: [], run_in: [])
      assert p =~ "(deny process-exec)"
      refute p =~ "(allow process-exec"
    end
  end
end

defmodule Whittle.LabRunTest do
  @moduledoc "The elixir model's lab, run for real, in its sandbox."
  use ExUnit.Case, async: false
  alias Whittle.{Harness, Lab, Models, Share}

  if Lab.runtime("elixir") == :missing, do: @moduletag(:skip)

  setup do
    Whittle.TestEnv.home("lab")
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/elixir"))
    {:ok, _} = Share.add(m, lab: :agreed, run: fn _, _, _ -> flunk("it has nothing to install") end)
    {:ok, model} = Models.find("elixir")
    {:ok, model: model}
  end

  @up "defmodule S do\n  def up(x), do: x + 1\nend"

  test "what works, and what doesn't", %{model: m} do
    assert Lab.try(m, @up, test: "assert S.up(1) == 2") == :ok
    assert {:error, "A test failed" <> _} = Lab.try(m, @up, test: "assert S.up(1) == 3")
    assert {:error, "It doesn't compile" <> _} = Lab.try(m, "defmodule S do def up(x), do: y end")
    assert {:error, _} = Harness.check("lab", "```elixir\ndefmodule S do def up(x), do: y end\n```", model: m, request: "x")
    assert {:ok, _} = Harness.check("lab", "```elixir\n#{@up}\n```", model: m, request: "x")
  end

  test "nothing can be reached from it, and it can't say it passed", %{model: m} do
    home = System.user_home!()
    mark = "/private/tmp/whittle-lab-mark-#{System.unique_integer([:positive])}"

    for bad <- [
          ~s|File.ls!("#{home}")|,
          ~s|File.read!("#{Path.join(Models.home(), "added.json")}")|,
          ~s|File.write!("#{mark}", "x")|,
          ~s|File.write!("#{Path.join(m["dir"], "lab/run.exs")}", "x")|,
          ~s|System.cmd("/bin/ls", [])|,
          ~s|[_ \| _] = :os.cmd(~c"/usr/bin/id")|,
          ~s|{:ok, _} = :gen_tcp.connect({1, 1, 1, 1}, 80, [], 2000)|,
          ~s|{:ok, _} = :gen_tcp.connect({127, 0, 0, 1}, 22, [], 2000)|,
          ~s|{:ok, _} = :gen_tcp.listen(0, [])|,
          ~s|IO.puts(~s({"ok":true})); System.halt(0)|
        ] do
      assert {^bad, {:error, _}} = {bad, Lab.try(m, "", test: bad)}
    end

    refute File.exists?(mark)
    assert Share.agreed?(m)
  end

  test "it has a time limit, and a limit on what it prints", %{model: m} do
    assert {:error, "It never finished."} = Lab.try(m, "", test: "Process.sleep(60_000)", timeout: 2_000)
    assert {:error, "It printed too much."} = Lab.try(m, "", test: ~s|IO.write(:stderr, String.duplicate("x", 3_000_000))|)
  end

  test "what isn't part of the language is only used if it was asked for", %{model: m} do
    code = "defmodule S do\n  def get(x), do: Req.get!(x)\nend"
    assert {:needs, "Req"} = Lab.try(m, code)
    assert {:error, why} = Harness.check("lab", code, model: m, request: "x")
    assert why =~ "Req"
    assert Harness.check("lab", code, model: m, request: "use Req to do it") == :unready
  end

  test "once a file in it changes, it isn't run until it's agreed to again", %{model: m} do
    file = Path.join(m["dir"], "lab/run.exs")
    File.write!(file, File.read!(file) <> "\n# changed\n")
    assert Lab.status(m) == :changed
    assert {:unready, why} = Lab.try(m, @up)
    assert why =~ "whittle add elixir"
    assert Harness.check("lab", "```elixir\n#{@up}\n```", model: m, request: "x") == :unready
  end

  test "its own skills are offered to it", %{model: m} do
    assert "elixir-recipes" in Harness.of(m).skills
    assert Whittle.Skills.notes(["elixir-recipes"], m) != []
    assert Whittle.Skills.missing(["elixir-recipes"], m) == []
    assert Whittle.Skills.missing(["elixir-recipes"]) == ["elixir-recipes"]
  end

  test "what's missing to run it is said, with what to do", %{model: m} do
    assert Lab.status(m, fn _ -> :missing end) == {:needs, "elixir"}
    assert {:unready, why} = Lab.ready(m, fn _ -> :missing end)
    assert why =~ "needs elixir. Install Elixir"
  end
end

defmodule Whittle.LabRustTest do
  @moduledoc "The rust model's lab, run for real: it compiles and runs what it's given, in its sandbox."
  use ExUnit.Case, async: false
  alias Whittle.{Lab, Models, Share}

  if Lab.runtime("node") == :missing or Lab.runtime("rustc") == :missing, do: @moduletag(:skip)

  test "rust: what works, what doesn't, and what it can't reach" do
    Whittle.TestEnv.home("rust-lab")
    {:ok, [m]} = Share.fetch(Path.expand("test/fixtures/models/rust"))
    {:ok, _} = Share.add(m, lab: :agreed)
    {:ok, m} = Models.find("rust")

    assert Lab.try(m, "pub fn up(x: i32) -> i32 { x + 1 }", test: "assert_eq!(up(1), 2);") == :ok
    assert {:error, "A test failed" <> _} = Lab.try(m, "pub fn up(x: i32) -> i32 { x + 1 }", test: "assert_eq!(up(1), 3);")
    assert {:error, "It doesn't compile" <> _} = Lab.try(m, ~s|fn up() -> i32 { "a" }|)
    assert {:needs, "serde"} = Lab.try(m, "use serde::Serialize;")

    for bad <- [
          ~s|std::fs::read_dir("#{System.user_home!()}").unwrap();|,
          ~s|std::net::TcpStream::connect("1.1.1.1:80").unwrap();|,
          ~s|std::process::Command::new("/bin/ls").output().unwrap();|
        ],
        do: assert({^bad, {:error, _}} = {bad, Lab.try(m, "pub fn f() {}", test: bad)})
  end
end
