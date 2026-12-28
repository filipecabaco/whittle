defmodule Whittle.Index do
  @moduledoc """
  The list of models people have shared: `index.json` on the website of
  `filipecabaco/whittle-models`, which that repository's CI builds and checks
  with `whittle models pin`. `WHITTLE_INDEX` can say somewhere else.

  The models in that repository's `models/` are pinned to the last commit that
  changed each. One kept in its author's own GitHub repository is listed in its
  `listed.json`, which `whittle publish` asks to change. Either way the list pins
  it to a commit and the SHA-256 of its file, so what's added is what was
  listed, whatever changes there later. A model that's a folder has the SHA-256
  of every other file in it too, in `files`: its lab, skills and tests. Being
  listed isn't being trusted: a model's checked like any other, and shown to
  whoever adds it first.

  The list says which `"format"` it's in, as a model can: see `version/0`. A
  listing can carry an `"adapter"`, the pin of an adapter shared with its
  model, and the list an `"orchestrator"`, the orchestrator's: see
  `Whittle.Shared`, and `"large"`, recipes for large models (see
  `large/1`), and `"evals"`, eval suites people shared (see `evals/1`). None changes the format, as a Whittle that doesn't know
  them reads the list as it always did, and one that does checks each pin
  before it uses it.
  """

  @upstream "filipecabaco/whittle-models"
  @url "https://filipecabaco.github.io/whittle-models/index.json"
  # An iPhone's own list: only models for it. A Mac's never has them, so no Whittle on a Mac lists one.
  @phone_url "https://filipecabaco.github.io/whittle-models/iphone.json"
  # Where Whittle 0.1.4x and before read it, from Whittle's own repository. It's
  # kept as it was when the models moved, so those still work, and read if the
  # new one can't be, until it's been published.
  @legacy "https://raw.githubusercontent.com/filipecabaco/whittle/main/docs/index.json"
  @path "listed.json"
  @version 1
  # A model can be newer than the list it's in: format 2 is one that says its `devices`
  # and isn't for a Mac, which a Whittle from before devices must refuse; 3 says `{again}` or has
  # the jobs that pause; and 4 has a lab that needs swiftc.
  @model_version 4
  @biggest 500_000
  @biggest_folder 6_000_000
  @most_files 300

  def upstream, do: @upstream

  @doc "Where, in the upstream repository, models kept in other repositories are listed."
  def path, do: @path

  @doc """
  The newest format of a list, and of a model, this Whittle reads. A model or
  list in a newer one is refused, as it could mean what this Whittle can't check.
  """
  def version, do: @version

  @doc "The newest format of a model this Whittle reads."
  def model_version, do: @model_version

  @doc """
  Where the list is: this device's own (see `Whittle.Device`). `WHITTLE_INDEX`
  can say somewhere else.
  """
  def url, do: System.get_env("WHITTLE_INDEX") || if(Whittle.Device.phone?(), do: @phone_url, else: @url)

  @doc "The name of each device's list, beside each other where they're published."
  def file("iphone"), do: "iphone.json"
  def file(_), do: "index.json"

  def legacy_url, do: @legacy

  @doc "How to get a Whittle that reads newer formats."
  def update_hint, do: "Update Whittle: curl -fsSL https://filipecabaco.github.io/whittle/install.sh | sh"

  # What gets an address. Tests have it read this repository's own fixtures, so nothing goes online.
  @doc false
  def getter, do: Application.get_env(:whittle, :index_get, &get/1)

  @doc "Every model listed. `get` is given an address and returns `{:ok, text}`."
  def all(get \\ getter()) do
    with {:ok, text} <- list_text(get), {:ok, list} <- parse(text), do: {:ok, list}
  end

  @doc """
  Every model listed, the orchestrator's shared adapter, if the list pins
  one, and the starter set, if it names one: `{:ok, %{models: list,
  orchestrator: pin_or_nil, starter: names_or_nil}}`.
  """
  def everything(get \\ getter()) do
    with {:ok, text} <- list_text(get), {:ok, list} <- parse(text) do
      {:ok, %{models: list, orchestrator: orchestrator(text), starter: starter(text)}}
    end
  end

  @doc """
  The starter set a list's text names, in `"starter"`, a list of names, which
  `whittle setup` recommends. Nil if it names none, or what it has isn't that.
  """
  def starter(text) do
    case JSON.decode(text) do
      {:ok, %{"starter" => [_ | _] = names}} ->
        if Enum.all?(names, &(is_binary(&1) and &1 =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/)), do: names

      _ ->
        nil
    end
  end

  @doc "The orchestrator's pin in a list's text, if it has one. It's checked when it's used."
  def orchestrator(text) do
    case JSON.decode(text) do
      {:ok, %{"orchestrator" => %{} = pin}} -> pin
      _ -> nil
    end
  end

  @doc """
  The recipes for large models in the list, under `"large"` (see
  `Whittle.Large.Recipe`): `{:ok, recipes}`, none if it has none. Each is
  checked, and one that isn't right is left out, so the rest can be used.
  """
  def large(get \\ getter()) do
    with {:ok, text} <- list_text(get), {:ok, _} <- parse(text), do: {:ok, recipes(text)}
  end

  @doc "The recipes in a list's text, each checked. A Whittle from before them reads the list as it always did."
  def recipes(text) do
    case JSON.decode(text) do
      {:ok, %{"large" => list}} when is_list(list) ->
        for r <- list, {:ok, r} <- [Whittle.Large.Recipe.check(r)], uniq: true, do: r

      _ ->
        []
    end
    |> Enum.uniq_by(& &1["name"])
  end

  @doc """
  The eval suites shared in the list, under `"evals"`: `{:ok, entries}`, none
  if it has none. Each is pinned as a model is, to a commit and the SHA-256 of
  its file, and one whose listing isn't right is left out.
  """
  def evals(get \\ getter()) do
    with {:ok, text} <- list_text(get), {:ok, _} <- parse(text), do: {:ok, eval_entries(text)}
  end

  @doc "The eval suites listed in a list's text, each listing checked. A Whittle from before them reads the list as it always did."
  def eval_entries(text) do
    case JSON.decode(text) do
      {:ok, %{"evals" => list}} when is_list(list) -> list |> Enum.filter(&eval_valid?/1) |> Enum.uniq_by(& &1["name"])
      _ -> []
    end
  end

  @doc "Whether an eval suite's listing has everything, and nothing that could lead anywhere else."
  def eval_valid?(%{} = e) do
    Map.keys(e) -- ~w(name about cases repo path commit sha256 author) == [] and
      Whittle.Eval.Suite.name?(e["name"]) and
      is_binary(e["about"]) and String.length(e["about"]) in 1..200 and
      is_integer(e["cases"]) and e["cases"] > 0 and
      is_binary(e["repo"]) and e["repo"] =~ ~r|\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z| and
      not String.contains?(e["repo"], "..") and
      e["path"] == "evals/#{e["name"]}.json" and
      is_binary(e["commit"]) and e["commit"] =~ ~r/\A[0-9a-f]{40}\z/ and
      is_binary(e["sha256"]) and e["sha256"] =~ ~r/\A[0-9a-f]{64}\z/ and
      is_binary(e["author"]) and e["author"] =~ ~r/\A[A-Za-z0-9][A-Za-z0-9-]{0,38}\z/
  end

  def eval_valid?(_), do: false

  @doc "A listing for an eval suite's text, kept in a repository at a commit, as `evals/NAME.json`."
  def eval_entry(text, name, repo, commit, author) do
    suite = JSON.decode!(text)

    %{
      "name" => name,
      "about" => String.slice(to_string(suite["about"]), 0, 200),
      "cases" => length(suite["cases"]),
      "repo" => repo,
      "path" => "evals/#{name}.json",
      "commit" => commit,
      "sha256" => sha256(text),
      "author" => author
    }
  end

  @doc "A listed eval suite's text, if it's what was listed, and its listing: `{:ok, text, entry}` or `{:error, why}`."
  def fetch_eval(name, get \\ getter()) do
    with {:ok, list} <- evals(get),
         %{} = e <-
           Enum.find(list, &(&1["name"] == name)) ||
             {:error, "There's no shared suite called #{String.slice(to_string(name), 0, 40)}. Try: whittle eval search"},
         {:ok, text} <- get.(address(e)),
         true <- sha256(text) == e["sha256"] || {:error, "#{name} isn't what was listed, so it wasn't added."} do
      {:ok, text, e}
    end
  end

  # The old list, only while the new one isn't there, and only if no other was asked for.
  defp list_text(get) do
    case get.(url()) do
      {:error, _} = error ->
        if System.get_env("WHITTLE_INDEX") || Whittle.Device.phone?(),
          do: error,
          else: with({:error, _} <- get.(@legacy), do: error)

      ok ->
        ok
    end
  end

  @doc "The models in a list's text, or why it isn't one."
  def parse(text) do
    case JSON.decode(text) do
      {:ok, %{"models" => list} = data} when is_list(list) ->
        cond do
          not known?(data["format"]) ->
            {:error,
             "The list of shared models is in a newer format (#{inspect(data["format"])}) than this Whittle reads. #{update_hint()}"}

          Enum.all?(list, &valid?/1) and unique?(list) ->
            {:ok, list}

          true ->
            {:error, "The list of shared models isn't right."}
        end

      _ ->
        {:error, "The list of shared models isn't right."}
    end
  end

  # No format is the first.
  defp known?(nil), do: true
  defp known?(n), do: is_integer(n) and n in 1..@version

  @doc "Whether a listing's model is in a format this Whittle reads."
  def readable?(e), do: is_nil(e["format"]) or (is_integer(e["format"]) and e["format"] in 1..@model_version)

  defp unique?(list), do: length(Enum.uniq_by(list, & &1["name"])) == length(list)

  @doc """
  Whether a listing has everything, and nothing that could lead anywhere else.
  A model in a newer format is still a listing, so the list can be read, but it isn't added.
  """
  def valid?(%{} = e) do
    Map.keys(e) -- ~w(name about kind repo path commit sha256 author files format adapter) == [] and
      files?(e["files"]) and
      (e["format"] == nil or (is_integer(e["format"]) and e["format"] >= 1)) and
      (e["adapter"] == nil or is_map(e["adapter"])) and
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

  @doc "A listed model's files, if they're each what was listed, by where each is in its folder."
  def download(e, get \\ getter()) do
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
         true <- readable?(e) || {:error, "#{name} is written for a newer Whittle (format #{e["format"]}). #{update_hint()}"},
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
    # Only a model in a later format says so, so a list of first-format ones reads as it always did.
    |> then(&if(m["format"] in [nil, 1], do: &1, else: Map.put(&1, "format", m["format"])))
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
          {:ok, format(%{"format" => @version, "models" => list})}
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
