defmodule Whittle.Reads.Train do
  @moduledoc """
  `whittle train NAME`: teaches a model's reader an adapter for its tiny base,
  and switches it on only if it passes on the model's tests.json.

   1. What it's taught from is made, and written by the large model, once, and
      kept beside its adapters (see `Whittle.Reads.Data`). tests.json is held out.
   2. It's scored before: the rules alone, and with the reader as it is.
   3. The worker teaches it (`tune` in worker.py), as LoRA on the top layers,
      only on the answer, with the prompt as it's asked. Ctrl+C stops it, and
      what was half taught is never used.
   4. It's scored again with the adapter. It's on if it gets at least as many
      right as the rules alone, and nothing it read was let through wrongly.
  """
  alias Whittle.{Models, Reads, Worker}
  alias Whittle.Decider.Generate
  alias Whittle.Reads.{Adapter, Data, Score}

  # A step of 4 took about 10 ms a token on an M5 Pro: 2.3 s for timezone's prompt, 3.6 s for schedule's.
  @seconds_per_token 0.0105
  @most_minutes 30

  @doc """
  Teaches `kit`'s reader, with `tests` held out. `opts`: `:say` for progress,
  `:write` to write its rows again, and, for tests, `:writer` (as
  `Generate.with_writer/1`), `:tune` (as the worker's tune, given the fields and
  a function for each event) and `:read` (as `Reads.ask/3`).
  """
  def run(kit, tests, opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    read = opts[:read] || (&Reads.ask/3)

    with :ok <- trainable(kit, tests),
         {:ok, rows} <- rows(kit, tests, opts, say),
         :ok <- in_time(kit, rows) do
      say.("Scoring it on #{length(tests)} tests before it's taught…")
      before = Score.run(kit, tests, &read.(&1, &2, adapter: false))

      say.("Teaching it on #{length(rows["train"])} rows, checking on #{length(rows["valid"])}…")
      scratch = Adapter.scratch(kit)

      with {:ok, taught} <- tune(kit, rows, scratch, opts, say) do
        folder = Adapter.keep(kit, scratch)

        meta = %{
          "key" => Adapter.key(kit),
          "date" => Date.to_iso8601(Date.utc_today()),
          "rows" => rows["counts"],
          "taught" => taught,
          "on" => false
        }

        Adapter.save_meta(folder, meta)
        gate(kit, tests, folder, meta, before, read, say)
      end
      |> tap(&noted(kit, &1))
    end
  end

  @doc """
  Scores the adapter it was taught again, as when Whittle's checks change, and
  switches it on or off by that, without teaching it again.
  """
  def rescore(kit, tests, opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    read = opts[:read] || (&Reads.ask/3)

    with :ok <- trainable(kit, tests),
         folder when is_binary(folder) <-
           Adapter.trained(kit) || {:error, "#{kit["name"]} hasn't been taught here. Try: whittle train #{kit["name"]}"} do
      say.("Scoring it on #{length(tests)} tests as it was before it was taught…")
      before = Score.run(kit, tests, &read.(&1, &2, adapter: false))
      gate(kit, tests, folder, Adapter.meta_at(folder), before, read, say)
    end
  end

  defp gate(kit, tests, folder, meta, before, read, say) do
    say.("Scoring it on the tests with what it was taught…")
    # This one, not whichever is in use: a shared one may be.
    after_ = Score.run(kit, tests, &read.(&1, &2, adapter: folder))
    on = Score.passes?(after_)
    score = %{"tests" => after_["tests"], "rules" => before["rules"], "before" => before["with"], "after" => after_["with"]}
    Adapter.save_meta(folder, Map.merge(meta, %{"score" => score, "on" => on}))

    {:ok,
     %{
       score: score,
       on: on,
       folder: folder,
       shared: if(shared = Adapter.shared(kit), do: %{used: Adapter.of(kit) == shared, score: Adapter.meta_at(shared)["score"]}),
       megabytes: Adapter.megabytes(folder),
       taught: meta["taught"] || %{},
       rows: after_["rows"]
     }}
  end

  # For `whittle stats`: each teaching, kept (switched on) or not, or why it stopped.
  defp noted(kit, {:ok, %{taught: t, score: score, on: on}}) do
    Whittle.Stats.training("tiny #{kit["name"]}",
      steps: t["steps"],
      minutes: t["seconds"] && Float.round(t["seconds"] / 60, 1),
      peak_gb: t["peak_gb"],
      scores: score,
      kept: on
    )
  end

  defp noted(kit, {:error, why}), do: Whittle.Stats.training("tiny #{kit["name"]}", kept: false, error: why)
  defp noted(_, _), do: :ok

  defp trainable(kit, tests) do
    cond do
      Reads.drafted(kit) == nil -> {:error, "#{kit["name"]} doesn't read requests, so there's nothing to train."}
      Score.part(kit) == nil -> {:error, "Only a model for Whittle's clock, jobs, curl or calc reads requests."}
      tests == [] -> {:error, "#{kit["name"]} has no tests.json to score it on, so it isn't trained."}
      true -> :ok
    end
  end

  ## What it's taught from

  defp data_file(kit), do: Path.join([Adapter.root(), ".data", "#{kit["name"]}-#{Adapter.key(kit)}.json"])

  defp rows(kit, tests, opts, say) do
    file = data_file(kit)

    case if(opts[:write], do: %{}, else: Models.read_json(file, %{})) do
      %{"train" => [_ | _]} = rows ->
        say.("Using the #{length(rows["train"])} rows written before. To write them again: --write")
        {:ok, rows}

      _ ->
        say.("Making what it's taught from…")
        writer = opts[:writer] || (&Generate.with_writer/1)

        rows =
          writer.(fn ask, who ->
            if who,
              do: say.("#{String.capitalize(who)} writes some, and reads them again."),
              else: say.("No large model, so only what's made here.")

            Data.build(kit, tests, ask, say)
          end)

        case rows do
          %{"train" => [_ | _]} ->
            Models.write_json(file, rows, private: true)
            c = rows["counts"]

            say.(
              "#{c["kept"]} kept: #{c["own"]} of its own, of #{c["made"]} made and #{c["written"]} written, #{c["near_tests"]} too like a test dropped."
            )

            {:ok, rows}

          {:error, why} ->
            {:error, why}

          _ ->
            {:error, "Nothing to teach it from."}
        end
    end
  end

  defp in_time(kit, rows) do
    reads = Reads.drafted(kit)
    # About four letters a token, and the chat's own.
    letters = Enum.sum(Enum.map(rows["train"], &String.length(&1["input"] <> &1["answer"]))) / max(1, length(rows["train"]))
    tokens = (String.length(reads.instructions) + letters) / 4 + 60
    minutes = steps(rows) * tokens * @seconds_per_token / 60

    if minutes > @most_minutes,
      do:
        {:error,
         "Teaching #{kit["name"]} would take about #{round(minutes)} minutes, more than #{@most_minutes}, so it wasn't started."},
      else: :ok
  end

  # About three times through, up to 400 steps of 4.
  defp steps(rows), do: rows["train"] |> length() |> Kernel.*(3) |> div(4) |> min(400) |> max(50)

  ## Teaching

  @doc "What the worker's sent: each row with the prompt it's asked with, either of the two ways, at random."
  def fields(kit, rows, out) do
    reads = Reads.drafted(kit)
    base = Models.base(kit)
    ways = Reads.prompts(base, reads, out)
    :rand.seed(:exsss, {3, 5, 7})

    as_asked = fn row ->
      way = Enum.random(ways)
      %{instructions: way.instructions, examples: way.examples, input: row["input"], answer: row["answer"]}
    end

    %{
      model: base,
      out: out,
      train: Enum.map(rows["train"], as_asked),
      valid: Enum.map(rows["valid"], as_asked),
      iters: steps(rows)
    }
  end

  defp tune(kit, rows, out, opts, say) do
    fields = fields(kit, rows, out)

    on_event = fn
      %{"event" => "step", "step" => s, "total" => t, "loss" => l} = e ->
        say.("  step #{s} of #{t}, loss #{l}, #{round(e["seconds"] || 0)} s")

      %{"event" => "valid", "loss" => l} when is_number(l) ->
        say.("  checked: loss #{l}")

      _ ->
        :ok
    end

    tune = opts[:tune] || fn fields, on_event -> Worker.with(&Worker.call(&1, "tune", fields, on_event)) end

    case tune.(fields, on_event) do
      {:ok, reply} ->
        {:ok, Map.take(reply, ["valid_loss", "best_step", "seconds", "peak_gb"]) |> Map.put("steps", fields.iters)}

      {:error, why} ->
        File.rm_rf(out)
        {:error, "Teaching it stopped: #{why}"}
    end
  end

  @doc "How it did, for people."
  def said(name, %{score: s, on: on, megabytes: mb, taught: t} = result) do
    said(name, s, on, mb, t) <> shared_said(result[:shared], on)
  end

  defp shared_said(nil, _), do: ""

  defp shared_said(%{used: true, score: %{"after" => a, "tests" => n}}, on),
    do:
      "\nThe shared adapter, which got #{a["right"]} of #{n} right, stays in use, as #{if on, do: "this one scored lower", else: "this one didn't pass"}. This one is kept."

  defp shared_said(%{used: false}, _), do: "\nIt did at least as well as the shared adapter, so it's used instead of that one."
  defp shared_said(_, _), do: ""

  defp said(name, s, on, mb, t) do
    n = s["tests"]

    """
    #{name}, on #{n} tests:
      the rules alone          #{s["rules"]["right"]} right
      with it, before          #{s["before"]["right"]} right, #{s["before"]["through"]} wrong let through
      with it, taught          #{s["after"]["right"]} right, #{s["after"]["through"]} wrong let through
    Taught in #{round(t["seconds"] || 0)} s, #{t["steps"]} steps; its adapter is #{mb} MB.
    """ <>
      if(on,
        do: "It's on: Whittle asks it, with its adapter, when the rules can't tell.",
        else: "It's kept off, as it #{why_off(s["after"], s["rules"])}. The adapter is kept."
      )
  end

  defp why_off(after_, rules) do
    cond do
      after_["through"] > 0 -> "let #{after_["through"]} wrong through"
      after_["right"] < rules["right"] -> "got fewer right than the rules alone"
      true -> "didn't pass"
    end
  end
end
