defmodule Whittle.Teacher do
  @moduledoc """
  The large models. They write practice examples for the small ones, build new
  ones, and answer what no small one can. There can be several, each run on
  llama.cpp, splash, MLX (`mlx_lm.server`) or a server you run, and one is the
  default. Whittle starts each when it's wanted: see `Whittle.Engine`. Only one
  it starts runs at a time, so starting another stops the last. A server you
  run is never stopped.

  They're kept in `~/.whittle/engines.json`, under `large` by name, with the
  default's name under `default`.
  """
  alias Whittle.{Engine, Engine.OpenAI, Engine.Served, Models}
  alias Whittle.Large.{Effort, Fit}

  @set "whittle large add NAME mlx MODEL"
  @first 8093
  @name ~r/\A[a-z0-9][a-z0-9._-]{0,31}\z/

  @doc "The large models, by name."
  def all, do: carried(Engine.stored())["large"] || %{}

  @doc """
  Stops each large model Whittle started that's loaded, as `{name, port}`,
  which frees its memory. Each starts again when it's next asked. The small
  models, and a server you run yourself, are left as they are.
  """
  def stop do
    loaded = for %{port: port} <- Engine.kept(), into: MapSet.new(), do: port

    for {name, %{"port" => port}} <- Enum.sort(all()), port in loaded do
      Engine.halt(port, "stopped by an agent")
      {name, port}
    end
  end

  @doc "The default's name, or nil if there's none."
  def default do
    all = carried(Engine.stored())
    if is_map_key(all["large"] || %{}, all["default"]), do: all["default"]
  end

  # There used to be one large model, as a size, and before that `whittle
  # teacher` with an address. Either is read once, as a model called large, the default.
  defp carried(all) do
    old = Path.join(Models.home(), "teacher.json")
    teacher = Models.read_json(old, %{})["url"]

    one =
      case all["large"] do
        %{"kind" => kind} = engine when is_binary(kind) -> engine
        _ -> if is_binary(teacher) and Engine.local?(teacher) and all["large"] == nil, do: %{"kind" => "openai", "at" => teacher}
      end

    if File.exists?(old), do: File.rm(old)

    if one do
      all = Map.merge(all, %{"large" => %{"large" => one}, "default" => "large"})
      Engine.store(all)
      all
    else
      all
    end
  end

  @doc """
  Adds a large model called `name`, run on `kind`. Options as for
  `Whittle.Engine.build/2`. A server Whittle starts gets the next port from
  #{@first} unless it's given one. The first is the default.
  """
  def add(name, kind, opts \\ []) do
    all = all()
    taken = Engine.ports({:large, name})
    port = opts[:port] || if kind != "openai", do: Enum.find(@first..65535, &(&1 not in taken))

    cond do
      not (is_binary(name) and name =~ @name) ->
        {:error, "Give it a short name, up to 32 lowercase letters, digits, dots and dashes, such as qwen."}

      match?({:ok, _}, Models.find(name)) ->
        {:error, "There's a small model called #{name}. Give the large one another name."}

      true ->
        with {:ok, engine} <- Engine.build(kind, Keyword.put(opts, :port, port)),
             :ok <- Engine.free(engine, {:large, name}) do
          stored = Engine.stored()
          default = if default(), do: stored["default"], else: name
          Engine.store(Map.merge(stored, %{"large" => Map.put(all, name, engine), "default" => default}))
          {:ok, "#{name} runs on #{Engine.describe(engine)}.#{if default == name, do: " It's the default.", else: ""}"}
        end
    end
  end

  @doc """
  Sets how much `name` thinks first when it answers a person or an agent,
  unless they say: a level on `Whittle.Large.Effort`'s scale, or `default`
  for Whittle's own default.
  """
  def effort(name, level) do
    all = all()
    scale = Effort.scale()

    cond do
      not is_map_key(all, name) ->
        {:error, unknown(name)}

      level not in ["default" | scale] ->
        {:error, "Say how much it thinks first: #{Enum.join(scale, ", ")}, or default."}

      true ->
        e = if level == "default", do: Map.delete(all[name], "effort"), else: Map.put(all[name], "effort", level)
        Engine.store(Map.put(Engine.stored(), "large", Map.put(all, name, e)))
        {:ok, "#{name} thinks first at #{Effort.said(e, Effort.default(e))}#{if level == "default", do: ", Whittle's default"}."}
    end
  end

  @doc "Keeps the effort levels `name`'s recipe says it has (see `Whittle.Large.Effort`), or none with nil."
  def thinking(name, levels) do
    all = all()

    if e = all[name] do
      e = if levels, do: Map.put(e, "thinking", levels), else: Map.delete(e, "thinking")
      Engine.store(Map.put(Engine.stored(), "large", Map.put(all, name, e)))
    end

    :ok
  end

  @doc "Makes `name` the default."
  def make_default(name) do
    if is_map_key(all(), name) do
      Engine.store(Map.put(Engine.stored(), "default", name))
      {:ok, "#{name} is the default large model."}
    else
      {:error, unknown(name)}
    end
  end

  @doc "Removes `name`, stopping it if Whittle started it. If it was the default, the first left is."
  def remove(name) do
    all = all()

    if is_map_key(all, name) do
      left = Map.delete(all, name)
      was = default()
      default = if was in [nil, name], do: left |> Map.keys() |> Enum.sort() |> List.first(), else: was
      Served.stop(all[name])
      Engine.store(Engine.stored() |> Map.put("large", left) |> Map.put("default", default))

      {:ok,
       "Removed #{name}." <>
         cond do
           default == was -> ""
           default -> " #{default} is the default now."
           true -> " There's no large model now. Add one with: #{@set}"
         end}
    else
      {:error, unknown(name)}
    end
  end

  defp unknown(name), do: "There's no large model called #{String.slice(to_string(name), 0, 40)}. See: whittle large"

  @doc "Says what each is, which is the default and which is running."
  def said do
    case Enum.sort(all()) do
      [] ->
        "None yet. Add one, and Whittle starts it when it's wanted: #{@set}\nSuch as: whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit"

      all ->
        running = Served.running()

        Enum.map_join(all, "\n", fn {name, e} ->
          marks = [name == default() && "default", Engine.running?(e, running) && "running"] |> Enum.filter(& &1)
          "#{name}: #{Engine.describe(e)}#{if marks != [], do: " (#{Enum.join(marks, ", ")})", else: ""}#{effort_said(e)}"
        end)
    end
  end

  @doc "How much it thinks first, as `whittle large` says it, or nothing when that isn't known."
  def effort_said(e) do
    case Effort.way(e) do
      {:levels, levels} -> ". Effort #{Effort.said(e, Effort.default(e))}, of #{Enum.join(levels, ", ")}"
      :switch -> ". Effort #{Effort.said(e, Effort.default(e))}"
      :unknown -> if level = Effort.set(e), do: ". Effort #{level}", else: ""
    end
  end

  @doc "What runs `name`, or the default with nil. Nil if there's no such model."
  def engine(name \\ nil) do
    name = name || default()
    if e = all()[name], do: Map.put(e, "name", name)
  end

  @doc "Whether `name`, or the default with nil, sees images: it was installed with its recipe's `vision`."
  def sees?(name \\ nil), do: match?(%{"vision" => v} when is_binary(v), engine(name))

  @doc """
  How many conversations `name`, or the default with nil, is worth having at
  once. `mlx_lm.server` answers several together: three took 4.7 s, against
  12.1 s one after another (Qwen3.5-9B). llama.cpp with a drafter was slower
  together, 62.6 s against 50.6 s (Glimmer). splash wrote three short answers
  together in 18.4 s, against 39.8 s, but a whole request took Glimmer 165.7 s
  with its own agents and 105 s alone. So there, and where it isn't known, it's
  one at a time.
  """
  def at_once(name \\ nil) do
    e = engine(name)
    # Tests say so of a server that isn't one Whittle starts.
    said = Application.get_env(:whittle, :at_once, %{})
    if e, do: said[e["name"]] || if(e["kind"] == "mlx", do: 4, else: 1), else: 1
  end

  @doc """
  The large model whose agents look things up for `name`, or the default with
  nil: another one, when that answers several conversations at once and `name`
  doesn't (`at_once/1`), such as Qwen for Glimmer. Nil when there's none, or
  when a large model is held by anyone, as it would have to be stopped. The two
  are never loaded together: with both, and four agents, a 48 GB Mac moved
  8.6 GB of other apps' memory to disk, and loading them in turn takes about 8 s.
  """
  def helper(name \\ nil) do
    main = engine(name)

    with %{} <- main,
         1 <- at_once(name),
         held = for({n, e} <- all(), Engine.start(e), Engine.Lease.held(e["port"]) != [], do: n),
         [] <- held do
      all() |> Map.keys() |> Enum.sort() |> Enum.find(&(&1 != main["name"] and at_once(&1) > 1 and tools?(&1)))
    else
      _ -> nil
    end
  end

  @doc "Whether it's there to be asked, starting it if Whittle starts it: `:ok`, or why not."
  def ready(name \\ nil) do
    with {:ok, _, _} <- up(name), do: :ok
  end

  @doc """
  Readies `name`, or the default with nil, starting it if Whittle starts it:
  `{:ok, url, engine}`, or `{:error, why}`.
  """
  def up(name) do
    case engine(name) do
      nil when name == nil ->
        {:error, "This needs a large model. Say which, and Whittle starts it when it's wanted: #{@set}"}

      nil ->
        {:error, unknown(name)}

      engine ->
        case Whittle.Stats.span("load", fn _ -> [model: engine["name"], size: "large"] end, fn -> Served.ready(engine) end) do
          {:ok, url} -> {:ok, url, engine}
          {:error, why} -> {:error, "The large model isn't ready. #{why}"}
        end
    end
  end

  @doc """
  How many tokens `name`, or the default with nil, reads at once, starting it if Whittle starts it, as
  only its server knows how much this Mac's memory holds: see `Whittle.Large.Fit.limit/3`.
  """
  def reads(name \\ nil) do
    case up(name) do
      {:ok, url, %{"kind" => kind} = engine} when kind != "mlx" -> Fit.limit(engine, OpenAI.reads(url, engine))
      _ -> Fit.limit(engine(name) || %{})
    end
  end

  # The most an answer that streams may be, in tokens: a long one, with tool calls.
  @stream_most 8192

  @doc """
  Its answer to `messages`. Options: `:model`, `:temperature`, `:most`,
  `:wait` and `:effort`, how much it thinks first (`Whittle.Large.Effort`):
  the lowest unless said, as this is how Whittle asks for its own work.
  An answer that reached `:most` ends there: `whole/2` says when it did.
  """
  def ask(messages, opts \\ []) do
    {text, _} = whole(messages, opts)
    text
  end

  @doc "The same, as `{text, cut?}`: whether it stopped at the most it may write, so its end is missing."
  def whole(messages, opts \\ []) do
    {:ok, url, engine} = up(opts[:model])
    body = %{model: name(url, engine), messages: messages, temperature: opts[:temperature] || 0, max_tokens: opts[:most] || 3500}
    thinking = Effort.fields(engine, opts[:effort] || Effort.lowest(engine))
    req = [receive_timeout: opts[:wait] || 180_000, thinking: thinking] ++ Engine.auth(engine)
    level = opts[:effort] || Effort.lowest(engine)
    {:ok, reply} = Whittle.Stats.large(engine["name"], [effort: level], fn _ -> OpenAI.chat(url, body, req) end)
    choice = get_in(reply, ["choices", Access.at(0)]) || %{}
    {get_in(choice, ["message", "content"]), OpenAI.cut?(choice)}
  end

  @doc "The most tokens an answer that streams may be."
  def most, do: @stream_most

  @doc """
  Has it answer as it writes, offered `tools` (OpenAI-style): see
  `Whittle.Engine.OpenAI.stream/4`. A server that turns tools away is asked
  again without them, and, once that works, isn't offered them again while
  Whittle runs. A request that's too long for the model isn't that: it says so.
  `model` names a large model; nil is the default. `effort` is
  how much it thinks first (`Whittle.Large.Effort`); nil is the model's
  default, as this answers a person or an agent. `day` is the date the chat
  began, as `2026-12-30`, for a model whose template says it.
  """
  def stream(messages, said, tools \\ [], model \\ nil, effort \\ nil, day \\ nil) do
    with {:ok, url, engine} <- up(model) do
      # Servers stop at a few hundred words unless told more: mlx_lm.server at 512.
      body = Map.merge(%{model: name(url, engine), messages: messages, max_tokens: @stream_most}, counted(engine))
      tools = if tools?(model), do: tools, else: []
      level = effort || Effort.default(engine)
      req = [thinking: engine |> Effort.fields(level) |> Effort.dated(engine, day)] ++ Engine.auth(engine)

      Whittle.Stats.large(engine["name"], [effort: level], fn first ->
        said = fn part ->
          first.()
          said.(part)
        end

        case OpenAI.stream(url, if(tools == [], do: body, else: Map.put(body, :tools, tools)), req, said) do
          {:error, "the model server said 400" <> _} = error when tools != [] ->
            untooled(error, engine, fn -> OpenAI.stream(url, body, req, said) end)

          reply ->
            reply
        end
      end)
    end
  end

  # What `again`, which asks without tools, gives, if that works; else `error`, the first answer.
  defp untooled({:error, why} = error, engine, again) do
    with false <- OpenAI.too_long?(why), {:ok, _} = ok <- again.() do
      # Only one that says it's the tools is never offered them again.
      if why =~ ~r/tool|function/i, do: :persistent_term.put({__MODULE__, :no_tools, Map.delete(engine, "name")}, true)
      ok
    else
      _ -> error
    end
  end

  # How many tokens it read and wrote is asked for, for `Whittle.Stats`, of the servers Whittle starts.
  # Another may turn away what it doesn't know, so it isn't asked.
  defp counted(%{"kind" => kind}) when kind in ~w(llama.cpp splash mlx), do: %{stream_options: %{include_usage: true}}
  defp counted(_), do: %{}

  @doc "Whether it's offered tools: not once its server has turned them away."
  def tools?(name \\ nil) do
    engine = engine(name)
    not (engine && :persistent_term.get({__MODULE__, :no_tools, Map.delete(engine, "name")}, false))
  end

  @doc "Its answer, as a small model's would be. `fields` are what `Whittle.Harness.asking/2` was given."
  def answer(fields, request) do
    with :ok <- ready() do
      messages = OpenAI.messages(fields[:instructions], fields[:examples] || [], request)

      case whole(messages, most: max(fields[:most] || 200, 1000), wait: 110_000) do
        {text, true} when is_binary(text) -> {:cut, text}
        {text, _} when is_binary(text) -> {:ok, text}
        _ -> {:error, "The large model didn't say anything."}
      end
    end
  rescue
    _ -> {:error, "The large model stopped, or took too long."}
  end

  @doc """
  What the server at `url` calls the model. A server you run may want its own
  name for it, so it's asked if it wasn't said.
  """
  def name(_, %{"model" => model}) when is_binary(model), do: model

  def name(url, engine) do
    case Req.get(url <> "/models", [retry: false, redirect: false, receive_timeout: 2000] ++ Engine.auth(engine)) do
      {:ok, %{status: 200, body: %{"data" => [%{"id" => id} | _]}}} -> id
      _ -> "local"
    end
  end
end
