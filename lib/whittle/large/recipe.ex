defmodule Whittle.Large.Recipe do
  @moduledoc """
  How to install a large model with one command: `whittle large add NAME`.
  A recipe is data, never code or arguments: which files to download from
  Hugging Face, each pinned to a commit, its size and SHA-256, and what
  Whittle needs to run them. Whittle turns the fields it knows into flags
  itself, and refuses a recipe with anything else in it.

      {"name": "glimmer", "title": "Muse Glimmer 1.5 30B", "for": "…", "license": "apache-2.0",
       "runtime": "llama.cpp", "min_build": 13468, "memory_gb": 32,
       "repo": "meta-models/Muse-Glimmer-1.5-30B-GGUF", "revision": "<40 hex>",
       "model": {"file": "….gguf", "size": 15686273440, "sha256": "<64 hex>"},
       "draft": {"file": "….gguf", "size": 1883980192, "sha256": "<64 hex>"},
       "context": 65536, "speculative": {"type": "draft-dflash", "max": 7},
       "sampling": {"temperature": 1.0, "top_p": 0.95, "top_k": 64},
       "effort": {"levels": ["low", "medium", "high", "xhigh"], "default": "xhigh", "send": "reasoning_effort"}}

  `draft`, `vision`, `speculative`, `sampling`, `effort`, `context`, `min_build`
  and `license` may be left out. `context` isn't a limit: a model reads as much as it's made for, or
  as this Mac's memory holds, and llama.cpp never less than that. `vision` is the file that lets the model see
  images (an `mmproj` GGUF), from the same repository as the model. `effort` says how much the model can be told to
  think first: its `levels`, from Whittle's scale (`Whittle.Large.Effort`),
  lowest first, the one it uses when told nothing, and how it's told, which
  is only `reasoning_effort` for now. A `speculative` needs a `draft`. Which
  llama.cpp or splash runs it is Whittle's to say (`Whittle.Large.LlamaCpp`,
  `Whittle.Large.Splash`): a llama.cpp recipe can only ask for a newer build
  than Whittle has, and then Whittle says to update.

  `runtime` is `llama.cpp` or `splash`. Splash drafts on its own, with a
  DFlash2 draft, which is a folder of BF16 weights and often in another
  repository, so a splash recipe's `draft` names its repository, commit and
  files, and it has no `speculative` or `min_build`:

      "runtime": "splash",
      "draft": {"repo": "meta-models/Muse-Glimmer-1.5-30B-assistant", "revision": "<40 hex>",
                "files": [{"file": "config.json", "size": 1173, "sha256": "<64 hex>"}, …]}

  A model in several files (`NAME-00001-of-00002.gguf`) has the first as its `model` and
  the others, in order, as `parts`. When they're in a folder of the repository, `folder` names it.

  The shared ones are in the index whittle-models publishes, under `"large"`
  (see `Whittle.Index.large/1`), each from its `large/NAME.json`.
  """

  @keys ~w(name title for license runtime min_build memory_gb repo revision folder model parts draft vision context speculative sampling effort)
  @needed ~w(name title for runtime memory_gb repo revision model)
  @file_keys ~w(file sha256 size)
  @runtimes ~w(llama.cpp splash)
  # Ways of drafting the llama.cpp Whittle pins was measured with.
  @speculative ~w(draft-dflash)
  @sampling ~w(temperature top_p top_k)
  @effort_keys ~w(default levels send)
  # How a model is told how much to think first.
  @sends ~w(reasoning_effort)
  @name ~r/\A[a-z0-9][a-z0-9._-]{0,31}\z/
  @repo ~r|\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z|
  @biggest_file 500 * 1024 * 1024 * 1024

  @doc "The fields a recipe may have."
  def keys, do: @keys

  @doc "A recipe from its JSON text, checked: `{:ok, recipe}` or `{:error, why}`."
  def parse(text) do
    case JSON.decode(text) do
      {:ok, %{} = r} -> check(r)
      _ -> {:error, "isn't a JSON object."}
    end
  end

  @doc "A recipe, checked: `{:ok, recipe}` or `{:error, why}`, the first thing wrong."
  def check(%{} = r) do
    case wrong(r) do
      nil -> {:ok, r}
      why -> {:error, why}
    end
  end

  def check(_), do: {:error, "isn't a JSON object."}

  defp wrong(r) do
    cond do
      (odd = Map.keys(r) -- @keys) != [] ->
        "has #{Enum.join(Enum.sort(odd), ", ")}, which a recipe doesn't. It may have: #{Enum.join(@keys, ", ")}."

      (missing = Enum.reject(@needed, &is_map_key(r, &1))) != [] ->
        "needs #{Enum.join(missing, ", ")}."

      not (is_binary(r["name"]) and r["name"] =~ @name) ->
        "needs a short name, up to 32 lowercase letters, digits, dots and dashes."

      not text?(r["title"], 80) ->
        "needs a title of up to 80 characters."

      not text?(r["for"], 200) ->
        "needs to say what it's for, in up to 200 characters."

      not (is_nil(r["license"]) or (is_binary(r["license"]) and r["license"] =~ ~r/\A[a-z0-9][a-z0-9.+-]{0,39}\z/)) ->
        "has a license that isn't a short name such as apache-2.0."

      r["runtime"] not in @runtimes ->
        "runs on #{inspect(r["runtime"])}. Whittle runs: #{Enum.join(@runtimes, ", ")}."

      r["runtime"] == "splash" and is_map_key(r, "min_build") ->
        "has a min_build, which is for llama.cpp. Whittle says which splash runs it."

      r["runtime"] == "splash" and is_map_key(r, "speculative") ->
        "has a speculative, which is for llama.cpp. Splash drafts on its own, with its draft."

      not (is_nil(r["min_build"]) or (is_integer(r["min_build"]) and r["min_build"] in 1..1_000_000)) ->
        "has a min_build that isn't a llama.cpp build number, such as 13468."

      not (is_integer(r["memory_gb"]) and r["memory_gb"] in 1..1024) ->
        "needs memory_gb, the memory it needs, from 1 to 1024."

      not (is_binary(r["repo"]) and r["repo"] =~ @repo and not String.contains?(r["repo"], "..")) ->
        "needs the Hugging Face repository as owner/name."

      not (is_binary(r["revision"]) and r["revision"] =~ ~r/\A[0-9a-f]{40}\z/) ->
        "needs the repository's commit, as 40 hex digits, so what's downloaded is what was pinned."

      why = file_wrong(r["model"]) ->
        "has a model that #{why}"

      not (is_nil(r["folder"]) or
               (is_binary(r["folder"]) and r["folder"] =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,99}\z/ and
                  not String.contains?(r["folder"], ".."))) ->
        "has a folder that isn't the plain name of one."

      why = parts_wrong(r["parts"], r["model"]) ->
        why

      why = r["draft"] && r["runtime"] == "splash" && folder_wrong(r["draft"]) ->
        "has a draft that #{why}"

      why = r["draft"] && r["runtime"] != "splash" && file_wrong(r["draft"]) ->
        "has a draft that #{why}"

      r["runtime"] != "splash" and is_map(r["draft"]) and r["draft"]["file"] == r["model"]["file"] ->
        "has the same file as its model and its draft."

      why = r["vision"] && file_wrong(r["vision"]) ->
        "has a vision that #{why}"

      is_map(r["vision"]) and
          r["vision"]["file"] in [r["model"]["file"], r["draft"]["file"] | Enum.map(r["parts"] || [], & &1["file"])] ->
        "has the same file as its vision and its model or draft."

      not (is_nil(r["context"]) or (is_integer(r["context"]) and r["context"] in 512..1_048_576)) ->
        "has a context that isn't from 512 to 1048576 tokens."

      why = speculative_wrong(r["speculative"], r["draft"]) ->
        why

      why = sampling_wrong(r["sampling"]) ->
        why

      why = effort_wrong(r["effort"]) ->
        why

      true ->
        nil
    end
  end

  defp text?(t, most), do: is_binary(t) and String.length(t) in 1..most and not String.match?(t, ~r/[\x00-\x1f\x7f]/)

  defp file_wrong(%{} = f) do
    cond do
      Enum.sort(Map.keys(f)) != @file_keys ->
        "isn't only file, size and sha256."

      not plain_file?(f["file"]) ->
        "isn't a plain file name: no folders, and ending in .gguf."

      not (is_integer(f["size"]) and f["size"] in 1..@biggest_file) ->
        "has a size that isn't a number of bytes."

      not (is_binary(f["sha256"]) and f["sha256"] =~ ~r/\A[0-9a-f]{64}\z/) ->
        "has a sha256 that isn't 64 hex digits."

      true ->
        nil
    end
  end

  defp file_wrong(_), do: "isn't file, size and sha256."

  # The rest of a model in several files, named as llama.cpp and splash find them from the first.
  defp parts_wrong(nil, _), do: nil

  defp parts_wrong([_ | _] = parts, model) when length(parts) < 100 do
    count = length(parts) + 1
    number = &String.pad_leading("#{&1}", 5, "0")
    named = &"-#{number.(&1)}-of-#{number.(count)}.gguf"

    cond do
      why = Enum.find_value(parts, &file_wrong/1) ->
        "has a part that #{why}"

      not String.ends_with?(model["file"], named.(1)) or
          Enum.map(parts, & &1["file"]) != for(n <- 2..count, do: String.replace_suffix(model["file"], named.(1), named.(n))) ->
        "has parts that aren't the rest of its model, in order, such as NAME-00002-of-00002.gguf."

      true ->
        nil
    end
  end

  defp parts_wrong(_, _), do: "has parts that aren't a list of files."

  # A splash draft: its own repository and commit, and its files, each pinned.
  defp folder_wrong(%{} = d) do
    files = d["files"]

    cond do
      Enum.sort(Map.keys(d)) != ~w(files repo revision) ->
        "isn't only repo, revision and files."

      not (is_binary(d["repo"]) and d["repo"] =~ @repo and not String.contains?(d["repo"], "..")) ->
        "needs its Hugging Face repository as owner/name."

      not (is_binary(d["revision"]) and d["revision"] =~ ~r/\A[0-9a-f]{40}\z/) ->
        "needs its repository's commit, as 40 hex digits."

      not (is_list(files) and files != [] and length(files) <= 32) ->
        "needs its files, from 1 to 32."

      why = Enum.find_value(files, &(draft_name_wrong(&1) || &1 |> Map.put("file", "x.gguf") |> file_wrong())) ->
        "has a file that #{why}"

      length(Enum.uniq_by(files, & &1["file"])) != length(files) ->
        "has the same file twice."

      true ->
        nil
    end
  end

  defp folder_wrong(_), do: "isn't repo, revision and files."

  defp draft_name_wrong(%{"file" => name}) when is_binary(name) do
    if name =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,199}\.(json|safetensors)\z/ and not String.contains?(name, ".."),
      do: nil,
      else: "isn't a plain file name: no folders, and ending in .json or .safetensors."
  end

  defp draft_name_wrong(_), do: "isn't file, size and sha256."

  defp plain_file?(name) do
    is_binary(name) and name =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,199}\.gguf\z/ and not String.contains?(name, "..")
  end

  defp speculative_wrong(nil, _), do: nil

  defp speculative_wrong(%{"type" => type, "max" => max} = s, draft) when map_size(s) == 2 do
    cond do
      type not in @speculative -> "has a speculative type Whittle doesn't know. It knows: #{Enum.join(@speculative, ", ")}."
      not (is_integer(max) and max in 1..32) -> "has a speculative max that isn't from 1 to 32."
      is_nil(draft) -> "drafts with no draft file."
      true -> nil
    end
  end

  defp speculative_wrong(_, _), do: "has a speculative that isn't only type and max."

  defp sampling_wrong(nil), do: nil

  defp sampling_wrong(%{} = s) when map_size(s) > 0 do
    cond do
      (odd = Map.keys(s) -- @sampling) != [] ->
        "has #{Enum.join(Enum.sort(odd), ", ")} in sampling. It may have: #{Enum.join(@sampling, ", ")}."

      not (is_nil(s["temperature"]) or (is_number(s["temperature"]) and s["temperature"] >= 0 and s["temperature"] <= 2)) ->
        "has a temperature that isn't from 0 to 2."

      not (is_nil(s["top_p"]) or (is_number(s["top_p"]) and s["top_p"] > 0 and s["top_p"] <= 1)) ->
        "has a top_p that isn't above 0 and up to 1."

      not (is_nil(s["top_k"]) or (is_integer(s["top_k"]) and s["top_k"] in 0..1000)) ->
        "has a top_k that isn't from 0 to 1000."

      true ->
        nil
    end
  end

  defp sampling_wrong(_), do: "has a sampling that isn't temperature, top_p or top_k."

  @doc "What's wrong with a recipe's `effort`, or nil."
  def effort_wrong(nil), do: nil

  def effort_wrong(%{} = e) do
    scale = Whittle.Large.Effort.scale()
    levels = e["levels"]

    cond do
      Enum.sort(Map.keys(e)) != @effort_keys ->
        "has an effort that isn't only levels, default and send."

      not (is_list(levels) and levels != [] and Enum.all?(levels, &(&1 in scale))) ->
        "has effort levels that aren't from Whittle's scale: #{Enum.join(scale, ", ")}."

      levels != Enum.uniq(levels) or levels != Enum.sort_by(levels, &Whittle.Large.Effort.rank/1) ->
        "has effort levels that aren't each once, lowest first."

      e["default"] not in levels ->
        "has an effort default that isn't one of its levels."

      e["send"] not in @sends ->
        "has an effort sent as #{inspect(e["send"])}. Whittle sends: #{Enum.join(@sends, ", ")}."

      true ->
        nil
    end
  end

  def effort_wrong(_), do: "has an effort that isn't levels, default and send."

  @doc """
  What's downloaded for it, model first, then its parts, and vision last, each `%{\"file\", \"size\",
  \"sha256\", \"url\"}`, where `file` is where it goes in the model's folder: a
  splash draft's files go in `draft/`.
  """
  def files(r) do
    [model | parts] = for f <- [r["model"] | r["parts"] || []], do: Map.put(f, "url", url(r, f, r["folder"]))

    drafts =
      case r["draft"] do
        nil ->
          []

        %{"files" => files} = d ->
          for f <- files,
              do: %{f | "file" => "draft/" <> f["file"]} |> Map.put("url", hub_url(d["repo"], d["revision"], f["file"]))

        d ->
          [Map.put(d, "url", url(r, d))]
      end

    vision = if v = r["vision"], do: [Map.put(v, "url", url(r, v))], else: []
    [model | parts] ++ drafts ++ vision
  end

  @doc "Where a splash draft's files go, in the model's folder."
  def draft_dir, do: "draft"

  @doc "How many bytes its files are."
  def bytes(r), do: Enum.sum_by(files(r), & &1["size"])

  @doc "Where a file of it is on Hugging Face, at the commit it's pinned to."
  def url(r, %{"file" => file}, folder \\ nil),
    do: hub_url(r["repo"], r["revision"], if(folder, do: folder <> "/" <> file, else: file))

  defp hub_url(repo, revision, file), do: "https://huggingface.co/#{repo}/resolve/#{revision}/#{file}"

  @doc "Bytes, as people say them: 16.4 GiB, 18 MB."
  def size(bytes) when bytes >= 1024 * 1024 * 1024, do: "#{Float.round(bytes / (1024 * 1024 * 1024), 1)} GiB"
  def size(bytes), do: "#{max(round(bytes / 1_000_000), 1)} MB"

  @doc "One line about it, for `whittle large`."
  def line(r),
    do:
      "#{String.pad_trailing(r["name"], 12)}#{r["title"]}: #{size(bytes(r))} to download, needs #{r["memory_gb"]} GB of memory. #{r["for"]}"
end
