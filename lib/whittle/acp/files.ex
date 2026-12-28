defmodule Whittle.ACP.Files do
  @moduledoc """
  What the large model's file tools would do, worked out before anything's
  asked or done: `read_file`, `write_file`, `edit_file` (one edit or several),
  `list_files`, `search` and `skill`. Each is a plan for `Whittle.ACP.Tools`
  to show, ask about and carry out through the app. Paths are checked by
  `Whittle.ACP.Folders`; a skill's files only against its own folder.

  Files are read and written with the app's `fs`, or, where it lends none but
  lends a terminal, through that terminal, with a program and its arguments
  Whittle builds (`read_argv/1`, `write_argv/2`): the path and the content go
  as arguments of their own, never into the script, so nothing the model gives
  is run. The terminal is a PTY, which changes line endings and drops escape
  sequences, so a file's read as base64. Up to 512 KB each way.
  """
  alias Whittle.ACP.{Folders, Tools}
  alias Whittle.Coordinator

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
    with {:ok, path} <- path(args, t),
         :ok <- fits(t, content) do
      old = if "read_file" in t.builtin, do: with({:ok, %{"content" => c}} <- Tools.read(t, path), do: c, else: (_ -> nil))
      write(path, old, content, "Write #{path}", "write_file", content)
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
            {:ok, ^old} ->
              {:error,
               "That edit changes nothing: new_text gives #{path} back as it is. Read it again if you're unsure what's there, and give new_text with the change in it."}

            {:ok, new} ->
              written = Enum.map_join(edits, "\n", &elem(&1, 1))
              with :ok <- fits(t, new), do: write(path, old, new, "Edit #{path}", "edit_file", written)

            error ->
              error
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
             do: {:skill, path, if(file == "SKILL.md", do: skill.dir)},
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

  # What the model wrote is checked for keys, and the person and the model are
  # told of any. It's a warning: what's written stays as the model wrote it.
  defp write(path, old, new, title, tool, written) do
    diff = [%{type: "diff", path: path, oldText: old, newText: new}]
    warning = with {:warn, why} <- Coordinator.check(written, :secrets), do: warning(why), else: (_ -> nil)
    shown = if warning, do: [%{type: "content", content: %{type: "text", text: warning}} | diff], else: diff

    {:ok,
     %{
       do: {:write, path, new},
       title: title,
       kind: "edit",
       locations: [%{path: path}],
       ask: tool,
       content: shown,
       warning: warning
     }}
  end

  defp warning(why), do: "Warning: #{why} Make sure it's meant to be in this file, as a file can end up shared or committed."

  defp path(args, t) do
    case args["path"] do
      path when is_binary(path) -> Folders.check(path, t.roots, resolve: Folders.through(t))
      _ -> {:error, "Give the full path."}
    end
  end

  ## Files through the app's terminal, when it lends no fs

  @most 512 * 1024
  # Each piece of what's written, as one argument: Linux takes at most 128 KB in one.
  @piece 64 * 1024

  @doc """
  What reads `path`: a check it's a file, then its first 512 KB and a byte more,
  as base64, which the terminal can't change. The path is an argument, `$1`.
  """
  def read_argv(path) do
    script =
      ~S'[ -f "$1" ] || { echo "No file at $1." >&2; exit 1; }; exec < "$1" || exit 1; /usr/bin/head -c "$2" | /usr/bin/base64'

    ["/bin/sh", "-c", script, "sh", path, Integer.to_string(@most + 1)]
  end

  @doc """
  What writes `content` to `path`, making its folder if it isn't there:
  `printf %s` prints each argument after the path exactly as it is, as `%s`
  reads nothing in it. The content goes in pieces of at most 64 KB, split
  between characters, as arguments of their own.
  """
  def write_argv(path, content) do
    script = ~S'f=$1; shift; d=${f%/*}; /bin/mkdir -p -- "${d:-/}" && printf %s "$@" > "$f"'
    ["/bin/sh", "-c", script, "sh", path | pieces(content)]
  end

  defp pieces(""), do: []
  defp pieces(text) when byte_size(text) <= @piece, do: [text]

  defp pieces(text) do
    at = between(text, @piece)
    <<piece::binary-size(^at), rest::binary>> = text
    [piece | pieces(rest)]
  end

  # Back to the start of a character: not a UTF-8 continuation byte.
  defp between(text, at) do
    if Bitwise.band(:binary.at(text, at), 0xC0) == 0x80, do: between(text, at - 1), else: at
  end

  @doc "Whether `content` can be written: anything with the app's fs, but through its terminal, 512 KB at most and no NUL."
  def fits(t, content) do
    cond do
      Tools.fs_write?(t) ->
        :ok

      byte_size(content) > @most ->
        {:error,
         "That's #{div(byte_size(content), 1024)} KB. The app lends no file writing, so Whittle writes through its terminal, at most 512 KB at a time. Split it into smaller files."}

      String.contains?(content, <<0>>) ->
        {:error, "The content has a NUL character, which can't be written through the app's terminal."}

      true ->
        :ok
    end
  end

  @doc "Reads a file through the app's terminal, as `fs/read_text_file` would give it: `{:ok, %{\"content\" => text}}` or `{:error, why}`."
  def read_through(t, path, at \\ %{}) do
    case Tools.exec(t, read_argv(path), 1_000_000) do
      {:ok, %{"exitCode" => 0}, out, false} ->
        case Base.decode64(String.replace(out, ~r/\s+/, "")) do
          {:ok, bytes} when byte_size(bytes) > @most ->
            {:error, "it's over 512 KB, too big to read whole through the app's terminal. Use search for the part you need."}

          {:ok, bytes} ->
            if String.valid?(bytes) and not String.contains?(bytes, <<0>>),
              do: {:ok, %{"content" => lines(bytes, at)}},
              else: {:error, "it looks binary, not text."}

          :error ->
            {:error, "the app's terminal didn't give back the file."}
        end

      {:ok, :timeout, _, _} ->
        {:error, "it took too long."}

      {:ok, _, _, true} ->
        {:error, "it's too big to read whole through the app's terminal."}

      {:ok, _, out, _} ->
        {:error, if(String.trim(out) == "", do: "it failed.", else: String.slice(String.trim(out), 0, 500))}

      {:error, why} ->
        {:error, why}
    end
  end

  # Some of its lines, as fs/read_text_file gives them: from `line` (from 1), `limit` of them.
  @doc "The lines of `text` that `at` picks, with its `line` and `limit`."
  def lines(text, at) when map_size(at) == 0, do: text

  def lines(text, at) do
    all = String.split(text, ~r/(?<=\n)/)
    from = Enum.drop(all, (at[:line] || 1) - 1)
    Enum.join(if(at[:limit], do: Enum.take(from, at[:limit]), else: from))
  end

  @doc "Writes a file through the app's terminal: `{:ok, %{}}` or `{:error, why}`."
  def write_through(t, path, content) do
    with :ok <- fits(t, content) do
      case Tools.exec(t, write_argv(path, content), 10_000) do
        {:ok, %{"exitCode" => 0}, _, _} -> {:ok, %{}}
        {:ok, :timeout, _, _} -> {:error, "it took too long."}
        {:ok, _, out, _} -> {:error, if(String.trim(out) == "", do: "it failed.", else: String.slice(String.trim(out), 0, 500))}
        {:error, why} -> {:error, why}
      end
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
