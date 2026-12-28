defmodule Whittle.Scan do
  @moduledoc """
  The words in a PDF or a picture, read by macOS itself: PDFKit for a PDF's own
  text, and Vision's text recognition for a picture or a scanned page. Of a film
  or a recording, AVFoundation says how long it is and gives a few frames, whose
  words are read too. What's said in it isn't. There's
  no model to download, and nothing leaves the Mac. `priv/scan.js` does it, run
  by `osascript`; it only reads.

  Which it is goes by the file's ending or its type, never by a model. Bytes
  Whittle was given go to it on standard input, so no copy is kept. A file it
  was only given a link to is read through the app's terminal (`through/3`),
  once `Whittle.ACP.Folders` has said it may be.

  Vision says how sure it is of each line. Those it isn't sure of are `hard`,
  so a large model that sees can be shown the picture instead. It can also be
  sure and wrong, about the smallest text.
  """
  alias Whittle.ACP.Tools
  alias Whittle.Models

  @osascript "/usr/bin/osascript"
  @pictures ~w(.png .jpg .jpeg .heic .tif .tiff .gif .bmp .webp)
  @media ~w(.mov .mp4 .m4v .mp3 .m4a .wav .aif .aiff .aac .flac .caf)
  @most_bytes 50_000_000
  @most 200_000
  @wait 60_000

  @typedoc """
  `hard`, the lines it wasn't sure of; `pages`, how many there are; `read`, how many of them were read;
  `media`, of a film or a recording, `%{seconds:, size: [wide, high] | nil, sound:}`; `frames`, its frames,
  as `data:` addresses.
  """
  @type t :: %{
          text: String.t(),
          hard: [String.t()],
          pages: non_neg_integer(),
          read: non_neg_integer(),
          scanned: boolean(),
          media: map() | nil,
          frames: [String.t()]
        }

  @doc "Whether this Mac can read them. Not on an iPhone or Linux."
  def here? do
    case Application.get_env(:whittle, :scan) do
      nil -> File.exists?(@osascript) and not Whittle.Device.phone?()
      false -> false
      _ -> true
    end
  end

  @doc "`\"pdf\"`, `\"image\"` or `\"media\"`, a film or a recording, from a file's name, address or MIME type, or nil for anything else."
  def kind("application/pdf"), do: "pdf"
  def kind("image/svg" <> _), do: nil
  def kind("image/" <> _), do: "image"
  # .ts, which is TypeScript far more often.
  def kind("video/mp2t"), do: nil
  def kind("video/" <> _), do: "media"
  def kind("audio/" <> _), do: "media"

  def kind(name) when is_binary(name) do
    case name |> Path.extname() |> String.downcase() do
      ".pdf" -> "pdf"
      ext when ext in @pictures -> "image"
      ext when ext in @media -> "media"
      _ -> nil
    end
  end

  def kind(_), do: nil

  @doc """
  Whether all that's asked is what a picture says, such as "what does this
  say" or "copy the text", so its words are the answer. Anything more, such as
  translating it or saying whether it looks right, isn't.
  """
  def only_words?(request) do
    said = request |> String.downcase() |> String.replace(~r/[^\p{L}\s']/u, " ") |> String.split() |> Enum.join(" ")
    said = Regex.replace(~r/\A(?:(?:please|can you|could you|hey|hi) )+|(?: (?:please|for me|thanks|thank you))+\z/, said, "")
    it = "(?:this|it|that|(?:this|the|that|my) (?:picture|image|screenshot|photo|scan|sign|note|page))"
    text = "(?:(?:all )?(?:the |its )?(?:text|words|writing))"

    said =~
      ~r/\A(?:ocr(?: #{it})?|what does #{it} say|what(?:'s| is) (?:written|the text)(?: (?:here|in #{it}|on #{it}))?|(?:read|transcribe) (?:#{it}|#{text})(?: out)?(?: (?:in|from|on) #{it})?|(?:copy|extract|get|give me|pull)(?: out)? #{text}(?: out)?(?: (?:in|from|on|of) #{it})?)\z/
  end

  @doc "The words in `bytes`, a PDF or a picture: `{:ok, t}` or `{:error, why}`."
  def bytes("media", _), do: {:error, "a film or a recording is only read from its file"}

  def bytes(kind, bytes) when byte_size(bytes) in 1..@most_bytes//1 do
    case Application.get_env(:whittle, :scan) do
      run when is_function(run, 2) -> kind |> run.(bytes) |> parse()
      _ -> if here?(), do: kind |> piped(bytes) |> parse(), else: {:error, "only a Mac can read that"}
    end
  end

  def bytes(_, ""), do: {:error, "it's empty"}
  def bytes(_, _), do: {:error, "it's over #{div(@most_bytes, 1_000_000)} MB"}

  @doc "The same, of the file at `path`, read where it is."
  def file(kind, path) do
    case Application.get_env(:whittle, :scan) do
      run when is_function(run, 2) -> kind |> run.(path) |> parse()
      _ -> if here?(), do: kind |> ran(args(kind, path, 0), nil) |> parse(), else: {:error, "only a Mac can read that"}
    end
  end

  @doc "The words in a file, read in the app's terminal. `path` has been checked already."
  def through(t, kind, "/" <> _ = path) do
    case Tools.exec(t, [@osascript | args(kind, path, 0)], 1_000_000) do
      {:ok, :timeout, _, _} -> {:error, "it took too long"}
      {:ok, _, out, _} -> parse(out)
      {:error, why} -> {:error, why}
    end
  end

  defp args(kind, path, size),
    do: ["-l", "JavaScript", "-e", File.read!(Path.join(Models.priv(), "scan.js")), kind, path, Integer.to_string(size)]

  # In a process of its own: a port that ends before it's read everything takes its owner with it.
  defp piped(kind, bytes), do: ran(kind, args(kind, "", byte_size(bytes)), bytes)

  defp ran(_, args, bytes) do
    {pid, ref} =
      spawn_monitor(fn ->
        port =
          Port.open({:spawn_executable, @osascript}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            args: args
          ])

        if bytes, do: Port.command(port, bytes)
        exit({:read, collected(port, [])})
      end)

    receive do
      {:DOWN, ^ref, _, _, {:read, out}} -> out
      {:DOWN, ^ref, _, _, _} -> ""
    after
      @wait ->
        Process.demonitor(ref, [:flush])
        Process.exit(pid, :kill)
        ""
    end
  end

  defp collected(port, out) do
    receive do
      {^port, {:data, data}} -> collected(port, [out, data])
      {^port, {:exit_status, _}} -> IO.iodata_to_binary(out)
    end
  end

  @doc false
  # What scan.js printed. A terminal may have wrapped it, or put something before it.
  def parse(out) do
    with [_, coded] <- Regex.run(~r/WHITTLE:([A-Za-z0-9+\/=\s]+)/, out),
         {:ok, json} <- Base.decode64(String.replace(coded, ~r/\s+/, "")),
         {:ok, said} <- JSON.decode(json) do
      read(said)
    else
      _ -> {:error, "macOS couldn't read it"}
    end
  end

  defp read(%{"error" => "locked"}), do: {:error, "it needs a password"}
  defp read(%{"error" => "pdf"}), do: {:error, "it isn't a PDF macOS can open"}
  defp read(%{"error" => "picture"}), do: {:error, "it isn't a picture macOS can open"}
  defp read(%{"error" => "media"}), do: {:error, "it isn't a film or a recording macOS can open"}

  defp read(%{"pages" => pages, "count" => count} = said) do
    text =
      case pages do
        _ when is_map_key(said, "media") ->
          pages |> Enum.reject(&(&1["text"] == "")) |> Enum.map_join("\n\n", &"[At #{clock(&1["at"])}]\n#{&1["text"]}")

        [%{"text" => text}] when count == 1 ->
          text

        _ ->
          pages |> Enum.with_index(1) |> Enum.map_join("\n\n", fn {p, n} -> "[Page #{n}]\n#{p["text"]}" end)
      end

    {:ok,
     %{
       text: String.trim(text),
       hard: Enum.flat_map(pages, & &1["hard"]),
       pages: count,
       read: length(pages),
       scanned: Enum.any?(pages, & &1["scanned"]),
       media:
         with(%{"seconds" => s, "size" => size, "sound" => sound} <- said["media"], do: %{seconds: s, size: size, sound: sound}),
       frames: for(%{"picture" => p} <- pages, is_binary(p), do: "data:image/jpeg;base64," <> p)
     }}
  end

  defp read(_), do: {:error, "macOS couldn't read it"}

  @doc "Whether there's text, and macOS was sure of every line."
  def clear?(%{text: text, hard: hard}), do: text != "" and hard == []

  @doc "What a film or a recording is, in a few words."
  def media_said(%{media: %{seconds: s, size: size, sound: sound}}) do
    case size do
      [wide, high] ->
        "a film, #{clock(s)} long, #{round(wide)}×#{round(high)}, #{if sound, do: "with sound", else: "with no sound"}"

      _ ->
        "a sound recording, #{clock(s)} long"
    end
  end

  defp clock(seconds) do
    s = round(seconds)

    [div(s, 3600), div(rem(s, 3600), 60), rem(s, 60)]
    |> Enum.map_join(":", &String.pad_leading("#{&1}", 2, "0"))
    |> String.replace_prefix("00:", "")
  end

  @doc "The words, and what a model or a person should know of how they were read."
  def said(%{text: text} = scan) do
    text = Whittle.Long.first(text, @most)
    Enum.join(about(scan) ++ [if(text == "", do: "[No text was found in it.]", else: text) | notes(scan)], "\n\n")
  end

  # Nobody has watched or heard it, so nobody may answer as if they had.
  defp about(%{media: %{size: [_, _], sound: sound}} = scan) do
    heard = if sound, do: " What's said in it wasn't heard."
    ["[This is #{media_said(scan)}. Whittle read the words in #{scan.pages} frames of it, not the rest.#{heard}]"]
  end

  defp about(%{media: %{}} = scan), do: ["[This is #{media_said(scan)}. What's said in it wasn't heard.]"]
  defp about(_), do: []

  defp notes(scan) do
    hard = scan.hard |> Enum.take(5) |> Enum.map_join(", ", &inspect(String.slice(&1, 0, 80)))

    [
      scan.read < scan.pages && "[Only the first #{scan.read} of #{scan.pages} pages were read.]",
      scan.hard != [] && "[macOS wasn't sure of #{length(scan.hard)} of the lines, such as #{hard}.]"
    ]
    |> Enum.filter(& &1)
  end

  @doc "The words of a picture for a model that can't see it, which is told that's all it has."
  def unseen(scan),
    do: "[These are only the words in a picture, read by macOS. You haven't seen the picture itself.]\n" <> said(scan)
end
