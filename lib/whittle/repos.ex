defmodule Whittle.Repos do
  @moduledoc "The Git repositories on this Mac, in folders you've pointed Whittle at."
  alias Whittle.{Models, Share}

  def folders, do: Models.read_json(file(), [])
  def add(folder), do: Models.write_json(file(), Enum.uniq(folders() ++ [Path.expand(folder)]))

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

  @doc """
  The repositories a request gives as owner/name, or as an address on GitHub.
  Things written the same way aren't: "CI/CD", a branch such as fix/login, a
  date, or anything in quotes, which is what to write or look for.
  """
  def said(request) do
    text = String.replace(request, ~r/"[^"]*"|“[^”]*”/u, " ")
    linked = Regex.scan(~r{\bgithub\.com[/:]([A-Za-z0-9][\w-]*/[\w.-]*\w)}, text, capture: :all_but_first)
    written = Regex.scan(~r{(?<![\w/.:@~-])([A-Za-z0-9][\w-]*/[\w.-]*\w)(?![\w/])}, text, capture: :all_but_first)

    (linked ++ Enum.reject(written, fn [name] -> other?(name) end))
    |> Enum.map(fn [name] -> String.replace_suffix(name, ".git", "") end)
    |> Enum.uniq_by(&String.downcase/1)
  end

  @pairs ~w(ci/cd and/or pass/fail passed/failed read/write yes/no on/off in/out input/output i/o open/closed
            opened/closed added/removed login/logout start/stop client/server tcp/ip n/a w/o his/her he/she)
  @branches ~w(feat feature fix bugfix hotfix chore release docs test refactor ci build perf style origin upstream
               refs heads dependabot renovate)

  defp other?(name) do
    name = String.downcase(name)
    [owner, _] = String.split(name, "/")
    name in @pairs or owner in @branches or name =~ ~r{\A\d+/\d+\z}
  end

  @doc "The one on this Mac that's owner/name on GitHub, as its path, or nil."
  def local(repos, slug, run) do
    slug = String.downcase(slug)

    # The folder is nearly always called the same, so those are looked at first.
    repos
    |> Enum.sort_by(fn {_, path} -> String.downcase(Path.basename(path)) != Path.basename(slug) end)
    |> Enum.find_value(fn {_, path} -> if String.downcase(slug(path, run) || "") == slug, do: path end)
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
