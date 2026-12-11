defmodule Whittle.Screen do
  @moduledoc """
  Turns what a command printed into rows for a screen.

  The screen-maker model only says which field goes where: the title, a label, a
  date. The values are always the command's own, so it can't make any up. Its
  choice is checked against them, and remembered, so it's asked once for each
  sort of answer.
  """
  alias Whittle.{Models, Talk, Worker}

  @most 1000

  ## Reading

  @doc "What was printed, as `{fields, rows}`, or nil if it's only text."
  def table(command, out) do
    cond do
      command["read"] -> pairs(out)
      command["columns"] -> tabbed(out, command["columns"])
      String.starts_with?(out, ["[", "{"]) -> json(out, command["fields"] || asked(command["run"] || []))
      out =~ ~r/^\s*-+\|[-|]+\s*$/m -> ruled(out)
      true -> aligned(out)
    end
    |> case do
      {[_ | _] = fields, [_ | _] = rows} -> {fields, Enum.take(rows, @most)}
      _ -> nil
    end
  end

  @doc "How many things were listed, or nil if it isn't a list."
  def count(command, out) do
    case table(command, out) do
      {_, rows} -> length(rows)
      nil -> if none?(out), do: 0
    end
  end

  defp none?(out) do
    out = String.trim(out)

    out in ["[]", "", "Nothing to show."] or out =~ ~r/\ANo resources found/ or
      (out =~ ~r/\A[A-Z][A-Z0-9 ()%\/-]*\z/ and out =~ "  ")
  end

  defp pairs(out) do
    rows = for line <- lines(out), [name, value] <- [String.split(line, ": ", parts: 2)], do: %{"name" => name, "value" => value}
    if length(rows) == length(lines(out)), do: {["name", "value"], rows}
  end

  defp tabbed(out, fields) do
    rows =
      for line <- lines(out),
          values = String.split(line, "\t"),
          length(values) == length(fields),
          do: fields |> Enum.zip(values) |> Map.new()

    if length(rows) == length(lines(out)), do: {fields, rows}
  end

  defp asked(argv) do
    case Enum.drop_while(argv, &(&1 != "--json")) do
      [_, fields | _] -> String.split(fields, ",")
      _ -> []
    end
  end

  defp rows(out) do
    case JSON.decode(out) do
      {:ok, rows} when is_list(rows) -> {:ok, Enum.map(rows, &commit/1)}
      {:ok, %{} = one} -> {:ok, for({k, v} <- one, do: %{"name" => label(k), "value" => plain(v)})}
      _ -> :error
    end
  end

  # What matters about a commit is further in.
  defp commit(%{"commit" => %{"message" => message, "author" => %{"date" => date}}} = row) do
    %{
      "title" => message |> String.split("\n") |> hd(),
      "repository" => row["repository"],
      "commit" => String.slice(row["sha"] || "", 0, 7),
      "date" => date,
      "url" => row["url"]
    }
  end

  defp commit(row), do: row

  # gh sorts fields by name, so they're put back in the order they were asked for.
  defp json(out, asked) do
    with {:ok, [%{} | _] = rows} <- rows(out), true <- Enum.all?(rows, &is_map/1) do
      keys = Map.keys(hd(rows))
      fields = Enum.filter(asked, &(&1 in keys)) ++ (keys -- asked)
      {fields, for(row <- rows, do: Map.new(fields, &{&1, plain(row[&1])}))}
    else
      _ -> nil
    end
  end

  defp plain(nil), do: ""
  defp plain(x) when is_binary(x), do: x
  defp plain(x) when is_list(x), do: Enum.map_join(x, ", ", &plain/1)
  defp plain(%{} = x), do: plain(x["nameWithOwner"] || x["fullName"] || x["login"] || x["name"] || x["tagName"])
  defp plain(x), do: to_string(x)

  # Columns with lines between them, and a rule under the headings.
  defp ruled(out) do
    cells = fn line -> line |> String.split("|") |> Enum.map(&String.trim/1) end

    case out |> lines() |> Enum.filter(&(&1 =~ "|")) |> Enum.reject(&(&1 =~ ~r/\A[\s|-]+\z/)) do
      [head | [_ | _] = rest] -> tabbed(Enum.map_join(rest, "\n", &(&1 |> cells.() |> Enum.join("\t"))), cells.(head))
      _ -> nil
    end
  end

  # Columns under headings in capitals. A cell can be empty, so it goes by position.
  defp aligned(out) do
    case lines(out) do
      [head | [_ | _] = rest] ->
        starts = Regex.scan(~r/\S+(?: \S+)*/, head, return: :index) |> Enum.map(fn [{at, _}] -> at end)
        fields = cells(head, starts)

        if length(fields) > 1 and Enum.all?(fields, &(&1 =~ ~r/\A[A-Z][A-Z0-9 ()%\/-]*\z/)),
          do: {fields, for(line <- rest, do: fields |> Enum.zip(cells(line, starts)) |> Map.new())}

      _ ->
        nil
    end
  end

  defp cells(line, starts) do
    for {at, next} <- Enum.zip(starts, tl(starts) ++ [nil]),
        do: if(next, do: String.slice(line, at, next - at), else: String.slice(line, at..-1//1)) |> String.trim()
  end

  defp lines(out), do: String.split(out, "\n", trim: true)

  ## Arranging

  @doc "Rows for Raycast, or nil. `pick` is asked for the layout."
  def view(plan, out, pick \\ &ask_model/2) do
    with {fields, rows} <- table(plan.command, out) do
      shown = Enum.reject(fields, &link?/1)
      layout = layout(plan, shown, rows, pick)
      actions = actions(plan)

      %{
        rows: for(row <- rows, do: row(row, shown, layout, plan)),
        actions: actions
      }
    end
  end

  defp row(row, fields, layout, plan) do
    %{
      title: row[layout["title"]],
      subtitle: row[layout["subtitle"]],
      tag: tag(layout["tag"], row[layout["tag"]]),
      date: row[layout["date"]],
      group: row[layout["group"]],
      url: Enum.find_value(row, fn {k, v} -> if link?(k) and v =~ ~r{\Ahttps://(github\.com|linear\.app)/}, do: v end),
      repo: Enum.find_value(row, fn {k, v} -> if link?(k), do: repo(v) end),
      target: target(plan.command["key"], row, plan.kit["join"]),
      fields: for(f <- fields, row[f] not in [nil, ""], do: [label(f), row[f]])
    }
  end

  # Where a row is from, so more can be asked about it.
  defp repo(link) do
    case Regex.run(~r{\Ahttps://github\.com/([\w-]+/[\w.-]+)/(?:pull|issues|actions)/}, link) do
      [_, repo] -> repo
      nil -> nil
    end
  end

  defp target(nil, _, _), do: nil
  defp target(keys, row, join), do: Enum.map_join(keys, join || " ", &row[&1])

  # What else this model can do with one of these.
  defp actions(%{command: %{"rows" => kinds}, kit: kit}) do
    for c <- kit["commands"],
        c["target"] in kinds,
        !c["count"],
        do: %{command: c["name"], title: label(c["name"]), change: !!c["change"]}
  end

  defp actions(_), do: []

  defp link?(field), do: field in ["url", "link"]
  defp tag(field, "true"), do: label(String.replace(field, ~r/\Ais(?=[A-Z])/, ""))
  defp tag(_, "false"), do: nil
  defp tag(_, value), do: value

  # updatedAt and LAST SEEN as Updated at and Last seen.
  defp label(field) do
    field
    |> String.replace(~r/(?<=[a-z])(?=[A-Z])/, " ")
    |> String.replace(~r/[-_]/, " ")
    |> String.downcase()
    |> String.capitalize()
    |> String.replace(~r/\A\w\w\z/, &String.upcase/1)
  end

  ## Choosing the layout

  # A plain answer with a name and a value needs no model.
  defp layout(_, ["name", "value"], rows, _) do
    if Enum.all?(rows, &(String.length(&1["value"]) <= 30)),
      do: %{"title" => "name", "tag" => "value"},
      else: %{"title" => "name", "subtitle" => "value"}
  end

  defp layout(plan, fields, rows, pick) do
    plan |> remembered(fields, fn -> pick.(fields, hd(rows)) end) |> checked(fields, rows)
  end

  @doc "A layout with only what suits the rows. There's always a title."
  def checked(layout, fields, rows) do
    named = fn pattern, part -> Enum.filter(fields, &(&1 =~ pattern and suits?(part, &1, rows))) end

    # Some names leave no doubt. A field the model put elsewhere may then be spare.
    wanted = %{
      "title" => named.(~r/\A(.*title|names?|nameWithOwner|pod)\z/i, "title") ++ [layout["title"] | fields],
      "tag" => named.(~r/\A(status|state|conclusion|size)\z/i, "tag") ++ [layout["tag"]],
      "date" => [layout["date"] | Enum.reverse(fields)],
      "group" => [layout["group"]],
      "subtitle" => [layout["title"], layout["subtitle"], layout["tag"]]
    }

    done =
      Enum.reduce(~w(title tag date group subtitle), %{}, fn part, done ->
        field = Enum.find(wanted[part], &(&1 in fields and &1 not in Map.values(done) and suits?(part, &1, rows)))
        if field, do: Map.put(done, part, field), else: done
      end)

    Map.put_new(done, "title", hd(fields))
  end

  defp suits?(part, field, rows) do
    values = for row <- rows, String.trim(row[field] || "") != "", do: row[field]
    kinds = values |> Enum.uniq() |> length()

    case part do
      "title" ->
        length(values) == length(rows) and not Enum.all?(values, &date?/1) and
          not Enum.all?(values, &(&1 =~ ~r/\A(true|false|\d+)\z/))

      "date" ->
        values != [] and Enum.all?(values, &date?/1)

      "tag" ->
        values != [] and Enum.all?(values, &(String.length(&1) <= 30)) and not Enum.any?(values, &date?/1)

      "group" ->
        length(values) == length(rows) and kinds > 1 and kinds * 2 <= length(rows)

      "subtitle" ->
        values != [] and not Enum.all?(values, &(&1 in ["true", "false"])) and not Enum.any?(values, &date?/1)
    end
  end

  defp date?(text), do: match?({:ok, _, _}, DateTime.from_iso8601(text))

  defp ask_model(fields, row) do
    about = Enum.map_join(fields, "\n", &"#{&1}=#{row[&1] |> String.slice(0, 60)}")

    with {:ok, model} <- Models.find("screen-maker"), {:ok, line} <- Worker.with(&Talk.say(&1, model, about)) do
      read(line)
    else
      _ -> nil
    end
  end

  @doc "The model's line, as a map."
  def read(line) do
    ~r/(title|subtitle|tag|date|group)=(.+?)(?= (?:title|subtitle|tag|date|group)=|\z)/
    |> Regex.scan(String.trim(line), capture: :all_but_first)
    |> Map.new(&List.to_tuple/1)
  end

  defp remembered(plan, fields, ask) do
    {:ok, maker} = Models.find("screen-maker")
    id = [plan.kit["name"], plan.command["name"], fields, maker["instructions"], maker["examples"]]
    id = :crypto.hash(:sha256, JSON.encode!(id)) |> Base.encode16(case: :lower) |> String.slice(0, 16)
    known = load()

    case known[id] || ask.() do
      nil ->
        %{}

      layout ->
        if known[id] == nil, do: save(Map.put(known, id, layout))
        layout
    end
  end

  defp load, do: with({:ok, text} <- File.read(file()), {:ok, %{} = m} <- JSON.decode(text), do: m, else: (_ -> %{}))

  defp save(m) do
    File.mkdir_p!(Models.home())
    File.write!(file(), JSON.encode!(m))
  end

  defp file, do: Path.join(Models.home(), "screens.json")

  ## As text

  @doc "What was printed, for a terminal."
  def text(command, out), do: command |> written(out) |> String.slice(0, 20_000)

  defp written(%{"read" => _}, out), do: out
  defp written(%{"columns" => ["name", "value"]}, out), do: String.replace(out, "\t", ": ")
  defp written(_, "[]"), do: "Nothing to show."

  defp written(command, out) do
    if command["columns"] || String.starts_with?(out, ["[", "{"]) do
      case table(command, out) do
        {fields, rows} -> grid(fields, rows)
        nil -> out
      end
    else
      out
    end
  end

  defp grid(fields, rows) do
    all = [Enum.map(fields, &label/1) | for(row <- rows, do: Enum.map(fields, &String.slice(row[&1], 0, 60)))]
    wide = all |> Enum.zip_with(fn column -> column |> Enum.map(&String.length/1) |> Enum.max() end)

    Enum.map_join(all, "\n", fn line ->
      line |> Enum.zip(wide) |> Enum.map_join("  ", fn {v, w} -> String.pad_trailing(v, w) end) |> String.trim_trailing()
    end)
  end
end
