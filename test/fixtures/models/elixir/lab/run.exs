# The elixir model's lab. Whittle runs it in a sandbox, with no network and nothing of
# yours to read. It reads one line of JSON, {code, test, request, before, token}, and
# says how it went on a line of the token and then JSON: {ok, why}, or {ok: false, needs}.
%{"code" => code, "token" => token} = said = JSON.decode!(IO.read(:stdio, :line))
test = said["test"]
out = Process.group_leader()

say = fn pass, more ->
  IO.puts(out, "\n" <> token <> JSON.encode!(Map.put(more, :ok, pass)))
  System.halt(0)
end

short = fn text ->
  ~r/\e\[[\d;]*m/
  |> Regex.replace(text, "")
  |> String.split("\n")
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
  |> Enum.join(" ")
  |> String.slice(0, 400)
end

# What it prints isn't wanted, and what it asks for isn't there.
{:ok, quiet} = StringIO.open("")
Process.group_leader(self(), quiet)
# Nothing here should ever be logged to what's read back.
:logger.set_primary_config(:level, :none)

defmodule WhittleLab.Told do
  use GenServer
  def init(_), do: {:ok, nil}

  def handle_cast({:test_finished, %{state: {:failed, failed}} = test}, _) do
    failed
    |> then(&ExUnit.Formatter.format_test_failure(test, &1, 1, 80, fn _, text -> text end))
    |> then(&:persistent_term.put(:failed, &1))

    {:noreply, nil}
  end

  def handle_cast(_, s), do: {:noreply, s}
end

Application.ensure_all_started(:ex_unit)
ExUnit.start(autorun: false, formatters: [WhittleLab.Told], colors: [enabled: false])

# What isn't part of Elixir can't be tried here.
needs =
  case Regex.run(~r/Mix\.install\(\s*\[\s*\{?\s*:(\w+)/, code) do
    [_, name] -> name
    nil -> nil
  end

if needs, do: say.(false, %{needs: needs})

lost = fn text ->
  case Regex.run(
         ~r/module ([A-Z][\w.]*) is not (?:loaded|available)|\(module ([A-Z][\w.]*) is not available\)|module ([A-Z][\w.]*) is not available/,
         text
       ) do
    [_ | names] -> Enum.find(names, &(&1 != ""))
    nil -> nil
  end
end

{result, said} =
  Code.with_diagnostics(fn ->
    try do
      {:ok, Code.compile_string(code, "code.ex")}
    rescue
      e -> {:error, Exception.message(e)}
    catch
      kind, what -> {:error, "#{kind} #{inspect(what)}"}
    end
  end)

at = fn d ->
  line =
    case d.position do
      {line, _} -> line
      line -> line
    end

  shown = is_integer(line) and line > 0 and code |> String.split("\n") |> Enum.at(line - 1)
  short.(d.message) <> if(shown, do: " On line #{line}: #{String.trim(shown) |> String.slice(0, 100)}", else: "")
end

case result do
  {:error, why} ->
    errors = Enum.filter(said, &(&1.severity == :error))
    text = Enum.map_join(errors, " ", & &1.message) <> why
    if name = lost.(text), do: say.(false, %{needs: name})

    say.(false, %{
      why: "It doesn't compile: " <> if(errors == [], do: short.(why), else: Enum.map_join(Enum.take(errors, 2), " ", at))
    })

  {:ok, _} ->
    :ok
end

# Compiles, but would fail as soon as it's used.
case Enum.find(said, &(&1.message =~ ~r/is undefined or private|is undefined \(module/)) do
  nil -> :ok
  d -> if name = lost.(d.message), do: say.(false, %{needs: name}), else: say.(false, %{why: at.(d)})
end

unless test in [nil, ""] do
  try do
    Code.eval_string("import ExUnit.Assertions\n" <> test)
  rescue
    e in ExUnit.AssertionError ->
      say.(false, %{why: "A test failed: " <> short.(Exception.message(e))})

    e ->
      say.(false, %{why: "It stopped with: #{inspect(e.__struct__)} #{short.(Exception.message(e))}"})
  catch
    kind, what -> say.(false, %{why: "It stopped with: #{kind} #{short.(inspect(what))}"})
  end
end

# Any tests it came with.
case ExUnit.run() do
  %{failures: 0} -> say.(true, %{})
  _ -> say.(false, %{why: "Its own test failed: " <> short.(:persistent_term.get(:failed, ""))})
end
