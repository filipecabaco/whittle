defmodule Whittle.ACP.Folders do
  @moduledoc """
  Where the large model may read and write in an ACP session: the session's
  folder and the app's `additionalDirectories`. A path is taken as it really
  is, with `..` and links followed, and must be inside one of them. Hidden
  folders inside them, such as `.git`, and `~/Library` are off limits.

  Packed, Whittle sees only a few folders itself (Ampoule's mounts), and any
  other path is not there to it: `:enoent`. Where it can't see a path, it's
  resolved through the app instead: one `realpath`, run in the app's terminal,
  which only reads, kept for the session. With no terminal, the path is only
  checked as it's written: absolute, without `..`, inside the folders and no
  hidden folder on the way. Links in it can't be followed then. Either way,
  whether its last part is a folder can't be told, so it's taken as a file.
  """
  alias Whittle.{ACP.Tools, Models}

  @realpath "/bin/realpath"
  # Paths kept per session, at most.
  @known 2000

  @doc "The folders, as they really are, as far as Whittle can see."
  def roots(folders), do: folders |> Enum.map(&real/1) |> Enum.uniq()

  @doc """
  The path as it really is, if the model may use it: `{:ok, path}` or
  `{:error, why}`. Options: `:resolve`, from `through/1`, for paths Whittle
  can't see; `:stat`, how it looks at a path itself (`File.lstat/1`); and
  `:whole`, whether it sees every path, so one it can't is one that isn't
  there (`whole_view?/0`).
  """
  def check(path, roots, opts \\ []) do
    o = %{
      stat: opts[:stat] || (&File.lstat/1),
      whole: Keyword.get_lazy(opts, :whole, &whole_view?/0),
      resolve: opts[:resolve]
    }

    with true <- is_binary(path) and Path.type(path) == :absolute and not (path =~ ~r/[\p{Cc}\p{Cf}]/u),
         {:ok, real, dir?} <- seen(path, o),
         roots = for(r <- roots, is_binary(r), {:ok, r, _} <- [seen(r, o)], do: r),
         root when is_binary(root) <- Enum.find(roots, &inside?(real, &1)) do
      cond do
        inside?(real, real(Path.join(System.user_home!(), "Library"))) -> {:error, "~/Library is off limits."}
        hidden?(real, root, dir?) -> {:error, "#{real} is in a hidden folder, which is off limits."}
        true -> {:ok, real}
      end
    else
      false -> {:error, "Give a full path, starting with /."}
      {:error, why} -> {:error, why}
      nil -> {:error, "#{path} isn't in a folder you can use: #{Enum.join(roots, ", ")}."}
    end
  end

  @doc "Whether Whittle sees every path itself: not when packed, as Ampoule shows it only its mounts."
  def whole_view?, do: not String.starts_with?(Models.priv(), "/app/")

  # `{:ok, real, dir?}` or `{:error, why}`: as Whittle sees it, or the app, or as it's written.
  defp seen(path, o) do
    case local(path, o) do
      {:ok, real} -> {:ok, real, match?({:ok, %{type: :directory}}, o.stat.(real))}
      :loop -> {:error, "#{path} has too many links in it."}
      :unseen when is_function(o.resolve, 1) -> o.resolve.(path)
      :unseen -> written(path)
    end
  end

  # Without the app's terminal: only what the path says.
  defp written(path) do
    parts = path |> Path.split() |> tl() |> Enum.reject(&(&1 == "."))

    if ".." in parts,
      do: {:error, "Whittle can't see #{path}, so it can't follow .. in it. Give the path without .."},
      else: {:ok, Path.join(["/" | parts]), false}
  end

  defp inside?(path, root), do: path == root or String.starts_with?(path, String.trim_trailing(root, "/") <> "/")

  defp hidden?(root, root, _), do: false

  defp hidden?(path, root, dir?) do
    parts = path |> Path.relative_to(root) |> Path.split()
    folders = if dir?, do: parts, else: Enum.drop(parts, -1)
    Enum.any?(folders, &String.starts_with?(&1, "."))
  end

  @doc """
  A full path as it really is: each `..` and link on the way followed. `:loop`
  if there are too many links. What Whittle can't see is taken as it's written.
  """
  def real(path) do
    case local(path, %{stat: &File.lstat/1, whole: true, lenient: true}) do
      {:ok, real} -> real
      :loop -> :loop
    end
  end

  # `{:ok, real}`, `:loop`, or `:unseen` when Whittle can't tell what a part of it is.
  defp local(path, o), do: path |> Path.split() |> tl() |> follow("/", 0, o)

  defp follow([], at, _, _), do: {:ok, at}
  defp follow(_, _, 40, _), do: :loop
  defp follow(["." | rest], at, n, o), do: follow(rest, at, n, o)
  defp follow([".." | rest], at, n, o), do: follow(rest, Path.dirname(at), n, o)

  defp follow([part | rest], at, n, o) do
    next = Path.join(at, part)

    case o.stat.(next) do
      {:ok, %{type: :symlink}} ->
        case :file.read_link_all(next) do
          {:ok, to} ->
            case Path.split(to_string(to)) do
              ["/" | parts] -> follow(parts ++ rest, "/", n + 1, o)
              parts -> follow(parts ++ rest, at, n + 1, o)
            end

          _ ->
            if o[:lenient], do: follow(rest, next, n, o), else: :unseen
        end

      {:ok, _} ->
        follow(rest, next, n, o)

      # Not there: a file still to be written. Unless Whittle only sees some paths, when it can't tell.
      {:error, why} when o.whole and why in [:enoent, :enotdir] ->
        follow(rest, next, n, o)

      _ ->
        if o[:lenient], do: follow(rest, next, n, o), else: :unseen
    end
  end

  ## Through the app

  @doc """
  What `check/3` resolves a path it can't see with: `realpath`, which only
  reads, run in the app's terminal (`run` runs an argv for tests). It's given
  the path and each folder it's in, so one run says where each really is, and
  which are there. What's found is kept for the session, sent to `t.main` as
  `{:known, pid, found}`. Without a terminal, nil.
  """
  def through(t, run \\ nil)

  def through(%{caps: %{"terminal" => true}} = t, run) do
    run = run || fn [program | args] -> Tools.terminal(t, program, args, nil) end
    fn path -> known(path, t) || asked(path, t, run) end
  end

  def through(_, _), do: nil

  @doc "What's known, with what's just been found, as long as there aren't too many."
  def remember(known, found) do
    all = Map.merge(known || %{}, found)
    if map_size(all) > @known, do: found, else: all
  end

  defp known(path, t) do
    path = Path.join(Path.split(path))

    case Process.get(:whittle_known) || t[:known] || %{} do
      %{^path => {real, dir?}} -> {:ok, real, dir?}
      _ -> nil
    end
  end

  defp asked(path, t, run) do
    parts = Path.split(path)
    joined = Path.join(parts)
    # Deepest first: the path, then each folder it's in.
    wanted = for n <- length(parts)..1//-1, do: Path.join(Enum.take(parts, n))

    with {:ok, %{"exitCode" => code}, out, _} when code in [0, 1] <- run.([@realpath, "-q", "--" | wanted]),
         lines = String.split(out, ~r/\r?\n/, trim: true),
         true <- lines != [] and length(lines) <= length(wanted) and Enum.all?(lines, &String.starts_with?(&1, "/")) do
      # Each that's there has every folder it's in there too, so those not there are the deepest.
      there = Enum.zip(Enum.drop(wanted, length(wanted) - length(lines)), lines)
      [{deepest, real} | above] = there
      # realpath can't say if the path itself is a folder, so its last part is taken as a file.
      found = Map.new(above, fn {p, r} -> {p, {r, true}} end)

      {said, found} =
        if deepest == joined,
          do: {{:ok, real, false}, Map.put(found, joined, {real, false})},
          else: {beyond(real, Enum.drop(parts, length(Path.split(deepest))), path), found}

      Process.put(:whittle_known, remember(Process.get(:whittle_known) || t[:known], found))
      if t[:main], do: send(t.main, {:known, self(), found})
      said
    else
      _ -> {:error, "Couldn't find where #{path} really is, through the app."}
    end
  end

  # The rest of a path that isn't there yet, under the folder that is.
  defp beyond(real, rest, path) do
    rest = Enum.reject(rest, &(&1 == "."))

    if ".." in rest,
      do: {:error, "#{path} goes up with .. from something that isn't there."},
      else: {:ok, Path.join([real | rest]), false}
  end
end
