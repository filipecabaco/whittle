defmodule Whittle.Models do
  @moduledoc """
  The models you added. Each is a folder: model.json says what it's for.

  Whittle has none of its own. Every model is added, as any shared one is (see
  `Whittle.Share`), and kept in ~/.whittle/models (or WHITTLE_HOME), with
  everything written while building one. `whittle setup` offers a starter set.
  """

  def home, do: System.get_env("WHITTLE_HOME") || Path.expand("~/.whittle")

  def all, do: Enum.reject(every(), &(&1["draft"] || not Whittle.Device.for?(&1)))

  @doc "Models being built. They can't answer yet."
  def drafts, do: Enum.filter(every(), & &1["draft"])

  # It's asked for often, so the files are read each time but only worked out
  # again when what's in them has changed.
  defp every do
    files =
      for dir <- [Path.join(home(), "models")],
          name <- names(dir),
          do: Path.join([dir, name, "model.json"])

    read = for file <- files, {:ok, text} <- [File.read(file)], do: {file, text}
    tuned = Path.join(home(), "tuned")
    changes = for name <- names(tuned), {:ok, text} <- [File.read(Path.join(tuned, name))], do: {name, text}

    remember(:models, {read, changes}, fn ->
      read
      |> Enum.map(fn {file, text} -> text |> JSON.decode!() |> Map.put("dir", Path.dirname(file)) end)
      |> Enum.uniq_by(& &1["name"])
      |> Enum.map(&Whittle.Retro.tuned/1)
    end)
  end

  # What's in a folder, in order, as `*` finds it.
  defp names(dir) do
    case File.ls(dir) do
      {:ok, names} -> names |> Enum.reject(&String.starts_with?(&1, ".")) |> Enum.sort()
      _ -> []
    end
  end

  @doc """
  What `fun` gives, worked out again only when `input` isn't what it was last
  time. It's kept for every process, by `key`, so `fun` must give the same for
  the same `input`.
  """
  def remember(key, input, fun) do
    case :persistent_term.get({__MODULE__, key}, nil) do
      {^input, value} ->
        value

      _ ->
        value = fun.()
        :persistent_term.put({__MODULE__, key}, {input, value})
        value
    end
  end

  @doc "A model that's ready to use."
  def get(name) do
    case find(name) do
      {:ok, %{"draft" => true}} ->
        {:error, "#{name} is still being built. It needs tests and a way to check its answers first."}

      other ->
        other
    end
  end

  @doc "Any model, ready or not."
  def find(name) do
    case Enum.find(every(), &(&1["name"] == name)) do
      nil -> {:error, "There's no model called #{name}. Try: whittle list"}
      model -> {:ok, model}
    end
  end

  @doc "Where a model's practice examples and results are kept."
  def work(name, file), do: Path.join([home(), "models", name, file])

  @doc """
  Requests the model handles: those in its model.json, and yours, one to a line
  in requests.txt beside it. The router learns from these.
  """
  def requests(name) do
    said = with {:ok, %{"requests" => list}} when is_list(list) <- find(name), do: list, else: (_ -> [])
    said ++ yours(name)
  end

  @doc "Only yours: those `whittle retro teach` and `retro new` gave it, in requests.txt."
  def yours(name) do
    case File.read(work(name, "requests.txt")) do
      {:ok, text} -> String.split(text, "\n", trim: true)
      _ -> []
    end
  end

  @doc "Adds requests the model should take."
  def add_requests(name, requests) do
    new = requests |> Enum.map(&(&1 |> String.split() |> Enum.join(" "))) |> Enum.uniq()
    file = work(name, "requests.txt")
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, Enum.map(new -- requests(name), &(&1 <> "\n")), [:append])
  end

  @doc "Starts building a model."
  def start(name, about) do
    about = about |> String.split() |> Enum.join(" ")

    cond do
      not (name =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/) or name in ["none", "router"] ->
        {:error, "Use a short name like git-helper."}

      about == "" ->
        {:error, "Say what it's for."}

      match?({:ok, _}, find(name)) ->
        {:error, "There's already a model called #{name}."}

      true ->
        file = work(name, "model.json")
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, JSON.encode!(%{name: name, about: about, draft: true}))
    end
  end

  @bases %{"tiny" => "mlx-community/Qwen3.5-0.8B-bf16", "medium" => "mlx-community/Qwen3.5-4B-MLX-4bit"}

  @doc """
  Which is the larger model, as a name for what `base/1` gives. It's whichever
  one someone runs on this Mac, so it's asked rather than opened.
  """
  def larger, do: "larger"

  @doc "What a model is made from. One someone shares can only say how big."
  def base(%{"size" => "large"}), do: larger()
  def base(model), do: model["base"] || @bases[model["size"] || "tiny"]

  def sizes, do: Map.keys(@bases) ++ ["large"]

  @doc "Which size a base is, if it's one Whittle comes with."
  def size_of(base), do: Enum.find_value(@bases, fn {size, b} -> if b == base, do: size end)

  def priv, do: :code.priv_dir(:whittle) |> to_string()

  @doc "What a JSON file holds, if it's a map or a list as `empty` is. If not, `empty`."
  def read_json(file, empty) do
    with {:ok, text} <- File.read(file),
         {:ok, held} when is_map(held) == is_map(empty) and is_list(held) == is_list(empty) <- JSON.decode(text),
         do: held,
         else: (_ -> empty)
  end

  @doc """
  Writes a file, and its folder if need be. It's written to one side first, so
  half a file is never left. With `private: true`, only you can read it, and
  the file it's written to first is made new, never one already there. With
  `once: true`, a file that's already there is kept, and it says
  `{:error, :eexist}`.
  """
  def write(file, data, opts \\ []) do
    File.mkdir_p!(Path.dirname(file))
    new = "#{file}.#{System.unique_integer([:positive])}.new"
    if opts[:private], do: File.write!(new, "", [:exclusive]), else: File.touch!(new)
    if opts[:private], do: File.chmod!(new, 0o600)
    File.write!(new, data)

    if opts[:once] do
      # A link can't be made over a file that's there, so two at once can't both win.
      linked = File.ln(new, file)
      File.rm(new)
      linked
    else
      File.rename!(new, file)
    end
  end

  def write_json(file, data, opts \\ []), do: write(file, JSON.encode!(data), opts)

  @doc """
  A key of Whittle's own, such as `engine-key`: made at random the first time,
  and kept in Whittle's folder where only you can read it.
  """
  def secret(name) do
    file = Path.join(home(), name)

    case File.read(file) do
      {:ok, key} when byte_size(key) >= 32 ->
        File.chmod(file, 0o600)
        String.trim(key)

      other ->
        # One too short to be a key isn't one of Whittle's.
        if match?({:ok, _}, other), do: File.rm(file)
        write(file, Base.encode16(:crypto.strong_rand_bytes(24), case: :lower), private: true, once: true)
        file |> File.read!() |> String.trim()
    end
  end

  @doc """
  A folder of Whittle's own where anyone can make one, such as /private/tmp,
  made if need be. It and the folder it's in must be yours, and not links, as
  whoever made either could read or swap what's put there. Only you can change
  the one it's in, and only you can use it.
  """
  def private_dir!(path) do
    File.mkdir_p!(path)
    me = File.stat!(System.user_home!()).uid

    for {dir, most} <- [{Path.dirname(path), 0o755}, {path, 0o700}] do
      case File.lstat(dir) do
        {:ok, %{type: :directory, uid: ^me, mode: now}} ->
          now = Bitwise.band(now, 0o7777)
          if Bitwise.band(now, most) != now, do: File.chmod!(dir, Bitwise.band(now, most))

        _ ->
          raise File.Error, reason: :eacces, action: "use a folder someone else made", path: dir
      end
    end

    path
  end

  @doc "The trained part, once there is one."
  def adapter(%{"rung" => true}), do: nil

  def adapter(model) do
    dir = work(model["name"], "adapter")
    if File.exists?(Path.join(dir, "adapters.safetensors")), do: dir
  end
end
