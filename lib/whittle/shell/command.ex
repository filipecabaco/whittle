defmodule Whittle.Shell.Command do
  @moduledoc """
  Reads a command a model wrote, and runs it only if it is a plain pipeline of
  jq and curl.

  The text never reaches a shell. It is split into words here, anything else a
  shell could do is refused, and every word is quoted again before running. It
  then runs in a throwaway folder, in a sandbox that can reach one local port.
  """

  @programs ~w(jq curl)
  @max_output 200_000

  @doc "Splits a pipeline into lists of words."
  def parse(text) do
    with {:ok, stages} <- words(String.trim(text), nil, [], []) do
      cond do
        Enum.any?(stages, &(&1 == [])) -> {:error, "empty command"}
        bad = Enum.find(stages, &(hd(&1) not in @programs)) -> {:error, "#{hd(bad)} isn't allowed"}
        true -> {:ok, stages}
      end
    end
  end

  # words(rest, word so far or nil, words in this stage, finished stages), all reversed
  defp words("", w, ws, stages), do: {:ok, Enum.reverse([Enum.reverse(push(w, ws)) | stages])}
  defp words("\\\n" <> rest, w, ws, stages), do: words(rest, w, ws, stages)
  defp words("|" <> rest, w, ws, stages), do: words(rest, nil, [], [Enum.reverse(push(w, ws)) | stages])
  defp words(<<c, rest::binary>>, w, ws, stages) when c in ~c" \t", do: words(rest, nil, push(w, ws), stages)

  defp words("'" <> rest, w, ws, stages) do
    case String.split(rest, "'", parts: 2) do
      [quoted, rest] -> words(rest, (w || "") <> quoted, ws, stages)
      _ -> {:error, "unclosed quote"}
    end
  end

  defp words("\"" <> rest, w, ws, stages) do
    with {:ok, quoted, rest} <- double(rest, ""), do: words(rest, (w || "") <> quoted, ws, stages)
  end

  defp words("\\" <> <<c::utf8, rest::binary>>, w, ws, stages), do: words(rest, (w || "") <> <<c::utf8>>, ws, stages)

  defp words(<<c::utf8, _::binary>>, _, _, _) when c in ~c"\n;&<>`$(){}\\",
    do: {:error, "#{inspect(<<c::utf8>>)} isn't allowed outside quotes"}

  defp words(<<c::utf8, rest::binary>>, w, ws, stages), do: words(rest, (w || "") <> <<c::utf8>>, ws, stages)
  defp words(_, _, _, _), do: {:error, "not text"}

  defp double("", _), do: {:error, "unclosed quote"}
  defp double("\"" <> rest, acc), do: {:ok, acc, rest}
  defp double("\\\n" <> rest, acc), do: double(rest, acc)
  defp double(<<"\\", c, rest::binary>>, acc) when c in ~c"\"\\$`", do: double(rest, acc <> <<c>>)
  defp double(<<c, _::binary>>, _) when c in ~c"$`", do: {:error, "#{<<c>>} isn't allowed in double quotes"}
  defp double(<<c, rest::binary>>, acc), do: double(rest, acc <> <<c>>)

  defp push(nil, ws), do: ws
  defp push(w, ws), do: [w | ws]

  @doc """
  The command, with an address given to jq fetched by curl instead: jq only opens
  files, so `jq FILTER URL` never works. Only when it's plainly that. Any other
  command is left just as it was.
  """
  def fetched(text) do
    with {:ok, [["jq" | args] | rest]} <- parse(text),
         {flags, [filter, "http" <> _ = url]} <- Enum.split_with(args, &String.starts_with?(&1, "-")),
         true <- url =~ ~r{\Ahttps?://\S+\z},
         # These take values of their own, so the address may be one.
         false <- Enum.any?(flags, &(&1 =~ ~r/\A--(json)?arg|\A--(slurp|raw)file/)) do
      written([["curl", "-s", url], ["jq" | flags ++ [filter]] | rest])
    else
      _ -> text
    end
  end

  @doc "What `parse/1` gave, as a command again."
  def written(stages), do: Enum.map_join(stages, " | ", fn words -> Enum.map_join(words, " ", &shown/1) end)

  # Quoted only when it has to be, as a person would write it.
  defp shown(word), do: if(word =~ ~r{\A[\w./:@%=,+-]+\z}, do: word, else: quote_word(word))

  @doc """
  Runs a command in `dir`. Only `port` on this machine can be reached, or nothing
  if it's nil. With `errors: true`, what it complained of is in what it printed.
  """
  def run(text, dir, port, opts \\ []) do
    with {:ok, stages} <- parse(text) do
      errors = if opts[:errors], do: "2>&1", else: "2>/dev/null"

      pipeline =
        Enum.map_join(stages, " | ", fn [prog | args] -> Enum.map_join(["/usr/bin/" <> prog | args], " ", &quote_word/1) end)

      script = "set -o pipefail; ulimit -t 5; { #{pipeline} ; } </dev/null #{errors} | head -c #{@max_output}"

      args =
        ["-e", "alarm 8; exec @ARGV", "/usr/bin/env", "-i", "PATH=/usr/bin:/bin", "HOME=#{dir}"] ++
          ["/usr/bin/sandbox-exec", "-p", profile(dir, port), "/bin/bash", "-c", script]

      task = Task.async(fn -> System.cmd("/usr/bin/perl", args, cd: dir) end)

      case Task.yield(task, 10_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, {out, 0}} -> {:ok, out}
        {:ok, {out, status}} -> {:failed, status, out}
        _ -> {:error, "took too long"}
      end
    end
  end

  defp quote_word(word), do: "'" <> String.replace(word, "'", "'\\''") <> "'"

  defp profile(dir, port) do
    """
    (version 1)
    (allow default)
    (deny network*)
    #{if port, do: ~s|(allow network-outbound (remote ip "localhost:#{port}"))|}
    (deny file-write*)
    (allow file-write* (subpath "#{dir}") (literal "/dev/null"))
    (deny file-read* (subpath "/Users") (subpath "/Volumes"))
    (allow file-read* (subpath "#{dir}"))
    (deny process-exec)
    (allow process-exec (literal "/bin/bash") (literal "/usr/bin/jq") (literal "/usr/bin/curl") (literal "/usr/bin/head"))
    """
  end
end
