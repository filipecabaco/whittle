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
  """
  alias Whittle.ACP
  alias Whittle.ACP.{Folders, Tools}

  # Characters of one linked file a model's given, and how many are read.
  @most 100_000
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
  nil when nothing's linked. `given` is what the session lends, as
  `Whittle.ACP.Tools.new/2` takes it.
  """
  def reader(prompt, given) do
    case for({"file://" <> _ = uri, nil} <- files(prompt), uniq: true, do: uri) do
      [] -> nil
      links -> %{links: Enum.take(links, @files), given: Map.merge(given, %{mcp: %{}, pending: [], skills: []})}
    end
  end

  @doc """
  `work`, with the linked files it can read put in: in its `prompt`, as
  embedded files, and in its `message`, and the large model's it escalates
  to, in place of their links. `read` reads one through the app, for tests.
  """
  def fill(work, main, read \\ nil)

  def fill(%{attached: %{links: links, given: given}} = work, main, read) do
    read = read || reads(Tools.new(given, main))
    texts = for uri <- links, text = read.(uri), is_binary(text), into: %{}, do: {uri, text}
    if texts == %{}, do: work, else: put(work, texts)
  end

  def fill(work, _, _), do: work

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

  defp embed(block, _), do: block

  defp reads(nil), do: fn _ -> nil end

  defp reads(t) do
    fn "file://" <> rest ->
      with path = URI.decode(rest),
           {:ok, real} <- Folders.check(path, t.roots, resolve: Folders.through(t)),
           {:ok, %{"content" => text}} when is_binary(text) <- Tools.read(t, real) do
        if String.length(text) > @most,
          do: String.slice(text, 0, @most) <> "\n[Whittle cut it here, at #{@most} characters.]",
          else: text
      else
        _ -> nil
      end
    end
  end
end
