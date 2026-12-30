defmodule Whittle.Engine do
  @moduledoc """
  What runs each model. MLX, through Whittle's own Python, is the default for
  the small sizes, run in-process, and the only one that trains, so a trained
  model always runs there. Each size can be run by something else instead, and
  so is each large model (see `Whittle.Teacher`):

    * `llama.cpp`, `splash` or `mlx` (`mlx_lm.server`, in Whittle's own
      Python): Whittle starts the server when it's wanted, offline and reaching
      nothing but its own address on this Mac. It isn't tied to the Whittle that
      started it: any Whittle of yours uses it, and it stops itself once it's
      been unused for an hour (`whittle engine idle MINUTES`), or with
      `whittle engine stop`. `model` is what the server is told to load.
      A large model installed from a recipe (`Whittle.Large`) runs on
      llama.cpp or splash from its own files instead: `file`, its weights,
      and maybe `draft`, a drafter (for splash, the folder it's in), with
      `context`, `speculative` (llama.cpp only) and `sampling`, and
      `runtime`, the `llama-server` or splash folder Whittle downloaded for it.
    * `openai`: any server already running behind an OpenAI-style address on
      this Mac, such as Ollama, LM Studio or vLLM. If it wants a key, `--key-from
      FILE` says where it's kept.

  They're kept in `~/.whittle/engines.json`: the small sizes by size, and the
  large models under `large`, by name.

  Anyone on this Mac can listen at 127.0.0.1, so a server Whittle starts must be
  Whittle's. llama.cpp and splash get a key, made once in
  `~/.whittle/engine-key`, which only you can read. It's given to the server in
  its environment (`LLAMA_API_KEY`, `SPLASH_API_KEY`), never on its command
  line, where `ps` shows it to everyone. Every request carries it, and a server
  at that address that answers without it isn't used. `mlx_lm.server` takes no
  key, so it's owned by process instead: it's used only if what listens at its
  port was started by a Whittle of yours, through `priv/keep.sh` and `serve.sh`
  with that port. Another user can't pass for you, and you are
  already trusted with everything Whittle has.
  """
  import Whittle.Said, only: [plural: 2]

  alias Whittle.{Engine.OpenAI, Engine.Served, Models}

  @kinds ~w(mlx llama.cpp splash openai)
  # What a llama.cpp or splash from a recipe has. See `Whittle.Large.Recipe`.
  @files ~w(file draft vision adapter context speculative sampling runtime)
  @ports %{"tiny" => 8091, "medium" => 8092}
  # How long a server Whittle starts stays loaded with nobody using it.
  @idle_minutes 60

  @doc "Each small size that doesn't run on MLX, and what it runs on."
  def all, do: Map.take(stored(), Map.keys(@ports))

  @doc "All of `engines.json`: the sizes, and the large models."
  def stored, do: Models.read_json(file(), %{})

  @doc "Keeps all of `engines.json`."
  def store(all), do: Models.write_json(file(), all)

  @doc """
  Has `size` run on `kind`. Options: `:model`, what the server loads (or, for
  `openai`, its name for it), `:at`, an `openai` server's address, `:key_from`,
  the file with its key, and `:port`.
  """
  def put(size, kind, opts \\ []) do
    cond do
      not is_map_key(@ports, size) ->
        {:error, "Say which size: #{@ports |> Map.keys() |> Enum.join(" or ")}. Large models are set with: whittle large add"}

      kind == "mlx" ->
        save(Map.delete(stored(), size), "#{size} runs on MLX.")

      true ->
        with {:ok, engine} <- build(kind, Keyword.put_new(opts, :port, @ports[size])),
             :ok <- free(engine, size),
             do: save(Map.put(stored(), size, engine), "#{size} runs on #{describe(engine)}.")
    end
  end

  @doc """
  The ports on this Mac the engines in `engines.json` use, all but `except`'s:
  a size, or `{:large, name}`. With `started: true`, only those Whittle starts.
  """
  def ports(except \\ nil, opts \\ []) do
    sizes = for {size, %{} = e} <- all(), size != except, do: e
    large = for {name, %{} = e} <- Whittle.Teacher.all(), {:large, name} != except, do: e
    orchestrator = if except != :orchestrator, do: [Whittle.Orchestrator.Server.engine()], else: []
    for e <- sizes ++ large ++ orchestrator, !opts[:started] or start(e) != nil, port = port(e), do: port
  end

  @doc """
  Those Whittle starts, each with what it's called: `{\"tiny\", engine}`, a
  large model's name or `{\"the orchestrator\", engine}`.
  """
  def started do
    orchestrator = [{"the orchestrator", Whittle.Orchestrator.Server.engine()}]

    for {_, e} = named <- Enum.sort(all()) ++ Enum.sort(Whittle.Teacher.all()) ++ orchestrator,
        start(e) != nil,
        do: named
  end

  @doc """
  `:ok` unless a server Whittle starts would share a port with another model,
  or why. Servers you run may share one. `self` is as for `ports/1`.
  """
  def free(engine, self) do
    if port(engine) in ports(self, started: start(engine) == nil),
      do: {:error, "Port #{port(engine)} is taken by another model. Give it another with --port N."},
      else: :ok
  end

  defp port(%{"at" => at}), do: URI.parse(at).port
  defp port(%{"port" => port}) when is_integer(port), do: port
  defp port(_), do: nil

  @doc """
  An engine from what was said, checked: `{:ok, engine}` or `{:error, why}`.
  For llama.cpp and splash, `:file`, `:draft`, `:vision`, `:context`, `:speculative`,
  `:sampling` and `:runtime` are as a recipe has them: see `Whittle.Large`. `:adapter` is
  the folder of a LoRA adapter splash runs the model with: see `Whittle.Large.Hub`. `:thinking`
  is a recipe's `effort`, for any kind: see `Whittle.Large.Effort`.
  """
  def build(kind, opts) do
    key_from = if opts[:key_from] && kind == "openai", do: Path.expand(opts[:key_from])

    engine =
      %{"kind" => kind, "model" => opts[:model], "at" => opts[:at], "port" => opts[:port], "key_from" => key_from}
      |> Map.merge(Map.new(@files, &{&1, opts[String.to_atom(&1)]}))
      # How much it can be told to think first, from its recipe. See `Whittle.Large.Effort`.
      |> Map.put("thinking", opts[:thinking])
      # Where it was downloaded to, as Whittle may later be started with another cache.
      |> Map.put("hub", if(kind == "mlx", do: hub(opts[:model])))
      |> Map.reject(fn {_, v} -> v in [nil, ""] end)

    cond do
      kind not in @kinds ->
        {:error, "Say which engine: #{Enum.join(@kinds, ", ")}."}

      kind == "openai" and not local?(engine["at"]) ->
        {:error, "Give an address on this Mac, such as --at http://localhost:1234/v1."}

      kind != "openai" and (opts[:at] || opts[:key_from]) != nil ->
        {:error, "--at and --key-from are for a server you run (openai). Whittle starts #{kind} itself: give it --port N."}

      kind != "openai" and engine["model"] == nil ->
        {:error,
         "Say which model it loads, such as unsloth/Qwen3.5-0.8B-GGUF:Q8_0, or mlx-community/Qwen3.5-9B-MLX-4bit for mlx."}

      not (is_nil(engine["port"]) or engine["port"] in 1024..65535) ->
        {:error, "Give a port from 1024 to 65535."}

      key_from != nil and not File.regular?(key_from) ->
        {:error, "There's no file at #{key_from}."}

      why = files_wrong(engine) ->
        {:error, why}

      why = Whittle.Large.Recipe.effort_wrong(engine["thinking"]) ->
        {:error, "It #{why}"}

      true ->
        {:ok, engine}
    end
  end

  defp files_wrong(engine) do
    given = Enum.filter(@files, &is_map_key(engine, &1))

    cond do
      given == [] ->
        nil

      engine["kind"] not in ~w(llama.cpp splash) ->
        "Only llama.cpp and splash run a model from its files."

      not Enum.all?(["file", "runtime"], &is_map_key(engine, &1)) ->
        "A model from its files needs the file and the #{if engine["kind"] == "splash", do: "splash", else: "llama-server"} that runs it."

      engine["kind"] != "splash" and is_map_key(engine, "adapter") ->
        "Only splash runs a model with an adapter."

      engine["kind"] == "splash" and is_map_key(engine, "speculative") ->
        "Splash drafts on its own: leave out speculative."

      why = engine["kind"] == "splash" && splash_wrong(engine) ->
        why

      (gone =
         Enum.find(
           Enum.map(if(engine["kind"] == "splash", do: ~w(file vision), else: ~w(file draft vision runtime)), &engine[&1]),
           &(&1 && not absolute_file?(&1))
         )) != nil ->
        "There's no file at #{gone}."

      why = Whittle.Large.Recipe.check(recipe_like(engine)) |> elem_why() ->
        "It #{why}"

      true ->
        nil
    end
  end

  defp absolute_file?(path), do: is_binary(path) and Path.type(path) == :absolute and File.regular?(path)
  defp absolute_dir?(path), do: is_binary(path) and Path.type(path) == :absolute and File.dir?(path)

  # Its draft and its splash are folders, and the splash has its launcher.
  defp splash_wrong(engine) do
    cond do
      gone = Enum.find([engine["draft"], engine["adapter"], engine["runtime"]], &(&1 && not absolute_dir?(&1))) ->
        "There's no folder at #{gone}."

      not File.regular?(Whittle.Large.Splash.launcher(engine["runtime"])) ->
        "There's no splash in #{engine["runtime"]}."

      true ->
        nil
    end
  end

  # Its numbers, checked as a recipe's are. A splash draft is a folder, checked above.
  defp recipe_like(engine) do
    file = fn path, as -> path && %{"file" => as, "size" => 1, "sha256" => String.duplicate("0", 64)} end

    %{
      "name" => "x",
      "title" => "x",
      "for" => "x",
      "runtime" => engine["kind"],
      "memory_gb" => 1,
      "repo" => "x/x",
      "revision" => String.duplicate("0", 40),
      "model" => file.(engine["file"], "model.gguf"),
      "draft" => engine["kind"] == "llama.cpp" && file.(engine["draft"], "draft.gguf"),
      "vision" => file.(engine["vision"], "vision.gguf"),
      "context" => engine["context"],
      "speculative" => engine["speculative"],
      "sampling" => engine["sampling"]
    }
    |> Map.reject(fn {_, v} -> v in [nil, false] end)
  end

  defp elem_why({:error, why}), do: why
  defp elem_why(_), do: nil

  defp save(all, said) do
    store(all)
    {:ok, said}
  end

  @doc "Says what runs each size."
  def said do
    all = all()

    Enum.map_join(Map.keys(@ports), "\n", fn size -> "#{size}: #{if e = all[size], do: describe(e), else: "MLX"}" end) <>
      "\nA model server Whittle starts stops after #{idle()} unused minutes." <>
      "\nWhat a large model on splash has read is #{if cache?(), do: "kept on disk, encrypted, for when it starts again", else: "forgotten when it stops"}.#{kept_now()}" <>
      if(due = Whittle.Large.Update.due(), do: "\n" <> due, else: "")
  end

  defp kept_now do
    case Whittle.Large.Splash.cached() do
      0 -> ""
      size -> " It takes #{Whittle.Large.Recipe.size(size)} now (whittle engine cache clear deletes it)."
    end
  end

  @doc "How many unused minutes a server Whittle starts stays loaded for."
  def idle do
    case stored()["idle"] do
      n when is_integer(n) and n > 0 -> n
      _ -> @idle_minutes
    end
  end

  @doc """
  Unloads every model server Whittle started, and the model worker kept between
  runs, and stops `whittle serve`, saying what was done. Each starts again when
  it's next needed.
  """
  def stop_everything do
    worker = Whittle.Worker.stop()

    models =
      case {halt_all(), worker} do
        {[], false} ->
          "No model was loaded."

        {[], true} ->
          "Unloaded the model worker."

        {ports, worker} ->
          "Unloaded #{plural(length(ports), "model")} (#{Enum.map_join(ports, ", ", &"port #{&1}")})" <>
            if(worker, do: " and the model worker.", else: ".")
      end

    {:ok, served} = Whittle.Service.stop()
    "#{models} #{served} Each starts again when it's next needed."
  end

  @doc """
  Whether splash keeps what it has read on disk, encrypted, so a chat goes on
  without being read again once the server has stopped. On unless it's turned off.
  """
  def cache?, do: stored()["cache"] != false

  @doc "Turns `cache?/0` on or off, for the servers started from now on."
  def cache(on) when is_boolean(on) do
    save(
      Map.put(stored(), "cache", on),
      if(on,
        do: "A large model on splash started from now on keeps what it has read on disk, encrypted.",
        else:
          "A large model on splash started from now on forgets what it has read when it stops. " <>
            "What was kept is still there, and splash drops it after 14 days unused. To delete it now: whittle engine cache clear"
      )
    )
  end

  @doc "Sets `idle/0`, for the servers started from now on."
  def idle(minutes) do
    case Integer.parse(to_string(minutes)) do
      {n, ""} when n in 1..1440 ->
        save(Map.put(stored(), "idle", n), "A model server Whittle starts from now on stops after #{n} unused minutes.")

      _ ->
        {:error, "Give the minutes, from 1 to 1440, such as: whittle engine idle 60"}
    end
  end

  @doc "What runs it, in words."
  def describe(%{"kind" => "openai", "key_from" => file} = e), do: "the server at #{e["at"]}, with the key in #{file}"
  def describe(%{"kind" => "openai"} = e), do: "the server at #{e["at"]}"

  def describe(%{"kind" => "llama.cpp", "file" => file} = e),
    do:
      "llama.cpp with #{e["model"]} (#{Path.basename(file)}#{if e["draft"], do: ", drafted by #{Path.basename(e["draft"])}"}#{if e["vision"], do: ", and it sees images"}), at #{at(e)}"

  def describe(%{"kind" => "splash", "file" => file} = e),
    do:
      "splash with #{e["model"]} (#{Path.basename(file)}#{if e["adapter"], do: ", changed by its adapter"}#{if e["draft"], do: ", drafted by its draft"}#{if e["vision"], do: ", and it sees images"}), at #{at(e)}"

  def describe(e), do: "#{e["kind"]} with #{e["model"]}, at #{at(e)}"

  @doc """
  Where a request goes: `{:server, engine}`, or `:mlx` for training, a trained
  model, a model made from something else, and a size nobody's moved.
  """
  def which(op, fields) do
    with true <- op in ["generate", "predict"],
         nil <- fields[:adapter],
         size when is_binary(size) <- Models.size_of(fields[:model]),
         %{} = engine <- all()[size] do
      {:server, engine}
    else
      _ -> :mlx
    end
  end

  @doc "Runs one request on a server, starting it if Whittle starts it."
  def call(engine, op, fields, on_event) do
    with {:ok, url} <- Served.ready(engine), do: OpenAI.call(url, engine, op, fields, on_event)
  end

  @doc "Its OpenAI-style address."
  def at(%{"at" => at}), do: at
  def at(%{"port" => port}), do: "http://127.0.0.1:#{port}/v1"

  @doc "What starts it, if Whittle does: the program and its arguments."
  def start(%{"kind" => "llama.cpp", "file" => file, "runtime" => server, "port" => port} = e) do
    draft =
      if d = e["draft"] do
        ["--model-draft", d, "-ngld", "999"] ++
          case e["speculative"] do
            %{"type" => type, "max" => max} -> ["--spec-type", type, "--spec-draft-n-max", "#{max}"]
            _ -> []
          end
      else
        []
      end

    sampling =
      for {key, flag} <- [{"temperature", "--temp"}, {"top_p", "--top-p"}, {"top_k", "--top-k"}],
          v = (e["sampling"] || %{})[key],
          v != nil,
          arg <- [flag, "#{v}"],
          do: arg

    # As long as the model's made for, or as this Mac's memory holds with room left for the rest of it,
    # and never less than its recipe says. llama.cpp can't count the drafter, so the room has that in it.
    [server, "-m", file] ++
      draft ++
      if(e["vision"], do: ["--mmproj", e["vision"]], else: []) ++
      ["-ngl", "999", "-fa", "on"] ++
      ["--fit-target", "#{div(memory(), 6 * 1024 * 1024)}"] ++
      if(e["context"], do: ["--fit-ctx", "#{e["context"]}"], else: []) ++
      sampling ++ ["--host", "127.0.0.1", "--port", "#{port}", "--offline", "--jinja"]
  end

  def start(%{"kind" => "llama.cpp", "model" => model, "port" => port}),
    do: ["llama-server", "-hf", model, "--host", "127.0.0.1", "--port", "#{port}", "--offline", "--jinja"]

  # Whittle's own splash, from its files: text only, unless it has a vision file.
  # The sampling is a recipe's; how much it thinks is sent with each request. It isn't told how much to
  # read: it takes what the model's made for, or the most memory holds.
  def start(%{"kind" => "splash", "file" => file, "runtime" => dir, "port" => port} = e) do
    sampling =
      for key <- ~w(temperature top_p top_k),
          v = (e["sampling"] || %{})[key],
          v != nil,
          arg <- ["--sampling-default", "#{key}=#{v}"],
          do: arg

    [Whittle.Large.Splash.python(dir), "-s", "-u", Whittle.Large.Splash.launcher(dir), "serve"] ++
      ["--model", e["model"], "--model-dir", file] ++
      if(e["draft"], do: ["--draft-model", e["draft"]], else: []) ++
      if(e["adapter"], do: ["--lora", e["adapter"]], else: []) ++
      if(e["vision"], do: ["--mmproj", e["vision"]], else: ["--language-only"]) ++
      if(cache?() and Whittle.Large.Splash.encrypts?(dir), do: ["--persistent-cache"], else: []) ++
      sampling ++ ["--host", "127.0.0.1", "--port", "#{port}", "--offline", "--no-webui"]
  end

  def start(%{"kind" => "splash", "model" => model, "port" => port}),
    do: ["splash", "serve", "--model", model, "--host", "127.0.0.1", "--port", "#{port}", "--offline", "--no-webui"]

  def start(%{"kind" => "mlx", "model" => model, "port" => port} = e),
    do:
      [python(), "-m", "mlx_lm.server", "--model", model, "--host", "127.0.0.1", "--port", "#{port}"] ++
        if(e["adapter"], do: ["--adapter-path", e["adapter"]], else: [])

  def start(_), do: nil

  @doc "Whittle's own Python, where MLX is."
  def python, do: Path.join(Models.home(), "worker/.venv/bin/python")

  # Those Whittle starts with its key. mlx_lm.server takes none.
  defp keyed?(engine), do: engine["kind"] in ~w(llama.cpp splash)

  @doc "The key the servers Whittle starts want."
  def key, do: Models.secret("engine-key")

  @doc """
  What's added to a server's environment when Whittle starts it: its key or, for
  mlx, the cache its model is in.
  """
  def env(%{"kind" => "llama.cpp"}), do: [{~c"LLAMA_API_KEY", String.to_charlist(key())}]
  # Whittle's own splash runs from a folder of yours, which its Python isn't to write to.
  def env(%{"kind" => "splash"} = e),
    do:
      [{~c"SPLASH_API_KEY", String.to_charlist(key())}] ++
        if(e["runtime"], do: [{~c"PYTHONDONTWRITEBYTECODE", ~c"1"}], else: [])

  # mlx_lm.server is offline, so it's told which cache has its model.
  def env(%{"kind" => "mlx", "model" => model} = e) do
    case hub(model, e["hub"]) do
      nil -> []
      hub -> [{~c"HF_HUB_CACHE", String.to_charlist(hub)}]
    end
  end

  def env(_), do: []

  @doc "Hugging Face's cache on this Mac, found as `huggingface_hub` finds it."
  def hub do
    set = fn name -> if (v = System.get_env(name)) not in [nil, ""], do: v end

    set.("HF_HUB_CACHE") ||
      Path.join(set.("HF_HOME") || Path.join(set.("XDG_CACHE_HOME") || Path.expand("~/.cache"), "huggingface"), "hub")
  end

  @doc "The cache with `model` in it: `hub/0`, else `seen`, where it was before. Nil if neither has it."
  def hub(model, seen \\ nil) do
    Enum.find([hub(), seen], fn dir ->
      is_binary(dir) and is_binary(model) and
        File.dir?(Path.join([dir, "models--" <> String.replace(model, "/", "--"), "snapshots"]))
    end)
  end

  @doc """
  What `model`, one of Hugging Face's on this Mac, says of how much it reads, or nil: `made_for`, the
  tokens it's made for, `each`, the bytes of memory each takes, or nil if it doesn't say enough to
  tell, and `size`, the bytes of the model itself.
  """
  def reads(model, seen \\ nil) do
    with dir when is_binary(dir) <- hub(model, seen),
         [file | _] <- Path.wildcard(Path.join([dir, "models--" <> String.replace(model, "/", "--"), "snapshots/*/config.json"])),
         {:ok, text} <- File.read(file),
         {:ok, %{} = config} <- JSON.decode(text) do
      # One that also sees keeps what's about words apart.
      config = config["text_config"] || config
      weights = file |> Path.dirname() |> Path.join("*.safetensors") |> Path.wildcard()
      %{made_for: config["max_position_embeddings"], each: each(config), size: Enum.sum_by(weights, &File.stat!(&1).size)}
    else
      _ -> nil
    end
  end

  # Two numbers of two bytes for each head it keeps, in each layer that looks at all it has read.
  # Others, a sliding window or a running state, take the same however long it is.
  defp each(%{"num_hidden_layers" => layers, "num_attention_heads" => heads} = c) when is_integer(layers) and is_integer(heads) do
    kept = c["num_key_value_heads"] || heads
    width = c["head_dim"] || (c["hidden_size"] && div(c["hidden_size"], heads))

    full =
      case c["layer_types"] do
        [_ | _] = types -> Enum.count(types, &(&1 == "full_attention"))
        _ -> layers
      end

    if width && full > 0, do: full * kept * width * 4
  end

  defp each(_), do: nil

  @doc "This Mac's memory, in bytes. 16 GB when it can't be told."
  def memory do
    with nil <- :persistent_term.get({__MODULE__, :memory}, nil) do
      found =
        with true <- File.exists?("/usr/sbin/sysctl"),
             {out, 0} <- System.cmd("/usr/sbin/sysctl", ["-n", "hw.memsize"], stderr_to_stdout: true),
             {n, _} <- Integer.parse(out) do
          n
        else
          _ -> 16 * 1024 ** 3
        end

      :persistent_term.put({__MODULE__, :memory}, found)
      found
    end
  end

  @doc "What a request to it carries: Whittle's key for one it starts, or the one in `key_from`."
  def auth(engine) do
    cond do
      keyed?(engine) ->
        [auth: {:bearer, key()}]

      file = engine["key_from"] ->
        case File.read(file) do
          {:ok, key} -> [auth: {:bearer, String.trim(key)}]
          _ -> []
        end

      true ->
        []
    end
  end

  @doc """
  Whether the server at the address of one Whittle starts is Whittle's: `:ours`,
  `:theirs` when it isn't (someone else got to the address first), or `:not_yet`
  when nothing there is ready to say.

  llama.cpp and splash must turn away a request without the key, and one with
  the wrong key, and take one with it. For `mlx`, whatever listens at its port
  must be `pid`, the program Whittle started, or a program it started. With no
  `pid`, anything listening there is someone else's.
  """
  def own(engine, pid \\ nil)

  def own(%{"kind" => "mlx"} = engine, pid) do
    case listening(engine["port"]) do
      [] ->
        :not_yet

      found ->
        table = processes()
        parents = Enum.reject([pid | launched(engine["port"], table)], &is_nil/1)

        cond do
          not Enum.all?(found, &from?(&1, parents, table)) -> :theirs
          answers?(at(engine)) -> :ours
          true -> :not_yet
        end
    end
  end

  def own(engine, _) do
    wrong = Base.encode16(:crypto.strong_rand_bytes(24), case: :lower)

    with :refused <- knock(engine, nil),
         :refused <- knock(engine, wrong) do
      case knock(engine, key()) do
        :let_in ->
          :ours

        :refused ->
          # It has seen the key now, so there'll be a new one.
          File.rm(Path.join(Models.home(), "engine-key"))
          :theirs

        _ ->
          :not_yet
      end
    else
      :let_in -> :theirs
      _ -> :not_yet
    end
  end

  # A request that needs a key on each server, and costs it nothing. llama.cpp's
  # model list needs none, so it's asked to count a word's tokens instead.
  defp knock(engine, key) do
    auth = if key, do: [auth: {:bearer, key}], else: []
    req = [retry: false, redirect: false, receive_timeout: 2000, connect_options: [timeout: 500]] ++ auth

    reply =
      case engine["kind"] do
        "llama.cpp" -> Req.post(String.replace_suffix(at(engine), "/v1", "") <> "/tokenize", [json: %{content: "a"}] ++ req)
        _ -> Req.get(at(engine) <> "/models", req)
      end

    case reply do
      {:ok, %{status: s}} when s in [401, 403] -> :refused
      {:ok, %{status: s}} when s < 500 -> :let_in
      _ -> :none
    end
  end

  @doc """
  The processes listening at a port on this Mac, at any address. Where
  `netstat -anv` names the process behind every socket, anyone's, as it does
  from macOS 26, it's read, in a few milliseconds. Otherwise `lsof` is asked,
  which takes over half a second.
  """
  def listening(port) do
    case System.cmd("/usr/sbin/netstat", ["-anv", "-p", "tcp"], stderr_to_stdout: true) do
      {out, 0} -> with(:unknown <- netstat_listening(out, port), do: lsof_listening(port))
      _ -> lsof_listening(port)
    end
  rescue
    ErlangError -> lsof_listening(port)
  end

  # Its rows are `tcp4 0 0 127.0.0.1.8089 *.* LISTEN … python3.13:12127 00000 …`: the
  # local address ends in the port, and the process, whose name may have spaces, is
  # `name:pid` just before the five-digit state. `:unknown` when its header has no
  # `process:pid`, as before macOS 26.
  @doc false
  def netstat_listening(out, port) do
    row = ~r/\Atcp\S*\s+\d+\s+\d+\s+\S*[.:](\d+)\s+\S+\s+LISTEN\s.*:(\d+)\s+[0-9a-f]{5}\s/

    if out =~ ~r/^Proto .*\sprocess:pid\s/m do
      for line <- String.split(out, "\n"),
          [_, at, pid] <- [Regex.run(row, line)],
          String.to_integer(at) == port,
          uniq: true,
          do: String.to_integer(pid)
    else
      :unknown
    end
  end

  defp lsof_listening(port) do
    case System.cmd("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:#{port}", "-sTCP:LISTEN"], stderr_to_stdout: true) do
      {out, 0} -> for line <- String.split(out), {pid, ""} <- [Integer.parse(line)], do: pid
      _ -> []
    end
  end

  @doc """
  Whether process `pid` is `parent` (or one of a list of them), or was started
  by it, or by one it started.
  """
  def from?(pid, parent, table \\ processes())
  def from?(pid, parent, table) when not is_list(parent), do: from?(pid, [parent], table)

  def from?(pid, parents, table) do
    pid
    |> Stream.iterate(&(table[&1] && table[&1].ppid))
    |> Enum.take(20)
    |> Enum.take_while(&(&1 not in [nil, 0, 1]))
    |> Enum.any?(&(&1 in parents))
  end

  # Every process on this Mac: its parent, who runs it, and its command line.
  defp processes do
    {out, _} = System.cmd("/bin/ps", ["-axww", "-o", "pid=,ppid=,uid=,command="])

    for line <- String.split(out, "\n", trim: true),
        [p, pp, uid, command] <- [String.split(String.trim(line), ~r/\s+/, parts: 4)],
        {p, ""} <- [Integer.parse(p)],
        {pp, ""} <- [Integer.parse(pp)],
        into: %{},
        do: {p, %{ppid: pp, uid: uid, command: command}}
  end

  @doc """
  Your processes, from any Whittle, that keep a model server at `port`:
  `keep.sh` running `serve.sh PORT`. The server is their child while it loads
  and runs. Each packed Whittle has its own `priv/` folder, so where `keep.sh`
  is doesn't matter, only that it's what runs, as `Whittle.Host.keep/5` starts
  it, with Whittle's `serve.sh` and that port.
  """
  def launched(port, table \\ processes()) do
    for {pid, _, ^port} <- keepers(table), do: pid
  end

  # Yours keeping a model server: `{pid, idle seconds, port}` each.
  defp keepers(table) do
    # Who runs this Whittle, as ps says. (Packed, the home folder's owner can read as 0.)
    me = with(%{uid: uid} <- table[String.to_integer(System.pid())], do: uid, else: (_ -> nil))
    serve = Regex.escape(Whittle.Host.in_priv(serve_sh()))
    keep = ~r{\A/bin/(?:ba)?sh /.*/priv/(?:[^/ ]+/)?keep\.sh (\d+) #{serve} (\d+) }

    for {pid, %{uid: ^me, command: command}} <- table,
        [_, idle, port] <- [Regex.run(keep, command)],
        do: {pid, String.to_integer(idle), String.to_integer(port)}
  end

  @doc """
  The model servers any Whittle of yours keeps now, by port: `%{port:, idle:,
  left:}`, `idle` the unused seconds it stops after, `left` how many of them
  are left (nil if its log isn't in this Whittle's home).
  """
  def kept(table \\ processes()) do
    for {_, idle, port} <- keepers(table) do
      left =
        case File.stat(log(port), time: :posix) do
          {:ok, %{mtime: at}} -> max(idle - (System.os_time(:second) - at), 0)
          _ -> nil
        end

      %{port: port, idle: idle, left: left}
    end
    |> Enum.uniq_by(& &1.port)
    |> Enum.sort_by(& &1.port)
  end

  @doc "Where what a model server at `port` says goes. When it last changed says when it was last used."
  def log(port), do: Path.join([Models.home(), "servers", "#{port}.log"])

  @doc "Keeps what the server at its port is started with, for `changed?/1`. No key is in it: that's in `env/1`."
  def note(engine) do
    File.mkdir_p!(Path.dirname(noted(engine)))
    File.write!(noted(engine), JSON.encode!(start(engine)))
  end

  @doc """
  Whether the server at its port was started with something else than it would
  be now, such as before it was given its `vision`. False when that isn't known.
  """
  def changed?(engine) do
    with {:ok, json} <- File.read(noted(engine)), {:ok, args} <- JSON.decode(json) do
      args != start(engine)
    else
      _ -> false
    end
  end

  defp noted(engine), do: Path.join([Models.home(), "servers", "#{engine["port"]}.start"])

  @doc "How many bytes the files `engine` loads are, all its parts too, or 0 when Whittle doesn't have them as files."
  def weighs(engine) do
    parts =
      case engine["file"] && Regex.run(~r/\A(.*)-00001-of-(\d{5})\.gguf\z/, engine["file"]) do
        [_, stem, count] ->
          for n <- 2..String.to_integer(count)//1, do: "#{stem}-#{String.pad_leading("#{n}", 5, "0")}-of-#{count}.gguf"

        _ ->
          []
      end

    draft = engine["draft"]
    drafts = if draft && File.dir?(draft), do: draft |> File.ls!() |> Enum.map(&Path.join(draft, &1)), else: [draft]

    [engine["file"], engine["vision"] | parts ++ drafts]
    |> Enum.filter(& &1)
    |> Enum.sum_by(fn file ->
      case File.stat(file) do
        {:ok, %{type: :regular, size: size}} -> size
        _ -> 0
      end
    end)
  end

  @doc """
  How many bytes should be free before `engine` starts: its files, or half this
  Mac's memory if they're more. What doesn't fit of a big one is read from the
  disk as it's needed, and a Mac never has much more than that free, so asking
  for all of it would keep it waiting for good. 0 when its files aren't known.
  """
  def wants(engine), do: min(weighs(engine), div(memory(), 2))

  @doc """
  How many bytes of this Mac's memory are free, as macOS counts it when it
  decides whether it's short: what's unused, and what it can take back. Nil
  where it doesn't say.
  """
  def memory_free, do: Application.get_env(:whittle, :memory_free, &measured_free/0).()

  defp measured_free do
    case System.cmd("/usr/sbin/sysctl", ["-n", "kern.memorystatus_level", "hw.memsize"], stderr_to_stdout: true) do
      {out, 0} ->
        [level, all] = out |> String.split() |> Enum.map(&String.to_integer/1)
        div(all * level, 100)

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @doc "Counts as a use of the server at `port`, so it stays loaded longer."
  def used(port), do: File.touch(log(port))

  @doc """
  Whether the model server at `port` is answering someone now: it has a
  connection open. mlx_lm.server closes each after its answer, and the others
  close an unused one within seconds.
  """
  def busy?(port) do
    case listening(port) do
      [] ->
        false

      pids ->
        args = ["-nP", "-a", "-p", Enum.join(pids, ","), "-iTCP:#{port}", "-sTCP:ESTABLISHED", "-t"]
        {out, _} = System.cmd("/usr/sbin/lsof", args, stderr_to_stdout: true)
        String.trim(out) != ""
    end
  end

  @doc "What starts a model server. Tests put something harmless here, so no real one is started."
  def serve_sh, do: Application.get_env(:whittle, :serve_sh, Path.join(Models.priv(), "engine/serve.sh"))

  @doc """
  Stops the model server any Whittle of yours started at `port`, loaded or
  loading, and waits for it to go. Its `keep.sh` ends then. Says which
  processes were told to.
  """
  def halt(port, reason \\ "stopped by Whittle") do
    table = processes()
    launchers = launched(port, table)

    # keep.sh's watcher is a keeper too: what it runs isn't the server.
    servers =
      for {pid, p} <- table,
          p.ppid in launchers,
          table[p.ppid].ppid not in launchers,
          pid not in launchers do
        pid
      end

    # Each leads its own process group, so whatever it started goes too.
    signal("TERM", servers)

    unless gone?(port, 15_000) do
      signal("KILL", servers ++ launchers)
      gone?(port, 2_000)
    end

    if servers != [], do: stopped(port, reason)
    servers
  end

  # For `whittle stats`: which model it was, as engines.json has it.
  defp stopped(port, reason) do
    e = Enum.find_value(started(), %{}, fn {_, e} -> if port(e) == port, do: e end)
    Whittle.Stats.engine(:stop, model: e["model"] || e["name"], kind: e["kind"], port: port, reason: reason)
  rescue
    _ -> Whittle.Stats.engine(:stop, port: port, reason: reason)
  end

  defp signal(_, []), do: :ok
  defp signal(sig, pids), do: System.cmd("/bin/kill", ["-#{sig}", "--" | Enum.map(pids, &"-#{&1}")], stderr_to_stdout: true)

  defp gone?(port, wait) do
    cond do
      launched(port) == [] ->
        true

      wait <= 0 ->
        false

      true ->
        Process.sleep(200)
        gone?(port, wait - 200)
    end
  end

  @doc "Stops every model server a Whittle of yours keeps. Says which ports they were at."
  def halt_all do
    ports = for %{port: port} <- kept(), do: port
    Enum.each(ports, &halt(&1, "whittle engine stop"))
    ports
  end

  @doc """
  Whether it's running. One Whittle starts: whether this Whittle has it
  (`running`, the addresses it has), or any of yours has started it. One you
  run: whether it answers.
  """
  def running?(engine, running \\ []) do
    cond do
      start(engine) == nil -> answers?(at(engine))
      at(engine) in running -> true
      true -> launched(engine["port"]) != []
    end
  end

  @doc "Whether something answers at an OpenAI-style address. One that wants a key is there all the same."
  def answers?(nil), do: false

  def answers?(url) do
    case Req.get(url <> "/models", retry: false, redirect: false, receive_timeout: 2000, connect_options: [timeout: 500]) do
      {:ok, %{status: status}} -> status < 500
      _ -> false
    end
  end

  @doc "Whether an address is on this Mac. What a model's asked can be about your own work."
  def local?(url) do
    match?(
      {:ok, %{scheme: s, host: h, userinfo: nil, query: nil}}
      when s in ["http", "https"] and h in ["localhost", "127.0.0.1", "::1"],
      URI.new(url || "")
    )
  end

  defp file, do: Path.join(Models.home(), "engines.json")
end
