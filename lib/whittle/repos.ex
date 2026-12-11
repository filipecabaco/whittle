defmodule Whittle.Repos do
  @moduledoc "The Git repositories on this Mac, in folders you've pointed Whittle at."
  alias Whittle.{Models, Share}

  def folders, do: with({:ok, text} <- File.read(file()), {:ok, list} <- JSON.decode(text), do: list, else: (_ -> []))

  def add(folder) do
    File.mkdir_p!(Models.home())
    File.write!(file(), JSON.encode!(Enum.uniq(folders() ++ [Path.expand(folder)])))
  end

  @doc "Every repository, as {name, path}. The name is its path in the folder."
  def all(run, holds \\ nil)

  # Only folders with a certain file in them.
  def all(run, "" <> file) do
    for folder <- folders(),
        {out, _} =
          run.("/usr/bin/find", [
            folder,
            "-maxdepth",
            "4",
            "-name",
            "node_modules",
            "-prune",
            "-o",
            "-path",
            "*/" <> file,
            "-print"
          ]),
        line <- String.split(out, "\n", trim: true),
        String.starts_with?(line, folder <> "/") and String.ends_with?(line, "/" <> file),
        path = String.replace_suffix(line, "/" <> file, ""),
        path != folder,
        do: {Path.relative_to(path, folder), path}
  end

  def all(run, nil) do
    for folder <- folders(),
        {out, _} = run.("/usr/bin/find", [folder, "-maxdepth", "3", "-name", ".git", "-prune", "-print"]),
        line <- String.split(out, "\n", trim: true),
        String.starts_with?(line, folder <> "/"),
        path = Path.dirname(line),
        path != folder,
        do: {Path.relative_to(path, folder), path}
  end

  @doc "The repository this was started from, or nil."
  def here(run) do
    case run.(Share.program("git"), ["-C", Process.get(:whittle_folder) || File.cwd!(), "rev-parse", "--show-toplevel"]) do
      {"/" <> _ = out, 0} -> String.trim(out)
      _ -> nil
    end
  end

  @doc "Those named in a request."
  def named(repos, request) do
    text = " " <> plain(request) <> " "

    # "Alerts in orders" is about orders, even with a repository called alerts.
    found =
      for {name, _} = repo <- repos, short = plain(Path.basename(name)), String.length(short) > 2, text =~ " #{short} " do
        placed = text =~ ~r/ (in|of|for|on|from|at|to)( the)? #{Regex.escape(short)} /
        {{placed, String.length(short)}, repo}
      end

    longest = found |> Enum.map(&elem(&1, 0)) |> Enum.max(fn -> nil end)
    for {^longest, repo} <- found, do: repo
  end

  defp plain(text), do: text |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, " ") |> String.trim()

  @doc "Its owner/name on GitHub, or nil."
  def slug(path, run) do
    {out, _} = run.(Share.program("git"), ["-C", path, "remote", "get-url", "origin"])

    case Regex.run(~r{github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?\s*\z}, out) do
      [_, slug] -> if String.starts_with?(slug, "-"), do: nil, else: slug
      nil -> nil
    end
  end

  defp file, do: Path.join(Models.home(), "folders.json")
end
