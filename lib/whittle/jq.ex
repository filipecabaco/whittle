defmodule Whittle.Jq do
  @moduledoc """
  Picks things out of JSON. A request becomes a jq filter, made from the JSON's
  own fields and values: which rows, in what order, grouped how, and which of
  their fields. These combine. The jq model is only asked when the words alone
  don't say which field is meant.
  """
  alias Whittle.{Harness, Models, Worker}

  @jq "/usr/bin/jq"
  @looked 300
  @names ~w(name displayName display_name login title username full_name fullName label email)
  @dates ~r/\A\d{4}-\d\d-\d\d(T|\z| )/
  @small ~w(a an the all any and or of in on to for with by is are no not yes true false id it my me at from as that this)
  # What could read other files, or the Mac's settings.
  @never ~r/(?<![.\w"])(import|include|env|input|inputs|input_filename|debug|stderr|modulemeta|get_search_list|halt|halt_error|limit|repeat|range|while|until|recurse)\b|\$ENV|\$__prog/

  @doc "Whether a filter someone else wrote only picks things out."
  def safe?(filter), do: String.length(filter) <= 2000 and not (filter =~ @never) and not (filter =~ "#")

  @doc "Runs a filter on some JSON, as `{:ok, out}` or `{:error, why}`."
  def run(filter, text, run, args \\ ["-c"]) do
    dir = Path.join(Models.home(), "tmp")
    file = Path.join(dir, "#{System.unique_integer([:positive])}-#{System.os_time()}.json")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    File.write!(file, text)

    try do
      case run.(@jq, args ++ [filter, file]) do
        {out, 0} -> {:ok, String.trim(out)}
        {out, _} -> {:error, out |> String.trim() |> String.replace(file, "the JSON") |> String.slice(0, 300)}
      end
    after
      File.rm(file)
    end
  end

  @doc "Does what's asked to some JSON, as `{:ok, filter, out}`."
  def ask(request, text, run, pick \\ &pick/2) do
    with {:ok, filter} <- build(request, text, pick), {:ok, out} <- run(filter, text, run), do: {:ok, filter, out}
  end

  @doc "An answer, for someone to read. Plain values go one to a line."
  def shown(out) do
    case JSON.decode(out) do
      {:ok, text} when is_binary(text) ->
        text

      {:ok, [first | _] = list} when not is_map(first) and not is_list(first) ->
        Enum.map_join(list, "\n", &if(is_binary(&1), do: &1, else: JSON.encode!(&1)))

      {:ok, nil} ->
        "Nothing to show."

      _ ->
        out
    end
  end

  @doc "The filter for a request."
  def build(request, text, pick \\ &pick/2) do
    case JSON.decode(text) do
      {:ok, data} when is_list(data) or is_map(data) -> {:ok, make(request, data, pick)}
      {:ok, _} -> {:ok, "."}
      _ -> {:error, "That isn't JSON."}
    end
  end

  defp make(request, data, pick) do
    request = request |> String.trim() |> String.replace(~r/[?.!]+\z/, "")
    {path, rows, whole?} = rows(data, request)
    fields = fields(rows)

    cond do
      request =~ ~r/\b(fields|keys|columns|attributes)\b/i and not (request =~ ~r/\bwith\b/i) ->
        if rows == [], do: "keys_unsorted", else: each(path, whole?) <> " | map(keys_unsorted) | add | unique"

      fields == [] and rows == [] ->
        if counting?(request), do: at(path) <> " | length", else: at(path)

      true ->
        if whole?, do: parts(request, fields, pick), else: filter(request, path, fields, pick)
    end
  end

  ## The rows

  # The biggest list of things, or one that's named.
  defp rows(data, request) do
    lists = lists(data, [])
    named = Enum.filter(lists, fn {path, _} -> path != [] and said?(request, words(List.last(path))) end)

    case Enum.max_by(if(named != [], do: named, else: lists), &length(elem(&1, 1)), fn -> nil end) do
      nil when is_map(data) -> {[], [data], true}
      nil -> {[], [], false}
      {path, rows} -> {path, Enum.filter(rows, &is_map/1), false}
    end
  end

  # One thing with lists in it, such as a repository with topics, is a row itself.
  defp lists(list, path) when is_list(list), do: if(Enum.any?(list, &is_map/1) or path == [], do: [{path, list}], else: [])
  defp lists(%{} = m, path) when length(path) < 5, do: Enum.flat_map(m, fn {k, v} -> lists(v, path ++ [k]) end)
  defp lists(_, _), do: []

  defp each(path, true), do: "[#{at(path)}]"
  defp each(path, false), do: at(path)

  ## Their fields

  # A field is a path, with "[]" for a list on the way, and what's been seen in it.
  defp fields(rows) do
    rows
    |> Enum.take(@looked)
    |> Enum.flat_map(&flat(&1, []))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {path, values} ->
      values = Enum.reject(values, &is_nil/1)

      %{
        path: path,
        values: Enum.uniq(values),
        kind: kind(values),
        words: words(last(path)),
        key: path |> Enum.reject(&(&1 == "[]"))
      }
    end)
    |> whole()
    |> Enum.sort_by(&{length(&1.path), &1.path})
  end

  # Someone to whom nothing is assigned leaves an empty field where others have a person.
  defp whole(fields),
    do: Enum.reject(fields, fn f -> f.kind == :empty and Enum.any?(fields, &(&1 != f and List.starts_with?(&1.path, f.path))) end)

  defp flat(%{} = m, path) when length(path) < 5, do: Enum.flat_map(m, fn {k, v} -> flat(v, path ++ [k]) end)

  defp flat(list, path) when is_list(list) and length(path) < 5 do
    if "[]" in path, do: [], else: Enum.flat_map(list, &flat(&1, path ++ ["[]"]))
  end

  defp flat(v, path) when is_binary(v) or is_number(v) or is_boolean(v) or is_nil(v), do: [{path, v}]
  defp flat(_, _), do: []

  defp kind([]), do: :empty

  defp kind(values) do
    cond do
      Enum.all?(values, &is_number/1) -> :number
      Enum.all?(values, &is_boolean/1) -> :bool
      Enum.all?(values, &(is_binary(&1) and &1 =~ @dates)) -> :date
      Enum.all?(values, &is_binary/1) -> :text
      true -> :mixed
    end
  end

  defp last(path), do: path |> Enum.reject(&(&1 == "[]")) |> List.last("")
  defp many?(f), do: "[]" in f.path

  # dueDate, due_date and due-date are all "due date".
  defp words(name) do
    name
    |> String.replace(~r/(?<=[a-z0-9])(?=[A-Z])/, " ")
    |> String.replace(~r/[^A-Za-z0-9]+/, " ")
    |> String.downcase()
    |> String.trim()
  end

  ## What's said

  defp counting?(request), do: request =~ ~r/\b(how many|number of|count|amount of)\b/i

  defp stem(word), do: word |> String.replace(~r/ies\z/, "y") |> String.replace(~r/(?<=[a-z]{2})(?<!s)s\z/, "")
  defp stems(text), do: text |> String.downcase() |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true) |> Enum.map(&stem/1)

  defp said?(request, name), do: at_words(stems(request), stems(name)) != nil
  defp at_words(_, []), do: nil

  defp at_words(said, name),
    do: Enum.find(0..max(length(said) - length(name), 0), &(Enum.slice(said, &1, length(name)) == name))

  # Fields a text names, best first: by its own name, what it's in, or part of its name.
  defp named(text, fields) do
    said = stems(text)

    fields
    |> Enum.flat_map(fn f ->
      parent = if length(f.key) > 1 and last(f.path) in @names, do: words(Enum.at(f.key, -2))
      full = Enum.map_join(f.key, " ", &words/1)

      [{full, 4}, {f.words, if(length(f.key) == 1, do: 3.5, else: 2.5)}]
      |> Kernel.++(if parent, do: [{parent, 3 - Enum.find_index(@names, &(&1 == last(f.path))) / 100}], else: [])
      |> Kernel.++(for w <- String.split(f.words, " "), w not in @small, String.length(w) > 3, do: {w, 1.5})
      |> Kernel.++(
        for {said, means} <- means(),
            said in stems(text),
            means == f.words or means in Enum.map(f.key, &words/1) or means == List.last(String.split(f.words)),
            do: {said, 1}
      )
      |> Kernel.++(
        for w <- said, v <- String.split(f.words <> " " <> (parent || ""), " ", trim: true), alike?(w, stem(v)), do: {w, 1.2}
      )
      |> Enum.flat_map(fn {name, score} ->
        case at_words(said, stems(name)) do
          nil -> []
          at -> [{f, score - length(f.path) / 1000, at, length(stems(name))}]
        end
      end)
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.take(1)
    end)
    # One field for each thing that's said.
    |> Enum.sort_by(fn {_, score, at, n} -> {-n, -score, at} end)
    |> Enum.reduce([], fn {_, _, at, n} = hit, kept ->
      if Enum.any?(kept, fn {_, _, a, m} -> at < a + m and a < at + n end), do: kept, else: kept ++ [hit]
    end)
    |> Enum.sort_by(&elem(&1, 2))
    |> Enum.map(&elem(&1, 0))
  end

  # Stars and stargazers, or licence and license.
  defp alike?(a, b) do
    same = Enum.zip(String.graphemes(a), String.graphemes(b)) |> Enum.take_while(fn {x, y} -> x == y end) |> length()
    a != b and same >= 4 and same >= min(String.length(a), String.length(b)) - 2 and abs(String.length(a) - String.length(b)) < 8
  end

  defp means do
    [
      {"who", "author"},
      {"who", "assignee"},
      {"link", "url"},
      {"address", "url"},
      {"status", "state"},
      {"state", "status"},
      {"cost", "price"},
      {"mail", "email"},
      {"title", "name"},
      {"name", "title"},
      {"tag", "labels"},
      {"label", "tags"},
      {"own", "owner"}
    ]
  end

  ## The filter

  # One thing, with nothing to sort or leave out: only which parts of it.
  defp parts(request, fields, pick) do
    case named(request, fields) do
      [] -> if(request =~ ~r/\b(everything|all of it|whole)\b/i, do: [], else: model(request, fields, pick))
      found -> found
    end
    |> case do
      [] -> "."
      [f] -> get(f)
      found -> "{#{Enum.map_join(found, ", ", &"#{name(&1)}: #{get(&1)}")}}"
    end
  end

  defp filter(request, path, fields, pick) do
    {wheres, rest, used} = wheres(request, fields)
    group = grouped(rest, fields)
    sort = sorted(rest, fields)
    rest = rest |> cut(group && group.said) |> cut(sort && sort.said)
    math = math(rest, fields)
    plain = cut(rest, math && math.said)
    unique = plain =~ ~r/\b(unique|distinct|different)\b/i
    counting = counting?(plain)
    chosen = named(plain, fields) -- used
    limit = limit(request)
    nothing = wheres == [] and group == nil and sort == nil and math == nil and not counting and limit == nil

    chosen =
      if chosen == [] and nothing and not (plain =~ ~r/\b(everything|all of it|whole)\b/i),
        do: model(request, fields, pick),
        else: chosen

    start = at(path)
    kept = if wheres == [], do: [start], else: [start, "map(select(#{Enum.join(wheres, " and ")}))"]

    steps =
      cond do
        group ->
          value =
            case math do
              %{op: op, field: f} when op in ["sum", "average", "max", "min"] -> "#{name(f)}: (#{total(op, f)})"
              _ -> "count: length"
            end

          label = name(group.field)

          [
            "group_by(#{get(group.field)})",
            "map({#{label}: (.[0] | #{get(group.field)}), #{value}})",
            "sort_by(-.#{value |> String.split(":") |> hd()})"
          ]

        math ->
          [total(math.op, math.field)]

        unique and chosen != [] ->
          ["map(#{get(hd(chosen))})" <> if(many?(hd(chosen)), do: " | flatten", else: ""), "unique"] ++
            if(counting, do: ["length"], else: [])

        counting ->
          ["length"]

        true ->
          order(sort) ++ limited(limit || (sort && sort.one && 1)) ++ columns(chosen, sort)
      end

    (kept ++ steps) |> Enum.reject(&(&1 == ".")) |> Enum.join(" | ") |> then(&if &1 == "", do: ".", else: &1)
  end

  defp model(request, fields, pick) do
    name = pick.(request, Enum.map(fields, &{key(&1), Enum.at(&1.values, 0)}))
    for f <- fields, key(f) == name, do: f
  end

  defp cut(text, nil), do: text
  defp cut(text, said), do: String.replace(text, said, " ")

  # Every condition that's said, and the request without them.
  defp wheres(request, fields) do
    {[], request, []} |> quoted(fields) |> compared(fields) |> dated(fields) |> values(fields) |> flags(fields) |> missing(fields)
  end

  defp quoted({ws, request, used}, _fields) do
    pattern =
      ~r/\b(?:that |which |whose \w+ |with (?:a )?(?:\w+ )?)?(starting with|starts? with|ending (?:in|with)|ends? (?:in|with)|containing|contains?|mentioning|mentions?|matching|about|called|named)\s+(?:"([^"]+)"|'([^']+)'|(\S+))/i

    case Regex.run(pattern, request) do
      [said, how | text] ->
        text = text |> List.last() |> String.downcase() |> JSON.encode!()

        test =
          cond do
            how =~ ~r/start/i -> "startswith(#{text})"
            how =~ ~r/end/i -> "endswith(#{text})"
            true -> "contains(#{text})"
          end

        {ws ++ ["any(.. | strings; ascii_downcase | #{test})"], cut(request, said), used}

      nil ->
        {ws, request, used}
    end
  end

  @compare ~r/(at least|at most|no more than|no less than|more than|greater than|less than|fewer than|higher than|lower than|above|over|under|below|exactly|equals?|>=|<=|>|<|=)\s*\$?(\d[\d,]*(?:\.\d+)?)\s*(k|m)?\b/i

  defp compared({ws, request, used}, fields) do
    case Regex.run(@compare, request, return: :index) do
      nil ->
        {ws, request, used}

      [{at, n}, _, _ | _] ->
        said = binary_part(request, at, n)
        [_, how, number | more] = Regex.run(@compare, said)
        by = %{"k" => 1000, "m" => 1_000_000}[String.downcase(List.first(more) || "")] || 1
        number = number |> String.replace(",", "") |> JSON.decode!() |> Kernel.*(by)
        numbers = Enum.filter(fields, &(&1.kind == :number and not many?(&1)))
        before = binary_part(request, 0, at)
        later = binary_part(request, at + n, byte_size(request) - at - n)

        # "Over 30 stars", "stars over 30", or "older than 30".
        aged = if before =~ ~r/(old|young)/i, do: Enum.find(numbers, &(&1.words == "age"))

        field =
          aged || named(later |> String.split(~r/\b(and|or|with|sorted|by)\b/) |> hd(), numbers) |> List.first() ||
            List.last(named(before, numbers)) ||
            Enum.find(numbers, &(not (&1.words =~ ~r/\b(id|number)\b/)))

        op =
          case String.downcase(how) do
            h when h in ["at least", "no less than", ">="] -> ">="
            h when h in ["at most", "no more than", "<="] -> "<="
            h when h in ["less than", "fewer than", "lower than", "under", "below", "<"] -> "<"
            h when h in ["exactly", "equal", "equals", "="] -> "=="
            _ -> ">"
          end

        if field,
          do: compared({ws ++ ["#{get(field)} #{op} #{number}"], cut(request, said), used ++ [field]}, fields),
          else: {ws, request, used}
    end
  end

  # "Older than 30" reads as a comparison once "older than" is "age over".
  defp dated({ws, request, used}, fields) do
    dates = Enum.filter(fields, &(&1.kind == :date and not many?(&1)))
    today = Date.utc_today()

    found =
      cond do
        dates == [] ->
          nil

        m = Regex.run(~r/\b(since|after|from|before|until)\s+(\d{4}-\d\d-\d\d)\b/i, request) ->
          {hd(m), Enum.at(m, 1), Enum.at(m, 2)}

        m = Regex.run(~r/\b(?:in |from |over )?(?:the )?(?:last|past)\s+(\d+)\s+(day|week|month)s?\b/i, request) ->
          {hd(m), "since",
           Date.add(
             today,
             -String.to_integer(Enum.at(m, 1)) * %{"day" => 1, "week" => 7, "month" => 30}[String.downcase(Enum.at(m, 2))]
           )}

        m = Regex.run(~r/\b(today|yesterday)\b/i, request) ->
          {hd(m), "on", Date.add(today, if(hd(m) =~ ~r/today/i, do: 0, else: -1))}

        m = Regex.run(~r/\bthis (week|month|year)\b/i, request) ->
          {hd(m), "since", start(today, String.downcase(Enum.at(m, 1)))}

        m = Regex.run(~r/\b(?:in |from |during )(20\d\d)\b/i, request) ->
          {hd(m), "in", Enum.at(m, 1)}

        m = Regex.run(~r/\boverdue\b/i, request) ->
          {hd(m), "before", today}

        true ->
          nil
      end

    case found do
      nil ->
        {ws, request, used}

      {said, how, day} ->
        field =
          List.first(named(request, dates)) || (said =~ ~r/overdue/i && Enum.find(dates, &(&1.words =~ "due"))) ||
            Enum.find(dates, &(&1.words =~ ~r/creat|start|open|date/)) || hd(dates)

        test =
          case String.downcase(how) do
            "in" -> "#{get(field)}[:4] == \"#{day}\""
            "on" -> "#{get(field)}[:10] == \"#{day}\""
            h when h in ["before", "until"] -> "#{get(field)} != null and #{get(field)}[:10] < \"#{day}\""
            _ -> "#{get(field)}[:10] >= \"#{day}\""
          end

        {ws ++ [test], cut(request, said), used ++ [field]}
    end
  end

  defp start(today, "week"), do: Date.beginning_of_week(today)
  defp start(today, "month"), do: Date.beginning_of_month(today)
  defp start(today, "year"), do: %{today | month: 1, day: 1}

  # A word that's one of a field's values, such as open, or a person's name.
  defp values({ws, request, used}, fields) do
    said = request |> spaced()
    names = Enum.flat_map(fields, &[&1.words | Enum.map(&1.key, fn k -> words(k) end)])

    hits =
      for f <- fields,
          f.kind == :text,
          v <- f.values,
          v = v |> String.trim(),
          String.length(v) in 2..60,
          plain = String.trim(spaced(v)),
          plain != "" and plain not in @small and plain not in names and (plain <> "s") not in names,
          found = Regex.run(~r/ ((?:(?:not|except|excluding|without|isn t|aren t|non) )?)#{Regex.escape(plain)}s? /, said),
          do: {f, v, plain, Enum.at(found, 1) != ""}

    # The same word in several fields means the one with fewest kinds of thing in it.
    best =
      hits
      |> Enum.group_by(&elem(&1, 2))
      |> Enum.map(fn {_, list} -> Enum.min_by(list, fn {f, _, _, _} -> {length(f.values), length(f.path)} end) end)
      |> then(fn list ->
        Enum.reject(list, fn {_, _, p, _} ->
          Enum.any?(list, fn {_, _, q, _} -> q != p and String.contains?(" #{q} ", " #{p} ") end)
        end)
      end)
      |> Enum.group_by(fn {f, _, _, no} -> {f, no} end)

    tests =
      for {{f, no}, list} <- best do
        one = list |> Enum.map(&JSON.encode!(elem(&1, 1))) |> Enum.uniq()

        test =
          cond do
            many?(f) -> "any(#{get(f)}[]; " <> Enum.map_join(one, " or ", &". == #{&1}") <> ")"
            true -> Enum.map_join(one, " or ", &"#{get(f)} == #{&1}")
          end

        test = if length(one) > 1 and not many?(f), do: "(#{test})", else: test
        if no, do: "(#{test} | not)", else: test
      end

    plains = best |> Map.values() |> List.flatten() |> Enum.map(&elem(&1, 2))

    rest =
      Enum.reduce(plains, request, fn p, r ->
        String.replace(
          r,
          ~r/\b(?:(?:not|except|excluding|without|non)[ -])?#{p |> Regex.escape() |> String.replace("\\ ", "[^a-z0-9]+")}s?\b/i,
          " "
        )
      end)

    {ws ++ Enum.sort(tests), rest, used ++ Enum.map(Map.keys(best), &elem(&1, 0))}
  end

  defp spaced(text), do: " " <> (text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, " ") |> String.trim()) <> " "

  # Yes or no fields: "archived", "not archived", "unread" for read.
  defp flags({ws, request, used}, fields) do
    for(f <- fields, f.kind == :bool, not many?(f), do: f)
    |> Enum.reduce({ws, request, used}, fn f, {ws, request, used} ->
      name = f.words |> String.replace(~r/\A(is|has) /, "") |> Regex.escape()

      case Regex.run(~r/\b((?:(?:not|no|isn't|aren't|without)\s+(?:yet\s+)?|un|non-|in)?)#{name}s?\b/i, request) do
        [said, no] ->
          {ws ++ ["#{get(f)} == #{no == ""}"], cut(request, said), used ++ [f]}

        nil ->
          {ws, request, used}
      end
    end)
  end

  defp missing({ws, request, used}, fields) do
    case Regex.run(
           ~r/\b(without|missing|with no|has no|have no|no|that have|that has|with)(?: an?| any)?\s+([\w -]+?)(?=\s+(?:and|sorted|by|or)\b|\z)/i,
           request
         ) do
      [said, how, what] ->
        none = not (how =~ ~r/\A(that|with\z)/i)
        that = how =~ ~r/that/i

        case named(what, fields) do
          [f | _] when none or that ->
            test =
              if many?(f),
                do: "(#{get(f)} | length) #{if none, do: "==", else: ">"} 0",
                else: "(#{get(f)} // \"\") #{if none, do: "==", else: "!="} \"\""

            {ws ++ [test], cut(request, said), used ++ [f]}

          _ ->
            {ws, request, used}
        end

      nil ->
        unassigned(ws, request, used, fields)
    end
  end

  defp unassigned(ws, request, used, fields) do
    f = Enum.find(fields, &(hd(&1.key) =~ ~r/\A(assignee|owner)/))

    # Nobody being assigned can leave an empty field or none at all.
    if request =~ ~r/\bunassigned\b/i and f,
      do: {ws ++ ["(.#{field(hd(f.key))} // \"\" | length) == 0"], cut(request, "unassigned"), used ++ [f]},
      else: {ws, request, used}
  end

  defp grouped(request, fields) do
    with false <- request =~ ~r/\b(sort|sorted|order|ordered|ranked|top \d+)\b.*\bby\b/i,
         [said, _, what] <- Regex.run(~r/\b(grouped by|group by|by|per|for each|in each|for every|each)\s+([\w -]+)\z/i, request),
         [f | _] <- named(what, fields) do
      %{field: f, said: said}
    else
      _ -> nil
    end
  end

  defp sorted(request, fields) do
    single = Enum.reject(fields, &many?/1)

    cond do
      m = Regex.run(~r/,?\s*\b(?:sort(?:ed)?|order(?:ed)?|rank(?:ed)?)\s+by\s+(.+)\z/i, request) ->
        what = Enum.at(m, 1)

        if f = List.first(named(what, single)),
          do: %{
            field: f,
            down: what =~ ~r/\b(desc|descending|most|highest|newest|latest|biggest|largest|reverse)/i,
            one: false,
            said: hd(m)
          }

      m = Regex.run(~r/\b(newest|latest|most recent|oldest|earliest)\b(\s+\w+)?/i, request) ->
        dates = Enum.filter(single, &(&1.kind == :date))

        f =
          List.first(named(request, dates)) || Enum.find(dates, &(&1.words =~ ~r/creat|start|open|date|publish/)) ||
            List.first(dates)

        if f, do: %{field: f, down: not (hd(m) =~ ~r/oldest|earliest/i), one: one?(Enum.at(m, 2)), said: Enum.at(m, 1)}

      m =
          Regex.run(
            ~r/\b(?:with (?:the )?)?(highest|largest|biggest|most|greatest|lowest|smallest|least|fewest|cheapest|most expensive|longest|shortest|slowest|fastest)\s*([\w -]*)/i,
            request
          ) ->
        numbers = Enum.filter(single, &(&1.kind == :number))
        f = List.first(named(hd(m), numbers)) || List.first(named(request, numbers)) || cheap(hd(m), numbers) || only(numbers)
        down = not (Enum.at(m, 1) =~ ~r/lowest|smallest|least|fewest|cheapest|shortest|fastest/i)
        # "The highest price" wants the number, and which one it is.
        if f,
          do: %{
            field: f,
            down: down,
            one: limit(request) == nil and one?(request |> String.split(Enum.at(m, 1)) |> Enum.join(" ")),
            said: Enum.at(m, 1)
          }

      m = Regex.run(~r/\btop\s+\d+(?:\s+[\w -]*?)?\s+by\s+([\w -]+)\z/i, request) ->
        if f = List.first(named(Enum.at(m, 1), single)), do: %{field: f, down: true, one: false, said: "by " <> Enum.at(m, 1)}

      true ->
        nil
    end
  end

  defp cheap(text, numbers), do: if(text =~ ~r/cheap|expensive/i, do: Enum.find(numbers, &(&1.words =~ ~r/price|cost|amount/)))
  defp only(numbers), do: numbers |> Enum.reject(&(&1.words =~ ~r/\b(id|number)\b/)) |> List.first()

  # Things, or just the one.
  defp one?(nil), do: false

  defp one?(text),
    do:
      not (text
           |> String.downcase()
           |> String.split()
           |> Enum.any?(&((&1 =~ ~r/[a-z]{2}(?<!s)s\z/ and &1 not in ~w(has is this was status)) or &1 in ~w(first last ones))))

  defp math(request, fields) do
    ops = [
      {~r/\b(average|mean|avg)\b/i, "average"},
      {~r/\b(total|sum|add up|altogether)\b/i, "sum"},
      {~r/\bmax(imum)?\b/i, "max"},
      {~r/\bmin(imum)?\b/i, "min"}
    ]

    numbers = Enum.filter(fields, &(&1.kind == :number))

    with {pattern, op} <- Enum.find(ops, fn {p, _} -> request =~ p end),
         false <- request =~ ~r/\btotal number of\b/i,
         f when f != nil <- List.first(named(request, numbers)) || only(numbers) do
      %{op: op, field: f, said: hd(Regex.run(pattern, request))}
    else
      _ -> nil
    end
  end

  defp total("average", f), do: "#{column(f)} | if length == 0 then null else add / length end"
  defp total("sum", f), do: "#{column(f)} | add // 0"
  defp total(op, f), do: "#{column(f)} | #{op}"
  defp column(f), do: "map(#{get(f)} | values)" <> if(many?(f), do: " | flatten", else: "")

  defp limit(request) do
    case Regex.run(
           ~r/\b(\d+)\s+(?:newest|latest|most recent|oldest|biggest|largest|highest|lowest|smallest|cheapest|most expensive|with the (?:most|highest|lowest|fewest|least))\b/i,
           request
         ) do
      [_, n] -> {:first, n}
      nil -> first(request)
    end
  end

  defp first(request) do
    case Regex.run(~r/\b(?:first|top|last|newest|latest|oldest|biggest|largest|highest|lowest|smallest)\s+(\d+)\b/i, request) do
      [said, n] -> if said =~ ~r/\Alast/i, do: {:last, n}, else: {:first, n}
      nil -> if request =~ ~r/\bfirst (one|\w+[^s\s\d])\b/i, do: {:first, "1"}
    end
  end

  defp limited(nil), do: []
  defp limited(false), do: []
  defp limited({:first, n}), do: [".[:#{n}]"]
  defp limited({:last, n}), do: [".[-#{n}:]"]
  defp limited(n), do: [".[:#{n}]"]

  defp order(nil), do: []
  defp order(%{field: f, down: true}), do: ["sort_by(#{get(f)})", "reverse"]
  defp order(%{field: f}), do: ["sort_by(#{get(f)})"]

  defp columns([], _), do: []

  defp columns(fields, sort) do
    fields = Enum.uniq_by(fields ++ if(sort, do: [sort.field], else: []), & &1.path)
    ["map({#{Enum.map_join(fields, ", ", &"#{name(&1)}: #{get(&1)}")}})"]
  end

  ## Writing it

  defp key(f), do: Enum.join(f.key, ".")

  defp name(f) do
    key = if length(f.key) > 1 and last(f.path) in @names, do: Enum.at(f.key, -2), else: last(f.path)
    field(key)
  end

  defp field(key), do: if(key =~ ~r/\A[A-Za-z_]\w*\z/, do: key, else: JSON.encode!(key))

  defp at([]), do: "."
  defp at(path), do: Enum.reduce(path, "", fn k, out -> out <> step(k, out) end)

  # Lists come out as lists, so a row stays one row.
  defp get(f) do
    if many?(f) do
      {before, ["[]" | later]} = Enum.split_while(f.path, &(&1 != "[]"))
      inside = later |> Enum.reject(&(&1 == "[]")) |> Enum.reduce("", fn k, out -> out <> step(k, "x") end)
      "[#{at(before)}[]?#{inside}]"
    else
      at(f.path)
    end
  end

  defp step(key, out) do
    if key =~ ~r/\A[A-Za-z_]\w*\z/, do: ".#{key}", else: "#{if out == "", do: "."}[#{JSON.encode!(key)}]"
  end

  ## The model

  # It only ever names one of the fields.
  defp pick(request, fields) do
    case Whittle.Capabilities.model("jq") do
      nil -> "none"
      jq -> pick(jq, request, fields)
    end
  end

  defp pick(jq, request, fields) do
    list =
      fields
      |> Enum.take(40)
      |> Enum.map_join("\n", fn {key, value} -> "#{key}=#{value |> to_string() |> String.slice(0, 30)}" end)

    input = "fields:\n#{list}\nrequest: #{request}"
    ask = %{model: Models.base(jq), adapter: Models.adapter(jq), instructions: jq["field"], examples: jq["fields"]}
    h = %{Harness.of(jq) | check: ["listed"]}

    case Worker.with(&Harness.run(h, input, Harness.asking(&1, ask), names: Enum.map(fields, fn {key, _} -> to_string(key) end))) do
      {:ok, name, _} -> name
      _ -> "none"
    end
  end
end
