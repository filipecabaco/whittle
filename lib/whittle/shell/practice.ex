defmodule Whittle.Shell.Practice do
  @moduledoc """
  Writes practice examples with a larger local model.

  The model invents some data and requests, with a command for each. Then, seeing
  only what Whittle's own model would see, it writes each command again. An
  example is kept when both commands run and give the same result.

  Each batch has its own theme, shape of data, skills and way of asking, so a model
  taught on them sees more than tidy lists and formal requests. None is about the
  tests' own data, and `Whittle.Practice` drops any that's too like a test.
  """

  alias Whittle.{Long, Shell, Teacher}

  @banned ~w(health old missing report movies plays files)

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
    "cinemas",
    "CI pipeline runs",
    "payment refunds",
    "DNS zones",
    "translations",
    "container registries",
    "feature usage metrics",
    "energy readings from a house",
    "a zoo's animals",
    "customer reviews",
    "crontab entries",
    "game save files",
    "open source licences",
    "vaccination records",
    "webhook deliveries",
    "a school timetable",
    "SSL certificates",
    "road closures",
    "podcast sponsors",
    "clinical trials",
    "3D printer filaments"
  ]

  # What the data's like. Most are what an API or a tool really gives, not a tidy list.
  @shapes %{
    "list" => "a JSON list of 8 short entries, each with 4 to 6 fields, including one nested object or list",
    "wrapped" =>
      "a JSON object with one or two fields about the whole, and one field holding a list of 8 entries. Each entry nests its fields two or three deep, as an API's reply does",
    "keyed" =>
      "a JSON object of 8 entries, each under its own key, such as an id or a name. Some keys have a dash, a dot, a slash or an @ in them",
    "columns" =>
      "a JSON object with one or two fields about the whole, and an object of 3 lists of the same length, 8 long, side by side: the first of each go together",
    "tree" =>
      "one JSON object that nests objects of the same kind inside it, 3 deep, about 9 in all, each with a name and one number",
    "lines" =>
      "a JSON list of 8 events that don't all have the same fields: 3 kinds, with a kind field, and a unix timestamp on each. Give it as a JSON list here",
    "csv" =>
      "CSV text with a header line and 8 rows of 4 columns, one of them a number, and no quotes or commas inside a value. Every row has all 4, though one can be empty. Give it as one JSON string"
  }

  # Lists are still the most common.
  @jq_shapes ~w(list wrapped lines list keyed columns list wrapped tree csv)
  @both_shapes ~w(list wrapped keyed list columns wrapped)

  # How people ask.
  @voices [
    "the way a busy developer types it",
    "in a few words, all lower case, with no full stop",
    "as a question",
    "in one or two full, polite sentences",
    "with one ordinary word misspelt, as someone typing fast would, that leaves it clear",
    "in the simple English of someone still learning it",
    "with what it's for first, then what to print",
    "as a short note with a warning about the data, such as that a field can be missing"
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
    "the top two entries by a number",
    "add up numbers that are stored as text",
    "compare numbers that are stored as text",
    "entries where a field is null or missing, treated the same",
    "a list inside entries that's sometimes null or missing, without failing",
    "how many different values there are",
    "a percentage, rounded",
    "round an average",
    "sort by two fields",
    "count in each group, and give the groups as an array of objects, most first",
    "a list of names in each group, as one JSON object",
    "the name of the group with the most entries, as plain text",
    "total for each month, from a date's first characters, as one JSON object",
    "turn a unix timestamp into a readable date",
    "values joined with commas on one line, as plain text",
    "CSV rows with a header row",
    "one line for each pair of an entry and something in its nested list, as plain text",
    "an array of flat objects, one for each thing in a nested list, with a field of its parent",
    "one object keyed by an entry's id",
    "take part of a text field, such as what's before a dash",
    "replace something in a text field",
    "entries that match a pattern",
    "every field name used, sorted, without repeats",
    "change one entry, found by its id, and print it all",
    "add an entry and print it all",
    "rename a field in every entry",
    "whether something is there, printing true or false",
    "one JSON object with two or three totals in it"
  ]

  # What only suits data of that shape.
  @only %{
    "keyed" => [
      "turn it into an array of objects, with each key as a field",
      "the value under a key with a dash, dot, slash or @ in it",
      "keys of the entries that match something, as an array",
      "drop some keys by how they start",
      "one line of key and value for each, as plain text",
      "rename a key"
    ],
    "columns" => [
      "put two of the lists together as an array of objects",
      "the value in one list that goes with the highest in another",
      "values in one list where another's is over a number",
      "the average of one list, rounded"
    ],
    "tree" => [
      "every name at any depth, one per line, as plain text",
      "add up a number at every depth",
      "the one with the highest number, anywhere in it",
      "count them all, at any depth",
      "only those that have nothing inside them"
    ],
    "lines" => [
      "count the lines of each kind, as one JSON object",
      "only the lines of one kind, each still on its own line as compact JSON",
      "one field from each line that has it, as plain text",
      "turn the lines into one JSON array",
      "the average, highest or lowest of a number, over the lines that have it",
      "lines after a time",
      "a timestamp from each line as a readable date"
    ],
    "csv" => [
      "one column, one per line, as plain text, without the header",
      "add up the number column",
      "turn it into a JSON array of objects named by the header, values left as text",
      "rows where a column is something, as a JSON array of arrays",
      "count the rows, without the header"
    ]
  }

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
    "post form fields with a character that needs encoding",
    "GET the list",
    "POST with no body",
    "POST a JSON body with a nested list or null in it",
    "POST a JSON body that has an apostrophe in its text",
    "a DELETE with a bearer token",
    "a JSON body with a bearer token",
    "two custom headers",
    "two cookies",
    "an API key in a header",
    "basic auth and a custom header",
    "send FILE as the JSON body",
    "upload FILE as a multipart form file, in a named field",
    "upload FILE as a multipart form file, with a text field too",
    "upload FILE with PUT as the raw body",
    "print only the content type of the reply",
    "a query parameter that needs encoding, and one that doesn't"
  ]

  ## Writing examples

  @doc "One batch of up to five examples, taking each theme in turn. Returns {kept, dropped}."
  def batch(kind, turn) do
    theme = Enum.at(@themes, rem(turn + div(turn, length(@themes)), length(@themes)))
    shape = shape(kind, turn)
    skills = skills(kind, shape)
    voice = Enum.random(@voices)

    with {:ok, scene} <- scene(kind, theme, shape, skills, voice) do
      results =
        for {item, i} <- Enum.with_index(scene.items) do
          with {what, e} when is_map(e) <- check(item, scene, kind) |> parted(),
               do: {what, Map.merge(e, %{shape: shape, skill: Enum.at(skills, i), voice: voice})}
        end

      {for({:keep, e} <- results, do: e), for({{:drop, why}, e} <- results, do: {why, e})}
    else
      {:error, why} -> {[], [{why, nil}]}
    end
  end

  defp parted({:keep, e}), do: {:keep, e}
  defp parted({:drop, why, e}), do: {{:drop, why}, e}

  @doc false
  # Kinds take turns too (see `Whittle.Practice`), so the turn's hashed: each kind sees every shape.
  def shape("curl", _), do: "list"
  def shape(kind, turn), do: pick(if(kind == "both", do: @both_shapes, else: @jq_shapes), turn)
  defp pick(list, turn), do: Enum.at(list, :erlang.phash2({:shape, turn}, length(list)))

  @doc false
  # Three of its own at most, and the rest that suit any data. A tree and CSV suit few of those.
  def skills("curl", _), do: Enum.take_random(@curl, 5)

  def skills(_, shape) do
    own = Enum.take_random(@only[shape] || [], if(shape in ["tree", "csv"], do: 5, else: 3))
    Enum.shuffle(own ++ Enum.take_random(@jq, 5 - length(own)))
  end

  defp ending("lines"), do: ".jsonl"
  defp ending("csv"), do: ".csv"
  defp ending(_), do: ".json"

  defp scene(kind, theme, shape, skills, voice) do
    file = "NAME" <> ending(shape)

    target =
      if kind == "jq",
        do: "a file called #{file}, in the folder, and every command is jq reading that file by its real name, with no curl",
        else:
          "the reply from http://localhost:4747/NAME, and every command fetches it with curl -s#{if kind == "both", do: " and pipes it to jq"}"

    read =
      case shape do
        "lines" ->
          "- In the file each entry is on its own line, not in a list, and the request says it's JSON lines. Use jq -s only when it needs all of them at once."

        "csv" ->
          "- The file is CSV, not JSON, and the request says so. Read it with jq -R, or jq -Rs."

        _ ->
          nil
      end

    curl =
      if kind == "curl",
        do:
          "- Use curl alone, never jq. The exercise is only about sending the right request, so don't ask to pick anything out of the reply.\n" <>
            "- FILE in a skill is NAME.json, which is in the folder and holds the same data. No other file is there. Other paths under http://localhost:4747 can be sent to, and answer."

    text =
      Teacher.ask(
        [
          %{role: "system", content: "You write practice exercises for a command line course. You reply with JSON only."},
          %{
            role: "user",
            content: """
            Invent some data about #{theme}: #{@shapes[shape]}. Vary the values: dates over several years, a comma in some text unless it's CSV, and a null, a missing field or a number stored as text where a skill needs one. Whoever does the exercise only sees the first entry, so put it there, or have the request warn of it.
            It is #{target}. NAME is one lower-case word, not any of: #{Enum.join(banned(), ", ")}.

            Then write 5 exercises, one for each skill, in this order:
            #{skills |> Enum.with_index(1) |> Enum.map_join("\n", fn {s, i} -> "#{i}. #{s}" end)}

            Each exercise is a request, written #{voice}, and one command that does it.
            - The request says exactly what to print and in what form: plain text one per line, a JSON array, one JSON object, and so on. Say it in different words each time. Don't mention jq or curl, or explain how.
            - Name fields the way people speak, unless the exact name matters. #{if kind != "jq", do: "Include the full http://localhost:4747 address."}
            - The command uses only jq and curl, with jq filters in single quotes. Nothing else: no sort, grep, redirects or variables. Use -r only when the request asks for plain text.
            - The command must still be right if the data changes, so test what the request says, not what this data happens to hold. CSV that's printed needs @csv. Dates are in UTC, so use todate or strftime, never local time. JSON on one line each needs -c.
            - The result must not be empty.
            #{[read, curl] |> Enum.filter(& &1) |> Enum.join("\n")}

            Reply with: {"name": "NAME", "data": ..., "exercises": [{"request": "...", "command": "..."}]}
            """
          }
        ],
        temperature: 0.8
      )

    with {:json, {:ok, %{"name" => name, "data" => data, "exercises" => [_ | _] = items}}} <-
           {:json, decoded(text)},
         {:name, true} <- {:name, is_binary(name) and name =~ ~r/\A[a-z]+\z/ and name not in banned()},
         {:data, {:ok, written}} <- {:data, written(shape, data)} do
      {:ok, %{name: name, value: value(shape, data), shape: shape, data: written, items: Enum.take(items, 5)}}
    else
      {:json, {:ok, _}} -> {:error, "unusable reply: something was missing"}
      {:json, _} -> {:error, "unusable reply: it wasn't JSON"}
      {:name, _} -> {:error, "unusable reply: its name can't be used"}
      {:data, _} -> {:error, "unusable reply: the data wasn't the shape asked for"}
    end
  end

  # JSON lines often come as the text of the file, which says the same.
  defp value("lines", text) when is_binary(text), do: text |> rows() |> Enum.map(&JSON.decode!/1)
  defp value(_, data), do: data

  defp banned, do: @banned ++ Shell.data()

  @doc false
  # The data as its file has it, or an error when it isn't the shape asked for.
  def written("csv", text) when is_binary(text),
    do: if(length(rows(text)) > 3, do: {:ok, String.trim(text) <> "\n"}, else: :error)

  def written("lines", text) when is_binary(text) do
    decoded = text |> rows() |> Enum.map(&JSON.decode/1)
    if Enum.all?(decoded, &match?({:ok, %{}}, &1)), do: written("lines", Enum.map(decoded, &elem(&1, 1))), else: :error
  end

  def written("lines", [_, _ | _] = list), do: {:ok, Enum.map_join(list, &(JSON.encode!(&1) <> "\n"))}
  def written("list", [_ | _] = list), do: {:ok, JSON.encode!(list)}
  def written(shape, %{} = map) when shape in ~w(wrapped keyed columns tree) and map != %{}, do: {:ok, JSON.encode!(map)}
  def written(_, _), do: :error

  defp rows(text), do: String.split(text, "\n", trim: true)

  @doc false
  # Part of the data, for trying two commands on more than what they were written from. Nil when it can't be cut.
  def part("csv", text) do
    [header | rows] = rows(text)
    Enum.join([header | some(rows)], "\n")
  end

  def part("tree", _), do: nil
  def part(shape, list) when shape in ["list", "lines"], do: some(list)

  def part("keyed", map) when map_size(map) >= 4, do: map |> Enum.sort() |> some() |> Map.new()

  # Every list at the same depth is cut alike, so columns still go together.
  def part(_, map) do
    cut = cut(map)
    if cut != map, do: cut
  end

  defp cut(map) do
    if Enum.any?(map, fn {_, v} -> is_list(v) and length(v) >= 4 end),
      do: Map.new(map, fn {k, v} -> {k, if(is_list(v) and length(v) >= 4, do: some(v), else: v)} end),
      else: Map.new(map, fn {k, v} -> {k, if(is_map(v), do: cut(v), else: v)} end)
  end

  defp some(list), do: list |> Enum.drop(1) |> Enum.take_every(2) |> Enum.reverse()

  @doc false
  # The reply's JSON. In a command it's easy to leave jq's \( as it is, which JSON doesn't
  # allow and can only mean one thing, so that's put right.
  def decoded(text) do
    text = unfence(text)

    with {:error, _} <- JSON.decode(text),
         do:
           ~r/\\(["\\\/bfnrtu])|\\/
           |> Regex.replace(text, fn all, known -> if known == "", do: "\\\\", else: all end)
           |> JSON.decode()
  end

  defp unfence(text), do: Regex.replace(~r/\A\s*```\w*\n|```\s*\z/, text, "")

  @doc false
  # Asked for lines, it printed several JSON values over many lines each. Marking reads both the same, but it's not what to teach.
  def spread?(request, out),
    do: request =~ ~r/\b(own|single|one|per|separate|each) line\b/i and length(Regex.scan(~r/^[\[{]$/m, out)) > 1

  defp check(%{"request" => request, "command" => command}, scene, kind) do
    file = scene.name <> ending(scene.shape)
    about = if kind == "jq", do: file, else: "/" <> scene.name
    # One that sends a file needs it there.
    files = if kind == "both", do: %{}, else: %{file => scene.data}
    unless kind == "jq", do: Shell.Server.serve(%{about => scene.data})

    example = %{
      kind: kind,
      about: about,
      request: request,
      answer: command,
      files: files,
      data: scene.data,
      # As `whittle run --file` shows it.
      sample:
        if(ending(scene.shape) == ".json", do: Shell.shorten(scene.data), else: scene.data |> String.trim() |> Long.sample())
    }

    case Shell.observe(command, files) do
      %{result: {:ok, out}} = seen ->
        cond do
          kind != "curl" and String.trim(out) in ["", "null", "[]", "{}"] -> {:drop, "empty result", example}
          command =~ ~r/localtime|\bnow\b/ -> {:drop, "depends on where or when it's run", example}
          spread?(request, out) -> {:drop, "not on one line each", example}
          kind != "jq" and seen.requests == [] -> {:drop, "made no request", example}
          kind == "curl" and command =~ ~r/\bjq\b/ -> {:drop, "didn't use curl alone", example}
          kind == "both" and not (command =~ ~r/\| *jq/) -> {:drop, "didn't use both", example}
          true -> second_opinion(example, scene)
        end

      %{result: {:error, why}} ->
        {:drop, why, example}

      %{result: {:failed, status, _}} ->
        {:drop, "failed (exit #{status})", example}
    end
  end

  defp check(_, _, _), do: {:drop, "unusable reply", nil}

  defp second_opinion(example, scene) do
    again =
      Teacher.ask([
        %{
          role: "system",
          content:
            Shell.instructions() <>
              "\nA name ending in .json, .jsonl or .csv is a file in this folder, not an address: give it straight to jq."
        },
        %{role: "user", content: Shell.prompt(example)}
      ])
      |> Shell.extract()

    # Agree on the data it saw, and on part of it, so luck with one set isn't enough.
    with :pass <- Shell.mark(example, again), :pass <- agree_on_part(example, scene, again) do
      {:keep, Map.put(example, :again, again)}
    else
      {:fail, why} -> {:drop, "second try disagreed: #{why}", Map.put(example, :again, again)}
    end
  end

  defp agree_on_part(example, scene, again) do
    case part(scene.shape, scene.value) do
      nil ->
        :pass

      some ->
        text = if scene.shape == "csv", do: some <> "\n", else: some_written(scene.shape, some)
        files = if example.kind == "both", do: %{}, else: %{(scene.name <> ending(scene.shape)) => text}
        unless example.kind == "jq", do: Shell.Server.serve(%{example.about => text})

        # The example's own command can fail on less data, when it wants an entry that isn't there.
        case Shell.observe(example.answer, files).result do
          {:ok, _} -> Shell.mark(%{example | files: files}, again)
          _ -> :pass
        end
    end
  end

  defp some_written("lines", list), do: Enum.map_join(list, &(JSON.encode!(&1) <> "\n"))
  defp some_written(_, value), do: JSON.encode!(value)
end
