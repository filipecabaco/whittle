defmodule Whittle.Models do
  @moduledoc """
  The micro models. Each is a folder: model.json says what it's for.

  Built-in ones are in priv/models. What you add, and everything written while
  building a model, is in ~/.whittle/models (or WHITTLE_HOME).
  """

  def home, do: System.get_env("WHITTLE_HOME") || Path.expand("~/.whittle")

  def all, do: Enum.reject(every(), & &1["draft"])

  @doc "Models being built. They can't answer yet."
  def drafts, do: Enum.filter(every(), & &1["draft"])

  defp every do
    [Path.join(priv(), "models"), Path.join(home(), "models")]
    |> Enum.flat_map(&Path.wildcard(Path.join(&1, "*/model.json")))
    |> Enum.map(fn file -> file |> File.read!() |> JSON.decode!() |> Map.put("dir", Path.dirname(file)) end)
    |> Enum.uniq_by(& &1["name"])
    |> Enum.map(&Whittle.Retro.tuned/1)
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

  @doc "Requests the model handles, one to a line in requests.txt. The router learns from these."
  def requests(name) do
    [Path.join([priv(), "models", name, "requests.txt"]), work(name, "requests.txt")]
    |> Enum.filter(&File.exists?/1)
    |> Enum.flat_map(&(&1 |> File.read!() |> String.split("\n", trim: true)))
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

  def priv, do: :code.priv_dir(:whittle) |> to_string()

  @doc "The trained part, once there is one."
  def adapter(%{"rung" => true}), do: nil

  def adapter(model) do
    dir = work(model["name"], "adapter")
    if File.exists?(Path.join(dir, "adapters.safetensors")), do: dir
  end
end
