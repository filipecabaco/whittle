defmodule Whittle.Shell.Practice do
  @moduledoc """
  Writes practice examples with a larger local model.

  The model invents some data and requests, with a command for each. Then, seeing
  only what Whittle's own model would see, it writes each command again. An
  example is kept when both commands run and give the same result.
  """

  alias Whittle.{Shell, Teacher}

  @banned ~w(issues users orders logs package settings health old missing report movies)

  @themes [
    "podcast episodes",
    "weather stations",
    "library loans",
    "train departures",
    "garden plants",
    "recipes",
    "chess games",
    "museum exhibits",
    "music albums",
    "satellites",
    "hiking trails",
    "language courses",
    "restaurants",
    "football matches",
    "job adverts",
    "volcanoes",
    "houses for sale",
    "concert tickets",
    "dog breeds",
    "photo albums",
    "server machines",
    "git commits",
    "support tickets",
    "bus stops",
    "coffee beans",
    "board games",
    "marathon runners",
    "hotel bookings",
    "shipping containers",
    "planets",
    "bridges",
    "novels",
    "lighthouses",
    "electric cars",
    "film festivals",
    "database backups",
    "deployments",
    "invoices",
    "feature flags",
    "sensors",
    "warehouse stock",
    "flights",
    "voters",
    "parking meters",
    "video calls",
    "newsletters",
    "bicycles",
    "cheeses",
    "paintings",
    "radio stations",
    "browser bookmarks",
    "calendar events",
    "chat messages",
    "DNS records",
    "API keys",
    "bug reports",
    "print jobs",
    "surveys",
    "exam results",
    "cinemas"
  ]

  @jq [
    "print one field of every entry, one per line, as plain text",
    "filter on a number",
    "filter on two conditions",
    "count the entries that match something",
    "add up a number",
    "average a number",
    "keep only two or three fields of each entry",
    "count the entries in each group, as one JSON object",
    "sort, highest first",
    "the first or last entry",
    "print a sentence for each entry built from two fields, as plain text",
    "a default where a value is null",
    "check whether all or any entries match, printing true or false",
    "remove a field from every entry",
    "change a field in every entry and print the whole list",
    "CSV rows with no header",
    "tab-separated rows",
    "a sorted list without repeats, as a JSON array",
    "values from a nested list inside each entry",
    "entries whose text contains a word, ignoring case",
    "the entry with the highest or lowest value",
    "total a number for each group",
    "print one nested field",
    "make an object from one field to another",
    "dates that start with a year or month",
    "entries whose nested list contains a value",
    "compact JSON, one entry per line",
    "put a text field in upper or lower case",
    "the top two entries by a number"
  ]

  @curl [
    "POST a JSON body given in the request",
    "PATCH or PUT a JSON body given in the request",
    "DELETE one entry",
    "send a custom header",
    "send a bearer token",
    "use basic auth",
    "send a cookie",
    "set the user agent",
    "save the reply to a named file",
    "print only the HTTP status code",
    "get only the headers with HEAD",
    "send two query parameters",
    "a query parameter that needs encoding",
    "post form fields",
    "GET the list"
  ]

  ## Writing examples

  @doc "One batch of up to five examples, taking each theme in turn. Returns {kept, dropped}."
  def batch(kind, turn) do
    theme = Enum.at(@themes, rem(turn + div(turn, length(@themes)), length(@themes)))
    skills = Enum.take_random(if(kind == "curl", do: @curl, else: @jq), 5)

    with {:ok, scene} <- scene(kind, theme, skills) do
      results = Enum.map(scene.items, &check(&1, scene, kind))
      {for({:keep, e} <- results, do: e), for({:drop, why, e} <- results, do: {why, e})}
    else
      {:error, why} -> {[], [{why, nil}]}
    end
  end

  defp scene(kind, theme, skills) do
    target =
      if kind == "jq",
        do: "a file called NAME.json, and every command reads that file",
        else:
          "the reply from http://localhost:4747/NAME, and every command fetches it with curl -s#{if kind == "both", do: " and pipes it to jq"}"

    text =
      Teacher.ask(
        [
          %{role: "system", content: "You write practice exercises for a command line course. You reply with JSON only."},
          %{
            role: "user",
            content: """
            Invent a JSON list about #{theme}: 8 short entries, each with 4 to 6 fields, including one nested object or list. Vary the values: dates over several years, a comma in some text, a null where a skill needs one.
            It is #{target}. NAME is one lower-case word, not any of: #{Enum.join(@banned, ", ")}.

            Then write 5 exercises, one for each skill:
            #{skills |> Enum.with_index(1) |> Enum.map_join("\n", fn {s, i} -> "#{i}. #{s}" end)}

            Each exercise is a request, the way a busy developer would type it, and one command that does it.
            - The request says exactly what to print and in what form: plain text one per line, a JSON array, one JSON object, and so on. Don't mention jq or curl, or explain how.
            - Name fields the way people speak, unless the exact name matters. #{if kind != "jq", do: "Include the full http://localhost:4747 address."}
            - The command uses only jq and curl, with jq filters in single quotes. Nothing else: no sort, grep, redirects or variables. Use -r only when the request asks for plain text.
            - The command must still be right if the data changes, so test what the request says, not what this data happens to hold. CSV needs @csv.
            #{if kind == "curl", do: "- Use curl alone, never jq. The exercise is only about sending the right request, so don't ask to pick anything out of the reply."}
            - The result must not be empty.

            Reply with: {"name": "NAME", "data": [...], "exercises": [{"request": "...", "command": "..."}]}
            """
          }
        ],
        temperature: 0.8
      )

    with {:ok, %{"name" => name, "data" => [_ | _] = data, "exercises" => [_ | _] = items}} <- text |> unfence() |> JSON.decode(),
         true <- name =~ ~r/^[a-z]+$/ and name not in @banned do
      {:ok, %{name: name, data: JSON.encode!(data), items: items}}
    else
      _ -> {:error, "unusable reply"}
    end
  end

  defp unfence(text), do: Regex.replace(~r/\A\s*```\w*\n|```\s*\z/, text, "")

  defp check(%{"request" => request, "command" => command}, scene, kind) do
    about = if kind == "jq", do: scene.name <> ".json", else: "/" <> scene.name
    files = if kind == "jq", do: %{about => scene.data}, else: %{}
    unless kind == "jq", do: Shell.Server.serve(%{about => scene.data})

    example = %{
      kind: kind,
      about: about,
      request: request,
      answer: command,
      files: files,
      data: scene.data,
      sample: Shell.shorten(scene.data)
    }

    case Shell.observe(command, files) do
      %{result: {:ok, out}} = seen ->
        cond do
          kind != "curl" and String.trim(out) in ["", "null", "[]", "{}"] -> {:drop, "empty result", example}
          kind != "jq" and seen.requests == [] -> {:drop, "made no request", example}
          kind == "curl" and command =~ ~r/\bjq\b/ -> {:drop, "didn't use curl alone", example}
          kind == "both" and not (command =~ ~r/\| *jq/) -> {:drop, "didn't use both", example}
          true -> second_opinion(example)
        end

      %{result: {:error, why}} ->
        {:drop, why, example}

      %{result: {:failed, status, _}} ->
        {:drop, "failed (exit #{status})", example}
    end
  end

  defp check(_, _, _), do: {:drop, "unusable reply", nil}

  defp second_opinion(example) do
    again =
      Teacher.ask([
        %{
          role: "system",
          content:
            Shell.instructions() <> "\nA name ending in .json is a file in this folder, not an address: give it straight to jq."
        },
        %{role: "user", content: Shell.prompt(example)}
      ])
      |> Shell.extract()

    # Agree on the data it saw, and on part of it, so luck with one set isn't enough.
    with :pass <- Shell.mark(example, again), :pass <- agree_on_half(example, again) do
      {:keep, Map.put(example, :again, again)}
    else
      {:fail, why} -> {:drop, "second try disagreed: #{why}", Map.put(example, :again, again)}
    end
  end

  defp agree_on_half(example, again) do
    half = example.data |> JSON.decode!() |> Enum.drop(1) |> Enum.take_every(2) |> Enum.reverse() |> JSON.encode!()
    files = if example.kind == "jq", do: %{example.about => half}, else: %{}
    unless example.kind == "jq", do: Shell.Server.serve(%{example.about => half})

    # The example's own command can fail on less data, when it wants an entry that isn't there.
    case Shell.observe(example.answer, files).result do
      {:ok, _} -> Shell.mark(%{example | files: files}, again)
      _ -> :pass
    end
  end
end
