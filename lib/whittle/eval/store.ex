defmodule Whittle.Eval.Store do
  @moduledoc """
  evals.db, in Whittle's folder, made only for you (see `Whittle.SQLite`): each
  run of `whittle eval`, and how each case came out.

    * `runs`: `model` (the large model's name), `engine` (JSON: what runs it),
      `device` (JSON: chip, memory, macOS), `whittle` (its version), `opts`
      (JSON: suites, repeat, temperature), `started` and `finished` (Unix
      seconds; no `finished` if it was stopped)
    * `results`: each attempt at a case, by `run`: `suite`, `name`, `attempt`,
      `pass`, `metrics` (JSON), `detail`, what went wrong, short, with keys
      hidden (`Whittle.Cleaner.secrets/1`), and `with_skill`, 1 if the run's
      skill (`opts`' `skill`) was added to what it was asked
  """
  alias Whittle.{Cleaner, Models, SQLite}

  @most_detail 300

  @migrations [
    {1,
     """
     create table runs (
       id integer primary key,
       model text not null,
       engine text not null,
       device text not null,
       whittle text not null,
       opts text not null,
       started integer not null,
       finished integer
     );
     create index runs_model on runs(model, started);
     create table results (
       id integer primary key,
       run integer not null references runs(id) on delete cascade,
       suite text not null,
       name text not null,
       attempt integer not null,
       pass integer not null,
       metrics text not null default '{}',
       detail text
     );
     create index results_run on results(run);
     """},
    {2, "alter table results add column with_skill integer not null default 0;"}
  ]

  @select "select id, model, engine, device, whittle, opts, started, finished from runs"

  def file, do: Path.join(Models.home(), "evals.db")

  @doc "Notes a run that's starting. Its id."
  def start(model, engine, device, opts) do
    open(fn db ->
      SQLite.all(db, "insert into runs (model, engine, device, whittle, opts, started) values (?1, ?2, ?3, ?4, ?5, ?6)", [
        model,
        JSON.encode!(engine),
        JSON.encode!(device),
        to_string(Application.spec(:whittle, :vsn)),
        JSON.encode!(opts),
        System.os_time(:second)
      ])

      [[id]] = SQLite.all(db, "select last_insert_rowid()")
      id
    end)
  end

  @doc """
  Notes how an attempt at a case came out: `result` has `suite`, `name`,
  `attempt`, `pass`, `metrics` and `detail`, and `with_skill`, true if the
  run's skill was added.
  """
  def result(run, r) do
    detail = if r[:detail], do: r.detail |> Cleaner.secrets() |> elem(0) |> String.slice(0, @most_detail)

    open(fn db ->
      SQLite.all(
        db,
        "insert into results (run, suite, name, attempt, pass, metrics, detail, with_skill) values (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        [
          run,
          r.suite,
          r.name,
          r.attempt,
          if(r.pass, do: 1, else: 0),
          JSON.encode!(r[:metrics] || %{}),
          detail,
          if(r[:with_skill], do: 1, else: 0)
        ]
      )
    end)

    :ok
  end

  @doc "Notes that a run is over."
  def finish(run), do: open(&SQLite.all(&1, "update runs set finished = ?2 where id = ?1", [run, System.os_time(:second)]))

  @doc "The latest runs, newest first, with their results."
  def runs(most \\ 20) do
    open(fn db -> for row <- SQLite.all(db, "#{@select} order by id desc limit ?1", [most]), do: with_results(db, run(row)) end)
  end

  @doc "A run, with its results, by id. Nil if there's none."
  def get(id) do
    open(fn db ->
      case SQLite.all(db, "#{@select} where id = ?1", [id]) do
        [row] -> with_results(db, run(row))
        [] -> nil
      end
    end)
  end

  @doc "The latest finished run of the large model called `model`, with its results. Nil if there's none."
  def latest(model) do
    open(fn db ->
      case SQLite.all(db, "#{@select} where model = ?1 and finished is not null order by id desc limit 1", [model]) do
        [row] -> with_results(db, run(row))
        [] -> nil
      end
    end)
  end

  @doc """
  The latest finished run of each large model that has one, with its results,
  the newest first. With no evals.db yet, none, and it isn't made.
  """
  def latest_each do
    if File.exists?(file()) do
      open(fn db ->
        sql = "#{@select} where id in (select max(id) from runs where finished is not null group by model) order by id desc"
        for row <- SQLite.all(db, sql), do: with_results(db, run(row))
      end)
    else
      []
    end
  end

  defp run([id, model, engine, device, whittle, opts, started, finished]) do
    %{
      id: id,
      model: model,
      engine: JSON.decode!(engine),
      device: JSON.decode!(device),
      whittle: whittle,
      opts: JSON.decode!(opts),
      started: started,
      finished: finished
    }
  end

  defp with_results(db, run), do: Map.put(run, :results, results(db, run.id))

  defp results(db, id) do
    sql = "select suite, name, attempt, pass, metrics, detail, with_skill from results where run = ?1 order by id"

    for [suite, name, attempt, pass, metrics, detail, skill] <- SQLite.all(db, sql, [id]) do
      %{
        suite: suite,
        name: name,
        attempt: attempt,
        pass: pass == 1,
        metrics: JSON.decode!(metrics),
        detail: detail,
        with_skill: skill == 1
      }
    end
  end

  defp open(fun), do: SQLite.open(file(), @migrations, fun)
end
