defmodule Whittle.Eval.Store do
  @moduledoc """
  evals.db, in Whittle's folder, made only for you (see `Whittle.SQLite`): each
  run of `whittle eval`, and how each case came out.

    * `runs`: `model` (the large model's name), `engine` (JSON: what runs it),
      `device` (JSON: chip, memory, macOS), `whittle` (its version), `opts`
      (JSON: suites, `checks`, which say what version of each it was, as
      `Whittle.Eval.Suite.checks/1` gives them, repeat, temperature), `started` and `finished` (Unix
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

  @doc """
  What changes whenever a run starts or finishes, or a result is kept, read
  without the results themselves, to tell whether runs read before are still
  the latest.
  """
  def stamp do
    open(&SQLite.all(&1, "select (select max(id) from runs), (select count(finished) from runs), (select max(id) from results)"))
  end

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
  The latest numbers of each large model at each effort it was evaluated at,
  the newest first, a run each. A run from before the effort was kept is an
  effort of its own. Each suite comes from the newest finished run of that
  model and effort that has it, so a run of one suite doesn't hide the
  others: the run is the newest of those, with the results of each suite from
  its own, `opts`' `suites` all of them, and `runs`, the ids they came from,
  newest first, and `from`, each suite's run id. With no evals.db yet, none,
  and it isn't made.
  """
  def latest_each do
    if File.exists?(file()) do
      open(fn db ->
        sql = """
        select runs.model, json_extract(runs.opts, '$.effort'), results.suite, max(runs.id)
        from runs join results on results.run = runs.id
        where runs.finished is not null
        group by 1, 2, 3
        """

        db
        |> SQLite.all(sql)
        |> Enum.group_by(fn [model, effort, _, _] -> {model, effort} end, fn [_, _, suite, id] -> {suite, id} end)
        |> Enum.map(fn {_, from} -> merged(db, Map.new(from)) end)
        |> Enum.sort_by(& &1.id, :desc)
      end)
    else
      []
    end
  end

  # One run of the newest of those `from` (suite to run id), with each suite's results from its run.
  defp merged(db, from) do
    ids = from |> Map.values() |> Enum.uniq() |> Enum.sort(:desc)
    runs = for id <- ids, [row] <- [SQLite.all(db, "#{@select} where id = ?1", [id])], do: run(row)
    [newest | _] = runs
    # The suites in the order each run has them, the newest run's first.
    suites = runs |> Enum.flat_map(&(&1.opts["suites"] || [])) |> Enum.concat(Map.keys(from) |> Enum.sort()) |> Enum.uniq()
    suites = Enum.filter(suites, &is_map_key(from, &1))

    results =
      Enum.flat_map(suites, fn suite ->
        sql =
          "select suite, name, attempt, pass, metrics, detail, with_skill from results where run = ?1 and suite = ?2 order by id"

        SQLite.all(db, sql, [from[suite], suite]) |> Enum.map(&result/1)
      end)

    skill = Enum.find_value(runs, & &1.opts["skill"])

    # What version each suite was is as its own run kept it.
    checks =
      for suite <- suites, r <- runs, r.id == from[suite], kept = get_in(r.opts, ["checks", suite]), into: %{}, do: {suite, kept}

    opts =
      newest.opts
      |> Map.merge(%{"suites" => suites, "checks" => checks})
      |> then(&if(skill, do: Map.put(&1, "skill", skill), else: &1))

    %{newest | opts: opts} |> Map.merge(%{results: results, runs: ids, from: from})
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

    for row <- SQLite.all(db, sql, [id]), do: result(row)
  end

  defp result([suite, name, attempt, pass, metrics, detail, skill]) do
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

  defp open(fun), do: SQLite.open(file(), @migrations, fun)
end
