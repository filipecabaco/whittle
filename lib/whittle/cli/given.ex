defmodule Whittle.CLI.Given do
  @moduledoc "What `whittle run --file` names, read as suits the model."
  alias Whittle.{Long, Scan, Shell}

  # What --file names. `-` is stdin, and only then is it read.
  def given(nil), do: {:ok, nil}

  def given("-") do
    case IO.read(:stdio, :eof) do
      text when is_binary(text) -> {:ok, text}
      _ -> {:ok, ""}
    end
  end

  # Where it really is first, as only that may be readable: /tmp is /private/tmp on a Mac.
  def given(file) do
    case Enum.find_value(Enum.uniq([real(file), file]), &with({:ok, text} <- File.read(&1), do: {:ok, text}, else: (_ -> nil))) do
      {:ok, text} ->
        words(file, text)

      nil ->
        {:error,
         "Can't read #{file}. Whittle only reads files in the folder it's run from. Run it there, or pipe the file in with --file -"}
    end
  end

  # A PDF or a picture is the words in it, which macOS reads.
  defp words(file, bytes) do
    with kind when is_binary(kind) <- Scan.kind(file), true <- Scan.here?() do
      case Scan.bytes(kind, bytes) do
        {:ok, scan} -> {:ok, Scan.said(scan)}
        {:error, why} -> {:error, "Can't read #{file}: #{why}."}
      end
    else
      _ -> {:ok, bytes}
    end
  end

  # Links on a Mac that Whittle's sandbox may not see as links.
  @firm %{"tmp" => "/private/tmp", "var" => "/private/var", "etc" => "/private/etc"}

  @doc false
  # A path with every link in it followed, as far as can be seen.
  def real(path), do: real(Path.split(Path.expand(path)), "/", 40)

  defp real(parts, at, 0), do: Path.join([at | parts])
  defp real([], at, _), do: at
  defp real(["/" | rest], _, n), do: real(rest, "/", n)

  defp real([part | rest], at, n) do
    here = Path.join(at, part)

    case :file.read_link_all(here) do
      {:ok, to} -> real(Path.split(Path.expand(to_string(to), at)) ++ rest, "/", n - 1)
      _ when at == "/" and is_map_key(@firm, part) -> real(Path.split(@firm[part]) ++ rest, "/", n - 1)
      _ -> real(rest, here, n)
    end
  end

  def sample(nil, _), do: {:ok, nil}

  def sample(file, text) do
    with {:ok, short} <- shortened(file, text), do: {:ok, "#{named(file)} contains: #{Long.sample(short)}"}
  end

  def named("-"), do: "What was piped in"
  def named(file), do: file

  # JSON as its first entry, which says what the rest are like.
  def shortened(file, text) do
    {:ok, if(String.ends_with?(file, ".json") or (file == "-" and json?(text)), do: Shell.shorten(text), else: text)}
  rescue
    _ -> {:error, "#{file} isn't valid JSON."}
  end

  @doc "Whether it's JSON: an object or a list."
  def json?(text) when is_binary(text), do: match?({:ok, v} when is_map(v) or is_list(v), JSON.decode(text))
  def json?(_), do: false
end
