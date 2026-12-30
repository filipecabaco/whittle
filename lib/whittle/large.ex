defmodule Whittle.Large do
  @moduledoc """
  Installs a large model from its recipe (`Whittle.Large.Recipe`) with one
  command, `whittle large add NAME`: checks the Mac can run it, asks once,
  downloads what runs it, Whittle's llama.cpp (`Whittle.Large.LlamaCpp`) or
  splash (`Whittle.Large.Splash`), as the recipe's `runtime` says, and the
  model's files from Hugging Face, each checked by size and SHA-256, and adds
  it as a large model (`Whittle.Teacher.add/3`) that Whittle starts with the
  flags the recipe's fields map to.

  The files go in `~/.whittle/large/NAME/`. One already there with the right
  size and SHA-256 isn't downloaded again, and one cut short is carried on
  from where it stopped.
  """
  alias Whittle.{Engine, Index, Models, Teacher}
  alias Whittle.Large.{LlamaCpp, Recipe, Splash}

  # Room left on the disk after everything's downloaded.
  @margin 2 * 1024 * 1024 * 1024
  # llama.cpp and splash take about this much more room unpacked than downloaded.
  @unpacked 3

  @doc "The recipes in the shared index: `{:ok, list}` or `{:error, why}`."
  def recipes(get \\ Index.getter()), do: Index.large(get)

  @doc "The recipe called `name`: `{:ok, recipe}` or `{:error, why}`."
  def recipe(name, get \\ Index.getter()) do
    with {:ok, all} <- recipes(get) do
      case Enum.find(all, &(&1["name"] == name)) do
        nil when all == [] -> {:error, "There's no recipe called #{name}, and the shared list has none yet."}
        nil -> {:error, "There's no recipe called #{name}. There's: #{Enum.map_join(all, ", ", & &1["name"])}"}
        r -> {:ok, r}
      end
    end
  end

  @doc "Where a recipe's files go."
  def dir(name), do: Path.join([Models.home(), "large", name])

  @doc """
  What the large model called `name` is for, as its recipe says, short: the
  first sentence of its `for`. Nil when it didn't come from a recipe, or its
  recipe wasn't kept (`keep/1`).
  """
  def about(name) do
    case Models.read_json(Path.join(dir(name), "recipe.json"), %{}) do
      %{"for" => text} when is_binary(text) -> short(text)
      _ -> nil
    end
  end

  defp short(text) do
    first = text |> String.replace(~r/\s+/, " ") |> String.trim() |> String.split(~r/(?<=[.!?])\s/, parts: 2) |> hd()
    if String.length(first) > 100, do: String.slice(first, 0, 99) <> "…", else: first
  end

  @doc """
  Keeps each of `recipes` that a large model here was installed from, by its
  name and folder, so what it's for can be said offline (`about/1`). A model
  installed before recipes were kept gets it the next time `whittle large`
  reads the index. So do the effort levels its recipe says it has, on its
  entry (`Whittle.Large.Effort`).
  """
  def keep(recipes) do
    for r <- recipes, e = Teacher.all()[r["name"]], from?(e, r["name"]) do
      Models.write_json(Path.join(dir(r["name"]), "recipe.json"), r)
      if e["thinking"] != r["effort"] and Recipe.effort_wrong(r["effort"]) == nil, do: Teacher.thinking(r["name"], r["effort"])
    end

    :ok
  end

  defp from?(%{"file" => file}, name) when is_binary(file), do: Path.dirname(file) == dir(name)
  defp from?(_, _), do: false

  @doc """
  Installs the recipe called `name`. Options:

    * `:yes`, agreed already, as `--yes`;
    * `:ask`, asks the question and says whether the answer's yes, or nil
      with no terminal to ask in;
    * `:port`, as for `Whittle.Teacher.add/3`;
    * `:get`, how the index is read, `:fetch`, how a file is downloaded
      (`fetch.(url, path)`, as `fetch/2`), `:machine`, what this Mac has (as
      `machine/1`), and `:llama_cpp` and `:splash`, the pins: for tests.

  Gives `{:ok, said}` or `{:error, why}`.
  """
  def install(name, opts \\ []) do
    with {:ok, r} <- recipe(name, opts[:get] || Index.getter()), do: install_recipe(r, opts)
  end

  @doc """
  Installs `r`, a checked recipe, wherever it's from: `install/2`'s options, and
  `:note` for one Whittle made from a repository (`Whittle.Large.Hub`), with
  what to say of it (`said`), the `link` it was added by, a `draft` that's here
  already, and the `effort` set for the model it was made from.
  """
  def install_recipe(%{"name" => name} = r, opts) do
    fetch = opts[:fetch] || (&fetch/2)
    note = opts[:note] || %{}

    with :ok <- unclaimed(name),
         :ok <- if(opts[:note], do: unused(name, r), else: :ok),
         pin = pin(r, opts),
         :ok <- new_enough(r, pin),
         plan = plan(r, pin),
         :ok <- fits(r, plan, opts[:machine] || machine(dir(name))),
         :ok <- agreed(r, plan, opts),
         :ok <- runtime(r, plan, fetch, pin),
         {:ok, paths} <- weights(r, fetch) do
      engine =
        [
          model: r["repo"],
          file: paths["model"],
          draft: paths["draft"] || note[:draft],
          vision: paths["vision"],
          context: r["context"],
          speculative: r["speculative"],
          sampling: r["sampling"],
          thinking: r["effort"],
          runtime: if(r["runtime"] == "splash", do: Splash.dir(pin), else: LlamaCpp.server(pin)),
          port: opts[:port]
        ]
        |> Enum.reject(fn {_, v} -> is_nil(v) end)

      before = Teacher.all()[name]

      with {:ok, said} <- Teacher.add(name, r["runtime"], engine) do
        # One that's running was started without what's changed, such as its vision.
        if before && Engine.start(before) != Engine.start(Teacher.all()[name]), do: Engine.Served.stop(before)
        keep([r])
        if note[:effort] && before == nil, do: Teacher.effort(name, note.effort)

        {:ok, "#{r["title"]} is installed. #{said} Whittle starts it when it's wanted. Try: whittle run \"/large:#{name} hello\""}
      end
    end
  end

  # A small model's name is taken.
  defp unclaimed(name) do
    case Models.find(name) do
      {:ok, _} -> {:error, "There's a small model called #{name}, so the large one can't have that name."}
      _ -> :ok
    end
  end

  # One added by its address doesn't take the place of another that has the name.
  defp unused(name, r) do
    case Teacher.all()[name] do
      nil -> :ok
      %{"model" => model} when model == :erlang.map_get("repo", r) -> :ok
      _ -> {:error, "There's a large model called #{name}. Give this one another with --name."}
    end
  end

  # Which llama.cpp or splash runs it.
  defp pin(%{"runtime" => "splash"}, opts), do: opts[:splash] || Splash.pin()
  defp pin(_, opts), do: opts[:llama_cpp] || LlamaCpp.pin()

  defp module(%{"runtime" => "splash"}), do: Splash
  defp module(_), do: LlamaCpp

  defp new_enough(%{"min_build" => min} = r, %{build: build} = pin) when is_integer(min) and min > build,
    do: {:error, "#{r["title"]} needs llama.cpp b#{min}, and this Whittle runs b#{pin.build}. #{Index.update_hint()}"}

  defp new_enough(_, _), do: :ok

  @doc """
  What's still to be downloaded: `%{runtime: bytes or 0, files: [file], bytes: total}`.
  A file of the recipe that's there with the right size is taken as there;
  its SHA-256 is checked before it's used.
  """
  def plan(r, pin \\ nil) do
    pin = pin || pin(r, [])
    missing = Enum.reject(Recipe.files(r), &(File.stat(Path.join(dir(r["name"]), &1["file"])) |> sized?(&1["size"])))
    # Part of one may be there already.
    left = Enum.sum_by(missing, &(&1["size"] - partial(r, &1)))
    runtime = if module(r).installed?(pin), do: 0, else: pin.size
    %{runtime: runtime, files: missing, bytes: left}
  end

  defp sized?({:ok, %{type: :regular, size: size}}, size), do: true
  defp sized?(_, _), do: false

  defp partial(r, f) do
    most = f["size"]

    case File.stat(part(r, f)) do
      {:ok, %{type: :regular, size: size}} when size <= most -> size
      _ -> 0
    end
  end

  defp part(r, f), do: Path.join(dir(r["name"]), f["file"] <> ".part")

  @doc """
  What this Mac has, for the checks: `%{memory: bytes, free: bytes, arm: boolean}`.
  `free` is what's free on the disk `dir` would be on.
  """
  def machine(dir) do
    # It may not be there yet, and asking doesn't make it.
    dir = dir |> Stream.iterate(&Path.dirname/1) |> Enum.find(&(File.dir?(&1) or &1 == Path.dirname(&1)))

    memory =
      case System.cmd("/usr/sbin/sysctl", ["-n", "hw.memsize"], stderr_to_stdout: true) do
        {out, 0} -> String.to_integer(String.trim(out))
        _ -> 0
      end

    free =
      case System.cmd("/bin/df", ["-k", dir], stderr_to_stdout: true) do
        {out, 0} ->
          out
          |> String.split("\n", trim: true)
          |> List.last()
          |> String.split()
          |> Enum.at(3)
          |> String.to_integer()
          |> Kernel.*(1024)

        _ ->
          0
      end

    arm = to_string(:erlang.system_info(:system_architecture)) =~ ~r/\A(aarch64|arm)/
    %{memory: memory, free: free, arm: arm}
  rescue
    _ -> %{memory: 0, free: 0, arm: false}
  end

  @doc "Whether this Mac can run it, and has room: `:ok` or why not."
  def fits(r, plan, machine) do
    need = plan.bytes + plan.runtime * @unpacked + @margin
    gb = 1024 * 1024 * 1024

    cond do
      not machine.arm ->
        {:error, "#{r["title"]} runs on a Mac with Apple silicon, and this one isn't."}

      machine.memory < r["memory_gb"] * gb ->
        {:error,
         "#{r["title"]} needs #{r["memory_gb"]} GB of memory, and this Mac has #{div(machine.memory, gb)} GB. It wasn't downloaded."}

      machine.free < need ->
        {:error,
         "#{r["title"]} needs #{Recipe.size(need)} free on the disk, with some to spare, and there's #{Recipe.size(machine.free)}. It wasn't downloaded."}

      true ->
        :ok
    end
  end

  # Going online is for the person to agree to. With nothing to download, there's nothing to ask.
  defp agreed(_, %{bytes: 0, runtime: 0, files: []}, _), do: :ok

  defp agreed(r, plan, opts) do
    note = opts[:note] || %{}
    question = question(r, plan)
    question = if note[:said], do: String.replace(question, "Go ahead?", note.said <> " Go ahead?"), else: question
    agree(question, "whittle large add #{note[:link] || r["name"]} --yes", opts)
  end

  @doc "Asks `question` as `install/2`'s options say to: `:ok`, or why not. `command` agrees without being asked."
  def agree(question, command, opts) do
    cond do
      opts[:yes] ->
        :ok

      ask = opts[:ask] ->
        if ask.(question), do: :ok, else: {:error, "Nothing was downloaded."}

      true ->
        {:error,
         "#{question |> String.replace_suffix(" Go ahead? [y/N] ", "")}\nRun it in a terminal to be asked, or agree now with: #{command}"}
    end
  end

  @doc "What it asks before it downloads anything."
  def question(r, plan) do
    repos = plan.files |> Enum.map(&repo_of(&1["url"])) |> Enum.uniq() |> Enum.join(", ")
    weights = if plan.files != [], do: ["#{Recipe.size(plan.bytes)} from Hugging Face (#{repos})"], else: []
    runtime = if plan.runtime > 0, do: ["#{module(r).named(pin(r, []))} (#{Recipe.size(plan.runtime)}) from GitHub"], else: []

    "#{r["title"]}: #{r["for"]}#{if r["license"], do: " License: #{r["license"]}."}\n" <>
      "This downloads #{Enum.join(weights ++ runtime, " and ")}, into #{Path.join(Models.home(), "")}. Go ahead? [y/N] "
  end

  # owner/name, from https://huggingface.co/owner/name/resolve/…
  defp repo_of(url), do: url |> URI.parse() |> Map.get(:path) |> String.split("/", trim: true) |> Enum.take(2) |> Enum.join("/")

  defp runtime(_, %{runtime: 0}, _, _), do: :ok

  defp runtime(r, _, fetch, pin) do
    IO.puts(:stderr, "Downloading #{module(r).named(pin)}")
    module(r).install(fetch, pin)
  end

  # Each file, downloaded unless it's there, then checked. One that isn't what was pinned is deleted.
  # A splash draft is the folder its files are in.
  defp weights(r, fetch) do
    File.mkdir_p!(dir(r["name"]))
    [model | rest] = Recipe.files(r)
    parts = for f <- r["parts"] || [], do: f["file"]

    role = fn f ->
      cond do
        f["file"] == r["vision"]["file"] -> "vision"
        f["file"] in parts -> "part"
        true -> "draft"
      end
    end

    done =
      Enum.reduce_while([{"model", model} | Enum.map(rest, &{role.(&1), &1})], {:ok, %{}}, fn {role, f}, {:ok, paths} ->
        case one(r, f, fetch) do
          {:ok, path} -> {:cont, {:ok, Map.put(paths, role, path)}}
          error -> {:halt, error}
        end
      end)

    case {r["runtime"], done} do
      {"splash", {:ok, %{"draft" => _} = paths}} ->
        {:ok, %{paths | "draft" => Path.join(dir(r["name"]), Recipe.draft_dir())}}

      {_, done} ->
        done
    end
  end

  defp one(r, f, fetch) do
    path = Path.join(dir(r["name"]), f["file"])
    part = part(r, f)
    File.mkdir_p!(Path.dirname(path))

    cond do
      sized?(File.stat(path), f["size"]) and sha256(path) == f["sha256"] ->
        {:ok, path}

      # It was counted as there, so downloading it again wasn't asked for.
      sized?(File.stat(path), f["size"]) ->
        File.rm(path)

        {:error,
         "#{f["file"]} isn't what the recipe pinned (its SHA-256 differs), so it was deleted. Run it again to download it."}

      true ->
        File.rm(path)
        # More than it should be can't be carried on from.
        if partial(r, f) == 0, do: File.rm(part)

        done =
          if sized?(File.stat(part), f["size"]) do
            :ok
          else
            IO.puts(:stderr, "Downloading #{f["file"]} (#{Recipe.size(f["size"])})")
            fetch.(f["url"], part)
          end

        with :ok <- done do
          cond do
            not sized?(File.stat(part), f["size"]) ->
              File.rm(part)
              {:error, "#{f["file"]} isn't the size the recipe says, so it was deleted. Try again."}

            sha256(part) != f["sha256"] ->
              File.rm(part)
              {:error, "#{f["file"]} isn't what the recipe pinned (its SHA-256 differs), so it was deleted."}

            true ->
              File.rename!(part, path)
              {:ok, path}
          end
        end
    end
  end

  @doc "A file's SHA-256, read a piece at a time."
  def sha256(path) do
    path
    |> File.stream!(8 * 1024 * 1024)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  @doc """
  Downloads `url` to `path` with curl, over HTTPS only, carrying on from
  what's there already, with curl's progress bar: `:ok` or `{:error, why}`.
  """
  def fetch(url, path) do
    File.mkdir_p!(Path.dirname(path))

    args =
      ["--fail", "--location", "--proto", "=https", "--proto-redir", "=https", "--retry", "3", "--continue-at", "-"] ++
        ["--progress-bar", "--output", path, url]

    case System.cmd("/usr/bin/curl", args) do
      {_, 0} -> :ok
      {_, 6} -> {:error, "Couldn't reach #{URI.parse(url).host}. Is this Mac online?"}
      {_, status} -> {:error, "Downloading #{Path.basename(url)} stopped (curl #{status}). Run it again to carry on."}
    end
  rescue
    ErlangError -> {:error, "This needs curl."}
  end
end
