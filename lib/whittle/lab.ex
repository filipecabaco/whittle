defmodule Whittle.Lab do
  @moduledoc """
  Where what a model wrote is tried out, in a sandbox with no network, no files
  to write, and nothing of yours to read. Each lab is set up once, with
  `whittle setup NAME`. Until then, what it would check goes unchecked.
  """
  alias Whittle.{Host, Models}

  @labs ["react", "elixir", "rust", "sql", "typescript"]
  @appears "render(React.createElement(App)); await sleep(30);"
  @long 20_000

  # Needs nothing set up.
  @plain ["json"]

  def all, do: @labs ++ @plain

  @doc "The code in an answer, or nil if there isn't any, or it isn't finished."
  def code(text) do
    case Regex.scan(~r/```\w*\n(.*?)```/s, text) do
      [] -> nil
      blocks -> blocks |> Enum.map(&List.last/1) |> Enum.max_by(&String.length/1)
    end
  end

  def ready?(lab) when lab in @plain, do: true
  def ready?(lab), do: lab in @labs and File.exists?(Path.join(dir(lab), "ready"))

  @doc """
  Tries some code, with a test if there is one. `request` is what it was asked
  for, which may have tables in it. Returns `:ok`, `{:error, why}`, `:unready`, or
  `{:needs, name}` for something that isn't here to try it with.
  """
  def check(lab, code, test \\ nil, request \\ "")
  def check("usable", code, _, _), do: ask("react", %{usable: true, code: code})
  def check("style", code, _, _), do: ask("react", %{style: true, code: code})
  def check("react", code, test, _), do: ask("react", %{code: code, test: test || @appears})
  def check("rust", code, test, _), do: if(ready?("rust"), do: rust(code, test), else: :unready)

  def check("sql", code, test, request),
    do: ask_safely("sql", %{code: code, test: test, tables: "#{request_sql(request)}\n;\n#{schema()}"})

  def check("json", code, test, _) do
    case {JSON.decode(code || ""), test && JSON.decode(test)} do
      {{:ok, _}, nil} -> :ok
      {{:ok, same}, {:ok, same}} -> :ok
      {{:ok, _}, _} -> {:error, "It isn't the JSON that was asked for."}
      _ -> {:error, "It isn't JSON."}
    end
  end

  def check(lab, code, test, _) when lab in ["elixir", "typescript"], do: ask_safely(lab, %{code: code, test: test})
  def check(_, _, _, _), do: :unready

  @hooks ~w(useState useEffect useRef useMemo useCallback useReducer useContext useId useLayoutEffect useTransition useDeferredValue useSyncExternalStore useActionState useOptimistic createContext memo forwardRef Fragment Suspense)

  @doc "Adds what's used from React and isn't imported."
  def mend(code) do
    imported = ~r/import[^;'"]*from\s*['"]react['"]/ |> Regex.scan(code) |> List.flatten() |> Enum.join(" ")

    missing =
      for name <- @hooks,
          code =~ ~r/(?<![.\w])#{name}\s*(?:\(|<[A-Z])|<#{name}[\s>]/,
          not (imported =~ ~r/\b#{name}\b/),
          not (code =~ ~r/(?:const|let|function|import|as)\s[^;=\n]*\b#{name}\b/),
          do: name

    if missing == [], do: code, else: "import { #{Enum.join(missing, ", ")} } from \"react\";\n" <> code
  end

  @doc "Whether two components show the same words and controls, however they look."
  def same(before, code), do: ask("react", %{before: before, code: code})

  # This lab has a sandbox of its own.
  defp ask(lab, said) do
    with true <- ready?(lab) || :unready, {:ok, node} <- File.read(Path.join(dir(lab), "ready")) do
      port =
        Host.open(node, [Path.join(dir(lab), "run.mjs")], input: "pipe", port: [{:line, 1_000_000}, cd: dir(lab)])

      Port.command(port, JSON.encode!(Map.put(said, :id, 1)) <> "\n")

      try do
        receive do
          {^port, {:data, {:eol, line}}} -> told(JSON.decode(line))
          {^port, {:exit_status, _}} -> :unready
        after
          40_000 -> {:error, "It took too long."}
        end
      after
        Host.close(port)
        flush(port)
      end
    else
      _ -> :unready
    end
  end

  # The same for these, which only differ in what runs them. What's said is found
  # by a word made up each time, so nothing that's printed can pass for it.
  defp ask_safely(lab, said) do
    if ready?(lab) do
      token = 12 |> :crypto.strong_rand_bytes() |> Base.encode16()
      {program, args, opts} = runs(lab, ready(lab))

      case sandboxed(program, args, [input: JSON.encode!(Map.put(said, :token, token)) <> "\n", cd: dir(lab)] ++ opts) do
        :slow -> {:error, "It never finished."}
        # It never started, which isn't what was wrong with the code.
        {_, status} when status in [64, 65, 69, 71, 126, 127] -> :unready
        {out, _} -> out |> String.split("\n" <> token) |> tl() |> List.first() |> then(&told(&1 && JSON.decode(line(&1))))
      end
    else
      :unready
    end
  end

  defp line(text), do: text |> String.split("\n") |> hd()

  defp runs("elixir", [root, elixir]) do
    # Started without the scripts that do this, as they'd need a shell.
    bin = Path.join(root, "erts-*/bin") |> Path.wildcard() |> hd()

    args =
      ~w(-noshell +hmax 60000000 -elixir_root #{elixir} -pa #{elixir}/elixir/ebin -s elixir start_cli -extra) ++
        [Path.join(dir("elixir"), "run.exs")]

    {Path.join(bin, "erlexec"), args,
     read: [root, elixir],
     run: for(p <- ~w(erlexec beam.smp erl_child_setup inet_gethost), do: Path.join(bin, p)),
     env: [{"ROOTDIR", root}, {"BINDIR", bin}, {"EMU", "beam"}, {"PROGNAME", "erl"}]}
  end

  defp runs(lab, [node]),
    do:
      {node, ["--max-old-space-size=800", Path.join(dir(lab), "run.mjs")],
       read: [node |> Path.dirname() |> Path.dirname()], run: [node]}

  defp ready(lab), do: dir(lab) |> Path.join("ready") |> File.read!() |> String.split("\n", trim: true)

  ## Rust

  # Two steps, each with no more than it needs: one that makes a program, and one that runs it.
  defp rust(code, test) do
    [rustc, linker, sdk] = ready("rust")
    work = "/private/tmp/whittle/lab-#{Base.encode16(:crypto.strong_rand_bytes(8))}"
    File.mkdir_p!(work)

    try do
      tested =
        if test in [nil, ""],
          do: "",
          else:
            "\n#[cfg(test)]\nmod whittle_tests {\n#[allow(unused_imports)]\nuse super::*;\n#[test]\nfn it_works() {\n#{test}\n}\n}\n"

      File.write!(Path.join(work, "code.rs"), code <> tested)
      args = ~w(--edition 2024 --test -A warnings -C debuginfo=0 -C linker=#{linker} -o it code.rs)
      tools = [Path.dirname(Path.dirname(rustc)), Path.dirname(Path.dirname(linker))]

      case sandboxed(rustc, args,
             cd: work,
             read: [work | tools],
             write: work,
             run: [rustc],
             run_in: tools,
             env: [{"SDKROOT", sdk}]
           ) do
        :slow ->
          {:error, "It took too long to compile."}

        {_, 0} ->
          ran(sandboxed(Path.join(work, "it"), ["--test-threads", "2"], cd: work, read: [work], run: [Path.join(work, "it")]))

        {out, _} ->
          uncompiled(out, code)
      end
    after
      File.rm_rf(work)
    end
  end

  defp ran(:slow), do: {:error, "It never finished."}

  defp ran({out, status}) do
    cond do
      status == 0 and out =~ ~r/^test result: ok\./m ->
        :ok

      why = Regex.run(~r/panicked at [^\n]*\n(.*?)(?:\nnote:|\n\n|\z)/s, out) ->
        {:error, "A test failed: " <> short(List.last(why))}

      true ->
        {:error, "It stopped before it finished."}
    end
  end

  defp uncompiled(out, code) do
    errors = Regex.scan(~r/^error(?:\[(E\d+)\])?: (.*?)\n(.*?)(?=\n\n|\z)/ms, out) |> Enum.reject(&(hd(&1) =~ "aborting due to"))

    own = fn name -> code =~ ~r/\b(?:mod|crate::)\s*#{name}\b/ end

    crate =
      Enum.find_value(errors, fn [all | _] ->
        with [_, name] <- Regex.run(~r/unresolved (?:import|module or unlinked crate) `(\w+)/, all),
             false <- own.(name),
             do: name,
             else: (_ -> nil)
      end)

    cond do
      crate && crate not in ~w(std core alloc crate super self) ->
        {:needs, crate}

      errors == [] ->
        :unready

      true ->
        {:error,
         "It doesn't compile: " <>
           (errors
            |> Enum.take(2)
            |> Enum.map_join(" ", fn [_, id, what, more] ->
              at = Regex.run(~r/code\.rs:(\d+)/, more)
              n = at && String.to_integer(List.last(at))
              lines = String.split(code, "\n")

              where =
                if n && n <= length(lines),
                  do: " On line #{n}: #{lines |> Enum.at(n - 1) |> String.trim() |> String.slice(0, 100)}.",
                  else: ""

              help = Regex.run(~r/= help: (.*)|help: (.*)/, more)
              "#{what}#{if id != "", do: " (#{id})"}.#{where}#{if help, do: " #{short(List.last(help))}"}"
            end))}
    end
  end

  defp short(text), do: text |> String.split() |> Enum.join(" ") |> String.slice(0, 300)

  ## SQL

  # Your tables, if you've said what they are, and any in the request.
  defp schema, do: with({:ok, text} <- File.read(schema_file()), do: text, else: (_ -> ""))
  defp schema_file, do: Path.join(Models.home(), "schema.sql")

  defp request_sql(text),
    do:
      Regex.scan(~r/create\s+(?:table|type|view)\b[^;]*(?:;|\z)/i, text || "")
      |> List.flatten()
      |> Enum.map_join("\n", &(String.trim_trailing(&1, ";") <> ";"))

  @doc "Keeps what your database's tables are, for trying queries with. Only that, and none of what's in them."
  def tables(sql) do
    case Regex.scan(~r/^\s*create\s+(?:or\s+replace\s+)?(?:unlogged\s+)?(?:table|type|view|schema|domain)\b[^;]*;/im, sql)
         |> List.flatten() do
      [] ->
        {:error, "There are no tables in that. Make one with: pg_dump --schema-only, or supabase db dump --local"}

      list ->
        File.mkdir_p!(Models.home())
        File.write!(schema_file(), Enum.map_join(list, "\n", &String.trim/1))
        {:ok, "Queries will be tried with #{length(list)} tables and types. Nothing in them was kept."}
    end
  end

  ## Sandbox

  # Runs something until it's done, or it's had long enough. `:read`, `:write`
  # and `:run` are all it's allowed.
  defp sandboxed(program, args, opts) do
    env =
      for {k, v} <- [{"PATH", "/usr/bin:/bin"}, {"LANG", "en_US.UTF-8"}, {"HOME", opts[:cd]} | opts[:env] || []], do: "#{k}=#{v}"

    port =
      Host.open("/usr/bin/env", ["-i"] ++ env ++ ["/usr/bin/sandbox-exec", "-p", profile(opts), program | args],
        input: if(opts[:input], do: "pipe", else: "none"),
        port: [:stderr_to_stdout, cd: opts[:cd]]
      )

    if opts[:input], do: Port.command(port, opts[:input])
    timer = Process.send_after(self(), {port, :slow}, @long)

    try do
      collect(port, [], 0)
    after
      Process.cancel_timer(timer)
      Host.close(port)
      flush(port)
    end
  end

  # Enough to say what's wrong. The last of it is what matters.
  defp collect(port, out, size) do
    receive do
      {^port, {:data, data}} when size < 2_000_000 -> collect(port, [out, data], size + byte_size(data))
      {^port, {:data, _}} -> :slow
      {^port, {:exit_status, status}} -> {out |> IO.iodata_to_binary() |> String.replace_invalid(), status}
      {^port, :slow} -> :slow
    end
  end

  defp profile(opts) do
    q = &JSON.encode!/1
    paths = fn list -> Enum.map_join(list, " ", &"(subpath #{q.(&1)})") end
    write = if w = opts[:write], do: "(subpath #{q.(w)})", else: ""

    """
    (version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (literal "/dev/null") #{write})
    (deny file-read-data (subpath #{q.(System.user_home!())}) (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders"))
    (allow file-read-data #{paths.([opts[:cd] | opts[:read] || []])})
    (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.pasteboard.1"))
    (deny appleevent-send)(deny process-exec)(allow process-exec #{Enum.map_join(opts[:run] || [], " ", &"(literal #{q.(&1)})")} #{paths.(opts[:run_in] || [])})
    """
  end

  defp flush(port) do
    receive do
      {^port, _} -> flush(port)
    after
      0 -> :ok
    end
  end

  defp told({:ok, %{"pass" => true}}), do: :ok
  defp told({:ok, %{"needs" => name}}) when is_binary(name), do: {:needs, name}
  defp told({:ok, %{"why" => why}}) when is_binary(why), do: {:error, why}
  defp told({:ok, %{"unready" => true}}), do: :unready
  # It was stopped, or stopped itself.
  defp told(nil), do: {:error, "It stopped before it finished."}
  defp told(_), do: :unready

  ## Setting up

  @doc "Installs what a lab needs. Nothing it installs is run while that's done."
  def setup(lab) when lab in @labs do
    File.mkdir_p!(dir(lab))
    from = Path.join([Models.priv(), "labs", lab])
    if File.dir?(from), do: for(f <- File.ls!(from), do: File.cp!(Path.join(from, f), Path.join(dir(lab), f)))
    File.rm(Path.join(dir(lab), "ready"))

    # Which ones, so they're the same later, wherever Whittle's started from.
    with {:ok, found} <- find(lab) do
      File.write!(Path.join(dir(lab), "ready"), found)
      {:ok, "The #{lab} lab is ready."}
    end
  rescue
    ErlangError -> {:error, "The #{lab} lab needs #{needs(lab)}. Install that first."}
  end

  def setup(lab), do: {:error, "There's no #{lab} lab. There's: #{Enum.join(@labs, ", ")}."}

  defp needs("elixir"), do: "Elixir"
  defp needs("rust"), do: "Rust"
  defp needs(_), do: "Node"

  defp find(lab) when lab in ["react", "sql", "typescript"] do
    with {:ok, node} <- got("node", ["-p", "process.execPath"]),
         {:ok, _} <- got("npm", ["ci", "--ignore-scripts", "--no-audit", "--no-fund"], cd: dir(lab)),
         do: {:ok, node}
  end

  # Where they really are, as the sandbox goes by that.
  defp find("elixir") do
    with {:ok, said} <-
           got("elixir", ["-e", "IO.puts(:code.root_dir()); IO.puts(Path.dirname(to_string(:code.lib_dir(:elixir))))"]),
         do: got("/usr/bin/readlink", ["-f" | said |> String.split("\n", trim: true) |> Enum.take(-2)])
  end

  defp find("rust") do
    with {:ok, sysroot} <- got("rustc", ["--print", "sysroot"]),
         {:ok, linker} <- got("/usr/bin/xcrun", ["-f", "clang"]),
         {:ok, sdk} <- got("/usr/bin/xcrun", ["--show-sdk-path"]),
         do: {:ok, Enum.join([Path.join(sysroot, "bin/rustc"), linker, sdk], "\n")}
  end

  defp got(program, args, opts \\ []) do
    case System.cmd(program, args, [stderr_to_stdout: true] ++ opts) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, _} -> {:error, "Couldn't set it up: #{String.slice(out, 0, 500)}"}
    end
  end

  def dir(lab), do: Path.join([Models.home(), "labs", lab])
end
