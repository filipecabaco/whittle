# Lists models in this repository's models/ in docs/index.json, pinned to the
# commit they're in, with the SHA-256 of every file in their folders. Commit
# them first, then run from the repository:
#
#     mix run --no-start site/pin.exs elixir rust sql typescript react
#
# A model with changes that aren't committed isn't listed, as what's pinned
# must be what anyone downloads.
alias Whittle.{Folder, Index, Share}

git = fn args ->
  case System.cmd("git", args, stderr_to_stdout: true) do
    {out, 0} -> out
    {out, _} -> raise "git #{Enum.join(args, " ")}: #{out}"
  end
end

names = System.argv()
if names == [], do: raise("Say which: mix run --no-start site/pin.exs NAME...")
commit = String.trim(git.(["rev-parse", "HEAD"]))
[author, _] = String.split(Index.upstream(), "/")

index =
  Enum.reduce(names, File.read!(Index.path()), fn name, index ->
    dir = "models/#{name}"
    if git.(["status", "--porcelain", "--", dir]) != "", do: raise("#{dir} has changes that aren't committed. Commit them first.")

    files =
      for path <- git.(["ls-tree", "-r", "--name-only", commit, dir <> "/"]) |> String.split("\n", trim: true),
          into: %{},
          do: {Path.relative_to(path, dir), git.(["show", "#{commit}:#{path}"])}

    if files == %{}, do: raise("There's no #{dir} at #{commit}.")
    {:ok, model} = Share.check(files["model.json"])
    :ok = Folder.check(model, files)
    entry = Index.entry(files["model.json"], Index.upstream(), commit, "#{dir}/model.json", author, Folder.extra(files))
    {:ok, index} = Index.put(index, entry)
    IO.puts("#{name}: #{map_size(files)} files, at #{String.slice(commit, 0, 7)}")
    index
  end)

File.write!(Index.path(), index)
