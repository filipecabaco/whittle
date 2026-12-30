defmodule Whittle.Shell do
  @moduledoc """
  The shell helper: turns a request into one jq or curl command.

  Commands are marked by what they do, not how they're written. Each test has a
  known good command; both are run, and their results compared.
  """

  alias Whittle.Shell.{Command, Server}

  @port 4747

  @instructions """
  You write shell commands. Turn the request into one command that uses only jq and curl.
  Reply with the command alone: no explanation and no code fences.
  Put jq filters in single quotes. Give curl the -s option. Don't use >, variables or other programs.
  """

  def port, do: @port
  def instructions, do: String.trim(@instructions)

  def file(name), do: File.read!(Path.join(dir("files"), name))

  @doc "What the tests' files are called, without their endings. Practice uses none of these names."
  def data, do: dir("files") |> File.ls!() |> Enum.map(&Path.rootname/1)

  # Its tests, and the files they're about, are Whittle's own: any model for it is marked by them.
  defp dir(name), do: Path.join([:code.priv_dir(:whittle), "shell", name])

  ## Tests

  @doc "The first 100 tests, in order: id, kind, about, request, answer."
  def tests, do: read("tests.txt", 1)

  @doc """
  The second set, wider and worded more as people type. Each also has the
  `skill` it tests, and `also`, other answers whose results are as right.
  """
  def fresh, do: read("fresh.txt", 101)

  defp read(name, first) do
    dir(name)
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reduce(%{skill: nil, about: nil, request: nil, tests: []}, fn
      "- " <> skill, s ->
        %{s | skill: skill}

      "@ " <> about, s ->
        %{s | about: about}

      "? " <> request, s ->
        %{s | request: request}

      "= " <> answer, %{request: nil, tests: [last | tests]} = s ->
        %{s | tests: [%{last | also: last.also ++ [answer]} | tests]}

      "= " <> answer, s ->
        test = %{about: s.about, request: s.request, answer: answer, also: [], kind: kind(answer), skill: s.skill}
        %{s | request: nil, tests: [test | s.tests]}

      _, s ->
        s
    end)
    |> Map.fetch!(:tests)
    |> Enum.reverse()
    |> Enum.with_index(first)
    |> Enum.map(fn {test, id} -> Map.put(test, :id, id) end)
  end

  defp kind("jq" <> _), do: "jq"
  defp kind(command), do: if(command =~ "| jq", do: "both", else: "curl")

  @doc "What the model is shown: a sample of the data, then the request."
  def prompt(%{about: about, request: request} = test) do
    intro = if String.starts_with?(about, "/"), do: "http://localhost:#{@port}#{about} returns", else: "#{about} contains"
    "#{intro}: #{test[:sample] || sample(about)}\n\nRequest: #{request}"
  end

  defp sample("/health"), do: ~s({"status": "ok", "version": "2.4.1"})
  defp sample("/report.csv"), do: "day,visits\nmon,12\ntue,30"
  defp sample("/" <> name), do: sample(name <> ".json")
  defp sample("logs.jsonl"), do: file("logs.jsonl") |> String.split("\n") |> hd()

  # Lists are cut to their first entry, as a person would paste.
  defp sample(name) do
    if String.ends_with?(name, ".json"), do: shorten(file(name)), else: String.trim(file(name))
  end

  @doc "Cuts a JSON list to its first entry."
  def shorten(text) do
    case JSON.decode!(text) do
      [first | _] -> "[" <> JSON.encode!(first) <> ", ...]"
      %{"orders" => [first | _]} -> ~s({"page": 1, "orders": [) <> JSON.encode!(first) <> ", ...]}"
      _ -> String.trim(text)
    end
  end

  @doc "The command in a model's reply, without fences or a leading prompt sign."
  def extract(reply) do
    text =
      case Regex.run(~r/```\w*\n(.*?)(```|\z)/s, reply) do
        [_, code | _] -> code
        nil -> reply
      end

    text |> String.trim() |> String.trim_leading("$ ") |> strip_ticks()
  end

  defp strip_ticks("`" <> _ = text), do: String.trim(text, "`")
  defp strip_ticks(text), do: text

  @movies ~S(movies.json contains: [{"title":"Heat","year":1995,"genres":["crime","drama"]}, ...])
  @movies_api ~S(http://localhost:4747/movies returns: [{"title":"Heat","year":1995,"genres":["crime","drama"]}, ...])

  @doc "Worked examples shown to the model before each request. Their data appears in no test."
  def examples do
    [
      {@movies, "Print the titles of the films made before 2000, earliest first, as plain text",
       "jq -r 'sort_by(.year) | .[] | select(.year < 2000) | .title' movies.json"},
      {@movies, "Put every title in lower case and print the whole list", "jq 'map(.title |= ascii_downcase)' movies.json"},
      {@movies_api,
       "Set the year of film 7 with a PUT of the JSON {\"year\": 1996} to http://localhost:4747/movies/7, with the header X-Team set to film",
       ~S(curl -s -X PUT -H 'X-Team: film' --json '{"year": 1996}' http://localhost:4747/movies/7)},
      {@movies_api, "Save the poster at http://localhost:4747/poster as heat.png. The address redirects",
       "curl -sL -o heat.png http://localhost:4747/poster"},
      {@movies_api, "Get http://localhost:4747/movies and count the films made after 2010",
       "curl -s http://localhost:4747/movies | jq '[.[] | select(.year > 2010)] | length'"}
    ]
    |> Enum.map(fn {data, request, answer} -> ["#{data}\n\nRequest: #{request}", answer] end)
  end

  ## Marking

  @doc "Runs a command in a fresh folder holding `files`. Start `Server` first."
  def observe(command, files \\ nil) do
    dir = Whittle.Models.private_dir!("/private/tmp/whittle/#{System.pid()}-#{System.unique_integer([:positive])}")

    try do
      before = files || Map.new(File.ls!(dir("files")), &{&1, file(&1)})
      Enum.each(before, fn {name, body} -> File.write!(Path.join(dir, name), body) end)
      Server.take_requests()
      result = Command.run(command, dir, @port)
      requests = Server.take_requests()

      files =
        for name <- File.ls!(dir),
            path = Path.join(dir, name),
            File.regular?(path),
            body = File.read!(path),
            before[name] != body,
            into: %{},
            do: {name, body}

      %{result: result, requests: requests, files: files}
    after
      File.rm_rf!(dir)
    end
  end

  @doc "Checks a command against a test. Returns `:pass` or `{:fail, why}`."
  def mark(test, command) do
    with {:fail, why} <- marked(test, command) do
      if Enum.any?(test[:also] || [], &(marked(%{test | answer: &1}, command) == :pass)), do: :pass, else: {:fail, why}
    end
  end

  defp marked(test, command) do
    want = observe(test.answer, test[:files])
    got = observe(command, test[:files])

    case {want.result, got.result} do
      {{:ok, _}, {:error, why}} -> {:fail, why}
      {{:ok, _}, {:failed, status, _}} -> {:fail, "the command failed (exit #{status})"}
      {{:ok, a}, {:ok, b}} -> compare(test, want, got, a, b)
      {bad, _} -> raise "test #{test.id}'s own answer doesn't work: #{inspect(bad)}"
    end
  end

  defp compare(test, want, got, a, b) do
    accept? = test.answer =~ "Accept:"

    cond do
      Enum.map(want.requests, &request(&1, accept?)) != Enum.map(got.requests, &request(&1, accept?)) ->
        {:fail, "sent the wrong request"}

      want.files != got.files ->
        {:fail, "saved the wrong file"}

      not same_output?(a, b) ->
        {:fail, "wrong output"}

      true ->
        :pass
    end
  end

  # Response headers include the time, so only their first line can match.
  defp same_output?("HTTP/" <> _ = a, b), do: first_line(a) == first_line(b)
  defp same_output?(a, b), do: String.trim(a) == String.trim(b) or (json(a) != :error and json(a) == json(b))

  defp first_line(text), do: text |> String.split("\r\n") |> hd()

  # One or more JSON values, however they're spaced or ordered.
  defp json(text) do
    case decode(String.trim(text), []) do
      [] -> :error
      values -> values
    end
  end

  defp decode("", acc), do: Enum.reverse(acc)

  defp decode(text, acc) do
    {value, _, rest} = JSON.decode(text, nil, [])
    decode(String.trim_leading(rest), [value | acc])
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp request(r, accept?) do
    # An empty body has no meaningful type.
    type = if r.body == "", do: "", else: r.headers |> Map.get("content-type", "") |> String.split(";") |> hd()

    headers =
      Map.filter(r.headers, fn {k, v} ->
        k in ~w(authorization cookie) or String.starts_with?(k, "x-") or (k == "accept" and accept?) or
          (k == "user-agent" and not String.starts_with?(v, "curl/"))
      end)

    {r.method, r.path, query(r.query), type, body(type, r), headers}
  end

  defp query(text), do: text |> URI.decode_query() |> Enum.sort()

  defp body("application/x-www-form-urlencoded", r), do: query(r.body)

  # The boundary is random; take it out.
  defp body("multipart/form-data", r) do
    case Regex.run(~r/boundary=(\S+)/, r.headers["content-type"]) do
      [_, boundary] -> String.replace(r.body, boundary, "")
      nil -> r.body
    end
  end

  defp body(_, r) do
    case JSON.decode(r.body) do
      {:ok, value} -> value
      _ -> String.trim(r.body)
    end
  end
end
