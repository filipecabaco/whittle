defmodule Whittle.ACP.Picture do
  @moduledoc """
  Pictures a tool gave back, such as a browser's screenshots, and how long they and
  the person's own stay in a chat. One a tool gave is
  `%{type: "image/png", data: base64}`. The app is sent them with the step they
  came from, and the large model is shown them if it sees (`Whittle.ACP.Answer`).

  The latest stay in the chat while it's open, as the model's server would read all
  that follows one again if it went. They're never written to disk with the chat, nor
  kept in the stats or the memory.
  """

  @types ~w(image/png image/jpeg image/gif image/webp)
  @most 10_000_000
  @start "[What your tools gave, as pictures"
  @left "[The pictures that came with this are left out here to make room. Ask for them again if you need them.]"
  @cannot "[An image came with this, and you can't see images. Say so if it matters.]"

  @doc "The picture in one of a tool's content blocks: `{:ok, picture}`, `{:error, why}`, or nil when it isn't one."
  def read(%{"type" => "image", "data" => data, "mimeType" => type}), do: checked(type, data)
  def read(%{"type" => "resource", "resource" => %{"blob" => data, "mimeType" => "image/" <> _ = type}}), do: checked(type, data)
  def read(%{"type" => "image"}), do: {:error, "with nothing in it"}
  def read(_), do: nil

  defp checked(type, data) when type in @types and is_binary(data) do
    cond do
      div(byte_size(data) * 3, 4) > @most -> {:error, "over #{div(@most, 1_000_000)} MB"}
      match?({:ok, <<_, _::binary>>}, Base.decode64(data)) -> {:ok, %{type: type, data: data}}
      true -> {:error, "that can't be read"}
    end
  end

  defp checked(type, _), do: {:error, "of a kind that isn't shown (#{type |> to_string() |> String.slice(0, 40)})"}

  @doc "It as the app is sent it, in a tool call's content."
  def block(%{type: type, data: data}), do: %{type: "content", content: %{type: "image", mimeType: type, data: data}}

  @doc "It as a `data:` URL, as a model's server takes it."
  def url(%{type: type, data: data}), do: "data:#{type};base64,#{data}"

  @doc """
  A message that shows `pictures` to a model that sees. It comes after the
  tools' results, as those only take words.
  """
  def message(pictures),
    do: %{
      role: "user",
      content: [
        %{type: "text", text: @start <> ", in order. The person sees them too.]"}
        | for(p <- pictures, do: %{type: "image_url", image_url: %{url: url(p)}})
      ]
    }

  @doc "Whether a message is one `message/1` made, and not something the person said."
  def message?(%{role: "user", content: [%{type: "text", text: @start <> _} | _]}), do: true
  def message?(_), do: false

  @doc """
  `messages` with only the latest pictures in them, from 4 to 7 messages of
  those tools gave and as many of those the person sent, as each takes room.
  The rest say they were left out. They go four at a time, as a model's server
  reads again all that follows what changed.
  """
  def latest(messages), do: messages |> latest(&message?/1, &left/1) |> latest(&sent?/1, &left/1)

  defp latest(messages, which?, left) do
    gone = max(div(Enum.count(messages, which?), 4) - 1, 0) * 4

    messages
    |> Enum.map_reduce(0, fn m, n ->
      cond do
        not which?.(m) -> {m, n}
        n < gone -> {left.(m), n + 1}
        true -> {m, n + 1}
      end
    end)
    |> elem(0)
  end

  # What the person sent with pictures, or that had them before they were left out.
  defp sent?(%{role: "user", content: parts} = m) when is_list(parts),
    do: not message?(m) and Enum.any?(parts, &(&1[:type] == "image_url" or &1[:text] == @left))

  defp sent?(_), do: false

  defp left(m) do
    if message?(m),
      do: %{m | content: [%{type: "text", text: @start <> ", are left out here to make room. Take another if you need it.]"}]},
      else: %{
        m
        | content: Enum.reject(m.content, &(&1[:type] == "image_url" or &1[:text] == @left)) ++ [%{type: "text", text: @left}]
      }
  end

  @doc "`messages` for a model that can't see: only their words, and where the person sent a picture, that they did."
  def unseen(messages) do
    for m <- messages, not message?(m) do
      if sent?(m) do
        words = for %{type: "text", text: text} <- m.content, text != @left, do: text
        %{m | content: Enum.join(words ++ [@cannot], "\n\n")}
      else
        m
      end
    end
  end

  @doc "`latest/1` for a chat's turns, each a list of messages."
  def latest_of(turns) do
    {turns, []} = Enum.map_reduce(turns, turns |> Enum.concat() |> latest(), &Enum.split(&2, length(&1)))
    turns
  end

  @doc "What it is, for someone who can't see it here: `Picture, 1440×900, 42 KB`."
  def about(%{data: data}) do
    bytes = Base.decode64!(data)
    Enum.join(["Picture"] ++ size(bytes) ++ [weight(byte_size(bytes))], ", ")
  end

  defp weight(n) when n < 1_000_000, do: "#{max(div(n, 1000), 1)} KB"
  defp weight(n), do: "#{Float.round(n / 1_000_000, 1)} MB"

  defp size(<<0x89, "PNG\r\n", 0x1A, "\n", _::64, w::32, h::32, _::binary>>), do: ["#{w}×#{h}"]
  defp size(<<0xFF, 0xD8, rest::binary>>), do: jpeg(rest)
  defp size(<<"GIF8", _::16, w::little-16, h::little-16, _::binary>>), do: ["#{w}×#{h}"]
  defp size(_), do: []

  # A JPEG says its size in the first of its frame headers.
  defp jpeg(<<0xFF, m, _::16, _, h::16, w::16, _::binary>>) when m in 0xC0..0xCF and m not in [0xC4, 0xC8, 0xCC],
    do: ["#{w}×#{h}"]

  defp jpeg(<<0xFF, _, n::16, rest::binary>>) when n >= 2 and byte_size(rest) >= n - 2,
    do: rest |> binary_part(n - 2, byte_size(rest) - n + 2) |> jpeg()

  defp jpeg(_), do: []

  @doc """
  Opens it in Preview, or what opens pictures here: `:ok` or `{:error, why}`.
  It's read from a file only this user can read, in `~/.whittle/shown`, where
  those over a day old are deleted.
  """
  def open(%{type: "image/" <> ext, data: data}, run \\ &System.cmd(&1, &2, stderr_to_stdout: true)) do
    dir = Path.join(Whittle.Models.home(), "shown")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    old = System.os_time(:second) - 86_400

    for file <- Path.wildcard(Path.join(dir, "*")),
        {:ok, %{mtime: at}} when at < old <- [File.stat(file, time: :posix)],
        do: File.rm(file)

    bytes = Base.decode64!(data)
    file = Path.join(dir, "#{:crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower) |> binary_part(0, 12)}.#{ext}")
    File.write!(file, bytes)
    File.chmod!(file, 0o600)

    case run.("open", [file]) do
      {_, 0} -> :ok
      {why, _} -> {:error, "Couldn't open it: #{String.trim(why)}"}
    end
  rescue
    e in [File.Error, ErlangError] -> {:error, "Couldn't open it: #{Exception.message(e)}"}
  end
end
