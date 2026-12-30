defmodule Whittle.Large.Update do
  @moduledoc """
  `whittle engine update`: moves the large models here to the splash and
  llama.cpp this Whittle pins (`Whittle.Large.Splash`, `Whittle.Large.LlamaCpp`).

  A new Whittle may pin a newer one, but a model goes on running on the one it
  was installed with, as `engines.json` says. This downloads what's missing,
  checked as ever, and changes only that. The version it was on stays, so
  there's a way back, until nothing runs on it and `whittle engine update` is
  asked again: then it offers to delete it.

  Only models on a runtime Whittle downloaded are moved. One you gave another
  `runtime` is left as it is.
  """
  alias Whittle.{Engine, Large, Models, Teacher}
  alias Whittle.Large.{LlamaCpp, Recipe, Splash}

  @doc """
  Updates, or cleans up when there's nothing to update: `{:ok, said}` or
  `{:error, why}`. Options as for `Whittle.Large.install/2`: `:yes`, `:ask`, and
  for tests `:fetch`, `:splash` and `:llama_cpp`, and `:commands`, what `ps` says is running.
  """
  def run(opts \\ []) do
    pins = pins(opts)

    case {moves(pins), left(pins)} do
      {[], []} ->
        {:ok, "Nothing to update. This Whittle runs large models on #{named(pins)}. A newer one comes with a newer Whittle."}

      {[], old} ->
        clean(old, opts)

      {moves, _} ->
        move(moves, pins, opts)
    end
  end

  @doc "A line for `whittle engine` when a model isn't on the version this Whittle has, or nil."
  def due(opts \\ []) do
    pins = pins(opts)

    case moves(pins) do
      [] -> nil
      moves -> "#{names(moves)} can move to #{named(needed(moves, pins))}: whittle engine update"
    end
  end

  defp pins(opts), do: [{Splash, opts[:splash] || Splash.pin()}, {LlamaCpp, opts[:llama_cpp] || LlamaCpp.pin()}]

  defp named(pins), do: Enum.map_join(pins, " and ", fn {module, pin} -> module.named(pin) end)

  # The large models on a version Whittle downloaded that isn't the one pinned: `{name, module, new runtime}`.
  defp moves(pins) do
    for {name, e} <- Enum.sort(Teacher.all()),
        {module, pin} <- pins,
        dir = folder(e, module),
        dir != nil and Path.dirname(dir) == Path.dirname(module.dir(pin)) and dir != module.dir(pin),
        do: {name, module, if(module == Splash, do: Splash.dir(pin), else: LlamaCpp.server(pin))}
  end

  # The version's folder that runs it.
  defp folder(%{"kind" => "splash", "runtime" => dir}, Splash), do: dir
  defp folder(%{"kind" => "llama.cpp", "runtime" => server}, LlamaCpp), do: Path.dirname(server)
  defp folder(_, _), do: nil

  defp needed(moves, pins), do: Enum.filter(pins, fn {module, _} -> Enum.any?(moves, &(elem(&1, 1) == module)) end)
  defp names(moves), do: Enum.map_join(moves, ", ", &elem(&1, 0))

  defp move(moves, pins, opts) do
    needed = needed(moves, pins)
    missing = Enum.reject(needed, fn {module, pin} -> module.installed?(pin) end)

    question =
      "#{names(moves)} will run on #{named(needed)}." <>
        if(missing == [],
          do: " It's here already, so nothing is downloaded.",
          else:
            " This downloads #{Enum.map_join(missing, " and ", fn {m, pin} -> "#{m.named(pin)} (#{Recipe.size(pin.size)})" end)} from GitHub."
        ) <> " No model is downloaded again. Go ahead? [y/N] "

    with :ok <- agree(question, opts, "Nothing was changed."), :ok <- install(missing, opts[:fetch] || (&Large.fetch/2)) do
      # Read again, as it may have changed while that was downloaded.
      stored = Engine.stored()

      large =
        Enum.reduce(moves, stored["large"] || %{}, fn {name, _, runtime}, large ->
          if is_map_key(large, name), do: put_in(large, [name, "runtime"], runtime), else: large
        end)

      Engine.store(Map.put(stored, "large", large))

      {:ok,
       "#{names(moves)} now on #{named(needed)}. One that's running moves when it's next wanted and nobody's using it. " <>
         "The version before is still here: once you're happy with this one, whittle engine update deletes it."}
    end
  end

  defp install(missing, fetch) do
    Enum.reduce_while(missing, :ok, fn {module, pin}, :ok ->
      IO.puts(:stderr, "Downloading #{module.named(pin)}")

      case module.install(fetch, pin) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # Versions Whittle downloaded that nothing here runs on, and that aren't the ones pinned.
  defp left(pins) do
    used = for {_, e} <- Teacher.all(), {module, _} <- pins, dir = folder(e, module), do: dir

    for {module, pin} <- pins,
        root = Path.dirname(module.dir(pin)),
        version <- ls(root),
        version =~ if(module == Splash, do: ~r/\A\d+(\.\d+)*\z/, else: ~r/\Ab\d+\z/),
        dir = Path.join(root, version),
        dir != module.dir(pin) and dir not in used and match?({:ok, %{type: :directory}}, File.lstat(dir)),
        do: dir
  end

  defp ls(dir) do
    case File.ls(dir) do
      {:ok, names} -> Enum.sort(names)
      _ -> []
    end
  end

  defp clean(old, opts) do
    said = Enum.map_join(old, " and ", &(&1 |> Path.relative_to(Models.home()) |> String.replace("/", " ")))
    commands = opts[:commands] || (&commands/0)

    with :ok <-
           agree(
             "Everything is up to date. This deletes #{said}, which no model here runs on. Go ahead? [y/N] ",
             opts,
             "Nothing was deleted."
           ),
         running = commands.(),
         nil <- Enum.find(old, &String.contains?(running, &1 <> "/")) do
      Enum.each(old, &File.rm_rf!/1)
      {:ok, "Deleted #{said}."}
    else
      dir when is_binary(dir) ->
        {:error, "A model is still running from #{dir}, so nothing was deleted. Stop it first with: whittle engine stop"}

      error ->
        error
    end
  end

  defp agree(question, opts, no) do
    cond do
      opts[:yes] -> :ok
      ask = opts[:ask] -> if ask.(question), do: :ok, else: {:error, no}
      true -> Large.agree(question, "whittle engine update --yes", opts)
    end
  end

  defp commands do
    {out, _} = System.cmd("/bin/ps", ["-axww", "-o", "command="])
    out
  end
end
