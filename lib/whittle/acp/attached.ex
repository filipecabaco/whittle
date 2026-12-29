defmodule Whittle.ACP.Attached do
  @moduledoc """
  The files attached to an ACP prompt. An app embeds a file's text (a
  `resource`), or links to it (a `resource_link`, which every agent must take).

  A linked file is read through the app before a model sees the prompt, as
  the large model's `read_file` reads one: with the app's `fs`, or else its
  terminal, once `Whittle.ACP.Folders` says the path is in the session's
  folders. Only reading, so nobody's asked. Then small models and the large
  one get its text as they get an embedded file's. A link that isn't a file
  here, is outside the folders, or isn't text stays a link, said by name. An
  embedded file that isn't text (a `blob`) is said by name too, not dropped.

  A PDF or a picture, linked or embedded, is given as the words in it, which
  macOS reads (`Whittle.Scan`). So is a linked film, with a few of its frames for
  a large model that sees. What's known of each file, `Whittle.FileFacts`, is
  kept in the turn's work, by name, to decide who can take it.
  """
  alias Whittle.ACP
  alias Whittle.ACP.{Folders, Tools}
  alias Whittle.{FileFacts, Long, Scan, Teacher}

  # Characters of one linked file a model's given, and how many are read.
  @most 1_000_000
  @files 10

  @doc """
  The files in an ACP prompt, in order: `{uri, text}` for an embedded text
  file, `{uri, nil}` for a link, and `{uri, :binary}` for an embedded file that
  isn't text.
  """
  def files(blocks) when is_list(blocks), do: for(b <- blocks, f = file(b), do: f)
  def files(_), do: []

  defp file(%{"type" => "resource", "resource" => %{"text" => t} = r}) when is_binary(t), do: {uri(r["uri"]), t}
  defp file(%{"type" => "resource", "resource" => %{"blob" => b} = r}) when is_binary(b), do: {uri(r["uri"]), :binary}
  defp file(%{"type" => "resource_link", "uri" => uri}) when is_binary(uri), do: {uri, nil}
  defp file(_), do: nil

  defp uri(uri) when is_binary(uri) and uri != "", do: uri
  defp uri(_), do: "file"

  @doc """
  What a turn needs to read the files linked in `prompt` through the app, or
  nil when nothing's linked, nor embedded that macOS can read. `given` is what the session lends, as
  `Whittle.ACP.Tools.new/2` takes it.
  """
  def reader(prompt, given) do
    links = for({"file://" <> _ = uri, nil} <- files(prompt), uniq: true, do: uri)

    case {links, if(Scan.here?(), do: scans(prompt), else: [])} do
      {[], []} ->
        nil

      {links, scans} ->
        %{
          links: Enum.take(links, @files),
          scans: Enum.take(scans, @files),
          given: Map.merge(given, %{mcp: %{}, pending: [], skills: []})
        }
    end
  end

  # Embedded files that aren't text, but whose words macOS can read: `{uri, kind, base64}`.
  defp scans(prompt) when is_list(prompt) do
    for %{"type" => "resource", "resource" => %{"blob" => b} = r} <- prompt,
        is_binary(b),
        not is_binary(r["text"]),
        kind = Scan.kind(r["mimeType"]) || Scan.kind(uri(r["uri"])),
        # A film is only read from its file.
        kind != "media",
        do: {uri(r["uri"]), kind, b}
  end

  defp scans(_), do: []

  @doc """
  `work`, with the linked files it can read put in: in its `prompt`, as
  embedded files, and in its `message`, and the large model's it escalates
  to, in place of their links. `read` reads one through the app, for tests, and gives
  its text, or what's known of it.
  """
  def fill(work, main, read \\ nil)

  def fill(%{attached: %{links: links, given: given} = attached} = work, main, read) do
    read = read || reads(Tools.new(given, main))
    linked = for uri <- links, got = read.(uri), into: %{}, do: {uri, got}
    known = for {uri, kind, coded} <- attached[:scans] || [], into: linked, do: {uri, scanned(uri, kind, coded)}
    texts = Map.new(known, fn {uri, got} -> {uri, with(%FileFacts{text: text} <- got, do: text)} end)
    facts = for {uri, %FileFacts{} = f} <- known, into: %{}, do: {Path.basename(uri), f}

    cond do
      texts == %{} -> work
      facts == %{} -> put(work, texts)
      true -> work |> put(texts) |> Map.put(:facts, facts) |> shown(facts)
    end
  end

  def fill(work, _, _), do: work

  # A film's frames go to the large model as pictures do, if it sees. If not, it has the words in them.
  defp shown(%{escalate: {large, big}} = work, facts) do
    frames = for {_, %{kind: "media", pictures: pictures}} <- facts, p <- pictures, do: p

    if frames != [] and Teacher.sees?(big[:model]),
      do: %{work | escalate: {large, Map.update(big, :images, frames, &((&1 || []) ++ frames))}},
      else: work
  end

  defp shown(work, _), do: work

  defp scanned(uri, kind, coded) do
    with {:ok, bytes} <- Base.decode64(coded, ignore: :whitespace), {:ok, scan} <- Scan.bytes(kind, bytes) do
      told(uri, kind, scan)
    else
      {:error, why} -> "[Whittle couldn't read it: #{why}.]"
      :error -> "[Whittle couldn't read it.]"
    end
  end

  defp told(uri, kind, scan) do
    facts = uri |> Path.basename() |> FileFacts.scanned(kind, nil, scan)
    if kind == "image", do: %{facts | text: Scan.unseen(scan)}, else: facts
  end

  defp put(work, texts) do
    work
    |> update(:prompt, fn blocks -> Enum.map(blocks, &embed(&1, texts)) end)
    |> update(:message, fn message -> Enum.reduce(texts, message, fn {uri, text}, m -> ACP.embedded(m, uri, text) end) end)
    |> update(:escalate, fn {large, w} -> {large, put(w, texts)} end)
  end

  defp update(work, key, change) do
    case work do
      %{^key => value} when value != nil -> %{work | key => change.(value)}
      _ -> work
    end
  end

  defp embed(%{"type" => "resource_link", "uri" => uri} = link, texts) do
    case texts[uri] do
      nil ->
        link

      text ->
        %{"type" => "resource", "resource" => %{"uri" => uri, "mimeType" => link["mimeType"] || "text/plain", "text" => text}}
    end
  end

  defp embed(%{"type" => "resource", "resource" => %{"blob" => _} = r} = block, texts) do
    case texts[uri(r["uri"])] do
      nil -> block
      text -> %{"type" => "resource", "resource" => %{"uri" => uri(r["uri"]), "mimeType" => "text/plain", "text" => text}}
    end
  end

  defp embed(block, _), do: block

  defp reads(nil), do: fn _ -> nil end

  defp reads(t) do
    fn "file://" <> rest ->
      with path = URI.decode(rest),
           {:ok, real} <- Folders.check(path, t.roots, resolve: Folders.through(t)),
           {:ok, got} <- got(t, path, real) do
        got
      else
        _ -> nil
      end
    end
  end

  defp got(t, path, real) do
    kind = Scan.kind(real)

    if kind && Scan.here?() && t.caps["terminal"] == true do
      with {:ok, scan} <- Scan.through(t, kind, real), do: {:ok, told(path, kind, scan)}
    else
      with {:ok, %{"content" => text}} when is_binary(text) <- Tools.look(t, real), do: {:ok, Long.first(text, @most)}
    end
  end
end
