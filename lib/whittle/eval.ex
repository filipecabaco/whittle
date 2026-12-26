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
  alias Whittle.{Engine, Engine.Lease, Engine.OpenAI, Engine.Served, Refs, Skills, Teacher, Writer}
  alias Whittle.Eval.{Added, Check, Make, Report, Speed, Store, Suite}
  alias Whittle.Large.Effort

  @repeat 3
  @most_repeat 20
  # The most times a model is answered in the refs loop before it must say something.
  @rounds 4
  @most_tokens 2048

  @doc """
  Runs the suites on the large model called `name`. Options: `suites` (names;
  Whittle's own if not given), `repeat`, `temperature`, `cold`, `skill` (a
  skill's name or folder: each case is asked without it, then with it, as
  `skilled/2` adds it), `effort` (how much it thinks first, on
  `Whittle.Large.Effort`'s scale: the model's default if not given, and kept
  with the run either way) and `said`, given each case's summary once its
  attempts are done. `{:ok, run}`, as `Whittle.Eval.Store.get/1` gives it, or
  `{:error, why}`.
  """
  def run(name, opts \\ []) do
    repeat = opts[:repeat] || @repeat

    with {:ok, suites} <- suites(opts[:suites]),
         {:ok, skill} <- skill(opts[:skill]),
         :ok <- if(repeat in 1..@most_repeat, do: :ok, else: {:error, "Give --repeat from 1 to #{@most_repeat}."}),
         :ok <- temperature(opts[:temperature]),
         :ok <- level(opts[:effort]),
         # Teacher.up says why there's none.
         %{} = engine <- Teacher.engine(name) || Teacher.up(name) do
      if opts[:cold], do: Served.stop(engine, "whittle eval --cold")
      opts = Keyword.merge(opts, repeat: repeat, skill: skill)
      Lease.hold(engine, "whittle eval", fn -> evaluated(name, engine, suites, opts) end)
    end
  end

  defp suites(nil), do: suites(Suite.builtin())

  defp suites(names) do
    Enum.reduce_while(names, {:ok, []}, fn name, {:ok, acc} ->
      case Suite.load(name) do
        {:ok, s} -> {:cont, {:ok, acc ++ [s]}}
        error -> {:halt, error}
      end
    end)
  end

  defp skill(nil), do: {:ok, nil}

  defp skill(given) do
    with {:ok, s} <- skill_at(given) do
      case s.notes do
        [] -> {:error, "#{s.name} has nothing a model could be given: no section long enough."}
        _ -> {:ok, s}
      end
    end
  end

  @doc """
  A skill, by the name of one Whittle has (`whittle skills`), or the folder
  it's in, or its SKILL.md: `{:ok, %{name, dir, text, notes}}`, `text` being
  its SKILL.md and `notes` its sections, as `Whittle.Skills.notes/2` gives
  them. Or `{:error, why}`.
  """
  def skill_at(given) do
    given = to_string(given)

    dir =
      cond do
        String.contains?(given, "/") or File.exists?(given) ->
          path = Path.expand(given)
          if Path.basename(path) == "SKILL.md", do: Path.dirname(path), else: path

        Skills.name?(given) and given in Skills.names() ->
          Path.join(Skills.dir(), given)

        true ->
          nil
      end

    case dir && File.read(Path.join(dir, "SKILL.md")) do
      {:ok, text} ->
        name = Skills.about(text)["name"] || Path.basename(dir)
        {:ok, %{name: name, dir: dir, text: text, notes: Skills.notes_in(dir)}}

      _ ->
        {:error,
         "There's no skill #{String.slice(given, 0, 60)}. Give the name of one in whittle skills, or the folder with its SKILL.md."}
    end
  end

  @doc """
  A case, ready to ask (`Whittle.Eval.Suite.prepare/3`), with a skill added as
  Whittle adds one to a model's prompt (`Whittle.Writer.instructions/2`): the
  section of it closest to what was last asked, if one is close enough, after
  the system message. `{kase, title}`: the title of the section added, or nil
  if none was.
  """
  def skilled(kase, notes) do
    asked = for %{"role" => "user", "content" => c} when is_binary(c) <- kase["messages"], do: c

    case Writer.suited(notes, List.last(asked) || "") do
      [] ->
        {kase, nil}

      [note | _] = suited ->
        {system, rest} = Enum.split_with(kase["messages"], &(&1["role"] == "system"))
        told = Enum.map_join(system, "\n\n", & &1["content"])
        said = %{"instructions" => told} |> Writer.instructions(suited) |> String.trim()
        {%{kase | "messages" => [%{"role" => "system", "content" => said} | rest]}, note["title"]}
    end
  end

  defp level(nil), do: :ok

  defp level(level),
    do: if(Effort.level?(level), do: :ok, else: {:error, "Give --effort as one of: #{Enum.join(Effort.scale(), ", ")}."})

  defp temperature(nil), do: :ok
  defp temperature(t) when is_number(t) and t >= 0 and t <= 2, do: :ok
  defp temperature(_), do: {:error, "Give --temperature from 0 to 2."}

  defp evaluated(name, engine, suites, opts) do
    loaded = Engine.start(engine) == nil or Engine.running?(engine, Served.running())
    started = now()

    with {:ok, url, engine} <- Teacher.up(name),
         effort = opts[:effort] || Effort.default(engine),
         ctx = %{url: url, engine: engine, model: Teacher.name(url, engine), temperature: opts[:temperature], effort: effort},
         {:ok, _} <- first(ctx) do
      load_ms = now() - started
      names = Enum.map(suites, & &1["name"])

      run_opts = %{
        suites: names,
        checks: Map.new(suites, &{&1["name"], Suite.checks(&1)}),
        repeat: opts[:repeat],
        temperature: opts[:temperature],
        cold: opts[:cold] == true,
        effort: effort
      }

      run_opts = if s = opts[:skill], do: Map.put(run_opts, :skill, s.name), else: run_opts
      run = Store.start(name, described(engine, ctx.model), device(), run_opts)
      watcher = Speed.watch(engine)
      refs = Path.join(System.tmp_dir!(), "whittle-eval-#{System.unique_integer([:positive])}")

      ctx =
        Map.merge(ctx, %{
          run: run,
          repeat: opts[:repeat],
          said: opts[:said] || fn _ -> :ok end,
          refs: Path.join(refs, "refs.db"),
          skill: opts[:skill]
        })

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

  @doc """
  Has the large model called `name` ready, held while `fun` runs, and gives
  `fun` what `attempt/2` needs to ask it: `fun.(ctx)`'s result, or `{:error,
  why}` if it couldn't be readied. `what` says who for. Nothing's kept in
  evals.db.
  """
  def using(name, what, fun) do
    with %{} = engine <- Teacher.engine(name) || Teacher.up(name) do
      Lease.hold(engine, what, fn ->
        refs = Path.join(System.tmp_dir!(), "whittle-eval-#{System.unique_integer([:positive])}")

        with {:ok, url, engine} <- Teacher.up(name) do
          try do
            fun.(%{
              url: url,
              engine: engine,
              model: Teacher.name(url, engine),
              temperature: nil,
              refs: Path.join(refs, "refs.db")
            })
          after
            File.rm_rf(refs)
          end
        end
      end)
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

      case ctx[:skill] do
        nil ->
          noted(ctx, s["name"], kase["id"], for(n <- 1..ctx.repeat, do: Map.put(attempt(ctx, kase), :attempt, n)))

        # Without it, then with it, each time, so both are asked as alike as can be.
        skill ->
          {with, title} = skilled(kase, skill.notes)

          tried =
            for n <- 1..ctx.repeat do
              without = attempt(ctx, kase)
              added = attempt(ctx, with)
              {Map.put(without, :attempt, n), Map.merge(added, %{attempt: n, metrics: Map.put(added.metrics, "skill", title)})}
            end

          noted(ctx, s["name"], kase["id"], Enum.map(tried, &elem(&1, 0)))
          noted(ctx, s["name"], kase["id"], Enum.map(tried, &Map.put(elem(&1, 1), :with_skill, true)))
      end
    end
  end

  # Keeps each attempt at a case, and says how the case went.
  defp noted(ctx, suite, name, tried) do
    for t <- tried, do: Store.result(ctx.run, Map.merge(t, %{suite: suite, name: name}))
    said = Report.case_summary(suite, name, Enum.map(tried, &Map.merge(&1, %{suite: suite, name: name})))
    ctx.said.(if tried != [] and hd(tried)[:with_skill], do: Map.put(said, :with_skill, true), else: said)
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

    req = [receive_timeout: 900_000, thinking: Effort.fields(ctx.engine, effort(ctx))] ++ Engine.auth(ctx.engine)

    case OpenAI.chat(ctx.url, body, req) do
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

  @doc "How much a run asks the model to think first: as said, else its default."
  def effort(ctx), do: ctx[:effort] || Effort.default(ctx.engine)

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
  def command(["make" | args]), do: Make.command(args)
  def command(["search" | words]), do: Added.search(words)

  def command([what, given | rest]) when what in ~w(add remove) do
    case OptionParser.parse(rest, strict: [yes: :boolean]) do
      {opts, [], []} -> if what == "add", do: Added.add(given, opts), else: Added.remove(given, opts)
      _ -> {:error, "Try: whittle eval #{what} #{if what == "add", do: "FILE|NAME", else: "NAME"} [--yes]"}
    end
  end

  def command(["add"]), do: {:error, "Say which: whittle eval add FILE, or the name of a shared one (whittle eval search)"}
  def command(["remove"]), do: {:error, "Say which: whittle eval remove NAME (whittle eval suites lists yours)"}

  def command(["suites" | args]) when args in [[], ["--json"]] do
    listed =
      for name <- Suite.names(), {:ok, s} = Suite.load(name) do
        made = s["made"] || %{}

        %{
          name: name,
          cases: length(s["cases"]),
          from: s["from"],
          origin: Added.origin(s),
          about: s["about"],
          made_from: made["from"],
          by: made["by"]
        }
      end

    {:ok, if(args == ["--json"], do: JSON.encode!(%{suites: listed}), else: suites_said(listed))}
  end

  def command(args) do
    strict = [
      suite: :string,
      repeat: :integer,
      json: :boolean,
      cold: :boolean,
      temperature: :float,
      skill: :string,
      effort: :string
    ]

    case OptionParser.parse(args, strict: strict) do
      {opts, [], []} when length(opts) <= 1 and opts in [[], [json: true]] ->
        runs = Store.runs()
        {:ok, if(opts[:json], do: JSON.encode!(%{runs: Report.listed(runs)}), else: Report.list(runs))}

      {opts, ["compare", a, b], []} when opts in [[], [json: true]] ->
        compare(a, b, opts[:json])

      {opts, [name], []} when name != "compare" ->
        suites = if opts[:suite], do: String.split(opts[:suite], ",", trim: true)
        json? = opts[:json] == true
        said = if json?, do: fn _ -> :ok end, else: &IO.puts(Report.case_line(&1))

        skill = if opts[:skill], do: ", without the skill #{opts[:skill]} and with it", else: ""
        unless json?, do: IO.puts("Evaluating #{name}, each case #{opts[:repeat] || @repeat} times#{skill}. It can take a while.")

        run_opts = [
          suites: suites,
          repeat: opts[:repeat],
          temperature: opts[:temperature],
          cold: opts[:cold],
          skill: opts[:skill],
          effort: opts[:effort],
          said: said
        ]

        case run(name, run_opts) do
          {:ok, run} -> {:ok, if(json?, do: JSON.encode!(Report.summary(run)), else: Report.said(run))}
          error -> error
        end

      _ ->
        {:error,
         "Try: whittle eval NAME [--suite speed,tools,refs,json] [--repeat N] [--cold] [--skill SKILL] [--effort LEVEL] [--json], whittle eval, whittle eval suites, whittle eval make, whittle eval add FILE|NAME, whittle eval remove NAME, whittle eval search, or whittle eval compare A B"}
    end
  end

  defp suites_said(listed) do
    lines =
      for s <- listed do
        from =
          case s do
            %{from: "whittle"} -> "Whittle's"
            %{origin: "file"} -> "yours, added from a file"
            %{origin: "index"} -> "yours, added from the shared index"
            %{made_from: %{"kind" => kind, "name" => name}, by: by} -> "yours, written by #{by} for the #{kind} #{name}"
            _ -> "yours"
          end

        "  #{String.pad_trailing(s.name, 22)} #{String.pad_leading("#{s.cases}", 3)} cases  #{from}"
      end

    Enum.join(
      ["Suites. Yours are in #{Suite.user_dir()}; make one with whittle eval make, or add one with whittle eval add." | lines],
      "\n"
    )
  end

  defp compare(a, b, json?) do
    case {Store.latest(a), Store.latest(b)} do
      {nil, _} ->
        {:error, "#{a} hasn't been evaluated. Run: whittle eval #{a}"}

      {_, nil} ->
        {:error, "#{b} hasn't been evaluated. Run: whittle eval #{b}"}

      {ra, rb} ->
        {a, b} = {Report.summary(ra), Report.summary(rb)}
        {:ok, if(json?, do: JSON.encode!(%{a: a, b: b, suites: Report.likeness(a, b)}), else: Report.compare(ra, rb))}
    end
  end
end
