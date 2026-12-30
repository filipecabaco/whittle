defmodule Whittle.TUI.Data do
  @moduledoc """
  What `whittle tui` shows, put in shape. The functions that read from this
  Mac (`installed/0`, `retro/0`, `settings/0`, `evals/0`) are kept apart from those that
  only shape what they're given, which are tested without any of it.
  """
  import Whittle.Said, only: [pad2: 1, plural: 2]

  alias Whittle.{ACP, Decide, Missed, Models, Projects, Teacher}
  alias Whittle.Large.Effort
  alias Whittle.Reads.Adapter

  ## Memory

  @doc "Each effort and how many memories are tagged with it, the busiest first."
  def efforts(memories) do
    memories |> Enum.flat_map(& &1.efforts) |> Enum.frequencies() |> Enum.sort_by(fn {name, n} -> {-n, name} end)
  end

  @doc "A memory in full, with the one it follows on from and those that follow it."
  def memory_lines(m, all) do
    about =
      [m.kind, Enum.join(m.efforts, ", "), String.slice(m.updated, 0, 10), m.source]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" · ")

    before = for o <- all, o.id == m.link, do: "Follows on from #{o.id}: #{first_line(o.text)}"
    later = for o <- Enum.reverse(all), o.link == m.id, do: "Followed by #{o.id}: #{first_line(o.text)}"
    links = before ++ later

    String.split(m.text, "\n") ++ ["", about] ++ if(links == [], do: [], else: ["" | links])
  end

  @doc "A text's first line."
  def first_line(text), do: text |> String.split("\n", parts: 2) |> hd()

  ## Jobs

  @doc """
  The jobs that are set, each with its `"runs"`, the latest first, then those
  that are gone and still have some, with `"gone"`.
  """
  def jobs do
    runs = Enum.group_by(Whittle.Jobs.Runs.all(), & &1["job"])
    here = for job <- Whittle.Jobs.list(), do: Map.put(job, "runs", runs[job["id"]] || [])

    gone =
      for {id, [latest | _] = all} <- Map.drop(runs, Enum.map(here, & &1["id"])),
          do: %{"id" => id, "kind" => latest["kind"], "what" => latest["what"], "gone" => true, "runs" => all, "latest" => latest}

    here ++ Enum.sort_by(gone, & &1["latest"]["at"], :desc)
  end

  @doc "A job in full: what it does, all its latest run said, and how those before it went."
  def job_lines(job) do
    does = if job["gone"], do: [job["what"], "It's done, or was cancelled."], else: String.split(job["does"], "\n")
    paused = if job["paused"], do: ["It's paused."], else: []

    case job["runs"] do
      [] ->
        does ++ paused ++ ["", "It hasn't run yet."]

      [run | before] ->
        earlier = for r <- before, do: "#{when_ran(r)}  #{how(r)}  #{r["id"]}"

        does ++
          paused ++
          ["" | tl(run_lines(run))] ++
          if(earlier == [], do: [], else: ["", "Before that, each to read with whittle jobs show ID:" | earlier])
    end
  end

  @doc "A run in full: what it was, when, how it went, all it said, and what it was refused."
  def run_lines(run) do
    refused = for r <- run["refused"] || [], line <- ["  " <> r["what"], "    " <> r["why"]], do: line

    [run["what"], "#{when_ran(run)}, #{how(run)}", ""] ++
      String.split(run["said"] || "It's still running.", "\n") ++
      if(refused == [], do: [], else: ["", "Refused, as a job only looks:" | refused])
  end

  @doc "How a run went, in a few words."
  def how(%{"state" => "running"}), do: "running"

  def how(run) do
    refused = length(run["refused"] || [])
    how = if run["state"] == "done", do: "done", else: "failed"
    took = if (run["ms"] || 0) >= 1000, do: " in #{div(run["ms"], 1000)} s", else: ""
    how <> took <> if(refused > 0, do: ", #{refused} refused", else: "")
  end

  @doc "When a run was, by this Mac's clock."
  def when_ran(run) do
    {:ok, at, _} = DateTime.from_iso8601(run["at"])

    at
    |> DateTime.to_unix()
    |> :calendar.system_time_to_local_time(:second)
    |> NaiveDateTime.from_erl!()
    |> Calendar.strftime("%a %-d %b %H:%M")
  end

  @doc "The start of what a job does, for where there's little room."
  def short(what), do: if(String.length(what) > 50, do: String.slice(what, 0, 49) <> "…", else: what)

  ## Models

  @doc "A row for each model added here, or being built."
  def installed do
    for m <- Models.all() ++ Models.drafts() do
      draft = m["draft"] == true

      %{
        name: m["name"],
        about: m["about"] || "",
        kind: m["kind"] || if(draft, do: "draft", else: "text"),
        needs: if(draft, do: nil, else: Decide.of(m["name"]).needs),
        score: score(m["score"], Whittle.Shell.Score.last(m["name"])),
        adapter: adapter(Map.has_key?(m, "reads"), Adapter.of(m), Adapter.trained(m)),
        state: if(draft, do: :building, else: :added)
      }
    end
  end

  @doc """
  How a model scored, short: on Whittle's tests (its `"score"`), and when it
  was last tested here. Nil if it hasn't been.
  """
  def score([passed, of], _) when is_integer(passed) and is_integer(of), do: "#{passed} of #{of}"
  def score(_, %{"rows" => rows, "passed" => passed}) when is_list(rows), do: "#{passed} of #{length(rows)} here"
  def score(_, _), do: nil

  @doc """
  The adapter its reader uses: the one taught here, a shared one, none yet,
  or nil for a model with no reader to teach.
  """
  def adapter(false, _, _), do: nil
  def adapter(true, nil, _), do: "none"
  def adapter(true, used, used), do: "taught here"
  def adapter(true, _, _), do: "shared"

  @doc """
  Every model to show: those here, then those in the index that aren't, with
  `filter` `:all`, `:added` (here, or being built) or `:shared` (only those
  not added). `index` is `{:ok, list}` once it's read.
  """
  def models(installed, index, filter \\ :all) do
    here = MapSet.new(installed, & &1.name)
    listed = with {:ok, list} <- index, do: list, else: (_ -> [])
    names = MapSet.new(listed, & &1["name"])

    shared =
      for e <- listed, not MapSet.member?(here, e["name"]) do
        %{
          name: e["name"],
          about: e["about"] || "",
          kind: e["kind"] || "",
          needs: nil,
          score: nil,
          adapter: if(is_map(e["adapter"]), do: "shared"),
          state: :shared,
          newer: not Whittle.Index.readable?(e)
        }
      end

    added = for row <- installed, do: Map.merge(%{newer: false}, Map.put(row, :listed, MapSet.member?(names, row.name)))
    order = %{added: 0, building: 1, shared: 2}

    (added ++ shared)
    |> Enum.filter(&(filter == :all or filter == :added == (&1.state != :shared)))
    |> Enum.sort_by(&{order[&1.state], &1.name})
  end

  @doc "What a model needs to run, for someone to read."
  def needs(nil), do: ""
  def needs("none"), do: "no model"
  def needs(size), do: size

  @doc "How many are added, and how many more are shared, for the top line."
  def counts(rows) do
    added = Enum.count(rows, &(&1.state == :added))
    shared = Enum.count(rows, &(&1.state == :shared))
    {added, shared}
  end

  ## Retro

  @doc """
  The requests no model took, each with the model Whittle would pick for it
  now (see `Whittle.Missed.suggester/1`), and the models whose answers failed
  their checks lately, from the stats, each saying whether the large model may
  suggest better words for it (`tunable`) and whether it has (`tuned`).
  `large` says whether there's a large model to ask.
  """
  def retro do
    missed = Missed.load()
    suggest = if missed != [], do: Missed.suggester(), else: fn _ -> nil end

    failed =
      try do
        for f <- Whittle.Stats.Query.retro(suggest: fn _ -> nil end), f.failed > 0 do
          kind = with {:ok, m} <- Models.find(f.model), do: m["kind"], else: (_ -> nil)
          Map.merge(f, %{tunable: kind in ["text", "writer"], tuned: Whittle.Retro.changed?(f.model)})
        end
      rescue
        _ -> []
      end

    missed |> shape(suggest, failed) |> Map.put(:large, Whittle.Teacher.engine() != nil)
  end

  @doc """
  Missed requests in groups, one for each model that might take them (nil for
  the large model), the biggest first and those for the large model last, and
  the models that failed. `suggest` gives a request's model, or `{model,
  source}` as `Whittle.Missed.suggester/1` does, or nil. A group's `source` is
  how most of its requests were suggested.
  """
  def shape(missed, suggest, failed) do
    groups =
      missed
      |> Enum.map(fn m ->
        {model, source} = safely(suggest, m["request"])
        %{id: m["id"], request: m["request"], count: m["count"] || 1, model: model, source: source}
      end)
      |> Enum.group_by(& &1.model)
      |> Enum.map(fn {model, items} ->
        source = items |> Enum.frequencies_by(& &1.source) |> Enum.max_by(&elem(&1, 1)) |> elem(0)
        %{model: model, source: source, items: Enum.sort_by(items, &{-&1.count, &1.id})}
      end)
      |> Enum.sort_by(&{&1.model == nil, -Enum.sum_by(&1.items, fn i -> i.count end), &1.model})

    keep = [:model, :failed, :examples, :tunable, :tuned]
    %{groups: groups, failed: Enum.map(failed, &Map.merge(%{tunable: false, tuned: false}, Map.take(&1, keep)))}
  end

  defp safely(suggest, text) do
    case suggest.(text) do
      {name, source} when is_binary(name) and name != "none" -> {name, source}
      name when is_binary(name) and name != "none" -> {name, nil}
      _ -> {nil, nil}
    end
  rescue
    _ -> {nil, nil}
  end

  @doc """
  What can be picked on the retro screen, in order: each group of missed
  requests, then the requests in it, then each model that failed.
  """
  def retro_items(%{groups: groups, failed: failed}),
    do:
      for(g <- groups, item <- [{:group, g} | Enum.map(g.items, &{:missed, &1})], do: item) ++
        for(f <- failed, do: {:failed, f})

  def retro_items(_), do: []

  @doc "How a group's model was suggested, for someone to read."
  def why(source) when source in [:rule, :learned], do: "its words match"
  def why(:draft), do: "it's being built for these"
  def why(nil), do: "a guess from what they're like"
  def why(_), do: "it's like what that's for"

  ## Settings

  @idle [10, 30, 60, 120, 240]
  @keep [7, 30, 90, 180, 365]

  @doc "A row for each setting, as `settings/1` has it, from `Whittle.Settings.all/0`."
  def settings, do: settings(Whittle.Settings.all())

  @doc """
  A row for each setting in `all`, as `Whittle.Settings.all/0` gives them, in
  order: those switched on and off (`kind: :toggle`, with `on`), those picked
  from a few choices, or typed (`kind: :choose`, with `options`, each `{label,
  value}`, a value of `{:url, label}` asking for an address, and `current`), and
  those only changed in a terminal (`kind: :fixed`). Each says what it is now
  (`value`), what it does (`about`) and the command that changes it. `typed`
  says what digits typed in the chooser are, for a number.
  """
  def settings(all) do
    large = all.large.models |> Map.keys() |> Enum.sort()
    searxng = all.websearch["searxng"]

    [
      %{
        key: :orchestrator,
        name: "orchestrator",
        kind: :toggle,
        on: all.orchestrator.on,
        value: Whittle.Settings.orchestrator(all.orchestrator),
        about:
          "When Whittle isn't sure which small model a request is for, the medium model asks the specialists that fit, then answers, or hands the large model what they found.",
        command: "whittle orchestrator on, or off",
        teach: true
      },
      %{
        key: :serve_specialists,
        name: "specialists",
        kind: :toggle,
        on: all.serve_specialists,
        value: on_off(all.serve_specialists),
        about:
          "Short requests to whittle serve's /v1 that a small model is sure of are answered by it, once checked; the rest go to the large model.",
        command: "whittle serve specialists on, or off"
      },
      %{
        key: :stats,
        name: "stats",
        kind: :toggle,
        on: all.stats.on,
        value: on_off(all.stats.on),
        about:
          "Whittle notes each request it answers or hands on, and which model took it, only on this Mac, for Stats and Retro.",
        command: "whittle stats on, or off"
      },
      %{
        key: :auto,
        name: "auto",
        kind: :toggle,
        on: all.auto,
        value: on_off(all.auto),
        about:
          "Commands and changes go ahead without asking. It still asks before what could lose something: deleting, writing over a file, dropping data, sudo, reading keys, publishing. What a script does isn't read.",
        command: "whittle auto on, or off"
      },
      %{
        key: :stats_keep,
        name: "stats kept",
        kind: :choose,
        current: "#{all.stats.keep_days}",
        value: plural(all.stats.keep_days, "day"),
        about: "How long what Whittle notes is kept, before it's dropped.",
        command: "whittle stats keep DAYS",
        options: Enum.map(@keep, &{plural(&1, "day"), "#{&1}"}),
        typed: "days, from 1 to 3650"
      },
      %{
        key: :engine_idle,
        name: "engine idle",
        kind: :choose,
        current: "#{all.engine_idle_minutes}",
        value: plural(all.engine_idle_minutes, "minute"),
        about:
          "A model server Whittle starts stops after this many unused minutes, which frees its memory. It starts again when it's next needed.",
        command: "whittle engine idle MINUTES",
        options: Enum.map(@idle, &{plural(&1, "minute"), "#{&1}"}),
        typed: "minutes, from 1 to 1440"
      },
      if large == [] do
        %{
          key: :large_default,
          name: "large",
          kind: :fixed,
          value: "none yet",
          about:
            "The large models take what no small one does, write practice examples and build new ones. Adding one downloads it, so it's done in a terminal.",
          command: "whittle large add NAME KIND MODEL"
        }
      else
        %{
          key: :large_default,
          name: "large default",
          kind: :choose,
          current: all.large.default,
          value: all.large.default || "none",
          about:
            "The large model used unless another is picked: it takes what no small one does, writes practice examples and builds new ones. Adding one is done in a terminal.",
          command: "whittle large default NAME, or large add NAME KIND MODEL",
          options: Enum.map(large, &{&1, &1})
        }
      end,
      large_effort(all.large),
      %{
        key: :websearch,
        name: "websearch",
        kind: :choose,
        current: if(searxng, do: :url, else: :parallel),
        value: searxng || "Parallel",
        about:
          "Where the agent searches the web: Parallel, which is free, needs no account and may learn from searches, or a SearXNG of your own. A key for it is given in a terminal.",
        command: "whittle websearch URL [--key-from FILE], or parallel",
        options: [
          {"Parallel", :parallel},
          {"Your SearXNG, at an address…", {:url, "its address, such as https://searx.example"}}
        ]
      },
      %{
        key: :engine,
        name: "engine",
        kind: :fixed,
        value: Enum.map_join(["tiny", "medium"], ". ", &"#{&1}: #{Whittle.Settings.engine(all.engine[&1])}"),
        about:
          "What runs the tiny and medium models: MLX, llama.cpp, splash or a server you run. Another may download a model, so it's changed in a terminal.",
        command: "whittle engine SIZE KIND [MODEL]"
      },
      %{
        key: :folders,
        name: "folders",
        kind: :fixed,
        value: if(all.folders == [], do: "none yet", else: Enum.join(all.folders, ", ")),
        about: "Where your Git repositories are, for the models that work in them.",
        command: "whittle folders FOLDER"
      }
    ]
    |> Enum.reject(&is_nil/1)
    # With no large model, its row is only changed in a terminal, so it goes with those.
    |> Enum.sort_by(&%{toggle: 0, choose: 1, fixed: 2}[&1.kind])
  end

  # How much the default large model thinks first, when it answers you or an agent. None without one.
  defp large_effort(%{default: name} = large) when is_binary(name) do
    e = (large[:models] || %{})[name] || %{}
    default = Whittle.Large.Effort.default(Map.delete(e, "effort"))
    set = Whittle.Large.Effort.set(e)

    %{
      key: :large_effort,
      name: "large effort",
      kind: :choose,
      current: set || "default",
      value: if(set, do: set, else: "#{default}, its default"),
      about:
        "How much #{name} thinks first when it answers you or an agent: more is slower, and better at long code and agent work. The orchestrator may choose when it's left at default. Whittle's own work asks for the least.",
      command: "whittle large effort #{name} LEVEL",
      options: [{"its default (#{default})", "default"} | Enum.map(Whittle.Large.Effort.scale(), &{&1, &1})]
    }
  end

  defp large_effort(_), do: nil

  defp on_off(true), do: "on"
  defp on_off(_), do: "off"

  ## Evals

  @doc """
  The latest numbers of each large model evaluated on this Mac at each effort,
  a row each, the newest first (see `Whittle.Eval.Store.latest_each/0`), as
  `Whittle.Eval.Report.detailed/1` sums them up, with `now` true on the row
  at the effort the model answers at now (`Whittle.Large.Effort.default/1`),
  for those of `large`, as `Whittle.Teacher.all/0` gives them. Only read:
  with no evals.db, none.
  """
  def evals(large \\ Whittle.Teacher.all()) do
    for run <- Whittle.Eval.Store.latest_each() do
      engine = large[run.model]
      now = engine != nil and Effort.same?(engine, run.opts["effort"], Effort.default(engine))
      run |> Whittle.Eval.Report.detailed() |> Map.put(:now, now)
    end
  end

  @doc "What tells an Evals row from another: its model and effort, nil for one that wasn't kept."
  def eval_key(run), do: {run.model, run.opts["effort"]}

  @doc "A row's effort, as it's shown: such as \"low\", or \"effort not kept\" for a run from before it was."
  def effort(run), do: run.opts["effort"] || "effort not kept"

  @doc "A row's name: its model and effort, such as \"glimmer · low\"."
  def eval_name(run), do: "#{run.model} · #{effort(run)}"

  @doc "The runs a row's numbers come from, such as \"run 12\" or \"runs 12, 9\"."
  def eval_runs(%{runs: [_, _ | _] = ids}), do: "runs " <> Enum.join(ids, ", ")
  def eval_runs(run), do: "run #{run.id}"

  @doc """
  The two rows the Evals screen sets side by side, from `evals`, newest first:
  the two `marked` (as `eval_key/1` gives them), one marked and the newest
  other, or else the newest two. One, or none, if that's all there is.
  """
  def pair(evals, marked) do
    chosen = Enum.filter(evals, &(eval_key(&1) in marked))
    others = Enum.reject(evals, &(eval_key(&1) in marked))
    Enum.take(chosen ++ others, 2)
  end

  @doc """
  What a pair is called: \"glimmer · low beside qwen · medium\", or, for one
  model at two efforts, \"glimmer, two efforts: low beside xhigh\".
  """
  def pair_title([%{model: m} = a, %{model: m} = b]), do: "#{m}, two efforts: #{effort(a)} beside #{effort(b)}"
  def pair_title(pair), do: Enum.map_join(pair, " beside ", &eval_name/1)

  ## Sessions

  @doc """
  What of a session starts folded: every request but the last, and each
  agent's own calls, as `session_rows/2` has their keys.
  """
  def folded(%{requests: requests}) do
    earlier = for r <- Enum.drop(requests, -1), do: {:request, r.id}
    agents = for r <- requests, %{kind: "agent", n: n} <- r.rows, do: {:step, r.id, n}
    MapSet.new(earlier ++ agents)
  end

  @doc """
  A session's rows as they're shown, those in `folded` without what they hold:
  each `%{key, what, folds, folded, request, step}`, `what` being `:request`,
  `:step`, or `:hint`, whose `says` is what stands out.
  """
  def session_rows(%{requests: requests}, folded) do
    Enum.flat_map(requests, fn r ->
      key = {:request, r.id}
      shut = key in folded
      head = %{key: key, what: :request, folds: r.rows != [], folded: shut and r.rows != [], request: r}
      if shut, do: [head], else: [head | steps(r, folded)] ++ hints(r)
    end)
  end

  defp steps(r, folded) do
    shut = for {:step, id, n} <- folded, id == r.id, into: MapSet.new(), do: n

    {rows, _} =
      Enum.flat_map_reduce(r.rows, MapSet.new(), fn s, hidden ->
        holds = s.calls + s.tools > 0
        hidden = if s.n in shut or s.parent in hidden, do: MapSet.put(hidden, s.n), else: hidden
        row = %{key: {:step, r.id, s.n}, what: :step, folds: holds, folded: holds and s.n in shut, request: r, step: s}
        {if(s.parent in hidden, do: [], else: [row]), hidden}
      end)

    rows
  end

  defp hints(r),
    do: for(h <- r.hints, do: %{key: {:hint, r.id, h.what}, what: :hint, folds: false, folded: false, request: r, says: h.says})

  ## Projects

  @doc """
  Every project, by name, each with how many `"chats"` are in it, the `"memories"` it
  has, the latest first, how many (`"remembered"`), and those of its folders that are `"missing"`.
  """
  def projects do
    with {:ok, projects} <- Projects.all() do
      chats = Enum.frequencies_by(ACP.Sessions.list(nil), &get_in(&1, [:_meta, :whittle, :project]))

      for p <- projects do
        memories = with({:ok, found} <- Projects.memories(p), do: found, else: (_ -> []))

        Map.merge(p, %{
          "chats" => chats[p["id"]] || 0,
          "memories" => memories,
          "remembered" => length(memories),
          "missing" => Enum.reject(p["folders"], &Projects.there?/1)
        })
      end
    end
  end

  @doc "A project in full: its brief, its folders, and what's remembered of it."
  def project_lines(p) do
    brief = if p["brief"] == "", do: ["It has no brief yet."], else: String.split(p["brief"], "\n")
    gone = &if(&1 in p["missing"], do: ", which isn't there any more", else: "")
    folders = if p["folders"] == [], do: ["No folder"], else: Enum.map(p["folders"], &("Folder: " <> home(&1) <> gone.(&1)))

    remembered =
      case p["memories"] do
        [] -> ["Nothing is remembered of it yet."]
        all -> ["Remembered, the newest first:" | for(m <- all, do: "#{String.slice(m.updated, 0, 10)}  #{first_line(m.text)}")]
      end

    brief ++ [""] ++ folders ++ [""] ++ remembered
  end

  @doc "A path, with ~ for the home folder."
  def home(path), do: String.replace(path, ~r/\A#{Regex.escape(System.user_home!())}(?=\/|\z)/, "~")

  ## Chats

  @doc """
  What the Chat screen starts from, in the folder `here`: the chats kept, the
  latest first, the projects, the large models to pick from and how much they can think, and
  whether there are small ones.
  """
  def chats(here) do
    kept =
      for s <- ACP.Sessions.list(nil),
          do: %{id: s.sessionId, title: s.title, cwd: s.cwd, at: s.updatedAt, project: get_in(s, [:_meta, :whittle, :project])}

    %{
      here: here,
      kept: kept,
      projects: Projects.list(),
      large: Teacher.all() |> Map.keys() |> Enum.sort(),
      default: Teacher.default(),
      efforts: Effort.scale(),
      small: Models.all() != []
    }
  end

  ## Words and numbers

  @doc "How long, for someone to read."
  def time(nil), do: "-"
  def time(ms) when ms < 1000, do: "#{ms} ms"
  def time(ms) when ms < 60_000, do: "#{:erlang.float_to_binary(ms / 1000, decimals: 1)} s"
  def time(ms), do: "#{div(ms, 60_000)} min"

  @doc "A share, as a percentage."
  def pct(nil), do: "-"
  def pct(r), do: "#{round(r * 100)}%"

  @doc "The hour and minute something happened, on this Mac's clock, and the second with `seconds: true`."
  def clock(at, opts \\ [])

  def clock(at, opts) when is_integer(at) do
    {{_, _, _}, {h, m, sec}} =
      :calendar.universal_time_to_local_time(:calendar.gregorian_seconds_to_datetime(at + 62_167_219_200))

    "#{pad2(h)}:#{pad2(m)}" <> if(opts[:seconds], do: ":#{pad2(sec)}", else: "")
  end

  def clock(_, _), do: "--:--"
end
