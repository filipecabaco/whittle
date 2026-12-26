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
  the request, is a request of its own, noted as asked `within` it.

  ## Sessions, and steps within steps

  A request is part of a session when the entry says which (`session_here/1`),
  as ACP does. Steps are a tree: `inside/3` runs a tool or an agent as a step,
  and what's timed in it is part of that step. An agent in a process of its own
  is given a `branch/0`, runs `within/2` it, and what it did is put back with
  `join/1`. Nothing waits on another, so a tree is all there is to draw.
  """
  alias Whittle.Models
  alias Whittle.Stats.{Store, Writer}

  @key {__MODULE__, :open}
  @days 90
  @outcomes ~w(answered composed handed missed failed)

  @doc """
  What can come of a request Whittle decided. One sent straight to a large model
  is `large`: it's part of its session, and isn't counted with these, as there
  was nothing to decide.
  """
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

  @doc "The session what's asked in this process is part of, as the app or agent calls it."
  def session_here(id) when is_binary(id) and id != "", do: Process.put({__MODULE__, :session}, String.slice(id, 0, 100))
  # One connection may ask for several, so the last one's is let go.
  def session_here(_), do: Process.delete({__MODULE__, :session})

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
  and `:only_seen`, for a `/v1` request that may only be passed on: if nothing
  was decided or answered, it's noted as `large`, if a large model was asked.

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
      ref: Store.ref(),
      within: outer && outer.ref,
      session: Process.get({__MODULE__, :session}),
      inside: nil,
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
          opts[:only_seen] && not r.decided -> if(Enum.any?(r.steps, &(&1.size == "large")), do: "large")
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
          |> Map.take([:ref, :within, :session, :via, :client, :text, :at, :model, :size, :source, :verified])
          |> Map.put(:steps, r.steps |> once() |> placed(r.started - r.before))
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

  # Each in the order it started, when that's known of them all, numbered as they're kept,
  # with where it started from the request's start, and the number of the step it's part of.
  defp placed(steps, started) do
    # None starts before its request did.
    steps = for s <- steps, do: if(is_integer(s[:at]), do: %{s | at: max(s.at, started)}, else: s)
    steps = if Enum.all?(steps, &is_integer(&1[:at])), do: Enum.sort_by(steps, &{&1.at, &1[:id] || 0}), else: steps
    n = for {%{id: id}, n} <- Enum.with_index(steps, 1), into: %{}, do: {id, n}

    for s <- steps do
      Map.merge(s, %{parent: n[s[:parent]], start_ms: if(is_integer(s[:at]), do: s.at - started)})
    end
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
    * `:large`, it was sent straight to a large model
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
        decide = %{id: id(), kind: "decide", ms: ms, at: ms && d.decided_at - ms, model: d.model, size: nil, outcome: nil}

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

  def saw(what, info) when what in [:handed, :missed, :failed, :answered, :large] do
    safely(fn -> merge(Map.merge(Map.new(info), %{outcome: to_string(what)})) end)
  end

  # Only what isn't decided yet: the first answer in a request is its answer,
  # unless `force` says the entry knows better, as when what a small model said
  # wasn't checked, so the large model was asked after all.
  defp merge(m) do
    r = Process.get(@key)

    if r && (r.outcome == nil or m[:force] == true) do
      m = m |> Map.delete(:force) |> Map.reject(fn {_, v} -> v == nil end)
      steps = r.steps ++ Enum.map(List.wrap(m[:steps]), &Map.merge(%{id: id(), parent: r.inside}, &1))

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
  loading or answering. `info` has `model` and `size`, and may have `tool`,
  `effort`, `tokens_in`, `tokens_out`, `tokens_cached`, and `at`, when it
  started (monotonic, in ms), if it didn't end just now.
  """
  def step(kind, ms, info \\ []) do
    safely(fn ->
      with %{steps: steps} = r <- Process.get(@key) do
        at = System.monotonic_time(:millisecond) - ms
        step = %{id: id(), parent: r.inside, kind: kind, ms: ms, at: at, model: nil, size: nil, outcome: nil}
        step = Map.merge(step, Map.new(info))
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

  # What tells a step from another until it's kept, in the order they started.
  defp id, do: System.unique_integer([:positive, :monotonic])

  @doc """
  Runs `fun`, a tool or an agent, as a `kind` step, however quick it is, and
  what's timed while it runs as part of that step. `info` is as `span/3` takes it.
  """
  def inside(kind, info, fun) do
    case Process.get(@key) do
      nil ->
        fun.()

      %{inside: outer} = r ->
        {id, at} = {id(), System.monotonic_time(:millisecond)}
        Process.put(@key, %{r | inside: id})

        try do
          got = fun.()
          noted(kind, outer, id, at, info, got)
          got
        catch
          error, reason ->
            noted(kind, outer, id, at, info, nil)
            :erlang.raise(error, reason, __STACKTRACE__)
        end
    end
  end

  defp noted(kind, outer, id, at, info, got) do
    safely(fn -> Process.put(@key, %{Process.get(@key) | inside: outer}) end)

    step(
      kind,
      System.monotonic_time(:millisecond) - at,
      [id: id, at: at] ++ with(said when is_list(said) <- safely(fn -> info.(got) end), do: said, else: (_ -> []))
    )
  end

  @doc "The request open in this process, for an agent in a process of its own to run `within/2`. Nil if there's none."
  def branch do
    with %{} = r <- Process.get(@key), do: {%{r | steps: []}, Process.get({__MODULE__, :session})}
  end

  @doc "Runs `fun` as part of a `branch/0`: what it returned, with the steps it took, for `join/1`."
  def within(nil, fun), do: {fun.(), []}

  def within({r, session}, fun) do
    Process.put(@key, r)
    session_here(session)
    result = fun.()
    {result, Process.delete(@key).steps}
  end

  @doc "Puts the steps taken `within/2` a branch with those of the request it's from."
  def join(steps) do
    safely(fn -> with(%{} = r <- Process.get(@key), do: Process.put(@key, %{r | steps: r.steps ++ steps})) end)
    :ok
  end

  @doc """
  Notes how many tokens the large model answering now read and wrote, as its
  server said: `usage` as OpenAI has it, and `timings`, llama.cpp's. For a
  caller of `large/3` whose `fun` doesn't return them.
  """
  def used(usage, timings \\ nil) do
    if is_map(usage) or is_map(timings) do
      # They may come apart.
      {u, t} = Process.get({__MODULE__, :used}, {nil, nil})
      Process.put({__MODULE__, :used}, {if(is_map(usage), do: usage, else: u), if(is_map(timings), do: timings, else: t)})
    end

    :ok
  end

  defp tokens({usage, timings}) do
    u = if is_map(usage), do: usage, else: %{}
    t = if is_map(timings), do: timings, else: %{}
    # llama.cpp counts what it read anew and what it had already apart.
    read = if is_number(t["prompt_n"]), do: t["prompt_n"] + (t["cache_n"] || 0)

    cached =
      case u["prompt_tokens_details"] do
        %{"cached_tokens" => n} when is_number(n) -> n
        _ -> t["cache_n"]
      end

    {[tokens_in: u["prompt_tokens"] || read, tokens_cached: cached], [tokens_out: u["completion_tokens"] || t["predicted_n"]]}
  end

  defp tokens(_), do: {[], []}

  defp said_used({:ok, %{usage: u} = got}), do: {u, got[:timings]}
  defp said_used({:ok, %{"usage" => u} = got}), do: {u, got["timings"]}
  defp said_used(_), do: nil

  @doc """
  Runs `fun`, the large model `model` answering, and notes how long it took,
  with the tokens it read and wrote, if its server said (see `used/2`).
  `fun` is given what to call when the first of the answer comes: with it,
  the time to the first of it is noted apart from the rest. `info` may have
  `effort`.
  """
  def large(model, info \\ [], fun) do
    at = System.monotonic_time(:millisecond)
    # One more than the milliseconds to the first of it, so 0 is none yet.
    first = :atomics.new(1, [])
    mark = fn -> :atomics.compare_exchange(first, 1, 0, System.monotonic_time(:millisecond) - at + 1) end

    Process.delete({__MODULE__, :used})
    result = make_ref()

    try do
      got = fun.(mark)
      Process.put(result, got)
      got
    after
      ms = System.monotonic_time(:millisecond) - at
      got = Process.delete(result)
      {read, wrote} = tokens(Process.delete({__MODULE__, :used}) || said_used(got))

      failed =
        if match?({:error, _}, got),
          do: [outcome: "error", error: with({:error, why} when is_binary(why) <- got, do: why, else: (_ -> nil))],
          else: []

      info = [model: model, size: "large", at: at] ++ info

      case :atomics.get(first, 1) do
        0 ->
          step("large", ms, info ++ read ++ wrote ++ failed)

        n ->
          step("large_wait", n - 1, info ++ read)
          step("large_answer", ms - (n - 1), Keyword.put(info, :at, at + n - 1) ++ wrote ++ failed)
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
        at: e[:at],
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
