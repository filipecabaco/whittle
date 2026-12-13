defmodule Whittle.Attach do
  @moduledoc """
  Sets up opencode or pi to use Whittle: its large models as their model, through
  `whittle serve`'s OpenAI-style address (see `Whittle.Service`), and `whittle
  mcp` for its tools.

  What changes is shown first, and only written once it's agreed to. It's merged
  into what's there, keeping everything else in the order it was, and the old
  file is copied next to it first. `remove: true` takes out what this put in.

  The key isn't written into their files: opencode reads it from
  `~/.whittle/serve-key` with `{file:...}`, and pi with `!cat ...` as it asks.

  Where they keep their settings: opencode in `$XDG_CONFIG_HOME/opencode`
  (`~/.config/opencode`), pi in `$PI_CODING_AGENT_DIR` (`~/.pi/agent`).
  """
  alias Whittle.{Models, Service, Teacher}

  @harnesses ["opencode", "pi"]
  def harnesses, do: @harnesses

  @doc """
  Shows what would change, asks with `ask` (a function given the question, nil
  when nobody's there to), and writes it if agreed. Options: `:remove`, `:yes`
  to agree without asking, `:program`, the `whittle` the MCP entry starts, and
  `:ask`.
  """
  def run(harness, opts \\ []) do
    with {:ok, changes} <- plan(harness, opts) do
      shown = shown(changes)

      cond do
        changes == [] and opts[:remove] -> {:ok, "#{harness} has nothing of Whittle's to remove."}
        changes == [] -> {:ok, "#{harness} is already set up to use Whittle.\n\n" <> after_attaching(harness)}
        opts[:yes] -> {:ok, shown <> "\n\n" <> write(harness, changes, opts)}
        opts[:ask] == nil -> {:error, shown <> "\n\nNothing was changed. Run this in a terminal to agree, or add --yes."}
        opts[:ask].(shown <> "\n\nChange these files? [y/N] ") -> {:ok, write(harness, changes, opts)}
        true -> {:ok, "Nothing was changed."}
      end
    end
  end

  @doc """
  The files that would change: `%{path, old, new, keys}` each, `old` nil for a
  file that isn't there yet, and `keys` what changes in it, `{:set, path, value}`
  or `{:remove, path}`. Or `{:error, why}`.
  """
  def plan(harness, opts \\ [])

  def plan(harness, opts) when harness in @harnesses do
    large = Teacher.all() |> Map.keys() |> Enum.sort()

    if large == [] and !opts[:remove] do
      {:error, "Whittle has no large model for #{harness} to use yet. Add one first: whittle large add NAME mlx MODEL"}
    else
      program = opts[:program] || "whittle"

      harness
      |> wanted(large, program)
      |> Enum.reduce_while({:ok, []}, fn {path, edits}, {:ok, acc} ->
        case read(path) do
          {:ok, old} ->
            keys = for edit <- edits, key = change(old || obj(), edit, opts[:remove]), do: key
            new = Enum.reduce(keys, old || obj(), &apply_key/2)
            {:cont, {:ok, if(keys == [], do: acc, else: [%{path: path, old: old, new: new, keys: keys} | acc])}}

          error ->
            {:halt, error}
        end
      end)
      |> case do
        {:ok, changes} -> {:ok, Enum.reverse(changes)}
        error -> error
      end
    end
  end

  def plan(_, _), do: {:error, "Say which: whittle attach opencode, or whittle attach pi"}

  @doc "Where `harness` keeps its settings."
  def dir("opencode"), do: Path.join(set("XDG_CONFIG_HOME") || Path.expand("~/.config"), "opencode")
  def dir("pi"), do: set("PI_CODING_AGENT_DIR") || Path.expand("~/.pi/agent")

  defp set(name), do: if((v = System.get_env(name)) not in [nil, ""], do: Path.expand(v))

  @doc "Whittle's OpenAI-style address."
  def url, do: "http://127.0.0.1:#{Service.port()}/v1"

  defp key_file do
    # Made now if it isn't there yet, so they've something to read.
    Service.key()
    Path.join(Models.home(), "serve-key")
  end

  # What each file should have: `{:put, path, value}` for Whittle's own
  # entries, `{:default, path, value}` for a setting that's only set if it
  # isn't, and taken out again only if it's still Whittle's.
  defp wanted("opencode", large, program) do
    models = obj(for name <- ["whittle" | large], uniq: true, do: {name, obj([{"name", label(name)}])})

    provider =
      obj([
        {"npm", "@ai-sdk/openai-compatible"},
        {"name", "Whittle"},
        {"options", obj([{"baseURL", url()}, {"apiKey", "{file:#{key_file()}}"}])},
        {"models", models}
      ])

    mcp = obj([{"type", "local"}, {"command", [program, "mcp"]}, {"enabled", true}])
    dir = dir("opencode")

    # A model picked in opencode.jsonc, which can't be read without its comments, is left as it is.
    model = if File.exists?(Path.join(dir, "opencode.jsonc")), do: [], else: [{:default, ["model"], "whittle/whittle"}]

    [
      {Path.join(dir, "opencode.json"),
       [
         {:default, ["$schema"], "https://opencode.ai/config.json"},
         {:put, ["provider", "whittle"], provider},
         {:put, ["mcp", "whittle"], mcp}
       ] ++ model}
    ]
  end

  defp wanted("pi", large, program) do
    models = for name <- ["whittle" | large], uniq: true, do: obj([{"id", name}, {"name", label(name)}, {"reasoning", false}])

    provider =
      obj([
        {"name", "Whittle"},
        {"baseUrl", url()},
        {"api", "openai-completions"},
        {"apiKey", "!cat " <> quoted(key_file())},
        {"compat", obj([{"supportsDeveloperRole", false}, {"supportsReasoningEffort", false}, {"maxTokensField", "max_tokens"}])},
        {"models", models}
      ])

    # A handful of tools, so they're offered as they are: a local model does better with those than with scripts.
    mcp =
      obj([
        {"command", program},
        {"args", ["mcp"]},
        {"description", Whittle.MCP.description()},
        {"exposure", "direct"}
      ])

    dir = dir("pi")

    [
      {Path.join(dir, "models.json"), [{:put, ["providers", "whittle"], provider}]},
      {Path.join(dir, "mcp.json"), [{:put, ["mcpServers", "whittle"], mcp}]},
      {Path.join(dir, "settings.json"), [{:default, ["defaultProvider"], "whittle"}, {:default, ["defaultModel"], "whittle"}]}
    ]
  end

  defp label("whittle"), do: "Whittle (the default large model#{if d = Teacher.default(), do: ", #{d}", else: ""})"
  defp label(name), do: "#{name} (Whittle)"

  defp quoted(path), do: "'" <> String.replace(path, "'", ~S('\'')) <> "'"

  # What's done to `old` for one entry, or nil if nothing need be.
  defp change(old, {:put, path, value}, remove) do
    cond do
      remove -> if get(old, path) != nil, do: {:remove, path}
      get(old, path) == value -> nil
      true -> {:set, path, value}
    end
  end

  # The $schema is left: it says what the file is, not that it's Whittle's.
  # It's added only to a file that's new.
  defp change(_, {:default, ["$schema"], _}, true), do: nil
  defp change({:obj, [_ | _]}, {:default, ["$schema"], _}, _), do: nil

  # pi's model is Whittle's while its provider is.
  defp change(old, {:default, ["defaultModel"], _}, true) do
    if get(old, ["defaultProvider"]) == "whittle" and get(old, ["defaultModel"]) != nil, do: {:remove, ["defaultModel"]}
  end

  defp change(old, {:default, path, value}, remove) do
    cond do
      remove -> if whittles?(get(old, path), value), do: {:remove, path}
      get(old, path) == nil -> {:set, path, value}
      true -> nil
    end
  end

  # A default that's still Whittle's: opencode's names a provider and a model.
  defp whittles?(said, value), do: said == value or (is_binary(said) and String.starts_with?(said, "whittle/") and value =~ "/")

  defp apply_key({:set, path, value}, json), do: put(json, path, value)
  defp apply_key({:remove, path}, json), do: delete(json, path)

  @doc "What would change, file by file, in words and JSON."
  def shown(changes) do
    Enum.map_join(changes, "\n\n", fn %{path: path, old: old, keys: keys} ->
      head = if old == nil, do: "#{path} (a new file):", else: "#{path}:"

      lines =
        for key <- keys do
          case key do
            {:set, p, value} ->
              verb = if get(old || obj(), p) == nil, do: "+ adds", else: "~ replaces"
              "  #{verb} #{Enum.join(p, ".")}: " <> String.replace(encode(value), "\n", "\n    ")

            {:remove, p} ->
              "  - removes #{Enum.join(p, ".")}"
          end
        end

      Enum.join([head | lines], "\n")
    end)
  end

  @doc """
  Writes each file, copying the one that's there first to `NAME.whittle-backup-TIME`
  next to it. Keeps who may read it. Says what was done.
  """
  def write(harness, changes, opts \\ []) do
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d-%H%M%S")

    copies =
      for %{path: path, old: old, new: new} <- changes do
        copy = if old != nil, do: "#{path}.whittle-backup-#{stamp}"
        mode = if copy, do: File.stat!(path).mode

        if copy, do: File.cp!(path, copy)
        Models.write(path, encode(new) <> "\n")
        if mode, do: File.chmod!(path, Bitwise.band(mode, 0o777))
        copy
      end

    kept =
      case Enum.reject(copies, &is_nil/1) do
        [] -> ""
        files -> "\nThe old #{if length(files) == 1, do: "file is", else: "files are"} kept as: #{Enum.join(files, ", ")}"
      end

    if opts[:remove] do
      "Took Whittle out of #{harness}'s settings.#{kept}"
    else
      "Set #{harness} up to use Whittle.#{kept}\n\n" <> after_attaching(harness)
    end
  end

  defp after_attaching(harness) do
    pick = if harness == "opencode", do: "opencode -m whittle/whittle", else: "pi --provider whittle --model whittle"

    """
    #{harness} reaches the large models through whittle serve, so keep it running in a terminal: whittle serve
    (whittle check says whether it is). Whittle starts the large model on the first request and keeps it loaded.
    To pick it: #{pick}. After adding or removing a large model, run this again so #{harness} lists it.
    To undo: whittle attach #{harness} --remove\
    """
  end

  # JSON objects keep their order, as {:obj, [{key, value}]}, so a file's
  # written back as it was, with what's new at the end.

  defp obj(pairs \\ []), do: {:obj, pairs}

  @doc false
  def read(path) do
    case File.read(path) do
      {:ok, text} ->
        case decode(text) do
          {:ok, {:obj, _} = json} -> {:ok, json}
          _ -> {:error, "#{path} isn't JSON Whittle can read, so it wasn't changed. Does it have comments in it?"}
        end

      {:error, :enoent} ->
        {:ok, nil}

      {:error, why} ->
        {:error, "Couldn't read #{path}: #{:file.format_error(why)}"}
    end
  end

  @doc false
  def decode(text) do
    decoders = [
      object_start: fn _ -> [] end,
      object_push: fn k, v, acc -> [{k, v} | acc] end,
      object_finish: fn acc, old -> {{:obj, Enum.reverse(acc)}, old} end
    ]

    case JSON.decode(text, nil, decoders) do
      {value, nil, rest} -> if String.trim(rest) == "", do: {:ok, value}, else: :error
      _ -> :error
    end
  rescue
    _ -> :error
  end

  @doc false
  # Readable, with two spaces, as people keep them.
  def encode(value, indent \\ "")
  def encode({:obj, []}, _), do: "{}"

  def encode({:obj, pairs}, indent) do
    inner = indent <> "  "

    "{\n" <>
      Enum.map_join(pairs, ",\n", fn {k, v} -> inner <> JSON.encode!(k) <> ": " <> encode(v, inner) end) <> "\n" <> indent <> "}"
  end

  def encode([], _), do: "[]"

  def encode(list, indent) when is_list(list) do
    if Enum.all?(list, &(not is_list(&1) and not match?({:obj, _}, &1))) do
      "[" <> Enum.map_join(list, ", ", &JSON.encode!/1) <> "]"
    else
      inner = indent <> "  "
      "[\n" <> Enum.map_join(list, ",\n", &(inner <> encode(&1, inner))) <> "\n" <> indent <> "]"
    end
  end

  def encode(value, _), do: JSON.encode!(value)

  @doc false
  def get(json, []), do: json
  def get({:obj, pairs}, [k | rest]), do: with({_, v} <- List.keyfind(pairs, k, 0), do: get(v, rest))
  def get(_, _), do: nil

  defp put(_, [], value), do: value

  defp put({:obj, pairs}, [k | rest], value) do
    case List.keyfind(pairs, k, 0) do
      {_, v} -> {:obj, List.keyreplace(pairs, k, 0, {k, put(v, rest, value)})}
      nil -> {:obj, pairs ++ [{k, put(obj(), rest, value)}]}
    end
  end

  # Something that isn't an object where one's wanted is replaced.
  defp put(_, path, value), do: put(obj(), path, value)

  defp delete({:obj, pairs}, [k]), do: {:obj, List.keydelete(pairs, k, 0)}

  defp delete({:obj, pairs} = json, [k | rest]) do
    case List.keyfind(pairs, k, 0) do
      {_, v} -> {:obj, List.keyreplace(pairs, k, 0, {k, delete(v, rest)})}
      nil -> json
    end
  end

  defp delete(json, _), do: json
end
