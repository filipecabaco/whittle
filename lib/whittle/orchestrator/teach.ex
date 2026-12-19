defmodule Whittle.Orchestrator.Teach do
  @moduledoc """
  `whittle orchestrator teach`: teaches the medium model an adapter for the
  orchestrator, and keeps it only if it does better.

   1. What it's taught from is made by `Whittle.Orchestrator.Data`, asking each
      specialist as the orchestrator would, and kept in `data/` until the
      specialists change, or `--write`.
   2. The worker teaches it (`tune_chat` in worker.py): LoRA on the top layers,
      on what the model says only, into `new/`, for at most 90 minutes. One
      conversation at a time, with a batch's gradients added up, so it holds
      little memory: slower, the same updates.
      `new/` is only ever loaded to be scored, so Ctrl+C, or a stop, leaves
      nothing that's used; it's cleared the next time.
   3. It's scored three ways, as `whittle orchestrator score` scores: today's
      decider, the medium model untaught, and taught. It's kept, in
      `adapter/`, only if taught it's right at least as often as the decider
      on routing and more often on compound; the medium model's server is
      stopped then, so it's loaded with it next time. With `apply`, the
      orchestrator's turned on too. One that isn't kept is put aside in
      `kept/`, to be scored again (`rescore/1`).

  It's out of date once the specialists change, as the decider is: a model
  added or removed, or taught more by `whittle retro` (see `fingerprint/1`).
  """
  alias Whittle.{Coordinator, Models, Orchestrator, Preflight, Runner, Setup, Teacher, Worker}
  alias Whittle.Decider.Generate
  alias Whittle.Large.{Choice, Effort, EffortPick}
  alias Whittle.Orchestrator.{Data, Score, Server, Tools}

  @most_minutes 90
  # Planned to end well before it's cut short.
  @planned_minutes 70
  @batch 4
  # Guesses, until it's been timed on a Mac: the shared prompt is worked out
  # once a step without learning, and what follows is learnt through, a token at a time.
  @prompt_seconds_per_token 0.0007
  @said_seconds_per_token 0.005

  def dir, do: Path.join(Models.home(), "orchestrator")
  defp data_dir, do: Path.join(dir(), "data")
  defp new_dir, do: Path.join(dir(), "new")
  defp kept_dir, do: Path.join(dir(), "kept")
  defp last_file, do: Path.join(dir(), "last.json")
  defp meta(folder), do: Models.read_json(Path.join(folder, "whittle.json"), %{})

  ## Whether it's out of date

  @doc """
  A fingerprint of what the orchestrator is offered: each specialist's tool as
  it's shown, the system prompt, and the requests each model is taught from.
  Teaching is out of date once it differs from the one it was taught with.
  """
  def fingerprint, do: Models.remember(:orchestrator_fingerprint, stamp(), fn -> fingerprint(Tools.specialists()) end)

  def fingerprint(specialists) do
    own =
      for %{model: model} <- specialists do
        m = with({:ok, m} <- Models.find(model), do: m, else: (_ -> %{}))
        [model, m["examples"] || [], get_in(m, ["route", "examples"]) || [], Models.requests(model)]
      end

    [Tools.system(), Tools.tools(specialists), Enum.sort(own)]
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  # What the fingerprint of the installed specialists is worked out from, cheaply,
  # so it's only worked out again once that changes: a model added, removed,
  # agreed to or taught more. Each model folder's files as they are at the top
  # (model.json and requests.txt by what's in them, the rest by size and time),
  # what was agreed to, and what retro taught.
  defp stamp do
    home = Models.home()
    models = Path.join(home, "models")

    {home, File.read(Path.join(home, "added.json")), entries(Path.join(home, "tuned"), :all),
     for(name <- ls(models), do: {name, entries(Path.join(models, name), ~w(model.json requests.txt))})}
  end

  defp entries(dir, read) do
    for name <- ls(dir), {:ok, s} <- [File.stat(Path.join(dir, name), time: :posix)] do
      read? = s.type == :regular and (read == :all or name in read)
      {name, s.type, s.size, s.mtime, if(read?, do: File.read(Path.join(dir, name)))}
    end
  end

  defp ls(dir), do: with({:ok, names} <- File.ls(dir), do: Enum.sort(names), else: (_ -> []))

  @doc "What the adapter in use was taught on and scored, or nil."
  def taught, do: if(dir = in_use(), do: meta(dir) |> nil_if_empty())

  @doc """
  Where the orchestrator's shared adapter is kept, as `whittle add`, `setup`
  and `update` download it (see `Whittle.Shared`), apart from one taught here.
  """
  def shared_dir, do: Path.join(dir(), "shared")

  @doc """
  The adapter the medium model is loaded with, or nil: the one taught here,
  unless the shared one fits these specialists and the one taught here is out
  of date or scored lower than it did.
  """
  def in_use do
    local = if whole?(Server.adapter()), do: Server.adapter()

    case {local, local && shared()} do
      {nil, _} ->
        shared()

      {local, nil} ->
        local

      {local, shared} ->
        mine = meta(local)

        if mine["fingerprint"] == fingerprint() and
             Whittle.Shared.at_least?(mine["scores"], meta(shared)["scores"], :orchestrator),
           do: local,
           else: shared
    end
  end

  # The shared one, if it's whole and fits the medium model and these specialists.
  defp shared do
    dir = shared_dir()
    m = meta(dir)

    if whole?(dir) and m["shared"] == true and m["base"] == Models.base(%{"size" => "medium"}) and
         m["fingerprint"] == fingerprint(),
       do: dir
  end

  # A shared one that's here and doesn't fit these specialists, so isn't used.
  defp shared_unfit do
    m = meta(shared_dir())
    if whole?(shared_dir()) and m["shared"] == true and shared() == nil, do: m
  end

  @doc "The last teaching or scoring, kept or not, or nil."
  def last, do: Models.read_json(last_file(), %{}) |> nil_if_empty()

  defp nil_if_empty(map), do: if(map == %{}, do: nil, else: map)

  @doc "Whether it was taught, or tried, on other specialists than there are now."
  def out_of_date? do
    case taught() || last() || shared_unfit() do
      nil -> false
      record -> record["fingerprint"] != fingerprint()
    end
  end

  @doc "What to say once the specialists have changed, or nil: call it after a model's added, removed or taught more."
  def changed, do: if(out_of_date?(), do: "The orchestrator's adapter is out of date: whittle orchestrator teach")

  @doc "Where its adapter stands, for `whittle check`: `{ok, detail, next}`."
  def state do
    taught = taught()
    last = last()
    unfit = taught == nil && shared_unfit()
    shared? = whole?(shared_dir()) and meta(shared_dir())["shared"] == true

    cond do
      taught && out_of_date?() ->
        {false, "taught #{taught["date"]}, but out of date: the specialists changed since", "whittle orchestrator teach"}

      taught && taught["shared"] ->
        {true, "shared, trained #{taught["date"]} for these specialists: #{scored(taught["scores"])}#{lower()}", nil}

      taught && shared? ->
        {true,
         "taught here #{taught["date"]}: #{scored(taught["scores"])}; used instead of the shared one, which scored no better",
         nil}

      taught ->
        {true, "taught #{taught["date"]}", nil}

      unfit ->
        {false,
         "the shared one is for the starter set's specialists (#{Enum.join(unfit["specialists"] || [], ", ")}), not the ones here, so it isn't used",
         "whittle orchestrator teach"}

      last && last["passed"] == false && out_of_date?() ->
        {false, "the last one taught didn't do better, and the specialists changed since", "whittle orchestrator teach"}

      last && last["passed"] == false ->
        {true, "the one taught #{last["date"]} didn't do better than today's decider, so it isn't used", nil}

      true ->
        {true, "untaught", nil}
    end
  end

  defp scored(%{"routing" => %{"trained" => r}, "compound" => %{"trained" => c}}),
    do: "#{r["right"]} of #{r["of"]} routed right, #{c["right"]} of #{c["of"]} compound"

  defp scored(_), do: "not scored"

  # One taught here that isn't used, as the shared one scored better.
  defp lower do
    if whole?(Server.adapter()), do: "; the one taught here scored lower, or is out of date, so it isn't used", else: ""
  end

  ## Teaching

  @doc """
  Teaches it, and keeps it if it does better. `opts`: `:say`, `:apply`, and
  `:write` to make what it's taught from again; and, for tests, `:specialists`,
  `:build` (given `:say`, gives what `Data.build/1` does), `:ready`, `:tune`
  (given the fields and a function for each event, as `Worker.call/4`),
  `:stop` (in place of stopping the medium model's server), and `:decide`,
  `:routing`, `:compound` and `:run` (given an adapter folder, or nil,
  gives a way to run the orchestrator with it), as `Score` takes them.
  """
  def run(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    specialists = Keyword.get_lazy(opts, :specialists, &Tools.specialists/0)

    with :ok <- (specialists != [] && :ok) || {:error, "There are no specialists to teach it to ask. Add some: whittle setup"},
         :ok <- (opts[:ready] || (&ready/0)).(),
         {:ok, data} <- data(specialists, opts, say),
         {:ok, fields} <- fields(data, new_dir()) do
      new = new_dir()
      File.rm_rf!(new)
      # It's loaded with the old one, and the memory is wanted for teaching.
      (opts[:stop] || (&Server.stop/0)).()

      say.(
        "Teaching it on #{data["counts"]["train"]} conversations, checking on #{data["counts"]["valid"]}: #{fields.iters} steps, about #{fields.minutes} minutes, #{@most_minutes} at most…"
      )

      case tune(fields, opts, say) do
        {:ok, taught} ->
          meta = %{
            "date" => Date.to_iso8601(Date.utc_today()),
            "fingerprint" => data["fingerprint"],
            "rows" => data["counts"],
            "taught" => taught
          }

          Models.write_json(Path.join(new, "whittle.json"), meta)
          tap(gate(new, meta, opts, say), fn _ -> noted(last()) end)

        {:error, why} ->
          File.rm_rf(new)
          Whittle.Stats.training("orchestrator", kept: false, error: why)
          {:error, "Teaching it stopped: #{why}. Nothing changed."}
      end
    end
  end

  @doc """
  Scores the adapter taught here again, without teaching it: the one in use,
  or else the one put aside. It's kept or put aside by that, as after teaching.
  Takes the options `run/1` does for scoring.
  """
  def rescore(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    from = Enum.find([Server.adapter(), kept_dir()], &whole?/1)

    with :ok <- (from && :ok) || {:error, "There's no adapter taught here to score. Run: whittle orchestrator teach"},
         :ok <- (opts[:ready] || (&ready/0)).() do
      meta = meta(from)

      if meta["fingerprint"] != fingerprint(),
        do: say.("The specialists changed since it was taught, so it may score lower than it would taught again.")

      gate(from, meta, opts, say)
    end
  end

  defp whole?(dir),
    do: File.regular?(Path.join(dir, "adapter_config.json")) and File.regular?(Path.join(dir, "adapters.safetensors"))

  defp ready do
    cond do
      not Setup.downloaded?("medium") ->
        {:error, "The medium model isn't downloaded. Run: whittle setup medium"}

      true ->
        case Enum.reject(Preflight.checks(), & &1.ok) do
          [] -> :ok
          failed -> {:error, Preflight.not_started(failed)}
        end
    end
  end

  ## What it's taught from

  # Made once for these specialists, and kept, as asking each one takes a while.
  # Made again too once the large models to choose between, or which is right for what, change,
  # or whether it may say how much the large model thinks first, or how much the evals say it should
  # (`Whittle.Large.EffortPick`), as a new eval run may.
  defp data(specialists, opts, say) do
    fingerprint = fingerprint(specialists)
    large = Keyword.get_lazy(opts, :large, fn -> Choice.offered() end)
    choices = Data.choices(large)
    effort = Keyword.get_lazy(opts, :effort, fn -> Effort.offered?(large) end)
    labels = Keyword.get_lazy(opts, :labels, fn -> EffortPick.labels(large) end)
    # Only what's taught with counts: without an effort offered, which large model, already in choices.
    taught = if effort, do: labels
    built = Models.read_json(Path.join(data_dir(), "built.json"), %{})
    files = for f <- ["train.jsonl", "valid.jsonl"], do: Path.join(data_dir(), f)

    if !opts[:write] and built["fingerprint"] == fingerprint and (built["large"] || %{}) == choices and
         (built["effort"] || false) == effort and built["labels"] == taught and Enum.all?(files, &File.regular?/1) do
      say.("Using what it was taught from before, made #{built["date"]}. To make it again: --write")
      {:ok, Map.merge(built, %{"train" => hd(files), "valid" => List.last(files)})}
    else
      say.("Making what it's taught from…")
      if effort, do: say.("How much the large model thinks first, as taught: " <> EffortPick.source(labels) <> ".")
      build = opts[:build] || (&build(specialists, Keyword.merge(&1, large: large, effort: effort, labels: labels)))

      case build.(say: say) do
        {:ok, %{rows: [_ | _] = rows, counts: counts}} ->
          {valid, train} = Enum.split_with(rows, & &1.valid)

          for {file, rows} <- Enum.zip(files, [train, valid]),
              do: Models.write(file, Enum.map(rows, &[JSON.encode!(&1.row), "\n"]), private: true)

          counts = Map.merge(counts, %{"train" => length(train), "valid" => length(valid)})

          built = %{
            "fingerprint" => fingerprint,
            "date" => Date.to_iso8601(Date.utc_today()),
            "counts" => counts,
            "large" => choices,
            "effort" => effort,
            "labels" => taught
          }

          Models.write_json(Path.join(data_dir(), "built.json"), built)

          say.(
            "Made #{counts["single"]} single, #{counts["compound"]} compound, #{counts["mixed"]} asking different specialists at once and #{counts["none"]} for the large model alone#{if (counts["large"] || 0) > 0, do: " (and #{counts["large"]} that say which large model, or how much it thinks first)"}; #{counts["composed"] || 0} end at the calls, as Whittle puts the answers together itself, #{counts["answered"]} with the medium model's answer, and the rest handed on."
          )

          {:ok, Map.merge(built, %{"train" => hd(files), "valid" => List.last(files)})}

        {:ok, _} ->
          {:error, "There was nothing to teach it from."}

        error ->
          error
      end
    end
  end

  # The large model writes other wordings, if there's one ready. Without it, only what's made here.
  defp build(specialists, opts) do
    ask = if Teacher.default() && Teacher.ready() == :ok, do: &Generate.large/3

    Data.build(
      specialists: specialists,
      large: opts[:large],
      effort: opts[:effort],
      labels: opts[:labels],
      ask: ask,
      say: opts[:say],
      decide: fn r -> Coordinator.decide(r, entry: :run, sort: &Runner.sort/1) end
    )
  end

  ## Teaching it

  @doc """
  What the worker's sent, and about how many minutes it takes: about twice
  through, at most 400 steps of #{@batch}, and fewer if that would take more
  than #{@planned_minutes} minutes. An error if even 50 would take more than #{@most_minutes}.
  """
  def fields(data, out) do
    {prompt, said} = tokens(data["train"])
    step = @prompt_seconds_per_token * prompt + @said_seconds_per_token * said
    n = data["counts"]["train"]
    iters = (2 * n / @batch) |> ceil() |> min(400) |> min(floor(@planned_minutes * 60 / step)) |> max(50)
    minutes = ceil(iters * step / 60)

    if minutes > @most_minutes do
      {:error, "Teaching it would take about #{minutes} minutes, more than #{@most_minutes}, so it wasn't started."}
    else
      {:ok,
       %{
         model: Models.base(%{"size" => "medium"}),
         train: data["train"],
         valid: data["valid"],
         out: out,
         iters: iters,
         batch_size: @batch,
         most_seconds: @most_minutes * 60,
         minutes: minutes
       }}
    end
  end

  # About four letters a token: the prompt every row shares, and the longest of what follows it.
  defp tokens(file) do
    rows = file |> File.stream!() |> Enum.map(&JSON.decode!/1)

    shared =
      case rows do
        [%{"messages" => [system | _], "tools" => tools} | _] -> String.length(system["content"] <> JSON.encode!(tools)) + 1500
        _ -> 0
      end

    longest = rows |> Enum.map(&String.length(JSON.encode!(tl(&1["messages"])))) |> Enum.max(fn -> 0 end)
    {div(shared, 4), div(longest, 4)}
  end

  defp tune(fields, opts, say) do
    on_event = fn
      %{"event" => "rows", "train" => t, "shared" => s} ->
        say.("  #{t} conversations, each starting with the same #{s} tokens, worked out once a step")

      %{"event" => "step", "step" => s, "total" => t, "loss" => l, "seconds" => secs} = e when rem(s, 10) == 0 or s == t ->
        left = round((t - s) * secs / s / 60)
        memory = if e["peak_gb"], do: ", at most #{e["peak_gb"]} GB", else: ""
        say.("  step #{s} of #{t}, loss #{l}, #{round(secs / 60)} min so far, about #{left} to go#{memory}")

      %{"event" => "valid", "loss" => l} when is_number(l) ->
        say.("  checked: loss #{l}")

      _ ->
        :ok
    end

    tune = opts[:tune] || fn fields, on_event -> Worker.with(&Worker.call(&1, "tune_chat", fields, on_event)) end

    case tune.(Map.delete(fields, :minutes), on_event) do
      {:ok, reply} ->
        if reply["cut"], do: say.("It ran out of time, so it's scored with the best it learnt by then.")
        {:ok, Map.take(reply, ["valid_loss", "best_step", "steps", "seconds", "peak_gb", "cut"])}

      {:error, why} ->
        {:error, why}
    end
  end

  ## Scoring it

  defp gate(from, meta, opts, say) do
    stop = opts[:stop] || (&Server.stop/0)
    decide = opts[:decide] || fn r -> Coordinator.decide(r, entry: :run, sort: &Runner.sort/1) end
    routing = Keyword.get_lazy(opts, :routing, &Score.routing/0)
    compound = Keyword.get_lazy(opts, :compound, &Score.compound/0)
    run = opts[:run] || (&orchestrate/1)

    say.(
      "Scoring it on #{length(routing)} routing requests and #{length(compound)} compound ones: today's decider, the medium model untaught, and taught…"
    )

    sets = Score.decided(routing, compound, decide)

    # One server at a time, each loaded afresh with its own adapter.
    paths =
      for {name, adapter} <- [{"untrained", nil}, {"trained", from}] do
        stop.()
        say.("  the medium model, #{name}…")
        {name, Score.tried(sets, run.(adapter))}
      end

    stop.()
    scores = Score.scores(sets, paths)
    passed = Score.better?(scores, "trained")
    record = Map.merge(meta, %{"scored" => Date.to_iso8601(Date.utc_today()), "scores" => scores, "passed" => passed})
    Models.write_json(Path.join(from, "whittle.json"), record)
    Models.write_json(last_file(), record)
    {:ok, settle(from, record, opts) |> then(&(said(record) <> "\n" <> &1))}
  end

  # For `whittle stats`: what the worker said of teaching it, and how it scored.
  defp noted(%{"taught" => t} = record) do
    Whittle.Stats.training("orchestrator",
      steps: t["steps"],
      minutes: t["seconds"] && Float.round(t["seconds"] / 60, 1),
      peak_gb: t["peak_gb"],
      scores: record["scores"],
      kept: record["passed"] == true
    )
  end

  defp noted(_), do: :ok

  defp orchestrate(adapter),
    do: &Orchestrator.run(&1, entry: :run, chat: fn m, t, w -> Server.chat(m, t, w, adapter: adapter) end)

  # Kept, put aside, or left as it was.
  defp settle(from, %{"passed" => true}, opts) do
    adapter = Server.adapter()

    if from != adapter do
      File.rm_rf!(adapter)
      File.mkdir_p!(Path.dirname(adapter))
      File.rename!(from, adapter)
    end

    File.rm_rf(kept_dir())

    cond do
      in_use() == shared_dir() ->
        "It did better than the decider, so it's kept, but the shared adapter scored higher, so the medium model is still loaded with that one."

      opts[:apply] ->
        Orchestrator.set(true)
        "It did better, so it's kept, and the orchestrator is on. whittle orchestrator off stops it."

      true ->
        "It did better, so it's kept, and the medium model is loaded with it from now on. To use it: whittle orchestrator on"
    end
  end

  defp settle(from, _, _) do
    in_use = from == Server.adapter()
    keep(from)

    if in_use,
      do:
        "It didn't do better, so it's put aside, and the medium model is asked #{if shared(), do: "with the shared adapter", else: "untaught"}. To score it again: whittle orchestrator teach --score",
      else: "It didn't do better, so it isn't used; it's put aside. To score it again: whittle orchestrator teach --score"
  end

  defp keep(from) do
    if from != kept_dir() do
      File.rm_rf!(kept_dir())
      File.rename!(from, kept_dir())
    end
  end

  @doc "Its scores, for people."
  def said(record) do
    t = record["taught"] || %{}

    taught =
      if t["steps"],
        do: [
          "Taught #{record["date"]} in #{round((t["seconds"] || 0) / 60)} minutes, #{t["steps"]} steps, on #{get_in(record, ["rows", "train"])} conversations."
        ],
        else: []

    Enum.join(taught ++ Score.lines(record["scores"], ["decider", "untrained", "trained"]), "\n")
  end
end
