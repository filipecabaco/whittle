defmodule Whittle.CLI.Large do
  @moduledoc "The model servers, and what Whittle serves."
  import Whittle.CLI.Terminal
  alias Whittle.{Models, Service, Teacher}

  @efforts Whittle.Large.Effort.scale()

  def run(["large", "--json"]), do: json(Whittle.App.large())

  def run(["serve"]), do: serve(false)
  def run(["serve", "--auto"]), do: serve(true)

  # For pi, which runs this for the key as it starts: it makes sure Whittle's serving first.
  def run(["serve", "--key"]) do
    case Service.ensure() do
      :ok -> {:ok, Service.key()}
      error -> error
    end
  end

  def run(["serve", "stop"]), do: Service.stop()
  def run(["serve", "specialists"]), do: {:ok, Service.Specialists.said()}
  def run(["serve", "specialists", on_off]) when on_off in ["on", "off"], do: Service.Specialists.set(on_off == "on")

  def run(["engine"]), do: {:ok, Whittle.Engine.said()}

  def run(["engine", "stop"]) do
    case Whittle.Engine.halt_all() do
      [] -> {:ok, "No model server Whittle started is running."}
      ports -> {:ok, "Stopped the model servers at #{Enum.map_join(ports, ", ", &"port #{&1}")}."}
    end
  end

  # Every model unloaded at once, and the server agents use: they start again when needed.
  def run(["stop"]), do: {:ok, Whittle.Engine.stop_everything()}

  def run(["engine", "update"]), do: Whittle.Large.Update.run(ask: if(terminal?(), do: &yes?/1))
  def run(["engine", "update", "--yes"]), do: Whittle.Large.Update.run(yes: true)
  def run(["engine", "update" | _]), do: {:error, "Try: whittle engine update"}
  def run(["engine", "idle", minutes]), do: Whittle.Engine.idle(minutes)
  def run(["engine", "cache", on_off]) when on_off in ["on", "off"], do: Whittle.Engine.cache(on_off == "on")
  def run(["engine", "cache", "clear"]), do: Whittle.Large.Splash.clear(ask: if(terminal?(), do: &yes?/1))
  def run(["engine", "cache", "clear", "--yes"]), do: Whittle.Large.Splash.clear(yes: true)
  def run(["engine", "cache" | _]), do: {:error, "Try: whittle engine cache on, off or clear"}

  def run(["engine", size, kind | rest]) do
    case OptionParser.parse(rest, strict: [at: :string, port: :integer, key_from: :string]) do
      {opts, model, []} when length(model) <= 1 -> Whittle.Engine.put(size, kind, [model: List.first(model)] ++ opts)
      _ -> {:error, "Try: whittle engine tiny llama.cpp unsloth/Qwen3.5-0.8B-GGUF:Q8_0"}
    end
  end

  def run(["large"]) do
    recipes =
      case Whittle.Large.recipes() do
        {:ok, [_ | _] = all} ->
          Whittle.Large.keep(all)

          "\n\nTo install with one command, whittle large add NAME:\n" <>
            Enum.map_join(all, "\n", &("  " <> Whittle.Large.Recipe.line(&1))) <>
            "\nAny other on Hugging Face, by its address: whittle large add https://huggingface.co/OWNER/NAME"

        _ ->
          ""
      end

    effort =
      if Teacher.all() != %{},
        do:
          "\nHow much one thinks first when it answers you or an agent: whittle large effort NAME #{Enum.join(@efforts, "|")}|default",
        else: ""

    {:ok, Teacher.said() <> effort <> recipes}
  end

  # One argument: from its recipe, or from Hugging Face by its address. More: a model you have, run on KIND.
  def run(["large", "add", name | rest]) do
    case OptionParser.parse(rest, strict: [yes: :boolean, port: :integer, name: :string]) do
      {opts, [], []} ->
        opts = [yes: opts[:yes], port: opts[:port], name: opts[:name], ask: if(terminal?(), do: &yes?/1)]

        # A recipe's name has no slash in it: with one, it's a model on Hugging Face.
        if String.contains?(name, "/"), do: Whittle.Large.Hub.add(name, opts), else: Whittle.Large.install(name, opts)

      _ ->
        large_add(name, rest)
    end
  end

  def run(["large", "default", name]), do: Teacher.make_default(name)
  def run(["large", "effort", name, level]), do: Teacher.effort(name, level)

  def run(["large", "effort" | _]),
    do: {:error, "Try: whittle large effort NAME LEVEL, where LEVEL is #{Enum.join(@efforts, ", ")}, or default"}

  def run(["large", "remove", name]), do: Teacher.remove(name)

  def run(["large" | _]),
    do:
      {:error,
       "Try: whittle large, whittle large add NAME, whittle large add https://huggingface.co/OWNER/NAME, whittle large add NAME KIND MODEL, default NAME, effort NAME LEVEL or remove NAME"}

  def run(["websearch"]) do
    case Whittle.ACP.Web.searxng() do
      nil -> {:ok, "The agent searches with Parallel."}
      s -> {:ok, "The agent searches with #{s["searxng"]}#{if s["key_from"], do: ", with the key in #{s["key_from"]}"}."}
    end
  end

  # DuckDuckGo turned Whittle away, so it isn't used any more. Whittle Assistant 0.1.98 and before still say it for the default.
  def run(["websearch", name]) when name in ["parallel", "duckduckgo"], do: Whittle.ACP.Web.use(nil)

  def run(["websearch", "http" <> _ = url | rest]) do
    case OptionParser.parse(rest, strict: [key_from: :string]) do
      {opts, [], []} -> Whittle.ACP.Web.use(url, opts[:key_from])
      _ -> run(["websearch", "?"])
    end
  end

  def run(["websearch" | _]),
    do: {:error, "Try: whittle websearch https://searx.example/ --key-from FILE, or whittle websearch parallel"}

  def run([word | _]), do: Whittle.CLI.unknown(word)

  defp large_add(name, [kind | rest]) do
    case OptionParser.parse(rest, strict: [at: :string, port: :integer, key_from: :string]) do
      {opts, model, []} when length(model) <= 1 -> Teacher.add(name, kind, [model: List.first(model)] ++ opts)
      _ -> {:error, "Try: whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit"}
    end
  end

  defp large_add(_, _),
    do: {:error, "Try: whittle large add glimmer, or whittle large add qwen mlx mlx-community/Qwen3.5-9B-MLX-4bit"}

  defp serve(auto) do
    case Service.start() do
      :ok ->
        if auto do
          Service.stop_when_unused()
          IO.puts("Serving at http://127.0.0.1:#{Service.port()}, until it's unused for #{Whittle.Engine.idle()} minutes.")
        else
          IO.puts(
            "Serving #{Models.all() |> Enum.map_join(", ", & &1["name"])} at http://127.0.0.1:#{Service.port()}. Press Ctrl-C to stop."
          )
        end

        Process.sleep(:infinity)

      {:error, {:shutdown, _}} ->
        {:error, "Port #{Service.port()} is in use. Is Whittle already serving?"}

      {:error, why} ->
        {:error, "Couldn't start: #{if is_binary(why), do: why, else: inspect(why)}"}
    end
  end
end
