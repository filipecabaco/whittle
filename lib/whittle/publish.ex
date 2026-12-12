defmodule Whittle.Publish do
  @moduledoc """
  Shares a model with everyone: `whittle publish NAME`.

  It goes in the person's own public GitHub repository, `whittle-models`, and a
  pull request asks for it to be listed in Whittle's index, pinned to that
  commit. One that's a folder goes with its lab, skills and tests, each pinned
  by its SHA-256 too. It's all done with `gh`, as them, and each step is asked
  first: what's public can't be taken back.
  """
  alias Whittle.{Folder, Index, Share}

  @repo "whittle-models"

  @doc """
  Publishes a model. `ask` is given a question and returns whether they said
  yes, `say` is told what's happening, and `gh` runs gh with some arguments,
  returning `{output, status}`.
  """
  def run(name, ask, say, gh \\ &gh/1) do
    with {:ok, files} <- Share.export_files(name),
         text = files["model.json"],
         {:ok, _} <- Share.check(text),
         {:ok, login} <- login(gh),
         repo = "#{login}/#{@repo}",
         dir = "models/#{name}",
         :ok <- repo(repo, ask, gh),
         {:ok, commit} <- put_model(repo, dir, files, name, ask, gh) do
      say.("#{name} is in https://github.com/#{repo}, at #{String.slice(commit, 0, 7)}.")
      list(Index.entry(text, repo, commit, "#{dir}/model.json", login, Folder.extra(files)), login, ask, gh)
    end
  end

  defp login(gh) do
    case gh.(["api", "user", "--jq", ".login"]) do
      {out, 0} -> {:ok, String.trim(out)}
      _ -> {:error, "gh isn't signed in. Run: gh auth login"}
    end
  end

  defp repo(repo, ask, gh) do
    case gh.(["repo", "view", repo, "--json", "visibility", "--jq", ".visibility"]) do
      {"PUBLIC" <> _, 0} ->
        :ok

      {_, 0} ->
        {:error, "#{repo} isn't public, so nobody else could add from it."}

      _ ->
        if ask.("Make a public GitHub repository, #{repo}, for your models?") do
          case gh.([
                 "repo",
                 "create",
                 repo,
                 "--public",
                 "--description",
                 "Models for Whittle: https://github.com/#{Index.upstream()}"
               ]) do
            {_, 0} -> :ok
            {out, _} -> {:error, "Couldn't make #{repo}: #{String.slice(out, 0, 300)}"}
          end
        else
          {:error, "Nothing was published."}
        end
    end
  end

  # model.json goes last, so the commit it's in has all the rest too.
  defp put_model(repo, dir, files, name, ask, gh) do
    order = Enum.sort(Map.keys(Folder.extra(files))) ++ ["model.json"]

    # Changing one that's there needs what's there now.
    before =
      Map.new(order, fn rel ->
        case gh.(["api", "repos/#{repo}/contents/#{dir}/#{rel}", "--jq", ".sha"]) do
          {sha, 0} -> {rel, String.trim(sha)}
          _ -> {rel, nil}
        end
      end)

    more = if length(order) > 1, do: ", with its #{length(order) - 1} other files,", else: ""

    if ask.("Put #{name}#{more} in #{repo}, for anyone to see?") do
      Enum.reduce_while(order, nil, fn rel, _ ->
        was = before[rel]

        args =
          [
            "api",
            "-X",
            "PUT",
            "repos/#{repo}/contents/#{dir}/#{rel}",
            "-f",
            "message=#{if was, do: "Update", else: "Add"} #{name}"
          ] ++
            ["-f", "content=#{Base.encode64(files[rel])}"] ++
            if(was, do: ["-f", "sha=#{was}"], else: []) ++ ["--jq", ".commit.sha"]

        case gh.(args) do
          {sha, 0} -> {:cont, {:ok, String.trim(sha)}}
          {out, _} -> {:halt, {:error, "Couldn't put #{rel} there: #{String.slice(out, 0, 300)}"}}
        end
      end)
    else
      {:error, "Nothing was published."}
    end
  end

  # A pull request to Whittle's own repository, from theirs.
  defp list(entry, login, ask, gh) do
    up = Index.upstream()
    branch = "list-#{entry["name"]}-#{String.slice(entry["commit"], 0, 7)}"
    {owner, _} = up |> String.split("/") |> List.to_tuple()
    fork = if login == owner, do: up, else: "#{login}/#{up |> String.split("/") |> List.last()}"
    title = "List #{entry["name"]} in the index"
    body = "#{entry["about"]}\n\nFrom https://github.com/#{entry["repo"]}/blob/#{entry["commit"]}/#{entry["path"]}"

    with true <-
           ask.("Open a pull request on #{up}, titled “#{title}”, to list it for everyone?") ||
             {:ok, "Published, and not listed."},
         :ok <- fork(fork, up, gh),
         {:ok, base} <- out(gh.(["api", "repos/#{up}/git/ref/heads/main", "--jq", ".object.sha"])),
         {:ok, now} <- out(gh.(["api", "repos/#{up}/contents/#{Index.path()}?ref=#{base}", "--jq", ".content"])),
         {:ok, blob} <- out(gh.(["api", "repos/#{up}/contents/#{Index.path()}?ref=#{base}", "--jq", ".sha"])),
         {:ok, text} <-
           now
           |> String.replace(~r/\s/, "")
           |> Base.decode64()
           |> then(&if(&1 == :error, do: {:error, "It couldn't read the index."}, else: &1)),
         {:ok, listed} <- Index.put(text, entry),
         {:ok, _} <-
           out(gh.(["api", "-X", "POST", "repos/#{fork}/git/refs", "-f", "ref=refs/heads/#{branch}", "-f", "sha=#{base}"])),
         {:ok, _} <-
           out(
             gh.(
               ["api", "-X", "PUT", "repos/#{fork}/contents/#{Index.path()}", "-f", "message=#{title}"] ++
                 ["-f", "content=#{Base.encode64(listed)}", "-f", "sha=#{blob}", "-f", "branch=#{branch}"]
             )
           ),
         {:ok, pr} <- out(gh.(["pr", "create", "--repo", up, "--head", "#{login}:#{branch}", "--title", title, "--body", body])) do
      {:ok, "Asked for it to be listed: #{pr}"}
    end
  end

  defp fork(same, same, _), do: :ok

  defp fork(fork, up, gh) do
    case gh.(["repo", "view", fork, "--json", "name"]) do
      {_, 0} -> with {:ok, _} <- out(gh.(["repo", "sync", fork, "--source", up])), do: :ok
      _ -> with {:ok, _} <- out(gh.(["repo", "fork", up, "--clone=false"])), do: :ok
    end
  end

  defp out({text, 0}), do: {:ok, String.trim(text)}
  defp out({text, _}), do: {:error, "gh said: #{text |> String.trim() |> String.slice(0, 300)}"}

  defp gh(args) do
    System.cmd(Share.program("gh"), args, stderr_to_stdout: true)
  rescue
    ErlangError -> {"Whittle needs gh: https://cli.github.com", 1}
  end
end
