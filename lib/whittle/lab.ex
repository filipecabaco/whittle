defmodule Whittle.Lab do
  @moduledoc """
  Where what a writer wrote is tried out.

  JSON is tried here, which needs nothing set up and runs nothing it wrote.
  Anything else is tried by the model's own lab: a program in its folder's
  `lab/`, named in its model.json as `"lab": "run.mjs"`, which its harness uses
  with `"check": ["lab"]`. What runs it is in `"needs"`: node runs a `.mjs`,
  `.js` or `.cjs`, and elixir an `.exs`. rustc can be needed too, and is given
  to the lab as `RUSTC`, `CC` and `SDKROOT`.

  ## The protocol

  The lab is started with one line of JSON on stdin:

      {"code": "...", "test": "..." or null, "request": "...", "before": "..." or null, "token": "..."}

  `test` tries the code, if there's one; `before` is the answer it was made
  from, in a finishing pass. It answers on stdout with a line of the token and,
  straight after it, JSON:

      TOKEN{"ok": true}
      TOKEN{"ok": false, "why": "what's wrong, for the model to put right"}
      TOKEN{"ok": false, "needs": "a library it used that isn't there"}
      TOKEN{"unsure": true}

  With `"code"` too, that's the code put right, such as with an import it left
  out. Whatever else is printed is ignored, so what the code prints can't pass
  for an answer, as it doesn't know the token.

  ## The sandbox

  A lab is someone else's code, so it's only run once you've agreed to it, as
  it is: a change to any of its files means agreeing again. It runs in a
  sandbox, a new one each time: no network; nothing to read in your home
  folder, other users', other disks or the shared temporary folders, but for
  its own lab folder and what it needs; nothing to write but a new folder that's
  its home, its temporary folder and where it's started, removed after; and
  only its own programs to start. It has 40 seconds, and 2 MB of output.
  """
  alias Whittle.{Host, Models}

  @plain ["json"]
  @runs %{".mjs" => "node", ".js" => "node", ".cjs" => "node", ".exs" => "elixir"}
  @needs ~w(node elixir rustc)
  @long 40_000
  @most_output 2_000_000

  @doc "The checks that try out code: a model's own lab, and JSON."
  def all, do: ["lab" | @plain]

  @doc "What a lab can need."
  def needs, do: @needs

  @doc "What runs a lab's entry file, by its extension, or nil."
  def runs(entry) when is_binary(entry), do: @runs[Path.extname(entry)]
  def runs(_), do: nil

  @doc "The code in an answer, or nil if there isn't any, or it isn't finished."
  def code(text) do
    case Regex.scan(~r/```\w*\n(.*?)```/s, text) do
      [] -> nil
      blocks -> blocks |> Enum.map(&List.last/1) |> Enum.max_by(&String.length/1)
    end
  end

  @doc """
  Tries JSON, with what it should be if there's that. Returns `:ok`,
  `{:error, why}`, or `:unready` for anything else: see `try/4` for a model's lab.
  """
  def check(lab, code, test \\ nil)

  def check("json", code, test) do
    case {JSON.decode(code || ""), test && JSON.decode(test)} do
      {{:ok, _}, nil} -> :ok
      {{:ok, same}, {:ok, same}} -> :ok
      {{:ok, _}, _} -> {:error, "It isn't the JSON that was asked for."}
      _ -> {:error, "It isn't JSON."}
    end
  end

  def check(_, _, _), do: :unready

  ## A model's own lab

  @doc """
  Whether a model's lab can be run: `{:ok, lab}`, or `{:unready, why}` with what
  to do. `find` finds what it needs, for tests.
  """
  def ready(model, find \\ &runtime/1) do
    name = model["name"]

    case status(model, find) do
      {:ok, lab} -> {:ok, lab}
      :none -> {:unready, "#{name} has no lab."}
      :gone -> {:unready, "#{name}'s lab isn't there. Add it again: whittle add #{name}"}
      :changed -> {:unready, "#{name}'s lab has changed since it was agreed to. Add it again: whittle add #{name}"}
      {:needs, need} -> {:unready, "#{name}'s lab needs #{need}. #{install(need)}#{then_setup(model)}"}
      :uninstalled -> {:unready, "#{name}'s lab hasn't got what it uses yet. Run: whittle setup #{name}"}
    end
  end

  @doc """
  The same, as what's wrong: `{:ok, lab}`, `:none`, `:gone` (its file isn't
  there), `:changed` (since it was agreed to), `{:needs, need}`, or
  `:uninstalled`, when what it uses from its lockfile isn't there yet.
  """
  def status(model, find \\ &runtime/1) do
    dir = model["dir"] && Path.join(model["dir"], "lab")

    with {:entry, entry} when is_binary(entry) and is_binary(dir) <- {:entry, model["lab"]},
         {:file, true} <- {:file, File.regular?(Path.join(dir, entry))},
         {:trusted, true} <- {:trusted, trusted?(model)},
         {:ok, runtimes} <- found(model["needs"] || [], find),
         {:installed, true} <- {:installed, installed?(dir)} do
      {:ok, %{dir: dir, entry: entry, runtimes: runtimes}}
    else
      {:entry, _} -> :none
      {:file, _} -> :gone
      {:trusted, _} -> :changed
      {:missing, need} -> {:needs, need}
      {:installed, _} -> :uninstalled
    end
  end

  @doc "What to run once what a lab needs is there, if anything."
  def then_setup(model) do
    if File.exists?(Path.join([model["dir"] || "", "lab", "package.json"])),
      do: " Then run: whittle setup #{model["name"]}",
      else: ""
  end

  @doc "What to do to have something a lab needs."
  def install("node"), do: "Install Node (https://nodejs.org), so node is in your PATH."
  def install("elixir"), do: "Install Elixir (https://elixir-lang.org/install.html), so elixir is in your PATH."
  def install("rustc"), do: "Install Rust (https://rustup.rs), and Xcode's command line tools: xcode-select --install"
  def install(need), do: "Install #{need}."

  # One that comes with Whittle, or one you've agreed to as it is now.
  defp trusted?(model) do
    Path.dirname(model["dir"]) == Path.join(Models.priv(), "models") or Whittle.Share.agreed?(model)
  end

  defp found(needs, find) do
    Enum.reduce_while(needs, {:ok, %{}}, fn need, {:ok, acc} ->
      case find.(need) do
        {:ok, r} -> {:cont, {:ok, Map.put(acc, need, r)}}
        _ -> {:halt, {:missing, need}}
      end
    end)
  end

  # npm writes this once it has installed everything in the lockfile.
  defp installed?(dir),
    do: not File.exists?(Path.join(dir, "package.json")) or File.exists?(Path.join(dir, "node_modules/.package-lock.json"))

  @doc """
  Has a model's lab try some code. Options: `:test`, `:request`, `:before`,
  `:find` and `:timeout`. Returns `:ok`, `{:ok, code}` with the code put right,
  `{:error, why}`, `{:needs, name}`, or `{:unready, why}`.
  """
  def try(model, code, opts \\ []) do
    with {:ok, lab} <- ready(model, opts[:find] || (&runtime/1)) do
      run(lab, %{code: code, test: opts[:test], request: opts[:request] || "", before: opts[:before]}, opts)
    end
  end

  @doc "Runs a lab that's ready with some input, in a sandbox of its own."
  def run(lab, input, opts \\ []) do
    # The sandbox goes by where it really is.
    lab = %{lab | dir: real(lab.dir)}
    token = 12 |> :crypto.strong_rand_bytes() |> Base.encode16()
    work = Models.private_dir!("/private/tmp/whittle/lab-#{Base.encode16(:crypto.strong_rand_bytes(8))}")

    try do
      {program, args, more} = start(lab, work)
      runtimes = Map.values(lab.runtimes)

      said =
        sandboxed(program, args,
          input: JSON.encode!(Map.put(input, :token, token)) <> "\n",
          cd: work,
          write: work,
          read: [lab.dir | Enum.flat_map(runtimes, & &1.read)],
          run: Enum.flat_map(runtimes, & &1.run),
          run_in: Enum.flat_map(runtimes, & &1.run_in) ++ more[:run_in],
          env: [{"WHITTLE_LAB", lab.dir} | Enum.flat_map(runtimes, & &1.env)] ++ more[:env],
          timeout: opts[:timeout] || @long
        )

      case said do
        :slow -> {:error, "It never finished."}
        :much -> {:error, "It printed too much."}
        # It never started, which isn't what was wrong with the code.
        {_, status} when status in [64, 65, 69, 71, 126, 127] -> {:unready, "Its lab couldn't start."}
        {out, _} -> out |> answer(token) |> told()
      end
    after
      File.rm_rf(work)
    end
  end

  # The last line that starts with the token.
  defp answer(out, token) do
    out
    |> String.split("\n")
    |> Enum.filter(&String.starts_with?(&1, token))
    |> List.last()
    |> then(&(&1 && JSON.decode(String.replace_prefix(&1, token, ""))))
  end

  defp told({:ok, %{"ok" => true, "code" => code}}) when is_binary(code), do: {:ok, code}
  defp told({:ok, %{"ok" => true}}), do: :ok
  defp told({:ok, %{"needs" => name}}) when is_binary(name), do: {:needs, String.slice(name, 0, 100)}
  defp told({:ok, %{"ok" => false, "why" => why}}) when is_binary(why), do: {:error, String.slice(why, 0, 1000)}
  defp told({:ok, %{"unsure" => true}}), do: {:unready, "Its lab couldn't tell."}
  # It was stopped, or stopped itself.
  defp told(nil), do: {:error, "It stopped before it finished."}
  defp told(_), do: {:unready, "Its lab said something Whittle doesn't understand."}

  # How the entry file is started, by what runs it.
  defp start(%{entry: entry, dir: dir, runtimes: runtimes}, work) do
    file = Path.join(dir, entry)
    # What its locked dependencies bring, such as esbuild, may be run too.
    modules = Path.join(dir, "node_modules")
    run_in = if File.dir?(modules), do: [modules], else: []
    # What it compiles, it may run.
    run_in = if runtimes["rustc"], do: [work | run_in], else: run_in

    case runs(entry) do
      "node" ->
        {runtimes["node"].program, ["--max-old-space-size=800", file], run_in: run_in, env: []}

      "elixir" ->
        %{program: erlexec, elixir: elixir, root: root, bin: bin} = runtimes["elixir"]

        {erlexec,
         ~w(-noshell +hmax 60000000 -elixir_root #{elixir} -pa #{elixir}/elixir/ebin -s elixir start_cli -extra) ++ [file],
         run_in: run_in, env: [{"ROOTDIR", root}, {"BINDIR", bin}, {"EMU", "beam"}, {"PROGNAME", "erl"}]}
    end
  end

  ## What labs need

  @doc """
  Where something a lab needs is on this Mac, as `{:ok, runtime}`, or `:missing`.
  Each is found by where it really is, not a link or a shim, as that's what the
  sandbox goes by. It's only worked out again when the program found changes.
  """
  def runtime(need) when need in @needs do
    case System.find_executable(need) do
      nil -> :missing
      path -> Models.remember({:lab_runtime, need}, path, fn -> locate(need, path) end)
    end
  end

  def runtime(_), do: :missing

  defp locate("node", node) do
    with {:ok, real} <- got(node, ["-p", "process.execPath"]) do
      {:ok,
       %{
         program: real,
         read: [real |> Path.dirname() |> Path.dirname()],
         run: [real],
         run_in: [],
         env: [{"PATH", "#{Path.dirname(real)}:/usr/bin:/bin"}]
       }}
    end
  end

  # Started without the scripts that do this, as they'd need a shell.
  defp locate("elixir", elixir) do
    with {:ok, said} <-
           got(elixir, ["-e", "IO.puts(:code.root_dir()); IO.puts(Path.dirname(to_string(:code.lib_dir(:elixir))))"]),
         [root, lib] <- said |> String.split("\n", trim: true) |> Enum.take(-2) |> Enum.map(&real/1),
         [bin | _] <- Path.wildcard(Path.join(root, "erts-*/bin")) do
      {:ok,
       %{
         program: Path.join(bin, "erlexec"),
         root: root,
         elixir: lib,
         bin: bin,
         read: [root, lib],
         run: for(p <- ~w(erlexec beam.smp erl_child_setup inet_gethost), do: Path.join(bin, p)),
         run_in: [],
         env: []
       }}
    else
      _ -> :missing
    end
  end

  # Compiling needs the linker and what's beside it, and the Mac's SDK.
  defp locate("rustc", rustc) do
    with {:ok, sysroot} <- got(rustc, ["--print", "sysroot"]),
         {:ok, linker} <- got("/usr/bin/xcrun", ["-f", "clang"]),
         {:ok, sdk} <- got("/usr/bin/xcrun", ["--show-sdk-path"]) do
      tools = [real(sysroot), linker |> Path.dirname() |> Path.dirname()]

      {:ok,
       %{
         read: tools,
         run: [],
         run_in: tools,
         env: [{"RUSTC", Path.join(real(sysroot), "bin/rustc")}, {"CC", linker}, {"SDKROOT", sdk}]
       }}
    end
  end

  defp real(path) do
    case System.cmd("/usr/bin/readlink", ["-f", path], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> path
    end
  end

  defp got(program, args) do
    case System.cmd(program, args, stderr_to_stdout: true) do
      {out, 0} -> {:ok, String.trim(out)}
      _ -> :missing
    end
  rescue
    ErlangError -> :missing
  end

  ## The sandbox

  # Runs something until it's done, or it's had long enough. `:read`, `:write`
  # and `:run` are all it's allowed.
  defp sandboxed(program, args, opts) do
    env =
      for {k, v} <-
            [{"PATH", "/usr/bin:/bin"}, {"LANG", "en_US.UTF-8"}, {"HOME", opts[:cd]}, {"TMPDIR", opts[:cd]} | opts[:env] || []]
            |> Enum.reverse()
            |> Enum.uniq_by(&elem(&1, 0)),
          do: "#{k}=#{v}"

    port =
      Host.open("/usr/bin/env", ["-i"] ++ env ++ ["/usr/bin/sandbox-exec", "-p", profile(opts), program | args],
        input: "pipe",
        port: [:stderr_to_stdout, cd: opts[:cd]]
      )

    Port.command(port, opts[:input])
    timer = Process.send_after(self(), {port, :slow}, opts[:timeout])

    try do
      collect(port, [], 0)
    after
      Process.cancel_timer(timer)
      Host.close(port)
      flush(port)
    end
  end

  # Enough to say what's wrong.
  defp collect(port, out, size) do
    receive do
      {^port, {:data, data}} when size + byte_size(data) <= @most_output -> collect(port, [out, data], size + byte_size(data))
      {^port, {:data, _}} -> :much
      {^port, {:exit_status, status}} -> {out |> IO.iodata_to_binary() |> String.replace_invalid(), status}
      {^port, :slow} -> :slow
    end
  end

  @doc """
  The sandbox: no network, nothing of anyone's to read but `:read` and where it's
  started, `:cd`, nothing to write but `:write`, and nothing to run but `:run`,
  or what's in `:run_in`.
  """
  def profile(opts) do
    q = &JSON.encode!/1
    paths = fn list -> Enum.map_join(list, " ", &"(subpath #{q.(&1)})") end
    write = if w = opts[:write], do: "(subpath #{q.(w)})", else: ""
    # With nothing in it, an allow would allow everything.
    runs = Enum.map(opts[:run] || [], &"(literal #{q.(&1)})") ++ Enum.map(opts[:run_in] || [], &"(subpath #{q.(&1)})")
    runs = if runs == [], do: "", else: "(allow process-exec #{Enum.join(runs, " ")})"
    private = [System.user_home!(), "/Users", "/Volumes", "/private/tmp", "/private/var/folders", "/Library/Keychains"]

    """
    (version 1)(allow default)
    (deny network*)
    (deny file-write*)(allow file-write* (literal "/dev/null") #{write})
    (deny file-read-data #{paths.(private)})
    (allow file-read-data #{paths.([opts[:cd] | opts[:read] || []])})
    (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.pasteboard.1"))
    (deny appleevent-send)
    (deny process-exec)#{runs}
    """
  end

  defp flush(port) do
    receive do
      {^port, _} -> flush(port)
    after
      0 -> :ok
    end
  end
end
