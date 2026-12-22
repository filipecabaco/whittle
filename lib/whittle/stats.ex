defmodule Whittle.Stats do
  @moduledoc """
  What Whittle did, kept on this Mac for `whittle stats` and the screens that
  read it: each request, the steps taken for it, the model servers started and
  stopped, each teaching, and what the person said of an answer.

  It's kept in whittle.db in Whittle's folder, which only you can read, apart
  from memory.db. Keys and tokens are hidden in any request kept, by
  `Whittle.Cleaner.secrets/1`. Requests are kept 90 days, unless
  `whittle stats keep DAYS` says otherwise; `whittle stats forget` wipes them,
  and `whittle stats off` stops keeping anything.

  Noting something never slows or breaks an answer: it's handed to
  `Whittle.Stats.Writer`, one process, which writes in batches, and counts
  what it couldn't write rather than saying so. Several Whittles at once
  (`run`, `acp`, `mcp`, `serve`) each write to the same file, waiting their
  turn as memory.db's do (see `Whittle.Stats.Store`).

  ## How a request is noted

  It's noted where it's decided and answered, `Whittle.Coordinator` and
  `Whittle.Orchestrator`, which each open a request with `request/4` and say
  what came of it. Whichever way it came in (`whittle run`, ACP, MCP, `/v1`)
  wraps its work in `request/4` too, so a request decided there and answered
  further on is one request, with what was decided, what answered and each
  step, not three. Within one, `saw/2` notes what only the entry knows, such
  as that it was handed to the large model.

  The first answer in a request is its answer. One that comes after, in the
  same process, such as a specialist the large model asks once it's been handed
  the request, is a request of its own.
  """
  alias Whittle.Models
  alias Whittle.Stats.{Store, Writer}

  @key {__MODULE__, :open}
  @days 90
  @outcomes ~w(answered composed handed missed failed)

  def outcomes, do: @outcomes

  ## Where, and the settings

  @doc "The file it's kept in."
  def file(home \\ Models.home()), do: Path.join(home, "whittle.db")

  defp settings_file(home), do: Path.join(home, "stats.json")

  @doc "Its settings, in `home`: whether it's `on` and how many `days` it keeps."
  def settings(home \\ Models.home()) do
    s = Models.read_json(settings_file(home), %{})
    %{on: s["on"] != false, days: days(s["days"])}
  end

  defp days(n) when is_integer(n) and n > 0, do: n
  defp days(_), do: @days

  @doc "Whether anything's kept."
  def on?(home \\ Models.home()), do: settings(home).on

  @doc "Turns keeping it on or off."
  def set(on?) do
    put("on", on?)

    {:ok,
     if(on?,
       do: "Whittle keeps what it does, on this Mac, for whittle stats. To stop: whittle stats off",
       else:
         "Whittle keeps nothing more for whittle stats. What's kept stays until whittle stats forget, or it's #{settings().days} days old."
     )}
  end

  @doc "How many days requests are kept."
  def keep(days) do
    case Integer.parse(to_string(days)) do
      {n, ""} when n in 1..3650 ->
        put("days", n)
        {:ok, "Whittle keeps what it does for #{n} days."}

      _ ->
        {:error, "Give the days, from 1 to 3650, such as: whittle stats keep 90"}
    end
  end

  defp put(key, value) do
    file = settings_file(Models.home())
    Models.write_json(file, Map.put(Models.read_json(file, %{}), key, value))
  end

  @doc "Wipes everything kept. It's kept from now on as before."
  def forget do
    flush()
    Store.wipe(file())
    {:ok, "Forgotten. Whittle's stats start again from now."}
  rescue
    e -> {:error, "Couldn't forget it: #{Exception.message(e)}"}
  end

  @doc """
  Whether a request is noted at all: not when `ctx` says `stats: false`, as
  for a step inside another, nor in a Whittle that only teaches or scores
  (`quiet/0`), nor in tests, unless they say so.
  """
  def recording?(ctx \\ []) do
    ctx[:stats] != false and Application.get_env(:whittle, :stats, true) == true and
      :persistent_term.get({__MODULE__, :quiet}, false) == false
  end

  @doc """
  Notes no requests in this Whittle from now on, as when it's only teaching
  or scoring, which asks models as a request would. Model servers and
  teachings are still noted.
  """
  def quiet, do: :persistent_term.put({__MODULE__, :quiet}, true)

  ## Who's asking

  @doc """
  Who this Whittle answers, such as the editor over ACP or the agent over MCP,
  each of which runs a Whittle of its own. `client/0` is who's asking here.
  """
  def client(name) when is_binary(name) do
    name = name |> String.replace(~r/[\p{C}]/u, "") |> String.trim() |> String.slice(0, 40)
    if name != "", do: :persistent_term.put({__MODULE__, :client}, name)
    :ok
  end

  def client(_), do: :ok

  @doc "Who's asking, in this process only, as each `/v1` request may be someone else."
  def client_here(name) when is_binary(name), do: Process.put({__MODULE__, :client}, String.slice(name, 0, 40))
  def client_here(_), do: :ok

  defp who(opts),
    do: opts[:client] || Process.get({__MODULE__, :client}) || :persistent_term.get({__MODULE__, :client}, nil)

  @doc """
  The program a `/v1` request came from, by its user agent, such as
  "opencode" for "opencode/0.4.1 ai-sdk/5".
  """
  def agent(nil), do: nil

  def agent(user_agent) when is_binary(user_agent) do
    case Regex.run(~r/\A\s*([A-Za-z][\w.-]{0,39})/, user_agent) do
      [_, name] -> String.downcase(name)
      _ -> nil
    end
  end

  # The terminal `whittle run` was run from, so `whittle good` finds its last
  # request, not another terminal's. Only a hash of it is kept.
  @terminals ~w(TERM_SESSION_ID ITERM_SESSION_ID TMUX_PANE WEZTERM_PANE KITTY_WINDOW_ID WT_SESSION)

  @doc "This terminal, as kept: a hash of what the terminal calls this window, or nil."
  def terminal do
    case Enum.find_value(@terminals, &System.get_env/1) do
      nil -> nil
      id -> :crypto.hash(:sha256, id) |> Base.encode16(case: :lower) |> binary_part(0, 16)
    end
  end

  ## Noting a request

  @doc """
  Runs `fun`, the work of answering `text`, which came in by `via` (`:run`,
  `:acp`, `:mcp`, `:v1`, `:serve`, `:local_agent`…), and notes it as one
  request once it's done, after the answer's on its way. Returns what `fun` does.

  `opts`: `:client`, who asked; `:model`, a model named, or picked before
  it's decided, with `:source` saying how (else it's `:named`); `:outcome`, given
  what `fun` returned, gives what came of it as a map (`outcome`, `model`,
  `size`, `source`, `verified`, `why`, `steps`), or nil when it can't tell;
  and `:only_seen`, to note it only if something was decided or answered,
  as for a `/v1` request that was only passed on.

  Inside another request, in the same process, that's not yet answered, it's
  part of that one; inside one that is, it's a request of its own.
  """
  def request(via, text, opts \\ [], fun) do
    open = Process.get(@key)

    cond do
      not recording?(opts) ->
        fun.()

      open != nil and open.outcome == nil ->
        result = fun.()
        seen(opts[:outcome], result)
        result

      true ->
        own(via, text, opts, open, fun)
    end
  end

  defp own(via, text, opts, outer, fun) do
    Process.put(@key, %{
      via: via,
      text: text,
      client: who(opts),
      started: System.monotonic_time(:millisecond),
      at: System.os_time(:second),
      model: opts[:model],
      size: nil,
      source: opts[:source] || if(opts[:model], do: :named),
      decided: opts[:model] != nil,
      outcome: nil,
      verified: nil,
      why: nil,
      steps: [],
      before: 0
    })

    try do
      result = fun.()
      seen(opts[:outcome], result)
      done(result, opts)
      result
    catch
      kind, reason ->
        safely(fn -> saw(:failed, why: Exception.format_banner(kind, reason)) end)
        done(nil, opts)
        :erlang.raise(kind, reason, __STACKTRACE__)
    after
      if outer, do: Process.put(@key, outer), else: Process.delete(@key)
    end
  end

  # What the caller makes of what `fun` returned: a map, `{:error, why}`, or nil.
  defp seen(nil, _), do: :ok

  defp seen(fun, result) do
    safely(fn ->
      case fun.(result) do
        %{} = m ->
          merge(m)

        {:error, why} ->
          r = Process.get(@key)
          merge(%{outcome: if(r.model, do: "failed", else: "missed"), why: if(is_binary(why), do: why)})

        _ ->
          :ok
      end
    end)
  end

  # What `fun` returned says what came of it, if nothing else has.
  defp done(result, opts) do
    safely(fn ->
      r = Process.get(@key)

      outcome =
        cond do
          opts[:only_seen] && not r.decided -> nil
          r.outcome -> r.outcome
          match?({:error, _}, result) and r.model == nil -> "missed"
          match?({:error, _}, result) -> "failed"
          r.model -> "answered"
          true -> "handed"
        end

      why = r.why || with({:error, why} when is_binary(why) <- result, do: why, else: (_ -> nil))

      if outcome do
        row =
          r
          |> Map.take([:via, :client, :text, :at, :model, :size, :source, :verified])
          |> Map.put(:steps, once(r.steps))
          |> Map.merge(%{
            outcome: outcome,
            why: why,
            ms: System.monotonic_time(:millisecond) - r.started + r.before,
            terminal: if(r.via == :run, do: terminal())
          })

        Writer.add(file(), :request, row)
      end
    end)
  end

  # What the coordinator tried is timed there, so the runs inside it aren't counted again.
  defp once(steps) do
    if Enum.any?(steps, &(&1.kind == "try")), do: Enum.reject(steps, &(&1.kind == "run")), else: steps
  end

  @doc """
  Notes, in the request open in this process, what's only known where it
  happened. `what`:

    * `:decision`, a `Whittle.Coordinator.Decision`: the first one counts
    * `:handed`, it went to the large model, and `:missed`, no small model
      takes it, each with `why:`
    * `:failed`, with `why:`
    * `:answered`, with `model:` and `verified:`

  Nothing's noted outside a request, or once it's answered.
  """
  def saw(what, info \\ [])

  def saw(:decision, %{} = d) do
    safely(fn ->
      with %{decided: false} = r <- Process.get(@key) do
        # Deciding that took a while, as when the medium model was asked, is a step: the first. When it
        # was decided before the request was noted, as for ACP, it's part of the request's time all the same.
        ms = Map.get(d, :ms)
        decide = %{kind: "decide", ms: ms, model: d.model, size: nil, outcome: nil}

        Process.put(@key, %{
          r
          | decided: true,
            steps: if(ms, do: [decide | r.steps], else: r.steps),
            before: if(ms && d.decided_at <= r.started, do: ms, else: r.before),
            model: r.model || d.model,
            size: r.size || (d.model && Map.get(d, :needs)),
            source: r.source || d.source
        })
      end
    end)
  end

  def saw(what, info) when what in [:handed, :missed, :failed, :answered] do
    safely(fn -> merge(Map.merge(Map.new(info), %{outcome: to_string(what)})) end)
  end

  # Only what isn't decided yet: the first answer in a request is its answer,
  # unless `force` says the entry knows better, as when what a small model said
  # wasn't checked, so the large model was asked after all.
  defp merge(m) do
    r = Process.get(@key)

    if r && (r.outcome == nil or m[:force] == true) do
      m = m |> Map.delete(:force) |> Map.reject(fn {_, v} -> v == nil end)
      steps = r.steps ++ List.wrap(m[:steps])

      Process.put(
        @key,
        r
        |> Map.merge(Map.take(m, [:outcome, :model, :size, :verified, :why]))
        |> Map.put(:source, r.source || m[:source])
        |> Map.put(:decided, r.decided or m[:model] != nil)
        |> Map.put(:steps, steps)
      )
    end
  end

  # What takes less than this isn't a step of its own: a rule, a server already up.
  @worth_noting 50

  @doc """
  Adds a timed step to the request open in this process, answered or not: the
  time deciding, the medium model thinking, a small model run, the large model
  loading or answering. `info` has `model` and `size`.
  """
  def step(kind, ms, info \\ []) do
    safely(fn ->
      with %{steps: steps} = r <- Process.get(@key) do
        step = Map.merge(%{kind: kind, ms: ms, model: nil, size: nil, outcome: nil}, Map.new(info))
        Process.put(@key, %{r | steps: steps ++ [step]})
      end
    end)
  end

  @doc """
  Runs `fun` and notes how long it took as a `kind` step, however it ends.
  `info`, given what `fun` returned (nil when it raised), says whose it was.
  """
  def span(kind, info, fun) do
    at = System.monotonic_time(:millisecond)
    result = make_ref()

    try do
      got = fun.()
      Process.put(result, got)
      got
    after
      ms = System.monotonic_time(:millisecond) - at
      got = Process.delete(result)
      if ms >= @worth_noting, do: step(kind, ms, info.(got))
    end
  end

  @doc """
  Runs `fun`, the large model `model` answering, and notes how long it took.
  `fun` is given what to call when the first of the answer comes: with it,
  the time to the first of it is noted apart from the rest.
  """
  def large(model, fun) do
    at = System.monotonic_time(:millisecond)
    # One more than the milliseconds to the first of it, so 0 is none yet.
    first = :atomics.new(1, [])
    mark = fn -> :atomics.compare_exchange(first, 1, 0, System.monotonic_time(:millisecond) - at + 1) end

    try do
      fun.(mark)
    after
      ms = System.monotonic_time(:millisecond) - at
      info = [model: model, size: "large"]

      case :atomics.get(first, 1) do
        0 ->
          step("large", ms, info)

        n ->
          step("large_wait", n - 1, info)
          step("large_answer", ms - (n - 1), info)
      end
    end
  end

  @doc """
  Steps for a request, from what `Whittle.Coordinator.Trail` noted: each
  model tried at a size, and each of the orchestrator's.
  """
  def steps(entries) do
    for e <- entries do
      orchestrator = e[:model] == "orchestrator"

      %{
        kind: if(orchestrator, do: "orchestrator", else: "try"),
        model: e[:model],
        size: e[:size] && to_string(e[:size]),
        outcome: e[:outcome],
        checked: e[:outcome] == :passed,
        ms: e[:ms],
        error: if(e[:outcome] in [:wrong, :error], do: e[:why])
      }
    end
  end

  defp safely(fun) do
    fun.()
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  ## Model servers and teaching

  @doc """
  Notes a model server `event`: `:start` (with `load_ms`), `:stop` (with
  `reason`) or `:reuse`, one Whittle started and another, or the same, used
  again. `info` has `model`, `kind` (mlx, llama.cpp…), `port`, `load_ms`
  and `reason`. Reuses of one server are noted once in a while, not each time.
  """
  def engine(event, info) when event in [:start, :stop, :reuse] do
    safely(fn ->
      if Application.get_env(:whittle, :stats, true) == true do
        row = info |> Map.new() |> Map.take([:model, :kind, :port, :load_ms, :reason]) |> Map.put(:event, to_string(event))
        Writer.add(file(), :engine, Map.put(row, :at, System.os_time(:second)))
      end
    end)
  end

  @doc """
  Notes a teaching, once it's done: `what` it taught ("decider", "tiny NAME",
  "orchestrator" or "retro NAME"), and in `info`, its `steps`, `minutes`,
  `peak_gb` (as the worker said), `scores` (anything JSON) and whether it was
  `kept`, or the `error` it stopped with.
  """
  def training(what, info) do
    safely(fn ->
      if Application.get_env(:whittle, :stats, true) == true do
        row = info |> Map.new() |> Map.take([:steps, :minutes, :peak_gb, :scores, :kept, :error]) |> Map.put(:what, what)
        Writer.add(file(), :training, Map.put(row, :at, System.os_time(:second)))
      end
    end)
  end

  @doc "Runs `fun`, a teaching, and gives how many minutes it took with what it returned."
  def timed(fun) do
    at = System.monotonic_time(:millisecond)
    result = fun.()
    {Float.round((System.monotonic_time(:millisecond) - at) / 60_000, 1), result}
  end

  ## Feedback

  @doc """
  What the person said of an answer: `good`, and a `note`. `request` is its
  number, as `whittle stats` shows it, its ref (as an app is given), or nil
  for the last one asked from this terminal with `whittle run` (or, with
  `last: :here`, the last this Whittle noted, as for ACP). The same, as JSON
  an app or editor sends:

      {"request": 42, "good": true, "note": "right time zone"}

  Returns `{:ok, said}` or `{:error, why}`.
  """
  def feedback(request, good, note \\ nil, opts \\ []) do
    note = note && note |> String.trim() |> String.slice(0, 500)
    note = if note in [nil, ""], do: nil, else: elem(Whittle.Cleaner.secrets(note), 0)

    cond do
      not on?() ->
        {:error, "Whittle keeps nothing for whittle stats now. To start again: whittle stats on"}

      not is_boolean(good) ->
        {:error, "Say whether it was good, as true or false."}

      true ->
        flush()
        last = if opts[:last] == :here, do: Writer.last()
        Store.feedback(file(), request || last, good, note, terminal())
    end
  rescue
    e -> {:error, "Couldn't note it: #{Exception.message(e)}"}
  end

  @doc "The same, from what an app sent as JSON (see `feedback/4`)."
  def feedback_json(%{} = said, opts \\ []) do
    request = said["request"] || said["id"]

    good =
      case said["good"] do
        g when is_boolean(g) -> g
        _ -> if is_boolean(said["bad"]), do: not said["bad"], else: nil
      end

    feedback(request, good, if(is_binary(said["note"]), do: said["note"]), opts)
  end

  ## Writing

  @doc "Waits, up to `wait` ms, for what's been noted to be written. As a Whittle stops, so nothing's lost."
  def flush(wait \\ 5_000), do: Writer.flush(wait)

  @doc "How many things this Whittle couldn't write, as the file was busy or broken."
  def dropped, do: Writer.dropped()
end
