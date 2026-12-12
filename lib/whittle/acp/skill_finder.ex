defmodule Whittle.ACP.SkillFinder do
  @moduledoc """
  Finds the skills an ACP session can use through the app, as Whittle can't
  see the session's folders, or the home folder, itself. One listing of the
  `SKILL.md` files, a program and its arguments that Whittle builds, runs in
  the app's terminal, then each one's frontmatter is read with
  `fs/read_text_file`. Both only read, so neither is asked about. Without a
  terminal and `fs`, there are none. Which wins, and in what order, is
  `Whittle.Skills.pick/1`.
  """
  alias Whittle.{ACP.Files, ACP.Tools, Skills}

  # The SKILL.md files read, at most, and how much of each.
  @most 100
  @lines 200
  @chars 8000

  @doc "Whether the app lends what finding them needs: its terminal, and reading files."
  def can?(caps), do: match?(%{"terminal" => true, "fs" => %{"readTextFile" => true}}, caps)

  @doc """
  The skills for a session working in `folders`, with `home` looked in last,
  asking the app through `main`, as `%{name, description, dir}`.
  """
  def find(main, cwd, folders, home) do
    roots = Enum.uniq(folders ++ [home])
    t = %{main: main, cwd: cwd}
    [program | args] = list(dirs(roots), Files.rg())

    case Tools.terminal(t, program, args, nil) do
      # A place that isn't there is an error, which the others found don't mind.
      {:ok, %{} = _ended, output, _} ->
        roots
        |> ordered(output)
        |> Enum.take(@most)
        |> Enum.flat_map(&read(t, &1))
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
  def ordered(roots, output) do
    lines = String.split(output, ~r/\r?\n/, trim: true)

    for dir <- dirs(roots),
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

  defp read(t, file) do
    case Tools.client(t, "fs/read_text_file", %{path: file, limit: @lines}) do
      {:ok, %{"content" => text}} when is_binary(text) -> [{file, String.slice(text, 0, @chars)}]
      _ -> []
    end
  end
end
