defmodule Whittle.SQLite do
  @moduledoc """
  Whittle's SQLite files (memory.db, stats.db, refs.db): each opened for one
  job and closed after, made only for you, and brought up to date first.

  No WAL: the packed binary's SQLite stays with a rollback journal, and
  `whittle mcp`, `whittle serve` and `whittle acp` may open the same file at
  once, so writes are short and taken with `begin immediate`.
  """
  alias Exqlite.Sqlite3

  @busy 5_000

  @doc """
  Opens `path`, made if need be, brings it up to `migrations` (`[{version, sql}]`),
  runs `ready` with it once, if given, and then `fun`.
  """
  def open(path, migrations, fun, ready \\ nil) do
    # One at a time in each Whittle: each waiting connection holds one of the
    # BEAM's few dirty schedulers, and enough of them would leave none for the
    # one holding the file to finish with. Other Whittles wait their turn in SQLite.
    :global.trans({{__MODULE__, path}, self()}, fn -> opened(path, migrations, fun, ready) end, [node()])
  end

  defp opened(path, migrations, fun, ready) do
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
      :ok = Sqlite3.execute(db, "pragma foreign_keys = on")
      migrate(db, migrations)
      if ready, do: ready.(db)
      fun.(db)
    after
      Sqlite3.close(db)
    end
  end

  defp migrate(db, migrations) do
    [[now]] = all(db, "pragma user_version", [])
    latest = migrations |> List.last() |> elem(0)

    if now < latest do
      # Another Whittle may be doing the same, so it's checked again once it's ours.
      transaction(db, fn ->
        [[now]] = all(db, "pragma user_version", [])
        for {v, sql} <- migrations, v > now, do: :ok = Sqlite3.execute(db, sql <> "\npragma user_version = #{v};")
      end)
    end
  end

  @doc "Runs `fun` taken for writing at once, so two Whittles never each wait on the other."
  def transaction(db, fun) do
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

  @doc "Every row `sql` gives, with `args` bound."
  def all(db, sql, args \\ []) do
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
