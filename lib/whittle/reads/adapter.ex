defmodule Whittle.Reads.Adapter do
  @moduledoc """
  What a model's reader was taught: a LoRA adapter for its tiny base. One
  `whittle train` taught here is kept in `~/.whittle/adapters/NAME/KEY/`, and
  one shared with the model, downloaded when it's added (see `Whittle.Shared`),
  in `~/.whittle/adapters/.shared/NAME/KEY/`. The key is made from what the
  reader is asked with, its base, instructions and examples, so a model whose
  `reads` changes has to be trained again, and takes no adapter shared for
  what it was, and one that's the same again, as when it's added once more,
  finds its adapter.

  Beside the adapter, `meta.json` says what it was taught from and how it
  scored on the model's tests.json: the rules alone, the rules with the reader
  before it was trained, and after. It's `on` only if, after, the rules with
  it got at least as many right as the rules alone, and nothing it read was let
  through wrongly. A shared one passed that where it was taught, and says so,
  with `"shared": true`. A reader that's `"on": false` in its model.json is
  used once its adapter is on, and with the adapter.

  When there are both, the one taught here is used only if it's on and scored
  at least as well as the shared one; otherwise the shared one is.
  """
  alias Whittle.Models

  # Changed when what's taught, or how it's asked, changes, so every adapter is taught again.
  @version 1

  def root, do: Path.join(Models.home(), "adapters")
  def dir(name), do: Path.join(root(), name)

  @doc "The key for a model's reader, or nil if it doesn't read."
  def key(%{"reads" => %{"instructions" => i, "examples" => e}} = model) do
    [@version, Models.base(model), i, e]
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  def key(_), do: nil

  @doc "Where a model's adapter taught here is, or would be."
  def path(%{"name" => name} = model) when is_binary(name), do: if(k = key(model), do: Path.join(dir(name), k))
  def path(_), do: nil

  @doc "Where a model's shared adapter is, or would be."
  def shared_path(%{"name" => name} = model) when is_binary(name),
    do: if(k = key(model), do: Path.join(shared_dir(name), k))

  def shared_path(_), do: nil

  @doc "Where a model's shared adapters are kept, whatever its reader: `whittle remove` takes them with it."
  def shared_dir(name), do: Path.join([root(), ".shared", name])

  @doc """
  The adapter in use: the one taught here if it's on and did at least as well
  as the shared one, or else the shared one. With only one, that one.
  """
  def of(model) do
    case {trained(model), shared(model)} do
      {nil, shared} -> shared
      {trained, nil} -> trained
      {trained, shared} -> if(better?(trained, shared), do: trained, else: shared)
    end
  end

  defp better?(trained, shared) do
    mine = read(trained)
    mine["on"] == true and Whittle.Shared.at_least?(mine["score"], read(shared)["score"], :model)
  end

  @doc "The adapter taught here, if there's one that's whole."
  def trained(model), do: whole(path(model))

  @doc "The shared adapter, if there's one that's whole, for this model as it is."
  def shared(model) do
    with p when is_binary(p) <- whole(shared_path(model)),
         %{"shared" => true, "base" => base} <- read(p),
         true <- base == Models.base(model),
         do: p,
         else: (_ -> nil)
  end

  defp whole(p) when is_binary(p) do
    if Enum.all?(~w(adapter_config.json adapters.safetensors meta.json), &File.regular?(Path.join(p, &1))), do: p
  end

  defp whole(_), do: nil

  defp read(folder), do: Models.read_json(Path.join(folder, "meta.json"), %{})

  @doc "What's said about the adapter in use, from its meta.json, or nil."
  def meta(model) do
    with p when is_binary(p) <- of(model), do: read(p)
  end

  @doc "What's said about the adapter in a folder."
  def meta_at(folder), do: read(folder)

  @doc "Whether the adapter in use passed, so the reader is used with it."
  def on?(model), do: match?(%{"on" => true}, meta(model))

  @doc "Keeps what's said about an adapter."
  def save_meta(folder, meta), do: Models.write_json(Path.join(folder, "meta.json"), meta)

  @doc "Puts a newly taught adapter in place, and drops the model's older ones. A shared one stays."
  def keep(model, from) do
    to = path(model)
    for old <- Path.wildcard(Path.join(dir(model["name"]), "*")), old != from, do: File.rm_rf!(old)
    File.mkdir_p!(Path.dirname(to))
    File.rename!(from, to)
    to
  end

  @doc "A folder to teach one into, which only becomes its adapter once it's whole."
  def scratch(model) do
    # What a run that was stopped left.
    for old <- Path.wildcard(Path.join(dir(model["name"]), ".new-*"), match_dot: true), do: File.rm_rf!(old)
    Path.join(dir(model["name"]), ".new-#{System.unique_integer([:positive])}")
  end

  @doc "Its size on disk, in MB."
  def megabytes(folder) do
    bytes = folder |> Path.join("*") |> Path.wildcard() |> Enum.map(&File.stat!(&1).size) |> Enum.sum()
    Float.round(bytes / 1_000_000, 1)
  end

  @doc """
  A line about a model's adapter, for whittle list, show and check, or nil if
  it has none: which is used, shared or trained here, and how it scored.
  """
  def said(model) do
    used = of(model)
    other = Enum.find([trained(model), shared(model)], &(&1 && &1 != used))

    case used && read(used) do
      %{"score" => %{"after" => _}} = m ->
        state = if m["on"], do: "on", else: "kept off"
        Enum.join([line(m, state) | List.wrap(other && also(read(other)))], "; ")

      %{} ->
        "trained reader, not scored"

      nil ->
        nil
    end
  end

  defp line(%{"score" => %{"after" => a, "rules" => r, "tests" => n}} = m, state) do
    who = if m["shared"], do: "shared reader #{state}, trained #{m["trained"]}", else: "reader trained here #{state}"
    "#{who}: #{a["right"]} of #{n} right with it, #{r["right"]} with the rules alone, #{a["through"]} wrong let through"
  end

  # Why the other one isn't used.
  defp also(%{"shared" => true, "score" => %{"after" => a, "tests" => n}}),
    do: "used instead of the shared one, which got #{a["right"]} of #{n} right"

  defp also(%{"score" => %{"after" => a, "tests" => n}} = m),
    do:
      "the one trained here #{if m["on"], do: "scored lower", else: "didn't pass"}, #{a["right"]} of #{n} right, so the shared one is used"

  defp also(_), do: "the one trained here isn't scored, so the shared one is used"
end
