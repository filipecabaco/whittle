defmodule Whittle.Eval do
  @moduledoc """
  `whittle eval`: scores a large model on this Mac, with suites of cases kept
  as data (`Whittle.Eval.Suite`), each checked by rule (`Whittle.Eval.Check`),
  and keeps how it went in evals.db (`Whittle.Eval.Store`), so two models can
  be compared on the same Mac, by the same cases.

  Each case is asked `repeat` times, 3 unless said, as the model samples by
  default on its server, or at `temperature`, and is passed by how many of
  them pass. Thinking is off, as it is whenever Whittle asks a large model.

  It holds the model while it runs (`Whittle.Engine.Lease`), so no other large
  model is loaded in its place. With `cold`, one Whittle started is stopped
  first, so how long it takes to load is measured.
  """
  alias Whittle.{Engine, Engine.Lease, Engine.OpenAI, Engine.Served, Refs, Teacher}
  alias Whittle.Eval.{Check, Report, Speed, Store, Suite}

  @repeat 3
  @most_repeat 20
  # The most times a model is answered in the refs loop before it must say something.
  @rounds 4
  @most_tokens 2048

  @doc """
  Runs the suites on the large model called `name`. Options: `suites` (names;
  all if not given), `repeat`, `temperature`, `cold` and `said`, given each
  case's summary once its attempts are done. `{:ok, run}`, as
  `Whittle.Eval.Store.get/1` gives it, or `{:error, why}`.
  """
  def run(name, opts \\ []) do
    repeat = opts[:repeat] || @repeat

    with {:ok, suites} <- suites(opts[:suites]),
         :ok <- if(repeat in 1..@most_repeat, do: :ok, else: {:error, "Give --repeat from 1 to #{@most_repeat}."}),
         :ok <- temperature(opts[:temperature]),
         # Teacher.up says why there's none.
         %{} = engine <- Teacher.engine(name) || Teacher.up(name) do
      if opts[:cold], do: Served.stop(engine, "whittle eval --cold")
      Lease.hold(engine, "whittle eval", fn -> evaluated(name, engine, suites, Keyword.put(opts, :repeat, repeat)) end)
    end
  end

  defp suites(nil), do: suites(Suite.names())

  defp suites(names) do
    Enum.reduce_while(names, {:ok, []}, fn name, {:ok, acc} ->
      case Suite.load(name) do
        {:ok, s} -> {:cont, {:ok, acc ++ [s]}}
        error -> {:halt, error}
      end
    end)
  end

  defp temperature(nil), do: :ok
  defp temperature(t) when is_number(t) and t >= 0 and t <= 2, do: :ok
  defp temperature(_), do: {:error, "Give --temperature from 0 to 2."}

  defp evaluated(name, engine, suites, opts) do
    loaded = Engine.start(engine) == nil or Engine.running?(engine, Served.running())
    started = now()

    with {:ok, url, engine} <- Teacher.up(name),
         ctx = %{url: url, engine: engine, model: Teacher.name(url, engine), temperature: opts[:temperature]},
         {:ok, _} <- first(ctx) do
      load_ms = now() - started
      names = Enum.map(suites, & &1["name"])
      run_opts = %{suites: names, repeat: opts[:repeat], temperature: opts[:temperature], cold: opts[:cold] == true}
      run = Store.start(name, described(engine, ctx.model), device(), run_opts)
      watcher = Speed.watch(engine)
      refs = Path.join(System.tmp_dir!(), "whittle-eval-#{System.unique_integer([:positive])}")

      ctx =
        Map.merge(ctx, %{run: run, repeat: opts[:repeat], said: opts[:said] || fn _ -> :ok end, refs: Path.join(refs, "refs.db")})

      try do
        for suite <- suites, do: suite(ctx, suite, %{load_ms: load_ms, cold: not loaded})
      after
        peak = Speed.peak(watcher)
        File.rm_rf(refs)

        if peak && "speed" in names do
          noted(ctx, "speed", "memory", [%{attempt: 1, pass: true, metrics: %{"peak_mb" => peak}, detail: nil}])
        end
      end

      Store.finish(run)
      {:ok, Store.get(run)}
    end
  end

  # A short answer, so whatever loads it has, and it's known to answer at all.
  defp first(ctx) do
    case ask(ctx, [%{role: "user", content: "Say OK."}], [], 8) do
      {:ok, _} = ok -> ok
      {:error, why} -> {:error, "#{ctx.engine["name"]} didn't answer: #{why}"}
    end
  end

  defp described(engine, model) do
    engine
    |> Map.take(~w(kind model at port))
    |> Map.merge(%{"name" => engine["name"], "said" => Engine.describe(engine), "served_as" => model})
  end

  @doc "This Mac: its chip, memory in GB and macOS version, as far as they're known."
  def device do
    memory =
      case cmd("/usr/sbin/sysctl", ["-n", "hw.memsize"]) do
        nil -> nil
        bytes -> with {n, _} <- Integer.parse(bytes), do: div(n, 1024 * 1024 * 1024), else: (_ -> nil)
      end

    %{
      chip: cmd("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"]),
      memory_gb: memory,
      macos: cmd("/usr/bin/sw_vers", ["-productVersion"])
    }
  end

  defp cmd(program, args) do
    case System.cmd(program, args, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  ## Suites

  defp suite(ctx, %{"name" => "speed"} = s, load) do
    for kase <- s["cases"] do
      case kase["measure"] do
        "load" ->
          noted(ctx, "speed", kase["id"], [
            %{attempt: 1, pass: true, metrics: %{"ms" => load.load_ms, "cold" => load.cold}, detail: nil}
          ])

        # Measured over the whole run, once it's over.
        "memory" ->
          :ok

        measure when measure in ["read", "write"] ->
          tried =
            for n <- 1..ctx.repeat do
              measured = if measure == "read", do: Speed.read(ctx, kase["tokens"]), else: Speed.write(ctx, kase["tokens"])

              case measured do
                {:ok, metrics} -> %{attempt: n, pass: true, metrics: metrics, detail: nil}
                {:error, why} -> %{attempt: n, pass: false, metrics: %{}, detail: why}
              end
            end

          noted(ctx, "speed", kase["id"], tried)
      end
    end
  end

  defp suite(ctx, s, _) do
    docs = if s["documents"], do: Suite.keep(s, ctx.refs), else: %{}

    for kase <- s["cases"] do
      kase = Suite.prepare(s, kase, docs)
      noted(ctx, s["name"], kase["id"], for(n <- 1..ctx.repeat, do: Map.put(attempt(ctx, kase), :attempt, n)))
    end
  end

  # Keeps each attempt at a case, and says how the case went.
  defp noted(ctx, suite, name, tried) do
    for t <- tried, do: Store.result(ctx.run, Map.merge(t, %{suite: suite, name: name}))
    ctx.said.(Report.case_summary(suite, name, Enum.map(tried, &Map.merge(&1, %{suite: suite, name: name}))))
  end

  @doc false
  # One attempt at a case: `%{pass:, metrics:, detail:}`.
  def attempt(ctx, kase) do
    at = now()

    result =
      if kase["loop"],
        do: looped(ctx, kase["messages"], kase["tools"], @rounds, 0),
        else: with({:ok, reply} <- ask(ctx, kase["messages"], kase["tools"]), do: {:ok, reply, 0})

    case result do
      {:ok, reply, expands} ->
        metrics =
          %{"ms" => now() - at, "tokens" => reply.tokens}
          |> then(&if(kase["loop"], do: Map.put(&1, "expands", expands), else: &1))

        case Check.check(kase["expect"], reply) do
          :ok -> %{pass: true, metrics: metrics, detail: nil}
          {:fail, why} -> %{pass: false, metrics: metrics, detail: why}
        end

      {:error, why} ->
        %{pass: false, metrics: %{"ms" => now() - at}, detail: why}
    end
  end

  # The model's expand calls answered from the run's refs.db, as `whittle
  # serve` does, until it answers. Other tools aren't there.
  defp looped(ctx, messages, tools, rounds, expands) do
    with {:ok, reply} <- ask(ctx, messages, tools) do
      cond do
        reply.calls == [] ->
          {:ok, reply, expands}

        rounds == 0 ->
          {:error, "still calling tools after #{@rounds} rounds"}

        true ->
          answers =
            for {call, raw} <- Enum.zip(reply.calls, reply.raw_calls) do
              %{"role" => "tool", "tool_call_id" => raw["id"], "content" => answered(ctx, call)}
            end

          assistant = %{"role" => "assistant", "content" => reply.text || "", "tool_calls" => reply.raw_calls}
          n = Enum.count(reply.calls, &(&1.name == "expand"))
          looped(ctx, messages ++ [assistant | answers], tools, rounds - 1, expands + n)
      end
    end
  end

  defp answered(ctx, %{name: "expand", arguments: %{"ref" => id} = args}) when is_binary(id) do
    case Refs.expand(id, Map.delete(args, "ref"), file: ctx.refs) do
      {:ok, text} -> text
      {:error, why} -> why
    end
  end

  defp answered(_, %{name: "expand"}), do: "Give the ref, such as r1a2b3c4d5."
  defp answered(_, %{name: name}), do: "#{name} isn't there now. Answer with what you have."

  # Asks it, as Whittle does: `{:ok, %{text:, calls:, raw_calls:, tokens:}}` or `{:error, why}`.
  defp ask(ctx, messages, tools, most \\ @most_tokens) do
    body = %{model: ctx.model, messages: messages, temperature: ctx[:temperature], max_tokens: most}
    body = if tools == [], do: body, else: Map.put(body, :tools, tools)

    case OpenAI.chat(ctx.url, body, Engine.auth(ctx.engine) ++ [receive_timeout: 900_000]) do
      {:ok, %{"choices" => [%{"message" => %{} = m} | _]} = reply} ->
        raw =
          for {c, i} <- Enum.with_index(List.wrap(m["tool_calls"])), is_map(c) do
            f = c["function"] || %{}
            args = if is_binary(f["arguments"]), do: f["arguments"], else: JSON.encode!(f["arguments"] || %{})
            %{"id" => c["id"] || "call_#{i}", "type" => "function", "function" => %{"name" => f["name"], "arguments" => args}}
          end

        calls = for c <- raw, do: %{name: c["function"]["name"], arguments: arguments(c["function"]["arguments"])}
        tokens = get_in(reply, ["usage", "completion_tokens"])
        {:ok, %{text: Check.unthought(m["content"] || ""), calls: calls, raw_calls: raw, tokens: tokens}}

      {:ok, _} ->
        {:error, "the model server's answer made no sense"}

      error ->
        error
    end
  end

  defp arguments(text) do
    case String.trim(text) do
      "" ->
        %{}

      t ->
        case JSON.decode(t) do
          {:ok, %{} = args} -> args
          _ -> {:invalid, t}
        end
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  ## The command

  @doc "`whittle eval ARGS`: `{:ok, said}` or `{:error, why}`."
  def command(args) do
    case OptionParser.parse(args, strict: [suite: :string, repeat: :integer, json: :boolean, cold: :boolean, temperature: :float]) do
      {opts, [], []} when length(opts) <= 1 and opts in [[], [json: true]] ->
        runs = Store.runs()
        {:ok, if(opts[:json], do: JSON.encode!(%{runs: Report.listed(runs)}), else: Report.list(runs))}

      {opts, ["compare", a, b], []} when opts in [[], [json: true]] ->
        compare(a, b, opts[:json])

      {opts, [name], []} when name != "compare" ->
        suites = if opts[:suite], do: String.split(opts[:suite], ",", trim: true)
        json? = opts[:json] == true
        said = if json?, do: fn _ -> :ok end, else: &IO.puts(Report.case_line(&1))

        unless json?, do: IO.puts("Evaluating #{name}, each case #{opts[:repeat] || @repeat} times. It can take a while.")

        case run(name, suites: suites, repeat: opts[:repeat], temperature: opts[:temperature], cold: opts[:cold], said: said) do
          {:ok, run} -> {:ok, if(json?, do: JSON.encode!(Report.summary(run)), else: Report.said(run))}
          error -> error
        end

      _ ->
        {:error,
         "Try: whittle eval NAME [--suite speed,tools,refs,json] [--repeat N] [--cold] [--json], whittle eval, or whittle eval compare A B"}
    end
  end

  defp compare(a, b, json?) do
    case {Store.latest(a), Store.latest(b)} do
      {nil, _} ->
        {:error, "#{a} hasn't been evaluated. Run: whittle eval #{a}"}

      {_, nil} ->
        {:error, "#{b} hasn't been evaluated. Run: whittle eval #{b}"}

      {ra, rb} ->
        {:ok, if(json?, do: JSON.encode!(%{a: Report.summary(ra), b: Report.summary(rb)}), else: Report.compare(ra, rb))}
    end
  end
end
