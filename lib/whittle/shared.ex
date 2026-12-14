defmodule Whittle.Shared do
  @moduledoc """
  Adapters shared with models: taught once, on one Mac, and downloaded by
  everyone who adds the model, so its reader works from the first request.

  A tiny model's reader is taught to read requests, nothing about the Mac it
  was taught on, so an adapter `whittle train` taught one Mac fits any other
  with the same model. The orchestrator's fits any Mac with the same
  specialists, as the starter set gives.

  An adapter is weights only, `adapters.safetensors`, and the
  `adapter_config.json` that says how they're laid on its base: nothing in it
  is ever run. They're release assets of `filipecabaco/whittle-models`, too big
  for Git, and the index pins them, under a model's `"adapter"` and, for the
  orchestrator, at its top, as `"orchestrator"`:

      {"base": "mlx-community/Qwen3.5-0.8B-bf16",
       "fits": "af7e2c5f864ac83e",
       "files": {"adapter_config.json": {"url": "...", "sha256": "...", "size": 261},
                 "adapters.safetensors": {"url": "...", "sha256": "...", "size": 7213456}},
       "score": {"tests": 27, "rules": {...}, "before": {...}, "after": {...}},
       "trained": "2026-12-12"}

  `fits` is what it was taught for: a model's reader key (see
  `Whittle.Reads.Adapter.key/1`), so a model whose `reads` changed doesn't
  take it, or the orchestrator's fingerprint (see
  `Whittle.Orchestrator.Teach.fingerprint/1`), with the names of its
  `specialists`. `score` is how it did on the gate it passed: the model's
  tests.json, or, for the orchestrator, its routing and compound requests.

  Each file is downloaded from a GitHub release, its size and SHA-256 checked
  before it's kept, and only these two files are ever taken, at most #{div(64_000_000, 1_000_000)} MB
  in all. It's kept apart from what's taught here (see `Whittle.Reads.Adapter`
  and `Whittle.Orchestrator.Teach`), marked shared, and used only if its base
  and `fits` are this Mac's. One taught here is used instead only if it
  scored at least as well.
  """
  alias Whittle.{Index, Models}
  alias Whittle.Orchestrator.Teach
  alias Whittle.Reads.Adapter

  @files ~w(adapter_config.json adapters.safetensors)
  @most_bytes 64_000_000
  @most_config 64_000
  # What mlx_lm writes in an adapter's config, and Whittle's own teaching adds.
  @config_keys ~w(model num_layers lora_parameters fine_tune_type rank scale dropout layers iters batch_size learning_rate most_seconds use_dora)

  @doc "The files an adapter is, and the only ones taken."
  def files, do: @files

  @doc "The most an adapter may be, in bytes."
  def most_bytes, do: @most_bytes

  @doc "The bases an adapter can be for: the tiny and medium models."
  def bases, do: [Models.base(%{"size" => "tiny"}), Models.base(%{"size" => "medium"})]

  ## Whether a pin is right

  @doc """
  Why a pin isn't right, or nil. `kind` is `:model` or `:orchestrator`. Only
  one that passed its gate is right.
  """
  def wrong(pin, kind) when is_map(pin) and kind in [:model, :orchestrator] do
    keys = ~w(base fits files score trained) ++ if(kind == :orchestrator, do: ["specialists"], else: [])

    cond do
      (odd = Map.keys(pin) -- keys) != [] -> "has #{Enum.join(Enum.sort(odd), ", ")}, which an adapter's pin doesn't"
      (missing = keys -- Map.keys(pin)) != [] -> "has no #{Enum.join(missing, ", ")}"
      pin["base"] not in bases() -> "is for #{inspect(pin["base"])}, which isn't a base Whittle shares adapters for"
      not (is_binary(pin["fits"]) and pin["fits"] =~ ~r/\A[0-9a-f]{16}\z/) -> "doesn't say what it fits"
      not date?(pin["trained"]) -> "doesn't say when it was trained, as 2026-12-31"
      why = files_wrong(pin["files"]) -> why
      kind == :orchestrator and not specialists?(pin["specialists"]) -> "doesn't name the specialists it was taught for"
      why = score_wrong(pin["score"], kind) -> why
      true -> nil
    end
  end

  def wrong(_, _), do: "isn't a JSON object"

  defp date?(d), do: is_binary(d) and match?({:ok, _}, Date.from_iso8601(d))

  defp specialists?(list),
    do:
      is_list(list) and list != [] and length(list) <= 200 and
        Enum.all?(list, &(is_binary(&1) and &1 =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/))

  defp files_wrong(%{} = files) do
    cond do
      Enum.sort(Map.keys(files)) != @files ->
        "has files #{Enum.join(Enum.sort(Map.keys(files)), ", ")}, and an adapter is only #{Enum.join(@files, " and ")}"

      bad = Enum.find(@files, &file_wrong(&1, files[&1])) ->
        "has #{bad} #{file_wrong(bad, files[bad])}"

      Enum.sum(Enum.map(@files, &files[&1]["size"])) > @most_bytes ->
        "is bigger than #{div(@most_bytes, 1_000_000)} MB, more than any adapter Whittle takes"

      true ->
        nil
    end
  end

  defp files_wrong(_), do: "doesn't say its files"

  defp file_wrong(name, %{} = f) do
    cond do
      Map.keys(f) -- ~w(url sha256 size) != [] or map_size(f) != 3 ->
        "with something other than its url, sha256 and size"

      not url?(f["url"], name) ->
        "from somewhere other than a GitHub release, as https://github.com/OWNER/REPO/releases/download/TAG/#{name}"

      not (is_binary(f["sha256"]) and f["sha256"] =~ ~r/\A[0-9a-f]{64}\z/) ->
        "without a SHA-256"

      not (is_integer(f["size"]) and f["size"] > 0) ->
        "without its size"

      name == "adapter_config.json" and f["size"] > @most_config ->
        "too big for a config"

      true ->
        nil
    end
  end

  defp file_wrong(_, _), do: "not said"

  @doc "Whether an address is a GitHub release's asset, called `name`."
  def url?(url, name) when is_binary(url) do
    case Regex.run(
           ~r|\Ahttps://github\.com/([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9_][A-Za-z0-9_.-]{0,99})/releases/download/([A-Za-z0-9][A-Za-z0-9._-]{0,99})/([A-Za-z0-9_.-]+)\z|,
           url
         ) do
      [_, _, repo, tag, ^name] -> not String.contains?(repo <> tag, "..")
      _ -> false
    end
  end

  def url?(_, _), do: false

  defp score_wrong(%{"tests" => n, "rules" => r, "after" => a} = s, :model) do
    if is_integer(n) and n > 0 and right?(r) and right?(a) and is_integer(a["through"]) and
         (s["before"] == nil or is_map(s["before"])),
       do:
         if(passed?(s, :model),
           do: nil,
           else: "didn't pass its gate: it got fewer right than the rules alone, or let one wrong through"
         ),
       else: "doesn't say how it scored on its model's tests"
  end

  defp score_wrong(%{"routing" => r, "compound" => c} = s, :orchestrator) do
    if Enum.all?([r, c], &(is_map(&1) and right?(&1["trained"]) and right?(&1["decider"]) and is_integer(&1["trained"]["of"]))),
      do: if(passed?(s, :orchestrator), do: nil, else: "didn't pass its gate: it didn't do better than the decider"),
      else: "doesn't say how it scored on routing and compound requests"
  end

  defp score_wrong(_, _), do: "doesn't say how it scored"

  defp right?(m), do: is_map(m) and is_integer(m["right"]) and m["right"] >= 0

  @doc "Whether scores passed the gate a model's reader, or the orchestrator, is switched on by."
  def passed?(s, :model), do: Whittle.Reads.Score.passes?(%{"rules" => s["rules"], "with" => s["after"]})
  def passed?(s, :orchestrator), do: Whittle.Orchestrator.Score.better?(s, "trained")

  @doc """
  Whether an adapter's scores (`what`, as `:model` or `:orchestrator`) are at
  least as good as another's: as many right for as many asked, and, for a
  reader, no more let through wrongly. Nil scores are never.
  """
  def at_least?(mine, theirs, :model) do
    with %{"tests" => n, "after" => a} <- mine, %{"tests" => m, "after" => b} <- theirs do
      a["through"] <= b["through"] and a["right"] * m >= b["right"] * n
    else
      _ -> false
    end
  end

  def at_least?(mine, theirs, :orchestrator) do
    with %{"routing" => _, "compound" => _} <- mine, %{"routing" => _, "compound" => _} <- theirs do
      Enum.all?(["routing", "compound"], fn set ->
        a = mine[set]["trained"]
        b = theirs[set]["trained"]
        a["right"] * b["of"] >= b["right"] * a["of"]
      end)
    else
      _ -> false
    end
  end

  @doc "Whether a pin is for `model` as it is here: `:ok`, or `{:error, why}`."
  def fits(pin, model) do
    cond do
      pin["base"] != Models.base(model) ->
        {:error, "it's for #{pin["base"]}, and #{model["name"]} is made from #{Models.base(model)}"}

      pin["fits"] != Adapter.key(model) ->
        {:error, "it was taught for another version of #{model["name"]}'s reader"}

      true ->
        :ok
    end
  end

  @doc "Whether the orchestrator's pin is for this Mac's medium model and specialists."
  def fits_orchestrator(pin) do
    cond do
      pin["base"] != Models.base(%{"size" => "medium"}) ->
        {:error, "it's for #{pin["base"]}, and the medium model is #{Models.base(%{"size" => "medium"})}"}

      pin["fits"] != Teach.fingerprint() ->
        {:error,
         "it was taught for the starter set's specialists (#{Enum.join(pin["specialists"] || [], ", ")}), not the ones here. To teach one for these: whittle orchestrator teach"}

      true ->
        :ok
    end
  end

  ## Getting them

  @doc """
  Gets the shared adapters for the models named (`:all` for every one added)
  and the orchestrator's, if it fits, from the index, and says what happened,
  a line for each. Nothing that fails stops anything: a model works by its
  rules without its reader. Options: `:get`, as `Whittle.Index.all/1` takes it,
  for the index; `:download`, as `download/1`, for the adapters; `:orchestrator`,
  false to leave it, `:medium?`, whether the medium model is here, and `:stop`,
  in place of stopping the medium model's server so it's loaded with it.
  """
  def sync(names \\ :all, opts \\ []) do
    case Index.everything(opts[:get] || Index.getter()) do
      {:ok, %{models: list, orchestrator: orchestrator}} ->
        added = for m <- Models.all(), names == :all or m["name"] in names, do: m
        pins = Map.new(list, &{&1["name"], &1["adapter"]})

        lines =
          for m <- added, pin <- [pins[m["name"]]], is_map(pin) do
            case model(m, pin, opts) do
              {:ok, :current} ->
                nil

              {:ok, said} ->
                said

              {:skip, why} ->
                "#{m["name"]}'s shared adapter isn't used: #{why}. It works by its rules."

              {:error, why} ->
                "Couldn't get #{m["name"]}'s shared adapter: #{why} It works by its rules until then. To try again: whittle update"
            end
          end

        lines ++ [if(Keyword.get(opts, :orchestrator, true) and is_map(orchestrator), do: orchestrator_line(orchestrator, opts))]

      {:error, why} ->
        ["Couldn't read the index of shared adapters: #{why} Models work by their rules until then. To try again: whittle update"]
    end
    |> Enum.filter(&is_binary/1)
  end

  defp orchestrator_line(pin, opts) do
    medium? = Keyword.get_lazy(opts, :medium?, fn -> Whittle.Setup.downloaded?("medium") end)

    if medium? do
      case orchestrator(pin, opts) do
        {:ok, :current} -> nil
        {:ok, said} -> said
        # It's only for the starter set's specialists, so it's said in whittle check, not each time.
        {:skip, _} -> nil
        {:error, why} -> "Couldn't get the orchestrator's shared adapter: #{why} To try again: whittle update"
      end
    end
  end

  @doc """
  Gets a model's shared adapter, if its pin fits: `{:ok, said}`, `{:ok,
  :current}` when it's here already, `{:skip, why}` when it doesn't fit, or
  `{:error, why}`.
  """
  def model(model, pin, opts \\ []) do
    with nil <- wrong(pin, :model) |> as_error(),
         :ok <- fits(pin, model) |> skip(),
         to = Adapter.shared_path(model),
         false <- current?(to, pin, "meta.json") do
      meta = %{
        "shared" => true,
        "on" => true,
        "key" => pin["fits"],
        "base" => pin["base"],
        "score" => pin["score"],
        "trained" => pin["trained"],
        "sha256" => pin["files"]["adapters.safetensors"]["sha256"],
        "url" => pin["files"]["adapters.safetensors"]["url"]
      }

      Whittle.Progress.line("Getting #{model["name"]}'s shared adapter…")

      with :ok <- put(to, pin, "meta.json", meta, opts) do
        for old <- Path.wildcard(Path.join(Path.dirname(to), "*")), old != to, do: File.rm_rf!(old)
        a = pin["score"]["after"]

        {:ok,
         "#{model["name"]}'s reader has its shared adapter, trained #{pin["trained"]}: #{a["right"]} of #{pin["score"]["tests"]} right with it on its tests."}
      end
    else
      true -> {:ok, :current}
      other -> other
    end
  end

  @doc "Gets the orchestrator's shared adapter, if it fits, as `model/3` does."
  def orchestrator(pin, opts \\ []) do
    with nil <- wrong(pin, :orchestrator) |> as_error(),
         :ok <- fits_orchestrator(pin) |> skip(),
         to = Teach.shared_dir(),
         false <- current?(to, pin, "whittle.json") do
      meta = %{
        "shared" => true,
        "base" => pin["base"],
        "fingerprint" => pin["fits"],
        "specialists" => pin["specialists"],
        "scores" => pin["score"],
        "passed" => true,
        "date" => pin["trained"],
        "sha256" => pin["files"]["adapters.safetensors"]["sha256"],
        "url" => pin["files"]["adapters.safetensors"]["url"]
      }

      Whittle.Progress.line("Getting the orchestrator's shared adapter…")

      with :ok <- put(to, pin, "whittle.json", meta, opts) do
        # The server keeps what it was loaded with.
        if Teach.in_use() == to, do: (opts[:stop] || (&Whittle.Orchestrator.Server.stop/0)).()

        {:ok,
         "The orchestrator has its shared adapter, trained #{pin["trained"]} for these specialists. It's used once it's on: whittle orchestrator on"}
      end
    else
      true -> {:ok, :current}
      other -> other
    end
  end

  defp as_error(nil), do: nil
  defp as_error(why), do: {:error, "its pin #{why}."}

  defp skip(:ok), do: :ok
  defp skip({:error, why}), do: {:skip, why}

  # Here already, whole, and the same.
  defp current?(dir, pin, meta_file) do
    Enum.all?(@files, &File.regular?(Path.join(dir, &1))) and
      Models.read_json(Path.join(dir, meta_file), %{})["sha256"] == pin["files"]["adapters.safetensors"]["sha256"] and
      Enum.all?(@files, &(File.stat!(Path.join(dir, &1)).size == pin["files"][&1]["size"]))
  end

  # Downloaded and checked beside where it goes, then put there whole.
  defp put(to, pin, meta_file, meta, opts) do
    download = opts[:download] || Application.get_env(:whittle, :adapter_download, &download/1)

    with {:ok, got} <- fetch(pin, download), :ok <- verify(got, pin) do
      scratch = Path.join(Path.dirname(to), ".new-#{System.unique_integer([:positive])}")
      File.mkdir_p!(scratch)
      for {name, bytes} <- got, do: File.write!(Path.join(scratch, name), bytes)
      Models.write_json(Path.join(scratch, meta_file), meta)
      File.rm_rf!(to)
      File.rename!(scratch, to)
      :ok
    end
  end

  @doc "Downloads a pin's files with `download`, as `download/1`, and checks them, keeping nothing: `:ok` or `{:error, why}`."
  def downloaded(pin, download \\ &download/1) do
    with {:ok, got} <- fetch(pin, download), do: verify(got, pin)
  end

  # Each file's bytes, as they come, are reported as part of all of them, which the pin says.
  defp fetch(pin, download) do
    outer = Whittle.Progress.reporter()
    total = Enum.sum_by(@files, &(get_in(pin, ["files", &1, "size"]) || 0))

    @files
    |> Enum.reduce_while({:ok, %{}, 0}, fn name, {:ok, got, before} ->
      report =
        outer &&
          fn
            %{done: done} -> outer.(%{done: before + done, total: total, unit: :bytes})
            other -> outer.(other)
          end

      case Whittle.Progress.with(report, fn -> download.(pin["files"][name]["url"]) end) do
        {:ok, bytes} when is_binary(bytes) -> {:cont, {:ok, Map.put(got, name, bytes), before + byte_size(bytes)}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
    |> case do
      {:ok, got, _} -> {:ok, got}
      error -> error
    end
  end

  @doc """
  Whether what was downloaded is what was pinned: only the adapter's two files,
  each its size and SHA-256, a config for LoRA on its base, and weights laid out
  as safetensors are. `:ok` or `{:error, why}`.
  """
  def verify(got, pin) do
    cond do
      Enum.sort(Map.keys(got)) != @files ->
        {:error, "it isn't only #{Enum.join(@files, " and ")}, so it wasn't kept."}

      name = Enum.find(@files, &(byte_size(got[&1]) != pin["files"][&1]["size"])) ->
        {:error, "its #{name} isn't the size that was pinned, so it wasn't kept."}

      name = Enum.find(@files, &(Index.sha256(got[&1]) != pin["files"][&1]["sha256"])) ->
        {:error, "its #{name} isn't what was pinned, so it wasn't kept."}

      why = config_wrong(got["adapter_config.json"], pin["base"]) ->
        {:error, "its adapter_config.json #{why}, so it wasn't kept."}

      not safetensors?(got["adapters.safetensors"]) ->
        {:error, "its adapters.safetensors isn't weights as safetensors are, so it wasn't kept."}

      true ->
        :ok
    end
  end

  @doc "Why an adapter's config isn't one for LoRA on `base`, or nil."
  def config_wrong(text, base) do
    case JSON.decode(text) do
      {:ok, %{} = c} ->
        cond do
          (odd = Map.keys(c) -- @config_keys) != [] -> "has #{Enum.join(Enum.sort(odd), ", ")}, which an adapter's config doesn't"
          c["fine_tune_type"] not in [nil, "lora"] -> "isn't for LoRA"
          c["model"] not in [nil, base] -> "is for #{c["model"]}, not #{base}"
          true -> nil
        end

      _ ->
        "isn't a JSON object"
    end
  end

  @doc """
  Whether bytes are laid out as safetensors are: the length of a JSON header,
  the header, and each tensor's place in the rest. Nothing in it is run.
  """
  def safetensors?(<<n::little-unsigned-64, rest::binary>>) when n > 1 and n <= 100_000_000 and n <= byte_size(rest) do
    <<header::binary-size(^n), data::binary>> = rest

    case JSON.decode(header) do
      {:ok, %{} = h} ->
        Enum.all?(h, fn
          # MLX writes null.
          {"__metadata__", nil} ->
            true

          {"__metadata__", m} ->
            is_map(m) and Enum.all?(m, fn {k, v} -> is_binary(k) and is_binary(v) end)

          {_, %{"dtype" => d, "shape" => s, "data_offsets" => [a, b]}} ->
            is_binary(d) and is_list(s) and is_integer(a) and is_integer(b) and 0 <= a and a <= b and b <= byte_size(data)

          _ ->
            false
        end) and map_size(Map.delete(h, "__metadata__")) > 0

      _ ->
        false
    end
  end

  def safetensors?(_), do: false

  @doc """
  An asset from a GitHub release, following GitHub's redirect to where it's
  kept, and never more than #{div(@most_bytes, 1_000_000)} MB: `{:ok, bytes}` or `{:error, why}`.
  """
  def download(url) do
    collect = fn {:data, data}, {req, resp} ->
      got = Req.Response.get_private(resp, :got, [])
      size = Req.Response.get_private(resp, :size, 0) + byte_size(data)
      resp = resp |> Req.Response.put_private(:got, [got | data]) |> Req.Response.put_private(:size, size)
      Whittle.Progress.report(%{done: size})
      if size > @most_bytes, do: {:halt, {req, Req.Response.put_private(resp, :too_big, true)}}, else: {:cont, {req, resp}}
    end

    case Req.get(url,
           retry: false,
           redirect: true,
           max_redirects: 5,
           redirect_log_level: false,
           decode_body: false,
           receive_timeout: 60_000,
           into: collect
         ) do
      {:ok, %{status: 200} = resp} ->
        if Req.Response.get_private(resp, :too_big),
          do: {:error, "it's bigger than #{div(@most_bytes, 1_000_000)} MB."},
          else: {:ok, resp |> Req.Response.get_private(:got, []) |> IO.iodata_to_binary()}

      {:ok, %{status: 404}} ->
        {:error, "it isn't there: #{url}."}

      {:ok, %{status: status}} ->
        {:error, "GitHub said #{status} for #{url}."}

      {:error, _} ->
        {:error, "Couldn't reach GitHub. Is this Mac online?"}
    end
  end

  ## Sharing them

  @doc """
  Packs the adapter taught here for `name`, a model added here or
  `"orchestrator"`, to be shared: its two files in `out/NAME/`, and its pin in
  `out/NAME.json`, with the address each file will have once it's uploaded to
  a release of `repo`. Only one that passed its gate is packed. Gives
  `{:ok, pin, said}`, where `said` has the commands to publish it.
  """
  def package(name, out, opts \\ []) do
    repo = opts[:repo] || Index.upstream()

    with true <-
           repo =~ ~r|\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z| ||
             {:error, "Say the repository as owner/name."},
         {:ok, from, pin} <- taught(name) do
      dir = Path.join(out, name)
      File.rm_rf!(dir)
      File.mkdir_p!(dir)
      for f <- @files, do: File.cp!(Path.join(from, f), Path.join(dir, f))

      with nil <- config_wrong(File.read!(Path.join(dir, "adapter_config.json")), pin["base"]) |> as_error(),
           true <-
             safetensors?(File.read!(Path.join(dir, "adapters.safetensors"))) ||
               {:error, "Its adapters.safetensors isn't safetensors."} do
        sha = Index.sha256(File.read!(Path.join(dir, "adapters.safetensors")))
        tag = "adapter-#{name}-#{binary_part(sha, 0, 8)}"

        files =
          Map.new(@files, fn f ->
            bytes = File.read!(Path.join(dir, f))

            {f,
             %{
               "url" => "https://github.com/#{repo}/releases/download/#{tag}/#{f}",
               "sha256" => Index.sha256(bytes),
               "size" => byte_size(bytes)
             }}
          end)

        pin = Map.put(pin, "files", files)
        kind = if name == "orchestrator", do: :orchestrator, else: :model

        with nil <- wrong(pin, kind) |> as_error() do
          file = Path.join(out, "#{name}.json")
          File.write!(file, Index.format(pin))
          {:ok, pin, said(name, pin, repo, tag, dir, file)}
        end
      end
    end
  end

  # The adapter taught here, and its pin without its files, if it passed.
  defp taught("orchestrator") do
    from = Whittle.Orchestrator.Server.adapter()
    meta = Models.read_json(Path.join(from, "whittle.json"), %{})

    cond do
      not Enum.all?(@files, &File.regular?(Path.join(from, &1))) ->
        {:error, "There's no orchestrator adapter taught here. Teach one: whittle orchestrator teach"}

      meta["shared"] || meta["passed"] != true ->
        {:error, "The orchestrator's adapter here didn't pass its gate, so it isn't shared."}

      meta["fingerprint"] != Teach.fingerprint() ->
        {:error,
         "The orchestrator's adapter was taught for other specialists than are here now. Teach it again first: whittle orchestrator teach"}

      true ->
        {:ok, from,
         %{
           "base" => Models.base(%{"size" => "medium"}),
           "fits" => meta["fingerprint"],
           "specialists" => Enum.map(Whittle.Orchestrator.Tools.specialists(), & &1.model),
           "score" => meta["scores"],
           "trained" => meta["date"]
         }}
    end
  end

  defp taught(name) do
    with {:ok, model} <- Models.find(name),
         from when is_binary(from) <-
           Adapter.trained(model) || {:error, "#{name} has no adapter taught here. Teach one: whittle train #{name}"},
         meta = Models.read_json(Path.join(from, "meta.json"), %{}),
         true <- meta["on"] == true || {:error, "#{name}'s adapter didn't pass its gate, so it isn't shared."} do
      {:ok, from,
       %{
         "base" => Models.base(model),
         "fits" => Adapter.key(model),
         "score" => meta["score"],
         "trained" => meta["date"] || modified(Path.join(from, "adapters.safetensors"))
       }}
    end
  end

  defp modified(file) do
    {{y, m, d}, _} = File.stat!(file, time: :universal).mtime
    Date.new!(y, m, d) |> Date.to_iso8601()
  end

  defp said(name, pin, repo, tag, dir, file) do
    size = Float.round(Enum.sum(Enum.map(@files, &pin["files"][&1]["size"])) / 1_000_000, 1)

    """
    Packed #{name}'s adapter, #{size} MB, trained #{pin["trained"]}, for #{pin["base"]}, fitting #{pin["fits"]}:
      #{Path.join(dir, "adapters.safetensors")}  sha256 #{pin["files"]["adapters.safetensors"]["sha256"]}
      #{Path.join(dir, "adapter_config.json")}  sha256 #{pin["files"]["adapter_config.json"]["sha256"]}
    Its pin: #{file}

    To publish it, upload the files to a release, then commit the pin as adapters/#{name}.json in #{repo}:
      gh release create #{tag} --repo #{repo} --latest=false --title "#{name} adapter #{String.replace_prefix(tag, "adapter-#{name}-", "")}" --notes "#{notes(name, pin)}" #{Path.join(dir, "adapter_config.json")} #{Path.join(dir, "adapters.safetensors")}
      cp #{file} WHITTLE_MODELS/adapters/#{name}.json\
    """
  end

  defp notes(name, pin) do
    {what, with} =
      if name == "orchestrator",
        do: {"The orchestrator's adapter", "for the starter set's specialists"},
        else: {"#{name}'s reader adapter", "with the model"}

    "#{what}, LoRA weights for #{pin["base"]}, trained #{pin["trained"]}. Pinned by SHA-256 in index.json; Whittle downloads it #{with}."
  end
end
