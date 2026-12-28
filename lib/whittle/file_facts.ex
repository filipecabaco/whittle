defmodule Whittle.FileFacts do
  @moduledoc """
  What a file someone gave is, worked out before a model is chosen, with no
  model: its kind, its size, and what macOS or Erlang can read of it.

  It decides who can take it: a film, a picture for a model that sees, or
  more text than the small model reads is for the large model at once
  (`larger/2`). And it goes along, as `said`, `text` and `pictures`, so the
  large model starts from what's known rather than from the file's name.
  """
  alias Whittle.{Long, Models, Scan, Teacher}

  defstruct name: nil, kind: "text", said: "", text: "", pictures: []

  @typedoc """
  `kind` is "text", "pdf", "image", "media" or "other"; `said`, what it is in a few words; `text`, the
  words in it; `pictures`, `data:` addresses for a model that sees.
  """
  @type t :: %__MODULE__{name: String.t(), kind: String.t(), said: String.t(), text: String.t(), pictures: [String.t()]}

  # As much as a model that sees is given of one picture (see `Whittle.ACP.Prompt`).
  @picture_most 8_000_000
  # Names of what's in an archive, at most.
  @names 200

  @doc "Of the file at `path`, called `name`: `{:ok, facts}`, or `{:error, why}`, with `:unread` when it can't be opened."
  def read(path, name) do
    kind = if Scan.here?(), do: Scan.kind(name)

    # A film is read where it is: only its frames are ever held.
    if kind == "media" do
      with {:ok, %{type: :regular, size: size}} <- File.stat(path),
           {:ok, file} <- File.open(path, [:read]),
           :ok <- File.close(file) do
        with {:ok, scan} <- Scan.file(kind, path), do: {:ok, scanned(name, kind, size, scan)}
      else
        {:error, why} when is_atom(why) -> {:error, :unread}
        {:ok, _} -> {:error, :unread}
        error -> error
      end
    else
      case File.read(path) do
        {:ok, bytes} -> of(name, bytes, kind)
        _ -> {:error, :unread}
      end
    end
  end

  @doc "Of `bytes`, whose `kind` is what `Whittle.Scan.kind/1` says, or nil."
  def of(name, bytes, kind \\ nil)

  def of(name, bytes, nil) do
    if String.valid?(bytes) and not String.contains?(bytes, <<0>>),
      do: {:ok, %__MODULE__{name: name, said: text_said(bytes), text: bytes}},
      else: {:ok, other(name, bytes)}
  end

  def of(name, bytes, kind) do
    with {:ok, scan} <- Scan.bytes(kind, bytes) do
      facts = scanned(name, kind, byte_size(bytes), scan)
      {:ok, if(kind == "image", do: %{facts | pictures: picture(bytes)}, else: facts)}
    end
  end

  @doc "Of what `Whittle.Scan` read of it. `size`, in bytes, is nil when that isn't known."
  def scanned(name, kind, size, scan) do
    what =
      case kind do
        "pdf" -> "a PDF, #{plural(scan.pages, "page")}"
        "image" -> "a picture"
        "media" -> Scan.media_said(scan)
      end

    %__MODULE__{
      name: name,
      kind: kind,
      said: if(size, do: "#{what}, #{size(size)}", else: what),
      text: Scan.said(scan),
      pictures: scan.frames
    }
  end

  defp picture(<<0x89, "PNG", _::binary>> = b) when byte_size(b) <= @picture_most,
    do: ["data:image/png;base64," <> Base.encode64(b)]

  defp picture(<<0xFF, 0xD8, _::binary>> = b) when byte_size(b) <= @picture_most,
    do: ["data:image/jpeg;base64," <> Base.encode64(b)]

  defp picture(_), do: []

  defp text_said(""), do: "empty"

  defp text_said(text) do
    lines = length(:binary.matches(text, "\n")) + if(String.ends_with?(text, "\n"), do: 0, else: 1)
    "text, #{size(byte_size(text))}, #{plural(lines, "line")}"
  end

  # Not text, and nothing here reads it: what it is, by how it starts, is still worth knowing.
  defp other(name, bytes) do
    {what, more} = sort(bytes)

    %__MODULE__{
      name: name,
      kind: "other",
      said: "#{what}, #{size(byte_size(bytes))}",
      text: more || "[Whittle can't read what's in it.]"
    }
  end

  defp sort(<<"PK", 3, 4, _::binary>> = bytes) do
    case :zip.list_dir(bytes) do
      {:ok, [_ | entries]} ->
        names = for e <- entries, do: e |> elem(1) |> to_string()
        left = length(names) - @names
        more = if left > 0, do: "\n[… #{left} more files]", else: ""

        {"a zip archive of #{plural(length(names), "file")}",
         "The files in it:\n" <> Enum.join(Enum.take(names, @names), "\n") <> more}

      _ ->
        {"a zip archive", nil}
    end
  end

  defp sort(<<"SQLite format 3", 0, _::binary>>), do: {"a SQLite database", nil}
  defp sort(<<0x1F, 0x8B, _::binary>>), do: {"a gzip archive", nil}
  defp sort(<<_::binary-size(4), "ftyp", _::binary>>), do: {"a film or a recording", nil}
  defp sort(<<magic::32, _::binary>>) when magic in [0xCFFAEDFE, 0xCAFEBABE], do: {"a Mac program", nil}
  defp sort(<<"%PDF", _::binary>>), do: {"a PDF", nil}
  defp sort(_), do: {"not text", nil}

  @doc """
  Why it's for a larger model than `model`, the small one that would take it, in a few words, or nil when
  it isn't. Nil too with no large model: then what's here is the best there is.
  """
  def larger(%__MODULE__{} = facts, model) do
    cond do
      Teacher.all() == %{} ->
        nil

      facts.kind in ["media", "other"] ->
        "#{facts.name} is #{facts.said}, which a small model can't make sense of."

      facts.kind == "image" and facts.pictures != [] and Teacher.sees?() ->
        "#{facts.name} is a picture, which the large model can look at."

      long?(facts.text, model) ->
        "#{facts.name} is longer than a small model reads: #{facts.said}."

      true ->
        nil
    end
  end

  # One that writes it again is given it a part at a time, and says itself when that's too many.
  defp long?(text, name) do
    case Models.get(name || "") do
      {:ok, %{"only" => "text"}} -> false
      {:ok, %{"kind" => "command"}} -> false
      {:ok, model} -> String.length(text) > Long.whole(model)
      _ -> false
    end
  end

  @doc "It, in bytes, as a person reads it."
  def size(n) when n < 1_000, do: plural(n, "byte")
  def size(n) when n < 1_000_000, do: "#{div(n + 500, 1_000)} KB"
  def size(n), do: "#{Float.round(n / 1_000_000, 1)} MB"

  defp plural(n, word), do: Whittle.Said.plural(n, word)
end
