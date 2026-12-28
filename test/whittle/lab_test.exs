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

  @tag :macos
  test "what works, and what doesn't", %{model: m} do
    assert Lab.try(m, @up, test: "assert S.up(1) == 2") == :ok
    assert {:error, "A test failed" <> _} = Lab.try(m, @up, test: "assert S.up(1) == 3")
    assert {:error, "It doesn't compile" <> _} = Lab.try(m, "defmodule S do def up(x), do: y end")
    assert {:error, _} = Harness.check("lab", "```elixir\ndefmodule S do def up(x), do: y end\n```", model: m, request: "x")
    assert {:ok, _} = Harness.check("lab", "```elixir\n#{@up}\n```", model: m, request: "x")
  end

  @tag :macos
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

  @tag :macos
  test "it has a time limit, and a limit on what it prints", %{model: m} do
    assert {:error, "It never finished."} = Lab.try(m, "", test: "Process.sleep(60_000)", timeout: 2_000)
    assert {:error, "It printed too much."} = Lab.try(m, "", test: ~s|IO.write(:stderr, String.duplicate("x", 3_000_000))|)
  end

  @tag :macos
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

  describe "finding what a lab needs, off PATH" do
    setup do
      dir = Path.join(System.tmp_dir!(), "lab where #{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, dir: dir}
    end

    defp program(path, body \\ "", mode \\ 0o755) do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "#!/bin/sh\n" <> body)
      File.chmod!(path, mode)
      path
    end

    # The Mac as the script sees it: only what's in the test's own folder.
    defp mac(dir, more \\ []),
      do: [
        env:
          [
            {"PATH", "/usr/bin:/bin"},
            {"HOME", dir},
            {"MISE_DATA_DIR", Path.join(dir, "mise")},
            {"ASDF_DATA_DIR", nil},
            {"XDG_DATA_HOME", nil}
          ] ++ more
      ]

    test "on PATH, else mise's choice, else its newest install, else asdf's; never a shim, nor what can't run", %{dir: dir} do
      data = Path.join(dir, "mise")
      old = program(Path.join(data, "installs/elixir/1.19.4-otp-27/bin/elixir"))
      new = program(Path.join(data, "installs/elixir/1.20.5-otp-29/bin/elixir"))
      program(Path.join(data, "installs/elixir/1.21.0/bin/elixir"), "", 0o644)
      shim = program(Path.join(dir, "shims/elixir"))

      # The newest that runs: one that can't isn't taken.
      assert Lab.where("elixir", mac(dir)) == new

      # PATH first, as ever.
      on_path = program(Path.join(dir, "bin/elixir"))
      assert Lab.where("elixir", mac(dir, [{"PATH", "#{dir}/bin:/usr/bin:/bin"}])) == on_path

      # What mise says, from its home, comes first; a shim it gives isn't taken.
      mise = Path.join(dir, ".local/bin/mise")
      program(mise, ~s([ "$1 $2" = "which elixir" ] && [ "$PWD" = "$HOME" ] && echo "#{old}"\n))
      assert Lab.where("elixir", mac(dir)) == old
      program(mise, ~s(echo "#{shim}"\n))
      assert Lab.where("elixir", mac(dir)) == new
      program(mise, "exit 1\n")
      assert Lab.where("elixir", mac(dir)) == new
      assert Lab.where("mise", mac(dir)) == mise

      # asdf calls node nodejs.
      node = program(Path.join(dir, "asdf/installs/nodejs/22.1.0/bin/node"))
      assert Lab.where("node", mac(dir, [{"ASDF_DATA_DIR", Path.join(dir, "asdf")}])) == node
      assert Lab.where("wombat-runtime", mac(dir)) == nil
      # A path is only checked.
      assert Lab.where(node, mac(dir)) == node
      assert Lab.where(Path.join(dir, "nothing"), mac(dir)) == nil
    end

    test "it's installed with mise, else Homebrew, saying the command; Rust, or neither, only with the link", %{dir: dir} do
      none = mac(dir)

      assert %{argv: ["/fake/mise", "use", "-g", "node@lts"], shown: "mise use -g node@lts"} =
               Lab.installer("node", [mise: "/fake/mise", brew: "/fake/brew"] ++ none)

      # Elixir brings Erlang with it, unless erl is here.
      assert %{shown: "mise use -g erlang@latest elixir@latest"} =
               Lab.installer("elixir", [mise: "/fake/mise", brew: nil] ++ none)

      program(Path.join(dir, "bin/erl"))

      assert %{shown: "mise use -g elixir@latest"} =
               Lab.installer("elixir", [mise: "/fake/mise", brew: nil] ++ mac(dir, [{"PATH", "#{dir}/bin:/usr/bin:/bin"}]))

      assert %{argv: ["/fake/brew", "install", "elixir"], shown: "brew install elixir"} =
               Lab.installer("elixir", [mise: nil, brew: "/fake/brew"] ++ none)

      assert Lab.installer("rustc", [mise: "/fake/mise", brew: "/fake/brew"] ++ none) == nil
      assert Lab.installer("node", [mise: nil, brew: nil] ++ none) == nil

      # It's run through env, what it prints is reported as it goes, and if it fails, that's said.
      me = self()

      cmd = fn "/usr/bin/env", ["/fake/mise", "use", "-g", "node@lts"], opts ->
        {Enum.into(["installing node\n", "boom\n"], opts[:into]), 1}
      end

      said = Whittle.Progress.with(&send(me, {:reported, &1}), fn -> Lab.get("node", [mise: "/fake/mise", cmd: cmd] ++ none) end)
      assert said == {:error, "mise use -g node@lts stopped (1): installing node\nboom"}
      assert_received {:reported, %{line: "Running: mise use -g node@lts"}}
      assert_received {:reported, %{line: "installing node"}}

      assert {:error, "Whittle can't install rustc itself" <> _} = Lab.get("rustc", none)
    end
  end
end

defmodule Whittle.LabSwiftTest do
  @moduledoc "What a lab that compiles Swift is given, and what it can't reach, with a lab of its own, run for real."
  use ExUnit.Case, async: false
  alias Whittle.{Lab, Share}

  if Lab.runtime("node") == :missing or Lab.runtime("swiftc") == :missing, do: @moduletag(:skip)

  # Compiles what it's given and runs it: `sdk` in the request is whose SDK it only checks it with.
  @lab """
  import { spawnSync } from "node:child_process";
  import { writeFileSync } from "node:fs";
  import { createInterface } from "node:readline";
  const { value: line } = await createInterface({ input: process.stdin })[Symbol.asyncIterator]().next();
  const { code, request, token } = JSON.parse(line);
  writeFileSync("main.swift", code);
  const env = { PATH: "/usr/bin:/bin", HOME: process.cwd(), TMPDIR: process.cwd() };
  const always = ["-disable-sandbox", "-module-cache-path", "cache"];
  const phone = ["-typecheck", "-sdk", process.env.IOS_SDKROOT, "-target", "arm64-apple-ios17.0-simulator"];
  const mac = ["-sdk", process.env.SDKROOT, "-target", "arm64-apple-macos14.0", "-o", "it"];
  const made = spawnSync(process.env.SWIFTC, [...always, ...(request === "phone" ? phone : mac), "main.swift"], { encoding: "utf8", env });
  const ran = made.status === 0 && request !== "phone" ? spawnSync("./it", [], { encoding: "utf8", env }) : made;
  const said = ran.status === 0 ? { ok: true } : { ok: false, why: (ran.stderr || String(ran.error)).slice(0, 900) };
  process.stdout.write("\\n" + token + JSON.stringify(said) + "\\n", () => process.exit(0));
  """

  setup do
    dir = Path.join(System.tmp_dir!(), "swift-lab-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "run.mjs"), @lab)
    on_exit(fn -> File.rm_rf!(dir) end)
    runtimes = Map.new(["node", "swiftc"], fn need -> {need, elem(Lab.runtime(need), 1)} end)
    lab = %{dir: dir, entry: "run.mjs", runtimes: runtimes}
    {:ok, run: fn code, request -> Lab.run(lab, %{code: code, test: nil, request: request, before: nil}) end, runtimes: runtimes}
  end

  test "it compiles and runs Swift, macros too, and can't read, connect or start anything", %{run: run} do
    assert run.("import Observation\n@Observable final class M { var n = 1 }\nprecondition(M().n == 1)", "mac") == :ok
    assert {:error, why} = run.("precondition(1 + 1 == 3, \"sums\")", "mac")
    assert why =~ "sums"

    # Each of these works outside the sandbox, so what isn't stopped is said.
    reach = """
    import Foundation
    var reached: [String] = []
    if (try? FileManager.default.contentsOfDirectory(atPath: "#{System.user_home!()}")) != nil { reached.append("home") }
    var to = sockaddr_in(sin_len: 16, sin_family: 2, sin_port: UInt16(80).bigEndian, sin_addr: in_addr(s_addr: 0x01010101), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    let net = socket(AF_INET, SOCK_STREAM, 0)
    if withUnsafePointer(to: &to, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(net, $0, 16) } }) == 0 { reached.append("the internet") }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ls")
    if (try? p.run()) != nil { reached.append("a program") }
    if (try? "x".write(toFile: "/private/tmp/whittle-swift-lab", atomically: false, encoding: .utf8)) != nil { reached.append("a file") }
    precondition(reached.isEmpty, "reached \\(reached)")
    """

    assert run.(reach, "mac") == :ok
  end

  test "with Xcode here, it's checked against the iPhone's SDK too", %{run: run, runtimes: runtimes} do
    if List.keymember?(runtimes["swiftc"].env, "IOS_SDKROOT", 0) do
      code = "import SwiftUI\nstruct V: View { var body: some View { Text(\"a\").navigationBarTitleDisplayMode(.inline) } }"
      assert run.(code, "phone") == :ok
      assert {:error, why} = run.(code, "mac")
      assert why =~ "unavailable in macOS"
    end
  end

  test "a model that needs it is in format 4, which older Whittles refuse" do
    model = %{
      "name" => "swift-x",
      "kind" => "writer",
      "about" => "Write Swift",
      "size" => "large",
      "instructions" => "You write Swift.",
      "lab" => "run.mjs",
      "needs" => ["node", "swiftc"],
      "harness" => %{"check" => ["lab"]}
    }

    assert {:error, why} = model |> JSON.encode!() |> Share.check()
    assert why =~ ~s("format": 4)
    assert {:ok, _} = model |> Map.put("format", 4) |> JSON.encode!() |> Share.check()
    assert Lab.installer("swiftc", mise: "/fake/mise", brew: "/fake/brew") == nil
  end
end
