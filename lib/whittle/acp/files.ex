defmodule Whittle.ACP.Files do
  @moduledoc """
  What the large model's file tools would do, worked out before anything's
  asked or done: `read_file`, `write_file`, `edit_file` (one edit or several),
  `list_files`, `search` and `skill`. Each is a plan for `Whittle.ACP.Tools`
  to show, ask about and carry out through the app. Paths are checked by
  `Whittle.ACP.Folders`; a skill's files only against its own folder.
  """
  alias Whittle.ACP.{Folders, Tools}

  # Lines of a listing or a search the model's given.
  @lines 500

  def plan("read_file", args, t) do
    with {:ok, path} <- path(args, t) do
      line = if is_integer(args["line"]) and args["line"] > 0, do: args["line"]
      limit = if is_integer(args["limit"]) and args["limit"] > 0, do: args["limit"]
      at = Map.reject(%{path: path, line: line, limit: limit}, fn {_, v} -> v == nil end)
      {:ok, %{do: {:read, at}, title: "Read #{path}", kind: "read", locations: [%{path: path, line: line}], ask: false}}
    end
  end

  def plan("write_file", %{"content" => content} = args, t) when is_binary(content) do
    with {:ok, path} <- path(args, t) do
      old = if "read_file" in t.builtin, do: with({:ok, %{"content" => c}} <- Tools.read(t, path), do: c, else: (_ -> nil))
      write(path, old, content, "Write #{path}", "write_file")
    end
  end

  # One read, each edit in turn, one write, and one question with the whole change.
  def plan("edit_file", args, t) do
    with {:ok, edits} <- edits(args),
         {:ok, path} <- path(args, t) do
      case Tools.read(t, path) do
        {:ok, %{"content" => old}} when is_binary(old) ->
          edits
          |> Enum.with_index(1)
          |> Enum.reduce_while({:ok, old}, fn {{from, to}, n}, {:ok, text} ->
            which = if length(edits) > 1, do: "Edit #{n}'s old_text", else: "old_text"

            case String.split(text, from) do
              [before, rest] -> {:cont, {:ok, before <> to <> rest}}
              [_] -> {:halt, {:error, "#{which} isn't in #{path}. Read it again, and give the text exactly as it is."}}
              _ -> {:halt, {:error, "#{which} is in #{path} more than once. Give more of it, so it's there once."}}
            end
          end)
          |> case do
            {:ok, new} -> write(path, old, new, "Edit #{path}", "edit_file")
            error -> error
          end

        {:error, why} ->
          {:error, "Couldn't read #{path}: #{why}"}

        _ ->
          {:error, "Couldn't read #{path}."}
      end
    end
  end

  def plan("list_files", args, t) do
    pattern = if is_binary(args["pattern"]) and args["pattern"] != "", do: args["pattern"]

    with {:ok, path} <- path(Map.put_new(args, "path", t.cwd), t) do
      {:ok,
       %{
         do: {:exec, list(path, pattern, rg()), &listed(&1, &2, "No files.")},
         title: "List #{path}#{if pattern, do: " (#{pattern})", else: ""}",
         kind: "search",
         locations: [%{path: path}],
         ask: false
       }}
    end
  end

  def plan("search", %{"pattern" => pattern} = args, t) when is_binary(pattern) and pattern != "" do
    glob = if is_binary(args["glob"]) and args["glob"] != "", do: args["glob"]

    with {:ok, path} <- path(Map.put_new(args, "path", t.cwd), t) do
      {:ok,
       %{
         do: {:exec, search(pattern, path, glob, rg()), &listed(&1, &2, "No matches.")},
         title: "Search #{path} for #{String.slice(pattern, 0, 100)}",
         kind: "search",
         locations: [%{path: path}],
         ask: false
       }}
    end
  end

  # Only the skill's own folder, though it's outside the session's: a path in
  # it, without `..`, and not through a link out of it.
  def plan("skill", %{"name" => name} = args, t) when is_binary(name) do
    file = if is_binary(args["file"]) and args["file"] != "", do: args["file"], else: "SKILL.md"

    case Enum.find(t.skills, &(&1.name == name)) do
      nil ->
        {:error, "There's no skill called #{String.slice(name, 0, 60)}. #{close(name, t.skills)}"}

      skill ->
        with :ok <- relative(file),
             {:ok, path} <- Folders.check(Path.join(skill.dir, file), Folders.roots([skill.dir]), resolve: Folders.through(t)) do
          {:ok,
           %{
             do: {:skill, path},
             title: "Skill #{name}#{if file != "SKILL.md", do: ": #{file}", else: ""}",
             kind: "read",
             locations: [%{path: path}],
             ask: false
           }}
        end
    end
  end

  def plan(name, _, _),
    do: {:error, "#{name} is missing something it needs: #{Enum.join(Whittle.ACP.Tools.Told.needs(name), ", ")}."}

  defp relative(file) do
    cond do
      Path.type(file) != :relative ->
        {:error, "file is a path in the skill's folder, such as references/more.md, not a full path."}

      ".." in Path.split(file) ->
        {:error, "file can't go up out of the skill's folder with .."}

      true ->
        :ok
    end
  end

  # The names nearest the one asked for, or, with none near, some of them.
  defp close(_, []), do: "There are none here."

  defp close(name, skills) do
    asked = String.downcase(name)

    near =
      for s <- skills,
          lower = String.downcase(s.name),
          score = String.jaro_distance(asked, lower),
          score >= 0.75 or String.contains?(lower, asked) or String.contains?(asked, lower),
          do: {score, s.name}

    case near do
      [] -> "Skills here include: #{skills |> Enum.take(20) |> Enum.map_join(", ", & &1.name)}."
      near -> "Did you mean: #{near |> Enum.sort(:desc) |> Enum.take(5) |> Enum.map_join(", ", &elem(&1, 1))}?"
    end
  end

  defp edits(%{"edits" => [_ | _] = edits}) do
    if Enum.all?(edits, &match?(%{"old_text" => o, "new_text" => n} when is_binary(o) and o != "" and is_binary(n), &1)),
      do: {:ok, Enum.map(edits, &{&1["old_text"], &1["new_text"]})},
      else: {:error, "Each edit needs old_text, which isn't empty, and new_text."}
  end

  defp edits(%{"old_text" => o, "new_text" => n}) when is_binary(o) and o != "" and is_binary(n), do: {:ok, [{o, n}]}
  defp edits(_), do: {:error, "Give old_text and new_text, or edits: a list of them."}

  defp write(path, old, new, title, tool) do
    diff = [%{type: "diff", path: path, oldText: old, newText: new}]
    {:ok, %{do: {:write, path, new}, title: title, kind: "edit", locations: [%{path: path}], ask: tool, content: diff}}
  end

  defp path(args, t) do
    case args["path"] do
      path when is_binary(path) -> Folders.check(path, t.roots, resolve: Folders.through(t))
      _ -> {:error, "Give the full path."}
    end
  end

  ## What's run, in the app's terminal

  @doc "Where ripgrep is, if it's here."
  def rg, do: System.find_executable("rg") || Enum.find(["/opt/homebrew/bin/rg", "/usr/local/bin/rg"], &File.exists?/1)

  @doc "The files under `path`, with ripgrep, or find without it. Hidden ones are left out."
  def list(path, pattern, nil) do
    named = if pattern, do: ["-name", pattern], else: []
    ["/usr/bin/find", path, "-type", "f", "-not", "-path", "*/.*"] ++ named
  end

  def list(path, pattern, rg) do
    glob = if pattern, do: ["--glob", pattern], else: []
    [rg, "--files", "--color", "never"] ++ glob ++ ["--", path]
  end

  @doc "Lines matching `pattern` under `path`, with ripgrep, or grep without it."
  def search(pattern, path, glob, nil) do
    only = if glob, do: ["--include=#{glob}"], else: []
    ["/usr/bin/grep", "-rnIE", "--exclude-dir=.*"] ++ only ++ ["-e", pattern, "--", path]
  end

  def search(pattern, path, glob, rg) do
    only = if glob, do: ["--glob", glob], else: []
    [rg, "-n", "--color", "never", "--max-columns", "300"] ++ only ++ ["-e", pattern, "--", path]
  end

  # grep and rg say 1 for nothing found.
  defp listed(code, out, none) when code in [0, 1] do
    lines = String.split(out, "\n", trim: true)

    case Enum.split(lines, @lines) do
      {[], _} -> {"completed", none}
      {shown, []} -> {"completed", Enum.join(shown, "\n")}
      {shown, rest} -> {"completed", Enum.join(shown, "\n") <> "\n[and #{length(rest)} more lines]"}
    end
  end

  defp listed(code, out, _), do: {"failed", String.trim(out) <> "\n[exit code #{code}]"}
end
