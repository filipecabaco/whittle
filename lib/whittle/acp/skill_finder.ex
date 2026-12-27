defmodule Whittle.ACP.SkillFinder do
  @moduledoc """
  Finds the skills an ACP session can use through the app, as Whittle can't
  see the session's folders, or the home folder, itself. One listing of the
  `SKILL.md` files, a program and its arguments that Whittle builds, runs in
  the app's terminal, then each one's frontmatter is read with
  `fs/read_text_file`, or through the terminal too when the app doesn't lend
  that, a hundred at a time. All of it only reads, so none is asked about.
  Without a terminal, there are none. Which wins, and in what order, is
  `Whittle.Skills.pick/1`.

  The skills of Claude Code's plugins are found too, for the plugins that are
  on, named as Claude Code names them: `PLUGIN:SKILL`. Which are on is a key in
  Claude Code's settings, which may hold secrets too, so `plutil` is asked for
  that one key, and the rest is never read.
  """
  alias Whittle.{ACP.Files, ACP.Tools, Skills}

  # How much of each SKILL.md is read: its frontmatter is at the top.
  @lines 200
  @chars 8000
  # How many are read by one command: what it says has to fit in what a terminal keeps.
  @at_once 100

  @doc "Whether the app lends what finding them needs: its terminal."
  def can?(caps), do: match?(%{"terminal" => true}, caps)

  @doc """
  The skills for a session working in `folders`, with `home` looked in after
  them and the plugins last, asking the app through `main`, which lends `caps`,
  as `%{name, description, dir}`.
  """
  def find(main, caps, cwd, folders, home) do
    roots = Enum.uniq(folders ++ [home])
    t = %{main: main, cwd: cwd}
    plugins = plugins(t, folders, home)
    places = dirs(roots) ++ Enum.map(plugins, &elem(&1, 1))
    [program | args] = list(places, Files.rg())

    case Tools.terminal(t, program, args, nil) do
      # A place that isn't there is an error, which the others found don't mind.
      {:ok, %{} = _ended, output, _} ->
        places
        |> in_order(output)
        |> read(t, get_in(caps, ["fs", "readTextFile"]) == true)
        |> Enum.map(fn {file, text} -> {file, String.slice(text, 0, @chars), plugin(file, plugins)} end)
        |> Skills.pick()

      _ ->
        []
    end
  end

  @doc "Where skills are kept under each root, in order."
  def dirs(roots), do: for(root <- roots, place <- Skills.places(), do: Path.join(root, place))

  @doc "Each `*/SKILL.md` in `dirs`, links followed, with ripgrep, or find without it."
  def list(dirs, nil),
    do: ["/usr/bin/find", "-L"] ++ dirs ++ ["-mindepth", "2", "-maxdepth", "2", "-type", "f", "-name", "SKILL.md"]

  def list(dirs, rg),
    do:
      [rg, "--files", "--hidden", "--follow", "--no-ignore", "--max-depth", "2", "--color", "never", "--glob", "SKILL.md", "--"] ++
        dirs

  @doc "The SKILL.md files listed, in the order they're looked at: by root, then place, then folder name."
  def ordered(roots, output), do: roots |> dirs() |> in_order(output)

  defp in_order(dirs, output) do
    lines = String.split(output, ~r/\r?\n/, trim: true)

    for dir <- dirs,
        name <- lines |> Enum.flat_map(&skill_in(&1, dir)) |> Enum.uniq() |> Enum.sort(),
        do: Path.join([dir, name, "SKILL.md"])
  end

  defp skill_in(line, dir) do
    with true <- String.starts_with?(line, dir <> "/"),
         [name, "SKILL.md"] when name not in [".", ".."] <-
           String.split(binary_part(line, byte_size(dir) + 1, byte_size(line) - byte_size(dir) - 1), "/") do
      [name]
    else
      _ -> []
    end
  end

  # Which plugin a skill is from, if it's from one.
  defp plugin(file, plugins) do
    dir = file |> Path.dirname() |> Path.dirname()
    Enum.find_value(plugins, fn {name, at} -> if at == dir, do: name end)
  end

  # Each file with its start, leaving out those that can't be read.
  defp read(files, t, true) do
    for file <- files,
        {:ok, %{"content" => text}} when is_binary(text) <-
          [Tools.client(t, "fs/read_text_file", %{path: file, limit: @lines})],
        do: {file, text}
  end

  defp read(files, t, false) do
    files
    |> Enum.chunk_every(@at_once)
    |> Enum.flat_map(fn some ->
      # It names each file only when there's more than one.
      case Tools.terminal(t, "/usr/bin/head", ["-c", to_string(@chars), "--"] ++ some ++ ["/dev/null"], nil) do
        {:ok, %{} = _ended, output, _} -> starts(some, output)
        _ -> []
      end
    end)
  end

  @doc "The start of each of `files` in what `head` says of them, in the order they were given to it."
  def starts(files, output) do
    {found, _} =
      Enum.reduce(files, {[], output}, fn file, {found, left} ->
        case String.split(left, "==> #{file} <==\n", parts: 2) do
          [_, text] -> {[{file, text} | found], text}
          _ -> {found, left}
        end
      end)

    # Each runs on to the end, so it's cut where the next one starts.
    found
    |> Enum.map_reduce("==> /dev/null <==", fn {file, text}, next ->
      {{file, text |> String.split("\n" <> next, parts: 2) |> hd()}, "==> #{file} <==\n"}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  ## Claude Code's plugins

  # The plugins that are on, and where each keeps its skills: `{name, dir}`, by name.
  defp plugins(t, folders, home) do
    claude = Path.join(home, ".claude")

    case key(t, Path.join(claude, "plugins/installed_plugins.json"), "plugins") do
      installed when map_size(installed) > 0 ->
        # As Claude Code has it: a project's settings win over the home folder's, and its local ones over those.
        settings =
          [Path.join(claude, "settings.json")] ++
            for(f <- folders, file <- ["settings.json", "settings.local.json"], do: Path.join([f, ".claude", file]))

        on = settings |> Enum.uniq() |> Enum.map(&key(t, &1, "enabledPlugins")) |> Enum.reduce(%{}, &Map.merge(&2, &1))
        installed(installed, on, folders, Path.join(claude, "plugins"))

      _ ->
        []
    end
  end

  @doc """
  The plugins of `installed`, as Claude Code's `installed_plugins.json` has
  them, that are `on` and meant for `folders`, as `{name, where its skills
  are}`. Only those kept under `root`, where Claude Code puts them.
  """
  def installed(installed, on, folders, root) do
    for {id, [_ | _] = copies} <- Enum.sort(installed),
        on[id] == true,
        %{"installPath" => path} <- [Enum.find(copies, &(is_map(&1) and theirs?(&1, folders)))],
        is_binary(path) and String.starts_with?(path, root <> "/") and ".." not in Path.split(path),
        do: {id |> String.split("@") |> hd(), Path.join(path, "skills")}
  end

  defp theirs?(%{"scope" => scope} = copy, folders) when scope in ["project", "local"], do: copy["projectPath"] in folders
  defp theirs?(_, _), do: true

  # One key of a JSON file, and nothing else in it. `%{}` when there's no such file or key.
  defp key(t, file, key) do
    with {:ok, %{"exitCode" => 0}, output, _} <-
           Tools.terminal(t, "/usr/bin/plutil", ["-extract", key, "json", "-o", "-", "--", file], nil),
         {:ok, %{} = found} <- JSON.decode(output) do
      found
    else
      _ -> %{}
    end
  end
end
