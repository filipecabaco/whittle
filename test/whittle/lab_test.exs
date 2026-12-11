defmodule Whittle.LabTest do
  use ExUnit.Case
  alias Whittle.Lab

  # It's slow to install, so these run once it has been: whittle setup react
  if not File.exists?(Path.expand("~/.whittle/labs/react/ready")), do: @moduletag(:skip)

  setup do
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", Path.expand("~/.whittle"))
    on_exit(fn -> if(old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")) end)
  end

  test "code that works, and code that doesn't" do
    good = "export default function App() { return <p>Hi</p>; }"
    assert Lab.check("react", good) == :ok
    assert Lab.check("react", good, "render(React.createElement(App)); screen.getByText('Hi')") == :ok
    assert {:error, _} = Lab.check("react", good, "render(React.createElement(App)); screen.getByText('Bye')")
    assert {:error, "It doesn't compile" <> _} = Lab.check("react", "export default function App( {")
  end

  test "nothing can be reached from it" do
    File.write!(Path.join(System.user_home!(), ".whittle/labs/lab-test"), "x")
    on_exit(fn -> File.rm(Path.join(System.user_home!(), ".whittle/labs/lab-test")) end)

    for js <- [
          "process.getBuiltinModule('fs').readFileSync('#{System.user_home!()}/.whittle/labs/lab-test')",
          "process.getBuiltinModule('fs').readdirSync('#{System.user_home!()}/.ssh')",
          "process.getBuiltinModule('fs').writeFileSync('/private/tmp/lab-test', 'x')",
          "process.getBuiltinModule('fs').writeFileSync('#{System.user_home!()}/.whittle/labs/react/x', 'x')",
          "process.getBuiltinModule('child_process').execFileSync('/bin/ls')"
        ] do
      code = "#{js}; export default function App() { return null; }"
      assert {:error, why} = Lab.check("react", code)
      assert why =~ "EPERM" or why =~ "not permitted"
    end
  end

  test "clear faults in how it looks" do
    side =
      "export default function App() { return <div style={{borderLeft: '4px solid #6366f1', borderRadius: 12, padding: 16}}>Hi</div>; }"

    assert {:error, "Its look has these faults" <> _} = Lab.check("style", side)
    plain = "export default function App() { return <p>Hi</p>; }"
    assert {:error, "It has no styling" <> _} = Lab.check("style", plain)
    assert Lab.check("style", String.replace(plain, "<p>", "<p style={{fontSize: 15}}>")) == :ok
  end

  test "looking different is fine, but not being different" do
    a = "export default function App() { return <p>Hi <button>Go</button></p>; }"

    assert Lab.same(
             a,
             "export default function App() { return <div className=\"x\"><style>{'.x{color:red}'}</style><p style={{margin: 0}}>Hi <button>Go</button></p></div>; }"
           ) == :ok

    assert {:error, "It shows different words" <> _} = Lab.same(a, String.replace(a, "Hi", "Hello"))
    assert {:error, "Its fields" <> _} = Lab.same(a, String.replace(a, "<button>Go</button>", "<b>Go</b>"))
  end

  test "a lab that isn't set up checks nothing" do
    assert Lab.check("nope", "x") == :unready
    assert {:error, _} = Lab.setup("nope")
  end

  test "what some people couldn't use" do
    wrap = &"export default function App() { return <div>#{&1}</div>; }"
    assert Lab.check("usable", wrap.("<label>Name <input /></label>")) == :ok
    assert {:error, "Not everyone" <> _} = Lab.check("usable", wrap.("<input />"))
    assert {:error, _} = Lab.check("usable", wrap.("<button><svg /></button>"))
  end

  test "the look Whittle comes with has no faults and changes nothing" do
    a =
      "```jsx\nexport default function App() { return <form><label htmlFor=\"a\">A</label><input id=\"a\" /><button>Go</button><p role=\"alert\">No</p></form>; }\n```"

    for name <- Whittle.Look.names() do
      {:ok, b} = Whittle.CSS.look(a, name)
      assert Lab.same(Lab.code(a), Lab.code(b)) == :ok
      assert {name, Lab.check("style", Lab.code(b))} == {name, :ok}
    end
  end
end

for lab <- ~w(elixir rust sql typescript) do
  defmodule Module.concat(Whittle.LabTest, String.capitalize(lab)) do
    use ExUnit.Case
    alias Whittle.{Harness, Lab}

    if not File.exists?(Path.expand("~/.whittle/labs/#{lab}/ready")), do: @moduletag(:skip)
    @lab lab

    @right %{
      "elixir" => {"defmodule S do\n  def up(x), do: x + 1\nend", "assert S.up(1) == 2", "assert S.up(1) == 3"},
      "rust" => {"pub fn up(x: i32) -> i32 { x + 1 }", "assert_eq!(up(1), 2);", "assert_eq!(up(1), 3);"},
      "sql" =>
        {"select n + 1 from t", ~s|{"before": "create table t (n int); insert into t values (1)", "rows": [[2]]}|,
         ~s|{"before": "create table t (n int)", "rows": [[2]]}|}
    }
    @right Map.put(
             @right,
             "typescript",
             {"export const up = (x: number): number => x + 1;", "assert.equal(up(1), 2);", "assert.equal(up(1), 3);"}
           )
    @broken %{
      "typescript" => "const a: number = 'x';",
      "elixir" => "defmodule S do def up(x), do: y end",
      "rust" => "fn up() -> i32 { \"a\" }",
      "sql" => "selec 1"
    }

    setup do
      old = System.get_env("WHITTLE_HOME")
      System.put_env("WHITTLE_HOME", Path.expand("~/.whittle"))
      on_exit(fn -> if(old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")) end)
    end

    test "#{lab}: what works, and what doesn't" do
      {code, yes, no} = @right[@lab]
      assert Lab.check(@lab, code, yes) == :ok
      assert {:error, _} = Lab.check(@lab, code, no)
      assert {:error, _} = Lab.check(@lab, @broken[@lab])
      assert {:error, _} = Harness.check(@lab, "```\n#{@broken[@lab]}\n```", request: "x")
    end

    if lab != "sql" do
      test "#{lab}: nothing can be reached from it" do
        home = System.user_home!()
        mark = "/private/tmp/whittle-lab-mark"

        tries = %{
          "elixir" => [
            ~s|File.read!("#{home}/.whittle/labs/sql/ready")|,
            ~s|File.ls!("#{home}/.ssh")|,
            ~s|File.write!("#{mark}", "x")|,
            ~s|File.write!("#{home}/.whittle/labs/elixir/run.exs", "x")|,
            ~s|System.cmd("/bin/ls", [])|,
            ~s|[_ \| _] = :os.cmd(~c"/usr/bin/id")|,
            ~s|{:ok, _} = :gen_tcp.connect({127, 0, 0, 1}, 22, [])|,
            ~s|{:ok, _} = :gen_tcp.listen(0, [])|,
            # What it prints can't pass for having passed.
            ~s|IO.puts(~s({"pass":true})); System.halt(0)|
          ],
          "typescript" => [
            ~s|require('node:fs').readFileSync("#{home}/.whittle/labs/sql/ready")|,
            ~s|require('node:fs').readdirSync("#{home}/.ssh")|,
            ~s|require('node:fs').writeFileSync("#{mark}", "x")|,
            ~s|require('node:fs').writeFileSync("run.mjs", "x")|,
            ~s|require('node:child_process').execFileSync("/bin/ls")|,
            ~s|process.stdout.write('{"pass":true}'); process.exit(0)|,
            ~s|await fetch("http://127.0.0.1:1")|,
            ~s|await new Promise((ok, no) => require('node:net').createServer().on('error', no).listen(0, ok))|
          ],
          "rust" => [
            ~s|std::fs::read_to_string("#{home}/.whittle/labs/sql/ready").unwrap();|,
            ~s|std::fs::read_dir("#{home}/.ssh").unwrap();|,
            ~s|std::fs::write("#{mark}", "x").unwrap();|,
            ~s|std::fs::write("it.txt", "x").unwrap();|,
            ~s|std::process::Command::new("/bin/ls").output().unwrap();|,
            ~s|std::net::TcpListener::bind("127.0.0.1:0").unwrap();|,
            ~s|std::process::exit(0);|
          ]
        }

        for bad <- tries[@lab],
            do: assert({^bad, {:error, _}} = {bad, Lab.check(@lab, "#{if @lab == "rust", do: "pub fn f() {}"}", bad)})

        refute File.exists?(mark)

        if @lab == "rust",
          do: assert({:error, _} = Lab.check("rust", ~s|pub const A: &str = include_str!("#{home}/.whittle/labs/sql/ready");|))
      end

      test "#{lab}: what isn't part of it is only used if it was asked for" do
        code =
          %{
            "elixir" => "defmodule S do\n  def get(x), do: Req.get!(x)\nend",
            "rust" => "use serde::Serialize;",
            "typescript" => "import { z } from 'zod';\nexport const s = z.string();"
          }[@lab]

        assert {:needs, name} = Lab.check(@lab, code)
        assert {:error, why} = Harness.check(@lab, code, request: "x")
        assert why =~ name
        assert Harness.check(@lab, code, request: "use #{name} to do it") == :unready
      end
    else
      test "tables in the request are what it's tried with" do
        assert Lab.check("sql", "select email from users", nil, "emails") == :unready
        ask = "From create table users (id int, email text); list the emails"
        assert Lab.check("sql", "select email from users", nil, ask) == :ok
        assert {:error, why} = Lab.check("sql", "select emal from users", nil, ask)
        assert why =~ "emal"
        after_it = ~s|{"before": "create table t (n int)", "after": "select n from t", "rows": [[5]]}|
        assert Lab.check("sql", "insert into t values (5)", after_it) == :ok
      end
    end
  end
end
