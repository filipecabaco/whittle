defmodule Whittle.Stats.Store do
  @moduledoc """
  whittle.db, the file `Whittle.Stats` keeps, as memory.db is kept (see
  `Whittle.Memory`): made only for you before SQLite writes to it, opened for
  each batch and closed after, as several Whittles may use it at once, each
  waiting up to `@busy` ms for another's write to finish, with a rollback
  journal, as the packed binary's SQLite may open it too.

  The tables:

    * `requests`: `id`, `ref` (a short random name an app can be given),
      `at` (Unix seconds), `via`, `client`, `terminal` (a hash), `text`
      (keys hidden), `model`, `size`, `source`, `outcome` (#{Enum.join(Whittle.Stats.outcomes(), ", ")}),
      `verified`, `ms` and `why`
    * `steps`: each step of a request, by `request_id` and `n`: `kind`
      (try, orchestrator, specialist, memory, hand), `model`, `size`,
      `outcome`, `checked`, `ms` and `error`
    * `engines`: `at`, `event` (start, stop, reuse), `model`, `kind`, `port`,
      `load_ms` and `reason`
    * `trainings`: `at`, `what`, `steps`, `minutes`, `peak_gb`, `scores`
      (JSON), `kept` and `error`
    * `feedback`: `request_id`, `at`, `good` and `note`
    * `meta`: what's been done once, such as importing asked.jsonl and missed.jsonl
  """
  alias Exqlite.Sqlite3
  alias Whittle.Cleaner

  @busy 5_000
  @most_text 2_000
  @most_error 300
  # Each missed request was counted, not repeated; this many of one are kept as requests.
  @most_repeats 50

  @migrations [
    {1,
     """
     create table requests (
       id integer primary key,
       ref text not null unique,
       at integer not null,
       via text not null,
       client text,
       terminal text,
       text text not null default '',
       model text,
       size text,
       source text,
       outcome text not null,
       verified integer,
       ms integer,
       why text
     );
     create index requests_at on requests(at);
     create index requests_model on requests(model, at);
     create table steps (
       request_id integer not null references requests(id) on delete cascade,
       n integer not null,
       kind text not null,
       model text,
       size text,
       outcome text,
       checked integer,
       ms integer,
       error text,
       primary key (request_id, n)
     );
     create table engines (
       id integer primary key,
       at integer not null,
       event text not null,
       model text,
       kind text,
       port integer,
       load_ms integer,
       reason text
     );
     create index engines_at on engines(at);
     create table trainings (
       id integer primary key,
       at integer not null,
       what text not null,
       steps integer,
       minutes real,
       peak_gb real,
       scores text,
       kept integer,
       error text
     );
     create index trainings_at on trainings(at);
     create table feedback (
       id integer primary key,
       request_id integer not null references requests(id) on delete cascade,
       at integer not null,
       good integer not null,
       note text
     );
     create index feedback_request on feedback(request_id);
     create table meta (key text primary key, value text);
     """}
  ]

  def latest, do: @migrations |> List.last() |> elem(0)

  ## Writing

  @doc """
  Writes `items`, each `{kind, row}` (`:request`, `:engine` or `:training`),
  in one transaction, and drops what's older than `days`.
  """
  def write(path, items, days) do
    open(path, fn db ->
      transaction(db, fn ->
        Enum.each(items, fn {kind, row} -> insert(db, kind, row) end)
        prune(db, days)
      end)
    end)
  end

  defp insert(db, :request, r) do
    run(
      db,
      "insert into requests (ref, at, via, client, terminal, text, model, size, source, outcome, verified, ms, why) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
      [
        r[:ref] || ref(),
        r[:at] || now(),
        word(r[:via]) || "unknown",
        word(r[:client]),
        r[:terminal],
        clean(r[:text], @most_text) || "",
        word(r[:model]),
        word(r[:size]),
        word(r[:source]),
        word(r[:outcome]),
        bool(r[:verified]),
        int(r[:ms]),
        clean(r[:why], @most_error)
      ]
    )

    {:ok, id} = Sqlite3.last_insert_rowid(db)

    for {s, n} <- Enum.with_index(r[:steps] || [], 1) do
      run(
        db,
        "insert into steps (request_id, n, kind, model, size, outcome, checked, ms, error) values (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        [
          id,
          n,
          word(s[:kind]) || "try",
          word(s[:model]),
          word(s[:size]),
          word(s[:outcome]),
          bool(s[:checked]),
          int(s[:ms]),
          clean(s[:error], @most_error)
        ]
      )
    end

    id
  end

  defp insert(db, :engine, e) do
    run(db, "insert into engines (at, event, model, kind, port, load_ms, reason) values (?, ?, ?, ?, ?, ?, ?)", [
      e[:at] || now(),
      word(e[:event]),
      word(e[:model], 200),
      word(e[:kind]),
      int(e[:port]),
      int(e[:load_ms]),
      clean(e[:reason], @most_error)
    ])
  end

  defp insert(db, :training, t) do
    run(db, "insert into trainings (at, what, steps, minutes, peak_gb, scores, kept, error) values (?, ?, ?, ?, ?, ?, ?, ?)", [
      t[:at] || now(),
      word(t[:what], 100),
      int(t[:steps]),
      num(t[:minutes]),
      num(t[:peak_gb]),
      if(t[:scores] != nil, do: JSON.encode!(t[:scores])),
      bool(t[:kept]),
      clean(t[:error], @most_error)
    ])
  end

  @doc "Drops what's older than `days`, with its steps and feedback."
  def prune(db, days) do
    before = now() - days * 86_400
    for table <- ~w(requests engines trainings), do: run(db, "delete from #{table} where at < ?", [before])
    :ok
  end

  @doc "Wipes it all. What was imported isn't imported again."
  def wipe(path) do
    open(path, fn db ->
      transaction(db, fn -> for t <- ~w(feedback steps requests engines trainings), do: run(db, "delete from #{t}", []) end)
    end)

    open(path, &Sqlite3.execute(&1, "vacuum"))
  end

  @doc """
  Notes what the person said of a request: `request` is its number, its ref,
  or nil for the last from `terminal` with `whittle run` (or any, if there's none).
  """
  def feedback(path, request, good, note, terminal) do
    open(path, fn db ->
      case find(db, request, terminal) do
        nil ->
          {:error,
           if(request, do: "There's no request #{request}. See: whittle stats", else: "There's no request to say that of yet.")}

        [id, model, text] ->
          run(db, "insert into feedback (request_id, at, good, note) values (?, ?, ?, ?)", [id, now(), bool(good), note])
          {:ok, "Noted, #{if good, do: "good", else: "bad"}: ##{id} (#{model || "no small model"}) #{quoted(text)}"}
      end
    end)
  end

  defp find(db, nil, terminal) do
    from_here =
      if terminal,
        do:
          all(db, "select id, model, text from requests where via = 'run' and terminal = ? order by id desc limit 1", [terminal])

    case from_here do
      [row] -> row
      _ -> one(all(db, "select id, model, text from requests where via != 'imported' order by id desc limit 1", []))
    end
  end

  defp find(db, request, _) do
    request = request |> to_string() |> String.trim() |> String.trim_leading("#")

    # A ref is 8 hex characters, which can be all digits, so it's looked up
    # as a ref first, and as a number only when no ref is that.
    by_ref = all(db, "select id, model, text from requests where ref = ?", [String.downcase(request)])

    case {by_ref, Integer.parse(request)} do
      {[_ | _], _} -> one(by_ref)
      {[], {n, ""}} -> one(all(db, "select id, model, text from requests where id = ?", [n]))
      _ -> nil
    end
  end

  defp one([row]), do: row
  defp one(_), do: nil

  defp quoted(text), do: ~s("#{text |> String.replace(~r/\s+/, " ") |> String.slice(0, 60)}")

  ## Importing what was kept before

  # asked.jsonl (each answer checked, from `Whittle.Retro`) and missed.jsonl
  # (`Whittle.Missed`) become requests, once. The files are kept, as retro reads them.
  defp import_once(db, home) do
    if all(db, "select value from meta where key = 'imported'", []) == [] do
      transaction(db, fn ->
        if all(db, "select value from meta where key = 'imported'", []) == [] do
          asked = lines(Path.join(home, "asked.jsonl"))
          missed = lines(Path.join(home, "missed.jsonl"))
          Enum.each(asked, &insert(db, :request, from_asked(&1)))

          for m <- missed,
              row = from_missed(m),
              _ <- 1..min(max(int(m["count"]) || 1, 1), @most_repeats),
              do: insert(db, :request, row)

          run(db, "insert into meta (key, value) values ('imported', ?)", ["#{length(asked)} asked, #{length(missed)} missed"])
        end
      end)
    end
  end

  defp lines(file) do
    case File.read(file) do
      {:ok, text} -> for line <- String.split(text, "\n", trim: true), {:ok, %{} = a} <- [JSON.decode(line)], do: a
      _ -> []
    end
  end

  defp from_asked(a) do
    ok = a["ok"] == true

    %{
      at: int(a["at"]),
      via: "imported",
      text: a["request"],
      model: a["model"],
      size: a["size"],
      outcome: if(ok, do: "answered", else: "failed"),
      verified: ok,
      why: a["why"],
      steps: [
        %{
          kind: "try",
          model: a["model"],
          size: a["size"],
          outcome: if(ok, do: "passed", else: "wrong"),
          checked: ok,
          error: a["why"]
        }
      ]
    }
  end

  defp from_missed(%{"request" => text} = m) when is_binary(text) do
    at =
      case Date.from_iso8601(to_string(m["last"])) do
        {:ok, d} -> d |> DateTime.new!(~T[12:00:00]) |> DateTime.to_unix()
        _ -> now()
      end

    %{at: at, via: "imported", text: text, outcome: "missed", why: "No small model was right for it."}
  end

  defp from_missed(_), do: nil

  ## The database

  @doc """
  Opens it, made if need be, only for you, brought up to date, with anything
  from before imported, and runs `fun` with it.
  """
  def open(path, fun) do
    # One at a time in each Whittle: each waiting connection holds one of the
    # BEAM's few dirty schedulers, and enough of them would leave none for the
    # one holding the file to finish with. Other Whittles wait their turn in SQLite.
    :global.trans({{__MODULE__, path}, self()}, fn -> opened(path, fun) end, [node()])
  end

  defp opened(path, fun) do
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
      :ok = Sqlite3.set_busy_timeout(db, @busy)
      # No WAL, as memory.db: the packed binary's SQLite stays with a rollback journal, and both may open the same file.
      :ok = Sqlite3.execute(db, "pragma foreign_keys = on")
      migrate(db)
      import_once(db, dir)
      fun.(db)
    after
      Sqlite3.close(db)
    end
  end

  defp migrate(db) do
    [[now]] = all(db, "pragma user_version", [])

    if now < latest() do
      # Another Whittle may be doing the same, so it's checked again once it's ours.
      transaction(db, fn ->
        [[now]] = all(db, "pragma user_version", [])
        for {v, sql} <- @migrations, v > now, do: :ok = Sqlite3.execute(db, sql <> "\npragma user_version = #{v};")
      end)
    end
  end

  # Taken for writing at once, so two Whittles never each wait on the other.
  defp transaction(db, fun) do
    :ok = Sqlite3.execute(db, "begin immediate")

    try do
      result = fun.()
      :ok = Sqlite3.execute(db, "commit")
      result
    rescue
      e ->
        Sqlite3.execute(db, "rollback")
        reraise e, __STACKTRACE__
    end
  end

  def run(db, sql, args), do: all(db, sql, args)

  def all(db, sql, args) do
    {:ok, st} = Sqlite3.prepare(db, sql)

    try do
      :ok = Sqlite3.bind(st, args)
      {:ok, rows} = Sqlite3.fetch_all(db, st)
      rows
    after
      Sqlite3.release(db, st)
    end
  end

  ## Values

  @doc "A short random name for a request, such as `3f9a01c2`."
  def ref, do: :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)

  defp now, do: System.os_time(:second)

  defp clean(nil, _), do: nil

  defp clean(text, most) do
    text = if is_binary(text), do: text, else: inspect(text)
    text = if String.valid?(text), do: text, else: ""
    text |> String.slice(0, most) |> Cleaner.secrets() |> elem(0)
  end

  defp word(value, most \\ 60)
  defp word(nil, _), do: nil
  defp word(value, most) when is_atom(value), do: value |> Atom.to_string() |> word(most)
  defp word(value, most) when is_binary(value), do: clean(value, most)
  defp word(value, most), do: value |> to_string() |> word(most)

  defp bool(nil), do: nil
  defp bool(true), do: 1
  defp bool(false), do: 0
  defp bool(_), do: nil

  defp int(n) when is_integer(n), do: n
  defp int(n) when is_float(n), do: round(n)

  defp int(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, _} -> i
      _ -> nil
    end
  end

  defp int(_), do: nil

  defp num(n) when is_number(n), do: n * 1.0
  defp num(_), do: nil
end
