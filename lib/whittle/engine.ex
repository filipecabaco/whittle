defmodule Whittle.Engine do
  @moduledoc """
  What runs the small models. MLX, through Whittle's own Python, is the default,
  and the only one that trains, so a trained model always runs there. Each size
  can be run by something else instead:

    * `llama.cpp` or `splash`: Whittle starts the server when it's wanted,
      offline and reaching nothing but its own address on this Mac, and stops it
      after 15 idle minutes. `model` is what the server is told to load.
    * `openai`: any server already running behind an OpenAI-style address on
      this Mac, such as Ollama, LM Studio or vLLM. If it wants a key, `--key-from
      FILE` says where it's kept.

  They're kept in `~/.whittle/engines.json`, by size.

  Anyone on this Mac can listen at 127.0.0.1, so a server Whittle starts needs a
  key, made once in `~/.whittle/engine-key`, which only you can read. It's given
  to the server in its environment (`LLAMA_API_KEY`, `SPLASH_API_KEY`), never
  on its command line, where `ps` shows it to everyone. Every request carries
  it, and a server at that address that answers without it isn't used.
  """
  alias Whittle.{Engine.OpenAI, Engine.Served, Models}

  @kinds ~w(mlx llama.cpp splash openai)
  @ports %{"tiny" => 8091, "medium" => 8092}

  @doc "Each size that doesn't run on MLX, and what it runs on."
  def all, do: Models.read_json(file(), %{})

  @doc """
  Has `size` run on `kind`. Options: `:model`, what the server loads (or, for
  `openai`, its name for it), `:at`, an `openai` server's address, `:key_from`,
  the file with its key, and `:port`.
  """
  def put(size, kind, opts \\ []) do
    sizes = Map.keys(@ports)
    key_from = if opts[:key_from] && kind == "openai", do: Path.expand(opts[:key_from])

    engine =
      %{"kind" => kind, "model" => opts[:model], "at" => opts[:at], "port" => opts[:port] || @ports[size], "key_from" => key_from}
      |> Map.reject(fn {_, v} -> v in [nil, ""] end)

    cond do
      size not in sizes ->
        {:error, "Say which size: #{Enum.join(sizes, " or ")}."}

      kind not in @kinds ->
        {:error, "Say which engine: #{Enum.join(@kinds, ", ")}."}

      kind == "mlx" ->
        save(Map.delete(all(), size), "#{size} runs on MLX.")

      kind == "openai" and not local?(engine["at"]) ->
        {:error, "Give an address on this Mac, such as --at http://localhost:1234/v1."}

      kind in ~w(llama.cpp splash) and engine["model"] == nil ->
        {:error, "Say which model it loads, such as unsloth/Qwen3.5-0.8B-GGUF:Q8_0."}

      key_from != nil and not File.regular?(key_from) ->
        {:error, "There's no file at #{key_from}."}

      true ->
        save(Map.put(all(), size, engine), "#{size} runs on #{describe(engine)}.")
    end
  end

  defp save(all, said) do
    Models.write_json(file(), all)
    {:ok, said}
  end

  @doc "Says what runs each size."
  def said do
    all = all()
    Enum.map_join(Map.keys(@ports), "\n", fn size -> "#{size}: #{if e = all[size], do: describe(e), else: "MLX"}" end)
  end

  defp describe(%{"kind" => "openai", "key_from" => file} = e), do: "the server at #{e["at"]}, with the key in #{file}"
  defp describe(%{"kind" => "openai"} = e), do: "the server at #{e["at"]}"
  defp describe(e), do: "#{e["kind"]} with #{e["model"]}, at #{at(e)}"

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
  def start(%{"kind" => "llama.cpp", "model" => model, "port" => port}),
    do: ["llama-server", "-hf", model, "--host", "127.0.0.1", "--port", "#{port}", "--offline", "--jinja"]

  def start(%{"kind" => "splash", "model" => model, "port" => port}),
    do: ["splash", "serve", "--model", model, "--host", "127.0.0.1", "--port", "#{port}", "--offline", "--no-webui"]

  def start(_), do: nil

  @doc "The key the servers Whittle starts want."
  def key, do: Models.secret("engine-key")

  @doc "What's added to a server's environment when Whittle starts it: its key."
  def env(%{"kind" => "llama.cpp"}), do: [{~c"LLAMA_API_KEY", String.to_charlist(key())}]
  def env(%{"kind" => "splash"}), do: [{~c"SPLASH_API_KEY", String.to_charlist(key())}]
  def env(_), do: []

  @doc "What a request to it carries: Whittle's key for one it starts, or the one in `key_from`."
  def auth(engine) do
    cond do
      start(engine) ->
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
  Whether the server at the address of one Whittle starts is Whittle's: it must
  turn away a request without the key, and one with the wrong key, and take one
  with it. `:ours`, `:theirs` when it isn't (someone else got to the address
  first), or `:not_yet` when nothing there is ready to say.
  """
  def own(engine) do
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
