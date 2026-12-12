defmodule Whittle.Memory do
  @moduledoc """
  One memory that every agent on this Mac shares, through `whittle mcp`: what
  was decided, how far something got, facts and notes, each tagged with the
  efforts it's about, and linked to another if it follows on from it.

  It's kept in memory.db in Whittle's folder, which only you can read. Keys and
  tokens are hidden before anything is kept, by `Whittle.Cleaner.secrets/1`.

  Search goes two ways, merged by reciprocal rank fusion:

    * by words, with SQLite's full-text search cut into three-letter pieces
      (the trigram tokenizer). A query is asked for any of its pieces and ranked
      by how many match, so "decison" still finds "decision", and part of a word
      or a file name finds the whole.
    * by meaning, with vectors from an embedding model, `model/0`
      (Qwen3-Embedding 0.6B): the last token's hidden state, normalized, with
      the query told what it's for and memories embedded as they are. They're
      made only when something's searched, and only if `whittle setup memory`
      has downloaded it, so without it memories still save and words still find
      them. A memory embedded by another model is embedded again, lazily. What
      only meaning finds must be at least `similar/0` alike, so unrelated
      memories aren't given just for being nearest.
  """
  alias Exqlite.Sqlite3
  alias Whittle.{Cleaner, Models, Setup, Worker}

  @kinds ~w(fact decision progress note)
  @most 4_000
  @tags 8
  # How far down each list counts, and the constant in 1 / (k + rank).
  @depth 50
  @k 60
  # The embedding model, downloaded by `whittle setup memory`, about 350 MB.
  @model "mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ"
  # The least cosine a memory found only by meaning needs, between a query
  # (with its instruction) and a memory. Measured on this model with five
  # memories and eight questions: each question scored highest on its own
  # memory (0.50 to 0.82), and unrelated ones, even a question about CI
  # among notes about Whittle, stayed under 0.47.
  @similar 0.48
  # The model process sends one line per reply, so vectors go in small batches.
  @batch 16
  @columns "m.id, m.text, m.kind, m.efforts, m.source, m.link, m.created, m.updated, m.vector_model"

  @migrations [
    {1,
     """
     create table memories (
       id integer primary key,
       text text not null,
       kind text not null,
       efforts text not null default '',
       source text,
       link integer references memories(id) on delete set null,
       created text not null,
       updated text not null,
       vector blob,
       vector_model text
     );
     create index memories_updated on memories(updated);
     create virtual table memories_fts using fts5(
       text, efforts, content='memories', content_rowid='id', tokenize='trigram remove_diacritics 1'
     );
     create trigger memories_ai after insert on memories begin
       insert into memories_fts(rowid, text, efforts) values (new.id, new.text, new.efforts);
     end;
     create trigger memories_ad after delete on memories begin
       insert into memories_fts(memories_fts, rowid, text, efforts) values ('delete', old.id, old.text, old.efforts);
     end;
     create trigger memories_au after update of text, efforts on memories begin
       insert into memories_fts(memories_fts, rowid, text, efforts) values ('delete', old.id, old.text, old.efforts);
       insert into memories_fts(rowid, text, efforts) values (new.id, new.text, new.efforts);
     end;
     """}
  ]

  def kinds, do: @kinds
  def similar, do: @similar
  def model, do: @model

  @doc """
  When an agent should use the memory, as `whittle mcp`'s instructions, the
  large model's system message in `whittle acp` and the whittle-memory skill say it.
  """
  def guidance, do: "Every agent on this Mac shares one memory. " <> Enum.join(rules(), " ")

  @doc "The rules `guidance/0` gives, one to a sentence."
  def rules,
    do: [
      "When you start on an effort, search it first (memory_search, or memory_recent for the latest).",
      "Save, with memory_save: decisions with their reasons, progress when you stop, and facts others will need.",
      "Write each so it stands alone, as whoever reads it won't have this conversation.",
      "Never save secrets: keys, tokens, passwords.",
      "Tag each with its effort, such as the project's name.",
      "When one is wrong or out of date, forget it with memory_forget, or save it again with its id."
    ]

  @doc "One memory, by its id, or nil."
  def get(id) do
    case id(id, "id") do
      {:ok, id} when id != nil -> db(&one(&1, id))
      _ -> nil
    end
  end

  def most, do: @most

  def file, do: Path.join(Models.home(), "memory.db")

  @doc """
  Keeps a memory, or with `"id"` changes one. Takes `"text"`, `"kind"` (one of
  #{Enum.join(@kinds, ", ")}; note if left out), `"efforts"` (a list, or words
  split by commas), `"source"` (which agent) and `"link"` (another's id).
  Returns `{:ok, memory, hidden}`, where `hidden` is how many secrets were taken out.
  """
  def save(attrs) do
    with {:ok, text, hidden} <- text(attrs["text"]),
         {:ok, kind} <- kind(attrs["kind"] || "note"),
         # `effort`, as search and recent take it, is read too, so a tag isn't lost.
         {:ok, efforts} <- efforts(attrs["efforts"] || attrs["effort"]),
         {:ok, source} <- source(attrs["source"]),
         {:ok, link} <- id(attrs["link"], "link"),
         {:ok, id} <- id(attrs["id"], "id") do
      db(fn db ->
        now = now()

        cond do
          link != nil and one(db, link) == nil ->
            {:error, "There's no memory #{link} to link to."}

          link != nil and link == id ->
            {:error, "A memory can't link to itself."}

          id == nil ->
            run(
              db,
              "insert into memories (text, kind, efforts, source, link, created, updated) values (?, ?, ?, ?, ?, ?, ?)",
              [text, kind, efforts, source, link, now, now]
            )

            {:ok, new} = Sqlite3.last_insert_rowid(db)
            {:ok, one(db, new), hidden}

          one(db, id) == nil ->
            {:error, "There's no memory #{id}."}

          true ->
            run(
              db,
              "update memories set text = ?, kind = ?, efforts = ?, source = coalesce(?, source), link = ?, updated = ?, vector = null, vector_model = null where id = ?",
              [text, kind, efforts, source, link, now, id]
            )

            {:ok, one(db, id), hidden}
        end
      end)
    end
  end

  @doc "The newest first, by when they last changed. Options: `:effort`, `:kind`, `:limit`."
  def recent(opts \\ []) do
    with {:ok, where, args} <- filters(opts) do
      db(fn db ->
        {:ok,
         rows(
           db,
           "select #{@columns} from memories m where #{where} order by updated desc, id desc limit ?",
           args ++ [limit(opts)]
         )}
      end)
    end
  end

  @doc "Removes one. What linked to it no longer does."
  def forget(id) do
    with {:ok, id} when id != nil <- id(id, "id") do
      db(fn db ->
        if one(db, id) do
          run(db, "delete from memories where id = ?", [id])
          :ok
        else
          {:error, "There's no memory #{id}."}
        end
      end)
    else
      {:ok, nil} -> {:error, "Say which memory, by its id."}
      error -> error
    end
  end

  @doc """
  The best matches for `query`, by words and by meaning, merged. Options:
  `:effort`, `:kind`, `:limit`, and `:embed`, which is `{name, fun}`: `fun`
  takes a list of `{kind, text}`, where kind is "query" or "document", and gives
  `{:ok, vectors}`, one for each, or `{:error, why}`. Each
  memory found says how, in `found_by`. `meaning` is false if vectors couldn't
  be made, so only words were searched.
  """
  def search(query, opts \\ []) do
    query = if is_binary(query), do: String.trim(query), else: ""

    with :ok <- if(query == "", do: {:error, "Say what to look for."}, else: :ok),
         :ok <- if(String.length(query) > @most, do: {:error, "That's too long to look for."}, else: :ok),
         {:ok, where, args} <- filters(opts) do
      db(fn db ->
        words = words(db, query, where, args)
        {meaning, by_meaning} = meaning(db, query, where, args, opts[:embed] || embedder(), MapSet.new(words))

        found =
          [{"words", words}, {"meaning", by_meaning}]
          |> Enum.flat_map(fn {how, ids} -> for {id, rank} <- Enum.with_index(ids, 1), id, do: {id, how, rank} end)
          |> Enum.group_by(&elem(&1, 0))
          |> Enum.map(fn {id, hits} ->
            {id, Enum.sum_by(hits, fn {_, _, rank} -> 1 / (@k + rank) end), for({_, how, _} <- hits, do: how)}
          end)
          |> Enum.sort_by(fn {id, score, _} -> {-score, -id} end)
          |> Enum.take(limit(opts))

        memories =
          for {id, score, how} <- found, m = one(db, id), do: Map.merge(m, %{score: Float.round(score, 5), found_by: how})

        {:ok, memories, meaning}
      end)
    end
  end

  @doc """
  Makes vectors for up to `most` memories that have none, or have one from
  another model. Returns how many it made, or why it couldn't.
  """
  def fill(most \\ 64, embed \\ embedder()) do
    db(fn db ->
      case missing(db, embed, most) do
        [] -> {:ok, 0}
        rows -> with {:ok, _} <- vectors(db, embed, rows, []), do: {:ok, length(rows)}
      end
    end)
  end

  ## Searching

  # Each piece of three letters is asked for on its own, so a word that's
  # misspelt still shares most of its pieces with the right one. A memory is
  # kept if it has at least a third of the pieces of one of the words, and those
  # with more of the words come first, then as SQLite ranks them.
  defp words(db, query, where, args) do
    asked =
      query
      |> plain()
      |> String.split(~r/[^\p{L}\p{N}_.\/-]+/u, trim: true)
      |> Enum.map(&grams/1)
      |> Enum.reject(&(&1 == []))
      |> Enum.uniq()

    pieces = asked |> List.flatten() |> Enum.uniq() |> Enum.take(64)

    if pieces == [] do
      []
    else
      match = Enum.map_join(pieces, " OR ", &(~s(") <> String.replace(&1, ~s("), ~s("")) <> ~s(")))

      db
      |> all(
        "select m.id, m.text, m.efforts from memories_fts f join memories m on m.id = f.rowid where memories_fts match ? and #{where} order by bm25(memories_fts) limit #{@depth * 4}",
        [match | args]
      )
      |> Enum.with_index()
      |> Enum.map(fn {[id, text, efforts], rank} ->
        has = MapSet.new(grams(plain(text <> " " <> efforts)))
        {id, rank, Enum.count(asked, fn g -> Enum.count(g, &MapSet.member?(has, &1)) * 3 >= length(g) end)}
      end)
      |> Enum.filter(&(elem(&1, 2) > 0))
      |> Enum.sort_by(fn {_, rank, words} -> {-words, rank} end)
      |> Enum.take(@depth)
      |> Enum.map(&elem(&1, 0))
    end
  end

  # As the tokenizer has it: lower case, without accents.
  defp plain(text), do: text |> String.downcase() |> :unicode.characters_to_nfd_binary() |> String.replace(~r/\p{Mn}/u, "")

  defp grams(text), do: text |> String.graphemes() |> Enum.chunk_every(3, 1, :discard) |> Enum.map(&Enum.join/1) |> Enum.uniq()

  # Fills in what's missing first, in the same call as the query, so the model's asked once.
  # Ranks are kept as they were, so what words found counts the same, cut-off or not;
  # what only meaning found is dropped below the cut-off.
  defp meaning(db, query, where, args, embed, by_words) do
    rows = missing(db, embed, @batch - 1)

    case vectors(db, embed, rows, [query]) do
      {:ok, [asked]} ->
        {name, _} = embed

        found =
          db
          |> all("select m.id, m.vector from memories m where m.vector_model = ? and #{where}", [name | args])
          |> Enum.map(fn [id, vector] -> {id, dot(asked, vector, 0.0)} end)
          |> Enum.sort_by(fn {id, s} -> {-s, -id} end)
          |> Enum.take(@depth)
          |> Enum.map(fn {id, s} -> if s >= @similar or MapSet.member?(by_words, id), do: id end)

        {true, found}

      _ ->
        {false, []}
    end
  end

  defp missing(db, {name, _}, most) do
    all(db, "select id, text from memories where vector_model is not ? order by updated desc limit ?", [name, most])
  end

  # Vectors for `rows`, memories, which are kept, and for `extra`, queries, which are returned.
  defp vectors(db, {name, fun}, rows, extra) do
    texts = Enum.map(extra, &{"query", &1}) ++ Enum.map(rows, &{"document", Enum.at(&1, 1)})

    texts
    |> Enum.chunk_every(@batch)
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, done} ->
      case fun.(chunk) do
        {:ok, vs} when length(vs) == length(chunk) -> {:cont, {:ok, done ++ Enum.map(vs, &packed/1)}}
        {:ok, _} -> {:halt, {:error, "The model gave the wrong number of vectors."}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, vs} ->
        if Enum.any?(vs, &is_nil/1) do
          {:error, "The model gave a vector that can't be used."}
        else
          {asked, kept} = Enum.split(vs, length(extra))

          for {[id, _], v} <- Enum.zip(rows, kept),
              do: run(db, "update memories set vector = ?, vector_model = ? where id = ?", [{:blob, v}, name, id])

          {:ok, asked}
        end

      error ->
        error
    end
  end

  # Little-endian 32-bit floats, normalized, so cosine is a dot product. The
  # worker sends them that way in base64; a list of numbers is taken too.
  defp packed(v) when is_binary(v) do
    case Base.decode64(v) do
      {:ok, bin} when rem(byte_size(bin), 4) == 0 and bin != "" -> unit(for <<x::float-32-little <- bin>>, do: x)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp packed([_ | _] = v), do: if(Enum.all?(v, &is_number/1), do: unit(v))
  defp packed(_), do: nil

  defp unit(v) do
    norm = :math.sqrt(Enum.sum_by(v, &(&1 * &1)))
    if norm > 0, do: for(x <- v, into: <<>>, do: <<x / norm::float-32-little>>)
  end

  defp dot(<<a::float-32-little, ra::binary>>, <<b::float-32-little, rb::binary>>, acc), do: dot(ra, rb, acc + a * b)
  defp dot(<<>>, <<>>, acc), do: acc
  # Different sizes: not from the same model.
  defp dot(_, _, _), do: -1.0

  @doc "The embedding model's, if it's downloaded. It's run in the model process, as any other."
  def embedder do
    Application.get_env(:whittle, :memory_embed) || {@model, &embed/1}
  end

  defp embed(items) do
    if Setup.downloaded?("memory") do
      {kinds, texts} = Enum.unzip(items)

      case Worker.with(&Worker.call(&1, "embed", %{model: @model, inputs: texts, kinds: kinds})) do
        {:ok, %{"vectors" => vectors}} -> {:ok, vectors}
        {:ok, _} -> {:error, "The model process can't make vectors. Run: whittle setup"}
        error -> error
      end
    else
      {:error, "Memory's meaning search isn't set up. Run: whittle setup memory"}
    end
  end

  ## Checking what's given

  defp text(text) when is_binary(text) do
    text = String.trim(text)

    cond do
      not String.valid?(text) -> {:error, "That isn't text."}
      text == "" -> {:error, "Say what to remember, in text."}
      String.length(text) > @most -> {:error, "That's too long to remember. Keep it under #{@most} characters."}
      true -> with {text, hidden} <- Cleaner.secrets(text), do: {:ok, text, hidden}
    end
  end

  defp text(_), do: {:error, "Say what to remember, in text."}

  defp kind(kind) when kind in @kinds, do: {:ok, kind}
  defp kind(_), do: {:error, "The kind is one of: #{Enum.join(@kinds, ", ")}."}

  # Kept as ",a,b," so one is found with instr, whatever it has in it.
  defp efforts(nil), do: {:ok, ""}
  defp efforts(text) when is_binary(text), do: efforts(String.split(text, ","))

  defp efforts(list) when is_list(list) do
    tags = list |> Enum.map(&tag/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    cond do
      Enum.any?(tags, &(&1 == :bad)) -> {:error, "An effort is a short name such as whittle or yaah/ui."}
      length(tags) > @tags -> {:error, "Tag it with #{@tags} efforts at most."}
      tags == [] -> {:ok, ""}
      true -> {:ok, ",#{Enum.join(tags, ",")},"}
    end
  end

  defp efforts(_), do: {:error, "Efforts are a list of names."}

  defp tag(t) when is_binary(t) do
    t = t |> String.trim() |> String.downcase()

    cond do
      t == "" -> ""
      # A key used as a name is still a key.
      elem(Cleaner.secrets(t), 1) > 0 -> :bad
      t =~ ~r/\A[\p{L}\p{N}][\p{L}\p{N}._\/-]{0,59}\z/u -> t
      true -> :bad
    end
  end

  defp tag(_), do: :bad

  defp source(nil), do: {:ok, nil}

  defp source(s) when is_binary(s) do
    s = s |> Cleaner.secrets() |> elem(0) |> String.replace(~r/[\p{C}]/u, "") |> String.trim() |> String.slice(0, 60)
    {:ok, if(s == "", do: nil, else: s)}
  end

  defp source(_), do: {:error, "The source is the agent's name."}

  defp id(nil, _), do: {:ok, nil}
  defp id(n, _) when is_integer(n) and n > 0, do: {:ok, n}

  defp id(s, what) when is_binary(s) do
    case Integer.parse(String.trim_leading(s, "#")) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> {:error, "The #{what} is a memory's number."}
    end
  end

  defp id(_, what), do: {:error, "The #{what} is a memory's number."}

  # Only what's asked for is checked: SQL to go after where, and what it's given.
  defp filters(opts) do
    with {:ok, effort} <- one_effort(opts[:effort]),
         {:ok, kind} <- if(opts[:kind] in [nil | @kinds], do: {:ok, opts[:kind]}, else: kind(opts[:kind])) do
      checks =
        [{effort, "instr(m.efforts, ',' || ? || ',') > 0"}, {kind, "m.kind = ?"}]
        |> Enum.reject(&is_nil(elem(&1, 0)))

      {:ok, Enum.map_join([{nil, "1"} | checks], " and ", &elem(&1, 1)), Enum.map(checks, &elem(&1, 0))}
    end
  end

  defp one_effort(nil), do: {:ok, nil}
  defp one_effort(""), do: {:ok, nil}

  defp one_effort(e) do
    case tag(e) do
      t when is_binary(t) -> {:ok, t}
      _ -> {:error, "An effort is a short name such as whittle or yaah/ui."}
    end
  end

  defp limit(opts) do
    case opts[:limit] do
      n when is_integer(n) and n > 0 -> min(n, 100)
      _ -> 10
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  ## The database

  defp one(db, id) do
    case rows(db, "select #{@columns} from memories m where m.id = ?", [id]) do
      [m] -> m
      [] -> nil
    end
  end

  defp rows(db, sql, args) do
    for [id, text, kind, efforts, source, link, created, updated, model] <- all(db, sql, args) do
      %{
        id: id,
        text: text,
        kind: kind,
        efforts: String.split(efforts, ",", trim: true),
        source: source,
        link: link,
        created: created,
        updated: updated,
        embedded: model != nil
      }
    end
  end

  # Opened for each job and closed after, as several agents may use it at once.
  defp db(fun) do
    path = file()
    dir = Path.dirname(path)
    File.mkdir_p!(dir)
    %{mode: mode} = File.stat!(dir)
    if Bitwise.band(mode, 0o077) != 0, do: File.chmod!(dir, Bitwise.band(mode, 0o700))

    # Made empty, only for you, before SQLite writes anything to it.
    case File.write(path, "", [:exclusive]) do
      r when r in [:ok, {:error, :eexist}] -> :ok
      {:error, why} -> raise File.Error, reason: why, action: "make", path: path
    end

    File.chmod!(path, 0o600)
    {:ok, db} = Sqlite3.open(path)

    try do
      :ok = Sqlite3.set_busy_timeout(db, 5_000)
      # No WAL: the packed binary's SQLite stays with a rollback journal, and both may open the same file.
      :ok = Sqlite3.execute(db, "pragma foreign_keys = on")
      migrate(db)
      fun.(db)
    after
      Sqlite3.close(db)
    end
  end

  defp migrate(db) do
    [[now]] = all(db, "pragma user_version", [])
    latest = @migrations |> List.last() |> elem(0)

    if now < latest do
      # Another agent may be doing the same, so it's checked again once it's ours.
      :ok = Sqlite3.execute(db, "begin immediate")

      try do
        [[now]] = all(db, "pragma user_version", [])
        for {v, sql} <- @migrations, v > now, do: :ok = Sqlite3.execute(db, sql <> "\npragma user_version = #{v};")
        :ok = Sqlite3.execute(db, "commit")
      rescue
        e ->
          Sqlite3.execute(db, "rollback")
          reraise e, __STACKTRACE__
      end
    end
  end

  defp run(db, sql, args), do: all(db, sql, args)

  defp all(db, sql, args) do
    {:ok, st} = Sqlite3.prepare(db, sql)

    try do
      :ok = Sqlite3.bind(st, args)
      {:ok, rows} = Sqlite3.fetch_all(db, st)
      rows
    after
      Sqlite3.release(db, st)
    end
  end
end
