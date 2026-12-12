defmodule Whittle.Index do
  @moduledoc """
  The list of models people have shared: `docs/index.json` in Whittle's own
  repository, which its website shows too.

  Each model stays in its author's own GitHub repository. The list pins it to
  a commit and the SHA-256 of its file, so what's added is what was listed,
  whatever changes there later. A model that's a folder has the SHA-256 of
  every other file in it too, in `files`: its lab, skills and tests. Being
  listed isn't being trusted: a model's checked like any other, and shown to
  whoever adds it first.
  """

  @upstream "filipecabaco/whittle"
  @path "docs/index.json"
  @biggest 500_000
  @biggest_folder 6_000_000
  @most_files 300

  def upstream, do: @upstream
  def path, do: @path

  @doc "Where the list is. `WHITTLE_INDEX` can say somewhere else."
  def url, do: System.get_env("WHITTLE_INDEX") || "https://raw.githubusercontent.com/#{@upstream}/main/#{@path}"

  # What gets an address. Tests have it read this repository's own models/, so nothing goes online.
  defp getter, do: Application.get_env(:whittle, :index_get, &get/1)

  @doc "Every model listed. `get` is given an address and returns `{:ok, text}`."
  def all(get \\ getter()) do
    with {:ok, text} <- get.(url()), {:ok, list} <- parse(text), do: {:ok, list}
  end

  @doc "The models in a list's text, or why it isn't one."
  def parse(text) do
    case JSON.decode(text) do
      {:ok, %{"models" => list}} when is_list(list) ->
        if Enum.all?(list, &valid?/1) and unique?(list),
          do: {:ok, list},
          else: {:error, "The list of shared models isn't right."}

      _ ->
        {:error, "The list of shared models isn't right."}
    end
  end

  defp unique?(list), do: length(Enum.uniq_by(list, & &1["name"])) == length(list)

  @doc "Whether a listing has everything, and nothing that could lead anywhere else."
  def valid?(%{} = e) do
    Map.keys(e) -- ~w(name about kind repo path commit sha256 author files) == [] and
      files?(e["files"]) and
      is_binary(e["name"]) and e["name"] =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/ and
      is_binary(e["about"]) and String.length(e["about"]) in 1..200 and
      e["kind"] in ~w(text writer cli tool command chain) and
      is_binary(e["repo"]) and e["repo"] =~ ~r|\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z| and
      not String.contains?(e["repo"], "..") and
      is_binary(e["path"]) and e["path"] =~ ~r|\A(models/[a-z][a-z0-9-]{0,39}/)?model\.json\z| and
      is_binary(e["commit"]) and e["commit"] =~ ~r/\A[0-9a-f]{40}\z/ and
      is_binary(e["sha256"]) and e["sha256"] =~ ~r/\A[0-9a-f]{64}\z/ and
      is_binary(e["author"]) and e["author"] =~ ~r/\A[A-Za-z0-9][A-Za-z0-9-]{0,38}\z/
  end

  def valid?(_), do: false

  # Only what a model's folder can have, each by where it is in there.
  defp files?(nil), do: true

  defp files?(files) when is_map(files) and map_size(files) in 1..@most_files,
    do:
      Enum.all?(files, fn {rel, sha} ->
        is_binary(sha) and sha =~ ~r/\A[0-9a-f]{64}\z/ and
          (rel in ["tests.json", "README.md"] or
             (rel =~ ~r"\A(lab|skills)(/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}){1,5}\z" and rel != "lab/node_modules" and
                not String.starts_with?(rel, "lab/node_modules/")))
      end)

  defp files?(_), do: false

  @doc "Those whose name or what they're for has every word."
  def search(list, words) do
    words = words |> String.downcase() |> String.split()
    Enum.filter(list, fn e -> Enum.all?(words, &String.contains?(String.downcase("#{e["name"]} #{e["about"]}"), &1)) end)
  end

  @doc "The address of a listed model's file, at the commit it's pinned to."
  def address(e), do: "https://raw.githubusercontent.com/#{e["repo"]}/#{e["commit"]}/#{e["path"]}"

  @doc "The address of another file in a listed model's folder."
  def address(e, rel) do
    dir = Path.dirname(e["path"])
    "https://raw.githubusercontent.com/#{e["repo"]}/#{e["commit"]}/#{if dir == ".", do: rel, else: Path.join(dir, rel)}"
  end

  # A listed model's files, if they're each what was listed.
  defp download(e, get) do
    wanted = Map.put(e["files"] || %{}, "model.json", e["sha256"])

    Enum.reduce_while(Enum.sort(wanted), {:ok, %{}, 0}, fn {rel, sha}, {:ok, got, size} ->
      with {:ok, text} <- get.(if(rel == "model.json", do: address(e), else: address(e, rel))),
           true <- sha256(text) == sha || {:error, "#{e["name"]} isn't what was listed, so it wasn't added."},
           true <- size + byte_size(text) <= @biggest_folder || {:error, "#{e["name"]} is too big to be a model."} do
        {:cont, {:ok, Map.put(got, rel, text), size + byte_size(text)}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, got, _} -> {:ok, got}
      error -> error
    end
  end

  @doc "A listed model, as its model.json to add, in a folder with the rest of it, and where it's from."
  def fetch(name, get \\ getter()) do
    with {:ok, list} <- all(get),
         %{} = e <-
           Enum.find(list, &(&1["name"] == name)) || {:error, "There's no shared model called #{name}. Try: whittle search"},
         {:ok, files} <- download(e, get) do
      dir = Path.join([Whittle.Models.home(), "tmp", "add", name])
      File.rm_rf!(Path.dirname(dir))
      File.mkdir_p!(dir)
      Whittle.Folder.write(dir, files)
      {:ok, Path.join(dir, "model.json"), e}
    end
  end

  def sha256(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)

  @doc """
  A listing for a model's text, kept in a repository at a commit. `files` is
  the rest of its folder, by where each is in there.
  """
  def entry(text, repo, commit, path, author, files \\ %{}) do
    m = JSON.decode!(text)

    %{
      "name" => m["name"],
      "about" => String.slice(m["about"] || "", 0, 200),
      "kind" => m["kind"],
      "repo" => repo,
      "path" => path,
      "commit" => commit,
      "sha256" => sha256(text),
      "author" => author
    }
    |> then(&if(files == %{}, do: &1, else: Map.put(&1, "files", Map.new(files, fn {rel, t} -> {rel, sha256(t)} end))))
  end

  @doc "The list with a listing added, or put in place of its author's last one."
  def put(text, e) do
    with {:ok, list} <- parse(text),
         true <- valid?(e) || {:error, "That listing isn't right."} do
      mine = e["author"]

      case Enum.find(list, &(&1["name"] == e["name"])) do
        %{"author" => author} when author != mine ->
          {:error, "There's already a shared model called #{e["name"]}, by #{author}. Choose another name."}

        _ ->
          list = list |> Enum.reject(&(&1["name"] == e["name"])) |> Kernel.++([e]) |> Enum.sort_by(& &1["name"])
          {:ok, format(%{"models" => list})}
      end
    end
  end

  def format(data), do: (data |> JSON.encode!() |> :json.decode() |> :json.format() |> IO.iodata_to_binary()) <> "\n"

  defp get(url) do
    case Req.get(url, retry: false, redirect: false, decode_body: false, receive_timeout: 15_000, max_redirects: 0) do
      {:ok, %{status: 200, body: body}} when byte_size(body) <= @biggest -> {:ok, body}
      {:ok, %{status: 200}} -> {:error, "That's too big for a model."}
      {:ok, %{status: 404}} -> {:error, "It isn't there: #{url}"}
      {:ok, %{status: status}} -> {:error, "GitHub said #{status} for #{url}"}
      {:error, _} -> {:error, "Couldn't reach GitHub. Is this Mac online?"}
    end
  end
end
