defmodule Whittle.Refs do
  @moduledoc """
  Large results kept out of an agent's context, behind a reference it can read
  from again.

  A result over `threshold/0` characters is kept in refs.db, in Whittle's
  folder, which only you can read, and the agent gets `described/1` instead:
  what it is, how big, its outline and how it starts, made by a program, so the
  same result is always described the same way, byte for byte, and a model
  provider's prompt cache still matches. `expand/2` gives back the parts asked
  for, in the result's own words: those about a question, a section, some
  lines, or, for JSON, what a jq filter picks out.

  A ref's id is a hash of what it keeps, so the same page read twice is kept
  once. Keys are hidden before anything is kept, and refs not read for
  `days/0` days are dropped.
  """
  alias Whittle.{Cleaner, Jq, Models, SQLite}

  @threshold 4_000
  @days 7
  # Each part searched on its own: a section, or a run of lines.
  @chunk 1_500
  # The most expand gives back at once.
  @most 6_000
  @most_lines 400
  @outline 12

  @migrations [
    {1,
     """
     create table refs (
       id text primary key,
       kind text not null,
       source text,
       title text,
       chars integer not null,
       lines integer not null,
       created integer not null,
       used integer not null
     );
     create index refs_used on refs(used);
     create table chunks (
       id integer primary key,
       ref text not null references refs(id) on delete cascade,
       n integer not null,
       heading text not null default '',
       first integer not null,
       last integer not null,
       text text not null
     );
     create index chunks_ref on chunks(ref, n);
     create virtual table chunks_fts using fts5(
       heading, text, content='chunks', content_rowid='id', tokenize='trigram remove_diacritics 1'
     );
     create trigger chunks_ai after insert on chunks begin
       insert into chunks_fts(rowid, heading, text) values (new.id, new.heading, new.text);
     end;
     create trigger chunks_ad after delete on chunks begin
       insert into chunks_fts(chunks_fts, rowid, heading, text) values ('delete', old.id, old.heading, old.text);
     end;
     """}
  ]

  def threshold, do: @threshold
  def days, do: @days
  def file, do: Path.join(Models.home(), "refs.db")

  ## Keeping

  @doc """
  `text` as it is, if it's short, or else kept and described. Options:
  `source` (the tool it came from), `title`, `kind` (`json`, `log` or `text`;
  guessed if not given), `threshold`, and `file`, a refs.db other than `file/0`.
  """
  def maybe(text, opts \\ []) when is_binary(text) do
    if String.length(text) <= (opts[:threshold] || @threshold) do
      text
    else
      case keep(text, opts) do
        {:ok, ref} -> described(ref)
        {:error, _} -> text
      end
    end
  end

  @doc "Keeps `text`, as `{:ok, ref}`, where ref has its id, kind, title, size and outline."
  def keep(text, opts \\ []) when is_binary(text) do
    {text, _} = Cleaner.secrets(String.replace_invalid(text, ""))
    kind = opts[:kind] || kind(text)
    # JSON a line at a time, so its parts can be searched and read by line.
    text = if kind == "json", do: laid_out(text), else: text
    id = id(text)
    parts = chunks(text, kind)
    lines = length(String.split(text, "\n"))
    now = System.os_time(:second)
    title = title(opts[:title], text, kind)

    SQLite.open(opts[:file] || file(), @migrations, fn db ->
      SQLite.transaction(db, fn ->
        case SQLite.all(db, "select 1 from refs where id = ?1", [id]) do
          [] ->
            SQLite.all(
              db,
              "insert into refs (id, kind, source, title, chars, lines, created, used) values (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7)",
              [id, kind, opts[:source], title, String.length(text), lines, now]
            )

            for {%{heading: h, first: f, last: l, text: t}, n} <- Enum.with_index(parts) do
              SQLite.all(db, "insert into chunks (ref, n, heading, first, last, text) values (?1, ?2, ?3, ?4, ?5, ?6)", [
                id,
                n,
                h,
                f,
                l,
                t
              ])
            end

          _ ->
            SQLite.all(db, "update refs set used = ?2 where id = ?1", [id, now])
        end

        SQLite.all(db, "delete from refs where used < ?1", [now - @days * 86_400])
      end)
    end)

    {:ok,
     %{
       id: id,
       kind: kind,
       source: opts[:source],
       title: title,
       chars: String.length(text),
       lines: lines,
       text: text,
       parts: parts
     }}
  rescue
    e -> {:error, "Whittle couldn't keep it: #{Exception.message(e) |> String.slice(0, 200)}"}
  end

  defp laid_out(json) do
    json |> :json.decode() |> :json.format() |> IO.iodata_to_binary()
  rescue
    _ -> json
  end

  @doc "The id for some text: r and 10 hex characters of its hash."
  def id(text), do: "r" <> (:crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 10))

  @doc "What kind of text it is: json, log or text."
  def kind(text) do
    trimmed = String.trim_leading(text)

    cond do
      String.starts_with?(trimmed, ["{", "["]) and match?({:ok, _}, JSON.decode(text)) -> "json"
      log?(text) -> "log"
      true -> "text"
    end
  end

  # Most lines start with a time, or a level such as ERROR.
  defp log?(text) do
    lines = text |> String.split("\n", trim: true) |> Enum.take(200)

    stamped =
      Enum.count(
        lines,
        &(&1 =~ ~r/\A\s*(\[?\d{4}-\d\d-\d\d[T ]\d\d:\d\d|\[?\d\d:\d\d:\d\d|\[?(DEBUG|INFO|WARN|WARNING|ERROR|FATAL)\b)/)
      )

    lines != [] and stamped * 2 >= length(lines)
  end

  defp title(t, _, _) when is_binary(t) and t != "", do: t |> String.replace(~r/\s+/, " ") |> String.slice(0, 120)

  defp title(_, text, "text") do
    case Regex.run(~r/^#\s+(.+)$/m, text) do
      [_, t] -> String.slice(String.trim(t), 0, 120)
      _ -> nil
    end
  end

  defp title(_, _, _), do: nil

  ## Parts

  @doc false
  # Sections for text with headings, and runs of lines for the rest, none over @chunk.
  def chunks(text, kind) do
    lines = text |> String.split("\n") |> Enum.with_index(1)

    sections =
      if kind == "text",
        do: Enum.chunk_while(lines, nil, &section/2, &done/1),
        else: [{"", lines}]

    Enum.flat_map(sections, fn {heading, ls} -> runs(heading, ls) end)
  end

  defp section({line, _} = l, acc) do
    cond do
      acc == nil -> {:cont, {heading(line) || "", [l]}}
      h = heading(line) -> {:cont, done(acc) |> elem(1), {h, [l]}}
      true -> {:cont, {elem(acc, 0), [l | elem(acc, 1)]}}
    end
  end

  defp done(nil), do: {:cont, nil}
  defp done({h, ls}), do: {:cont, {h, Enum.reverse(ls)}, nil}

  defp heading(line) do
    case Regex.run(~r/\A\#{1,6}\s+(.+)\z/, String.trim_trailing(line)) do
      [_, h] -> String.trim(h)
      _ -> nil
    end
  end

  # A section's lines, in runs of at most @chunk characters, cut at a line.
  defp runs(heading, lines) do
    lines
    |> Enum.chunk_while(
      [],
      fn {line, _} = l, acc ->
        size = acc |> Enum.map(&String.length(elem(&1, 0))) |> Enum.sum()
        if acc != [] and size + String.length(line) > @chunk, do: {:cont, Enum.reverse(acc), [l]}, else: {:cont, [l | acc]}
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
    |> Enum.map(fn ls ->
      %{
        heading: heading,
        first: ls |> hd() |> elem(1),
        last: ls |> List.last() |> elem(1),
        text: Enum.map_join(ls, "\n", &elem(&1, 0))
      }
    end)
  end

  ## Describing

  @doc "What the agent's given in place of a kept result: what it is, its outline, how it starts, and how to read more."
  def described(%{id: id} = ref) do
    title = if ref.title, do: " \"#{ref.title}\"", else: ""
    from = if ref[:source], do: " from #{String.slice(ref.source, 0, 200)}", else: ""

    [
      "[ref #{id} · #{ref.kind}#{title}#{from} · #{ref.chars} characters, #{ref.lines} lines · kept by Whittle, not shown in full]",
      ref |> outline() |> short(1_200),
      "How it starts:\n" <> start(ref.text),
      how(ref)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  # At most `most` characters, cut at a line, so a description stays well under the threshold.
  defp short(nil, _), do: nil

  defp short(text, most) do
    if String.length(text) <= most do
      text
    else
      cut = String.slice(text, 0, most)
      (String.replace(cut, ~r/\n[^\n]*\z/, "") |> String.slice(0, most - 2)) <> "\n…"
    end
  end

  defp outline(%{kind: "json", text: text}) do
    case JSON.decode(text) do
      {:ok, data} -> "Shape: " <> shape(data)
      _ -> nil
    end
  end

  defp outline(%{kind: "log", text: text}) do
    errors =
      text
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.filter(fn {l, _} -> l =~ ~r/\b(error|fatal|panic|exception|failed|failure)\b/i end)

    case errors do
      [] ->
        "No line says error or failed."

      _ ->
        shown = Enum.take(errors, 8) |> Enum.map_join("\n", fn {l, n} -> "#{n}: #{String.slice(l, 0, 200)}" end)
        more = if length(errors) > 8, do: "\n…and #{length(errors) - 8} more", else: ""
        "#{length(errors)} lines say error or failed:\n" <> shown <> more
    end
  end

  defp outline(%{parts: parts}) do
    headings = parts |> Enum.map(& &1.heading) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    case headings do
      [] ->
        nil

      hs ->
        more = if length(hs) > @outline, do: ", …and #{length(hs) - @outline} more", else: ""
        "Sections: " <> Enum.join(Enum.take(hs, @outline), " · ") <> more
    end
  end

  # What JSON holds, without its values: keys and their types, and how many in a list.
  defp shape(data, depth \\ 0)

  defp shape(map, depth) when is_map(map) and depth < 2 and map_size(map) <= 30,
    do: "{" <> Enum.map_join(Enum.sort(map), ", ", fn {k, v} -> "#{k}: #{shape(v, depth + 1)}" end) <> "}"

  defp shape(map, _) when is_map(map), do: "object with #{map_size(map)} keys"
  defp shape([], _), do: "[]"
  defp shape([first | _] = list, depth), do: "#{length(list)} × #{shape(first, depth)}"
  defp shape(s, _) when is_binary(s), do: "text"
  defp shape(n, _) when is_number(n), do: "number"
  defp shape(b, _) when is_boolean(b), do: "true/false"
  defp shape(nil, _), do: "null"

  # Its first lines, at most 600 characters, cut at a line.
  defp start(text) do
    text
    |> String.split("\n")
    |> Enum.reduce_while({[], 0}, fn line, {acc, size} ->
      if acc != [] and size + String.length(line) > 600,
        do: {:halt, {acc, size}},
        else: {:cont, {[line | acc], size + String.length(line)}}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.join("\n")
    |> String.slice(0, 600)
  end

  defp how(%{id: id, kind: kind}) do
    jq = if kind == "json", do: ~s{, or jq: ".items[] | select(.id == 42)" to pick out of it}, else: ""

    "What's above is exact. If it answers the question, answer from it, without calling anything. " <>
      "For what isn't shown, call expand with ref \"#{id}\" and question: \"…\" for the parts about something, " <>
      "section: \"…\", or lines: \"120-180\"#{jq}. Don't guess what isn't shown."
  end

  @doc """
  The expand tool, as a name, a description and a JSON schema for its
  arguments. `whittle mcp` and `whittle serve` both give it this way.
  """
  def tool do
    %{
      name: "expand",
      description:
        "A result too big to give in full is kept by Whittle and given as a ref, such as [ref r1a2b3c4d5 · …], with its outline and how it starts. " <>
          "This reads more of it, in its own words: the parts about a question, a section by name, some lines, or, for JSON, what a jq filter picks out. Give one of them. " <>
          "Use it for what the ref doesn't show, rather than guessing; what the ref does show, such as its error lines or its shape's counts, is exact and needs no call.",
      parameters: %{
        type: "object",
        properties: %{
          ref: %{type: "string", description: "The ref, such as r1a2b3c4d5"},
          question: %{type: "string", description: "What you want from it, to get only the parts about that"},
          section: %{type: "string", description: "A section's name, or part of it"},
          lines: %{type: "string", description: "A range of lines, such as 120-180"},
          jq: %{type: "string", description: "For JSON: a jq filter that picks things out, such as .items[] | select(.id == 42)"}
        },
        required: ["ref"]
      }
    }
  end

  ## Reading again

  @doc """
  Parts of a kept result, in its own words: `question`, `section`, `lines`
  ("120-180") or `jq`, one of them. `{:ok, text}` or `{:error, why}`.
  `file` in `opts` reads a refs.db other than `file/0`.
  """
  def expand(id, ask, opts \\ []) when is_binary(id) and is_map(ask) do
    SQLite.open(opts[:file] || file(), @migrations, fn db ->
      case SQLite.all(db, "select kind, chars, lines from refs where id = ?1", [id]) do
        [] ->
          {:error, "There's no ref #{String.slice(id, 0, 20)}: it may be over #{@days} days old. Get it again."}

        [[kind, _, lines]] ->
          SQLite.all(db, "update refs set used = ?2 where id = ?1", [id, System.os_time(:second)])
          read(db, id, kind, lines, ask)
      end
    end)
  rescue
    e -> {:error, "Whittle couldn't read it: #{Exception.message(e) |> String.slice(0, 200)}"}
  end

  defp read(db, id, kind, _, %{"jq" => filter}) when is_binary(filter) do
    cond do
      kind != "json" -> {:error, "jq only reads JSON, and #{id} is #{kind}."}
      not Jq.safe?(filter) -> {:error, "That jq filter does more than pick things out."}
      true -> Jq.run(filter, whole(db, id), fn p, a -> System.cmd(p, a, stderr_to_stdout: true) end) |> capped()
    end
  end

  defp read(db, id, _, total, %{"lines" => range}) when is_binary(range) do
    case Regex.run(~r/\A\s*(\d+)\s*(?:-|–|to)\s*(\d+)\s*\z/, range) do
      [_, a, b] ->
        {a, b} = {String.to_integer(a), String.to_integer(b)}
        b = min(b, a + @most_lines - 1)

        text = whole(db, id) |> String.split("\n") |> Enum.slice((a - 1)..(b - 1)//1) |> Enum.join("\n")
        if text == "", do: {:error, "It has #{total} lines."}, else: {:ok, Whittle.Long.first(text, @most * 3)}

      _ ->
        {:error, "Give lines as a range, such as 120-180."}
    end
  end

  defp read(db, id, _, _, %{"section" => section}) when is_binary(section) do
    rows =
      SQLite.all(db, "select heading, text from chunks where ref = ?1 and heading like ?2 escape '\\' order by n", [
        id,
        "%" <> escape(String.trim(section)) <> "%"
      ])

    case rows do
      [] -> {:error, "No section is called that. " <> sections(db, id)}
      _ -> {:ok, joined(rows)}
    end
  end

  defp read(db, id, _, _, %{"question" => question}) when is_binary(question) do
    case words(question) do
      [] ->
        {:error, "Ask with a word or two of what you're after."}

      words ->
        # FTS narrows it to those with any word of three letters or more; then
        # each is scored by how many of the words it has, short ones too, such as 42.
        candidates =
          case match(words) do
            nil ->
              SQLite.all(db, "select n, heading, text from chunks where ref = ?1 order by n", [id])

            q ->
              SQLite.all(
                db,
                """
                select c.n, c.heading, c.text from chunks_fts f join chunks c on c.id = f.rowid
                where chunks_fts match ?2 and c.ref = ?1 order by bm25(chunks_fts) limit 60
                """,
                [id, q]
              )
          end

        scored =
          candidates
          |> Enum.with_index()
          |> Enum.map(fn {[_, h, t] = row, rank} -> {score(h <> "\n" <> t, words), rank, row} end)
          |> Enum.filter(fn {score, _, _} -> score > 0 end)
          |> Enum.sort_by(fn {score, rank, _} -> {-score, rank} end)
          |> Enum.map(&elem(&1, 2))

        case within(scored) do
          [] -> {:ok, "Nothing in #{id} matches that. " <> sections(db, id)}
          picked -> {:ok, picked |> Enum.sort_by(&hd/1) |> Enum.map(&tl/1) |> joined()}
        end
    end
  end

  defp read(_, _, _, _, _), do: {:error, "Say what to read: question, section, lines or jq."}

  # How many of the words it has, as whole words.
  defp score(text, words) do
    text = String.downcase(text)

    Enum.reduce(words, 0, fn w, acc ->
      if Regex.match?(~r/(?<![\p{L}\p{N}])#{Regex.escape(w)}(?![\p{L}\p{N}])/u, text), do: acc + 1, else: acc
    end)
  end

  defp whole(db, id),
    do: db |> SQLite.all("select text from chunks where ref = ?1 order by n", [id]) |> Enum.map_join("\n", &hd/1)

  defp sections(db, id) do
    case SQLite.all(db, "select distinct heading from chunks where ref = ?1 and heading != '' order by n", [id]) do
      [] -> "Try lines, such as 1-80."
      hs -> "Its sections: " <> Enum.map_join(Enum.take(hs, 20), " · ", &hd/1)
    end
  end

  # The best parts, as many as fit in @most.
  defp within(rows) do
    rows
    |> Enum.reduce_while({[], 0}, fn [_, _, text] = r, {acc, size} ->
      if acc != [] and size + String.length(text) > @most,
        do: {:halt, {acc, size}},
        else: {:cont, {[r | acc], size + String.length(text)}}
    end)
    |> elem(0)
  end

  defp joined(rows) do
    rows
    |> Enum.chunk_by(&hd/1)
    |> Enum.map_join("\n\n", fn [[heading, _] | _] = same ->
      body = Enum.map_join(same, "\n", fn [_, t] -> t end)
      if heading == "" or String.starts_with?(String.trim_leading(body), "#"), do: body, else: "## #{heading}\n\n#{body}"
    end)
    |> Whittle.Long.first(@most * 2)
  end

  defp capped({:ok, out}), do: {:ok, Whittle.Long.first(Jq.shown(out), @most * 2)}
  defp capped(error), do: error

  @small ~w(a an i is it of in on to the and for with what how does are was were from that this which who why when where into about have has its it's do me my say says)
  # What it's asked about, without the little words.
  defp words(question) do
    Regex.scan(~r/[\p{L}\p{N}_.\-]+/u, String.downcase(question))
    |> List.flatten()
    |> Enum.map(&String.trim(&1, "."))
    |> Enum.reject(&(&1 == "" or &1 in @small))
    |> Enum.uniq()
    |> Enum.take(12)
  end

  # Those of three letters or more, each a phrase, any of them: trigrams need three.
  defp match(words) do
    case Enum.filter(words, &(String.length(&1) >= 3)) do
      [] -> nil
      long -> Enum.map_join(long, " OR ", &(~s{"} <> String.replace(&1, ~s{"}, "") <> ~s{"}))
    end
  end

  defp escape(text), do: String.replace(text, ~r/[\\%_]/, "\\\\\\0")
end
