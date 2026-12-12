defmodule Whittle.Reads.Adapter do
  @moduledoc """
  What `whittle train` taught a model's reader: a LoRA adapter for its tiny
  base, kept in `~/.whittle/adapters/NAME/KEY/`. The key is made from what the
  reader is asked with, its base, instructions and examples, so a model whose
  `reads` changes has to be trained again, and one that's the same again, as
  when it's added once more, finds its adapter.

  Beside the adapter, `meta.json` says what it was taught from and how it
  scored on the model's tests.json: the rules alone, the rules with the reader
  before it was trained, and after. It's `on` only if, after, the rules with
  it got at least as many right as the rules alone, and nothing it read was let
  through wrongly. A reader that's `"on": false` in its model.json is used once
  its adapter is on, and with the adapter.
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

  @doc "Where a model's adapter is, or would be."
  def path(%{"name" => name} = model) when is_binary(name), do: if(k = key(model), do: Path.join(dir(name), k))
  def path(_), do: nil

  @doc "Its adapter's folder, if it has one that's whole."
  def of(model) do
    with p when is_binary(p) <- path(model),
         true <- Enum.all?(~w(adapter_config.json adapters.safetensors meta.json), &File.regular?(Path.join(p, &1))),
         do: p,
         else: (_ -> nil)
  end

  @doc "What's said about its adapter, from meta.json, or nil."
  def meta(model) do
    with p when is_binary(p) <- of(model), do: Models.read_json(Path.join(p, "meta.json"), %{})
  end

  @doc "Whether its adapter passed, so the reader is used with it."
  def on?(model), do: match?(%{"on" => true}, meta(model))

  @doc "Keeps what's said about an adapter."
  def save_meta(folder, meta), do: Models.write_json(Path.join(folder, "meta.json"), meta)

  @doc "Puts a newly taught adapter in place, and drops the model's older ones."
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

  @doc "A line about a model's adapter, for whittle list and whittle check, or nil if it has none."
  def said(model) do
    case meta(model) do
      %{"score" => %{"after" => a, "rules" => r, "tests" => n}} = m ->
        state = if m["on"], do: "on", else: "kept off"

        "trained reader #{state}: #{a["right"]} of #{n} right with it, #{r["right"]} with the rules alone, #{a["wrong"]} wrong let through"

      %{} ->
        "trained reader, not scored"

      nil ->
        nil
    end
  end
end
