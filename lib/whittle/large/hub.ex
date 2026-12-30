defmodule Whittle.Large.Hub do
  @moduledoc """
  Adds a large model from its page on Hugging Face, with no recipe written for
  it: `whittle large add https://huggingface.co/OWNER/NAME`, or `OWNER/NAME`.
  `:QUANT` after it says which of its GGUF files, such as `:Q5_K_M`.

  It reads what the repository says it has, and takes the first of these:

    * a LoRA adapter for a large model that's here already, run by splash. Only
      the adapter is downloaded, and the model's own files are used as they are;
    * GGUF files. It's made into a recipe (`Whittle.Large.Recipe`), checked and
      installed as any other. One made from a model that's here on splash runs
      as that does, with its draft; any other runs on llama.cpp.

  Anything else is refused, and it says which repositories have it as GGUF.
  Nothing in a repository is ever run: only `.gguf` files, and an adapter's
  `adapter_config.json` and `adapter_model.safetensors`, are downloaded, each
  pinned to the commit, size and SHA-256 that Hugging Face gives.
  """
  alias Whittle.{Large, Models, Teacher}
  alias Whittle.Large.{LlamaCpp, Recipe}

  @hub "https://huggingface.co/"
  @repo ~r|\A([A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99})(?::([A-Za-z0-9_]{1,30}))?\z|
  # The best of its size first: about 4 bits a weight, which is what fits.
  @quants ~w(UD-Q4_K_M Q4_K_M Q4_K_S IQ4_NL IQ4_XS Q4_K Q4_0)
  @adapter ~w(adapter_config.json adapter_model.safetensors)
  # How far back what a model was made from is followed.
  @hops 3
  @gb 1024 * 1024 * 1024

  @doc "Whether `text` is a Hugging Face repository, or a link to one: `{:ok, repo, quant or nil}` or `:error`."
  def repo(text) do
    path =
      text
      |> String.replace(~r{\Ahttps?://(www\.)?(huggingface\.co|hf\.co)/}, "")
      |> String.replace(~r{[?#].*\z}, "")
      |> String.replace(~r{/(tree|blob|resolve)/.*\z}, "")
      |> String.trim_trailing("/")

    case Regex.run(@repo, path) do
      [_, repo] -> if String.contains?(repo, ".."), do: :error, else: {:ok, repo, nil}
      [_, repo, quant] -> if String.contains?(repo, ".."), do: :error, else: {:ok, repo, quant}
      nil -> :error
    end
  end

  @doc """
  Adds the model at `link`. Options are `Whittle.Large.install/2`'s, with
  `:name`, what to call it, and `:hub`, how Hugging Face's API is read, as
  `hub.(path)`, which gives `{:ok, json}` or `{:error, why}`: for tests.
  """
  def add(link, opts \\ []) do
    hub = opts[:hub] || (&read/1)

    with {:ok, repo, quant} <- known(link),
         {:ok, found} <- look(repo, hub),
         {:ok, plan} <- plan(found, quant, opts[:name], hub) do
      # What to type to agree to the same thing without being asked.
      again =
        Enum.join([repo] ++ if(quant, do: [":", quant], else: []) ++ if(opts[:name], do: [" --name ", opts[:name]], else: []))

      case plan do
        {:adapter, a} -> adapt(a, again, opts)
        {:recipe, r, note} -> Large.install_recipe(r, Keyword.put(opts, :note, Map.put(note, :link, again)))
      end
    end
  end

  defp known(link) do
    with :error <- repo(link), do: {:error, "Give a Hugging Face model, such as https://huggingface.co/OWNER/NAME."}
  end

  # What Hugging Face says of a repository: its commit, its card and its files.
  defp look(repo, hub) do
    with {:ok, %{"id" => id, "sha" => sha} = found} <- hub.("models/#{repo}?blobs=true") do
      if found["gated"] in [nil, false],
        do: {:ok, Map.merge(found, %{"repo" => id, "sha" => sha, "files" => files(found["siblings"])})},
        else: {:error, "#{id} asks you to agree to its terms on Hugging Face first, which Whittle can't do for you."}
    else
      {:ok, _} -> {:error, "Hugging Face's answer about #{repo} wasn't one Whittle understands."}
      error -> error
    end
  end

  defp files(list) do
    for %{"rfilename" => name, "size" => size} = f <- list || [], is_binary(name), is_integer(size) do
      %{"path" => name, "file" => Path.basename(name), "size" => size, "sha256" => get_in(f, ["lfs", "sha256"])}
    end
  end

  ## What it is

  defp plan(found, quant, name, hub) do
    made = made_from(found, hub)
    base = base(made)
    folders = if quant, do: [], else: adapters(found["files"])
    ggufs = Enum.filter(found["files"], &String.ends_with?(&1["path"], ".gguf"))

    cond do
      folders != [] and base != nil and base["kind"] == "splash" and is_binary(base["file"]) ->
        adapter(found, folders, base, name)

      weights(ggufs) != [] ->
        recipe(found, ggufs, quant, base, name)

      folders != [] ->
        {:error,
         "#{found["repo"]} changes another model, #{List.first(made) || "which it doesn't name"}. " <>
           "Whittle can add it once that model is here and runs on splash. See: whittle large"}

      true ->
        {:error, elsewhere(found["repo"], hub)}
    end
  end

  # What it says it was made from, nearest first: its card's base_model, and theirs.
  defp made_from(found, hub, hops \\ @hops)
  defp made_from(_, _, 0), do: []

  defp made_from(found, hub, hops) do
    case List.wrap(get_in(found, ["cardData", "base_model"])) do
      [base | _] when is_binary(base) ->
        with {:ok, ^base, nil} <- repo(base), {:ok, %{} = next} <- hub.("models/#{base}") do
          [base | made_from(next, hub, hops - 1)]
        else
          _ -> [base]
        end

      _ ->
        []
    end
  end

  # The large model here that's one of `made`: its repository is that one's, or that one's as GGUF.
  defp base(made) do
    bare = &(&1 |> String.split(":") |> hd() |> String.downcase() |> String.replace_suffix("-gguf", ""))
    made = Enum.map(made, bare)

    Teacher.all()
    |> Enum.sort()
    |> Enum.find_value(fn {name, e} ->
      if is_binary(e["model"]) and bare.(e["model"]) in made and e["adapter"] == nil, do: Map.put(e, "name", name)
    end)
  end

  # Said when there's nothing here Whittle can run.
  defp elsewhere(repo, hub) do
    said = "#{repo} has no GGUF files, and isn't an adapter for a model that's here, so Whittle can't run it."

    case hub.("models?filter=base_model:quantized:#{repo}&sort=downloads&direction=-1&limit=20") do
      {:ok, list} when is_list(list) ->
        case for(%{"id" => id, "tags" => tags} <- list, "gguf" in tags, {:ok, ^id, nil} <- [repo(id)], do: id) do
          [] -> said
          ids -> said <> " These have it as GGUF:\n" <> Enum.map_join(Enum.take(ids, 5), "\n", &"  whittle large add #{&1}")
        end

      _ ->
        said
    end
  end

  ## An adapter

  # The folders with a whole PEFT adapter in them.
  defp adapters(files) do
    files
    |> Enum.group_by(&Path.dirname(&1["path"]))
    |> Enum.filter(fn {_, in_it} -> Enum.all?(@adapter, fn f -> Enum.any?(in_it, &(&1["file"] == f)) end) end)
    |> Enum.sort()
  end

  defp adapter(found, [{_, files}], base, name) do
    files = for f <- files, f["file"] in @adapter, do: f

    with {:ok, name} <- named(name, base["name"] <> "-" <> new_words(found["repo"], base["model"])) do
      {:ok, {:adapter, %{name: name, repo: found["repo"], sha: found["sha"], license: license(found), files: files, base: base}}}
    end
  end

  defp adapter(found, folders, _, _),
    do: {:error, "#{found["repo"]} has #{length(folders)} adapters, and Whittle can't tell which is the model."}

  # The words of its name that the model it changes doesn't have, such as thinkingless.
  defp new_words(repo, model) do
    words = &(&1 |> String.split("/") |> List.last() |> String.downcase() |> String.split(~r/[^a-z0-9.]+/, trim: true))

    case words.(repo) -- words.(model) do
      [] -> "adapted"
      new -> Enum.join(new, "-")
    end
  end

  defp adapt(a, again, opts) do
    dir = Path.join(Large.dir(a.name), "adapter")
    bytes = Enum.sum_by(a.files, & &1["size"])

    question =
      "#{a.repo} is a change to #{a.base["name"]}, which is here already#{licensed(a.license)}.\n" <>
        "This downloads #{small(bytes)} from Hugging Face, into #{dir}, and uses #{a.base["name"]}'s files, which stay as they are. " <>
        "#{untried()} Go ahead? [y/N] "

    with :ok <- unclaimed(a.name),
         :ok <- Large.agree(question, "whittle large add #{again} --yes", opts),
         :ok <- fetched(a, dir, opts[:fetch] || (&Large.fetch/2)),
         {:ok, renamed} <- renamed(Path.join(dir, "adapter_model.safetensors")) do
      keep =
        for key <- ~w(model file draft vision context sampling thinking runtime), v = a.base[key], do: {String.to_atom(key), v}

      with {:ok, said} <- Teacher.add(a.name, "splash", keep ++ [adapter: dir, port: opts[:port]]) do
        if level = a.base["effort"], do: Teacher.effort(a.name, level)

        {:ok, "#{said}#{renamed} Try: whittle run \"/large:#{a.name} hello\""}
      end
    end
  end

  # Each checked before it's kept. The small one isn't in Hugging Face's large file store, so it has no
  # SHA-256 there: its size is checked, and splash checks what's in it.
  defp fetched(a, dir, fetch) do
    File.mkdir_p!(dir)

    Enum.reduce_while(a.files, :ok, fn f, :ok ->
      path = Path.join(dir, f["file"])
      part = path <> ".part"
      File.rm(part)

      with :ok <- fetch.("#{@hub}#{a.repo}/resolve/#{a.sha}/#{f["path"]}", part),
           true <- match?({:ok, %{size: size}} when size == :erlang.map_get("size", f), File.stat(part)) || :wrong,
           true <- f["sha256"] in [nil, Large.sha256(part)] || :wrong do
        File.rename!(part, path)
        {:cont, :ok}
      else
        :wrong ->
          File.rm(part)
          {:halt, {:error, "#{f["file"]} isn't what Hugging Face says it is, so it was deleted. Try again."}}

        error ->
          {:halt, error}
      end
    end)
  end

  # PEFT names what an adapter changes base_model.model. and then its place in the model, which starts with
  # model. too. Some leave that one out, and splash then finds nothing it knows. The names are put right, and
  # the numbers, which come after them in the file, are copied as they are.
  defp renamed(path) do
    with <<size::little-64, rest::binary>> when size <= byte_size(rest) <- File.read!(path),
         <<header::binary-size(^size), numbers::binary>> = rest,
         {:ok, %{} = named} <- JSON.decode(header) do
      put_right =
        Map.new(named, fn {name, at} ->
          {String.replace(name, ~r/\Abase_model\.model\.(?=(language_model|layers)\.)/, "base_model.model.model."), at}
        end)

      if put_right == named do
        {:ok, ""}
      else
        header = JSON.encode!(put_right)
        # The numbers start at a multiple of 8, as the format asks.
        header = header <> String.duplicate(" ", rem(8 - rem(byte_size(header), 8), 8))
        File.write!(path <> ".part", [<<byte_size(header)::little-64>>, header, numbers])
        File.rename!(path <> ".part", path)

        {:ok,
         " Its author named its parts in a way splash doesn't read, so Whittle corrected the names. Its numbers are untouched."}
      end
    else
      _ ->
        File.rm(path)
        {:error, "The adapter isn't a safetensors file, so it was deleted."}
    end
  end

  ## GGUF files

  # The model's own: not a draft, a projector, an adapter or what it was measured with.
  defp weights(ggufs) do
    Enum.reject(ggufs, fn f ->
      f["path"] =~ ~r{(^|/)adapters?/} or f["file"] =~ ~r/\A(mmproj|dflash|dspark|mtp|draft|imatrix)|imatrix\.gguf\z|lora/i
    end)
  end

  defp recipe(found, ggufs, quant, base, name) do
    with {:ok, [model | parts]} <- pick(weights(ggufs), quant, found["repo"]),
         :ok <- runs(get_in(found, ["gguf", "architecture"]), base),
         {:ok, name} <- named(name, called(found["repo"], base)) do
      splash = base && base["kind"] == "splash" && base["draft"]
      vision = if parts == [] and Path.dirname(model["path"]) == ".", do: vision(ggufs)
      all = Enum.sum_by([model, vision | parts], &((&1 && &1["size"]) || 0))
      folder = Path.dirname(model["path"])

      r =
        %{
          "name" => name,
          "title" =>
            found["repo"] |> String.split("/") |> List.last() |> String.replace_suffix("-GGUF", "") |> String.slice(0, 80),
          "for" => "Added from Hugging Face by its address.",
          "license" => license(found),
          "runtime" => if(splash, do: "splash", else: "llama.cpp"),
          # Its files, and room for what it reads and for everything else that's open.
          "memory_gb" => ceil(all * 1.2 / @gb + 8),
          "repo" => found["repo"],
          "revision" => found["sha"],
          "folder" => if(folder != ".", do: folder),
          "model" => pinned(model),
          "parts" => if(parts != [], do: Enum.map(parts, &pinned/1)),
          "vision" => vision && pinned(vision),
          "sampling" => base["sampling"],
          "effort" => base["thinking"]
        }
        |> Map.reject(fn {_, v} -> is_nil(v) end)

      case Recipe.check(r) do
        {:ok, r} -> {:ok, {:recipe, r, %{said: untried(), draft: splash || nil, effort: base["effort"]}}}
        {:error, why} -> {:error, "Whittle can't add #{found["repo"]}: it #{why}"}
      end
    end
  end

  defp pinned(f), do: Map.take(f, ~w(file size sha256))

  # The files of the quant asked for, or of the best that's there, first part first.
  defp pick(files, quant, repo) do
    named = fn q -> Enum.filter(files, &(&1["file"] =~ ~r/(^|[-._])#{Regex.escape(q)}(-\d{5}-of-\d{5})?\.gguf\z/i)) end
    order = if quant, do: [quant], else: @quants
    whole = &Regex.replace(~r/(-\d{5}-of-\d{5})?\.gguf\z/, &1["path"], "")

    case Enum.find_value(order, &if((found = named.(&1)) != [], do: found)) || (quant == nil && files) do
      [_ | _] = found ->
        case found |> Enum.group_by(whole) |> Map.values() do
          [one] -> {:ok, Enum.sort_by(one, & &1["file"])}
          _ -> {:error, which(files, repo)}
        end

      _ ->
        {:error, "There's no #{quant} in #{repo}. " <> which(files, repo)}
    end
  end

  defp which(files, repo) do
    names = files |> Enum.map(&"  #{&1["path"]} (#{Recipe.size(&1["size"])})") |> Enum.sort()
    "Say which of its files, by the end of its name, as in: whittle large add #{repo}:Q4_K_M\n" <> Enum.join(names, "\n")
  end

  # The smaller of the good ones: 8 bits, else 16.
  defp vision(ggufs) do
    all = Enum.filter(ggufs, &(&1["path"] =~ ~r/\Ammproj/i))
    Enum.find_value(~w(Q8_0 BF16 F16), fn q -> Enum.find(all, &(&1["file"] =~ ~r/#{q}\.gguf\z/i)) end) || List.first(all)
  end

  # Whether what would run it knows its kind. llama.cpp has the names of those it knows in its library.
  defp runs(arch, base) do
    library = Path.join(Path.dirname(LlamaCpp.server()), "libllama.dylib")

    with true <- is_binary(arch) and not match?(%{"kind" => "splash"}, base),
         {:ok, bytes} <- File.read(library),
         :nomatch <- :binary.match(bytes, <<0, arch::binary, 0>>) do
      {:error, "It's a kind of model (#{arch}) that Whittle's #{LlamaCpp.named()} can't run yet. Nothing was downloaded."}
    else
      _ -> :ok
    end
  end

  ## What it's called, and what's said

  defp named(nil, name), do: named(name, name)

  defp named(name, _) do
    if name =~ ~r/\A[a-z0-9][a-z0-9._-]{0,31}\z/,
      do: {:ok, name},
      else: {:error, "Give it a short name with --name, up to 32 lowercase letters, digits, dots and dashes."}
  end

  # By the model it was made from, when that's here, and what's new in its name. That can be the end of a
  # long one, which `short/1` would leave out.
  defp called(repo, nil), do: short(repo)

  defp called(repo, base) do
    name = base["name"] <> "-" <> (repo |> String.replace_suffix("-GGUF", "") |> new_words(base["model"]))
    if String.length(name) <= 32, do: name, else: short(repo)
  end

  # As much of the repository's name as fits, whole words, from the start.
  defp short(repo) do
    repo
    |> String.split("/")
    |> List.last()
    |> String.downcase()
    |> String.replace_suffix("-gguf", "")
    |> String.split(~r/[^a-z0-9.]+/, trim: true)
    |> Enum.reduce_while("", fn word, name ->
      longer = if name == "", do: word, else: name <> "-" <> word
      if String.length(longer) <= 32, do: {:cont, longer}, else: {:halt, name}
    end)
  end

  # A small model's name is taken, and so is another large one's.
  defp unclaimed(name) do
    cond do
      match?({:ok, _}, Models.find(name)) -> {:error, "There's a small model called #{name}. Give this one another with --name."}
      match?(%{"adapter" => _}, Teacher.all()[name]) or Teacher.all()[name] == nil -> :ok
      true -> {:error, "There's a large model called #{name}. Give this one another with --name."}
    end
  end

  # As its card says: "other" has its name beside it.
  defp license(found) do
    card = found["cardData"] || %{}
    said = if card["license"] == "other", do: card["license_name"] || "other", else: card["license"]
    if is_binary(said) and said =~ ~r/\A[a-z0-9][a-z0-9.+-]{0,39}\z/, do: said
  end

  defp licensed(nil), do: ", and doesn't say its license"
  defp licensed(license), do: " (license: #{license})"

  defp untried, do: "Nobody has checked it for Whittle: it's as its author put it there."

  defp small(bytes) when bytes < 1_000_000, do: "#{ceil(bytes / 1000)} KB"
  defp small(bytes), do: Recipe.size(bytes)

  ## Reading Hugging Face

  # Its public API, with nothing about this Mac or who's asking.
  defp read(path) do
    case Req.get(@hub <> "api/" <> path, receive_timeout: 30_000, retry: :transient, max_retries: 2) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      # It says 401 for one that isn't there, as it does for a private one.
      {:ok, %{status: s}} when s in [401, 403, 404] -> {:error, "There's no such model on Hugging Face, or it's private."}
      {:ok, %{status: s}} -> {:error, "Hugging Face said #{s}. Try again in a while."}
      {:error, _} -> {:error, "Couldn't reach huggingface.co. Is this Mac online?"}
    end
  end
end
