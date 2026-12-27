defmodule Whittle.Kit do
  @moduledoc """
  Models that run commands. Each has a list of them in its model.json. The model
  only picks one by name; the command itself is fixed there.

  Looking runs at once. A change is shown first, and runs once someone agrees.
  Names, such as a container's, must be on the list of real ones. Models someone
  adds are checked first: see `Whittle.Share`.
  """
  alias Whittle.{
    Actions,
    Calc,
    Capabilities,
    Clock,
    Curl,
    Harness,
    Jobs,
    Jq,
    Models,
    Output,
    Plainly,
    Readings,
    Reads,
    Repos,
    Router,
    Search,
    Share,
    Worker
  }

  # Never passed to a model, so it can't be talked into something like it.
  @never ~r/\b(delete|deleting|remove|erase|wipe|prune|purge|destroy|drop|uninstall|rm|exec|secrets?|passwords?|prod|production|staging)\b/i
  @most 1_000_000
  @git Share.program("git")
  @counts ~w(zero one two three four five six seven eight nine ten)

  @doc "Those that have been added, and haven't changed since."
  def all, do: for(m <- Models.all(), m["kind"] == "cli", Share.agreed?(m), do: m)

  @doc """
  Works out what a request wants, as `{:ok, plan}`, `{:ask, plan}`, or
  `{:choose, plan, names}` when it's for one of several things. `{:none, why}`
  means the model has no command for it.
  """
  def plan(request, opts \\ []) do
    with {:ok, kit} <- kit(request, opts[:model]),
         :ok <- allowed(request, kit),
         {:ok, command, read} <- command(kit, request, opts) do
      filled_in(
        %{
          kit: kit,
          command: together(kit, command, request),
          request: request,
          target: opts[:target],
          count: opts[:count],
          repo: opts[:repo],
          read: opts[:read],
          now: opts[:now],
          said: read
        },
        opts[:run] || (&run/2)
      )
    end
  end

  # "battery and storage": a model picks one command, but when the request names
  # more of what this model reads, joined by "and" or a comma, they're read together.
  defp together(kit, %{"read" => names} = command, request) when is_list(names) do
    if request =~ ~r/\band\b|[,+&]/i do
      said = Readings.mentioned(request)

      more =
        for %{"read" => reads} when is_list(reads) <- kit["commands"] || [],
            Enum.any?(reads, &(&1 in said)),
            name <- reads,
            do: name

      Map.put(command, "read", Enum.uniq(names ++ more))
    else
      command
    end
  end

  defp together(_, command, _), do: command

  # These want something written or explained, not done.
  @wants_text ~r/\b(commands?|scripts?|one-liner|regex|write|explain|how (do|can|would|should) (i|you|we))\b/i

  @doc """
  The model that should run something for a request, or nil: a guess, for when
  there's no model to ask. What a model's `plainly` says settles it, as does
  naming what it's about, such as Docker. Otherwise it must be closer to what
  that model handles than to any other's, or to what none do.
  """
  def claim(request) do
    said = words(request)

    cond do
      # What's to be done again and again is a job, even one that writes something.
      name = Plainly.again(request, Plainly.of(all())) -> name
      request =~ @wants_text -> nil
      name = Plainly.find(request, Plainly.of(all()), work: false) -> name
      kit = named(said) -> kit["name"]
      true -> closest(request)
    end
  end

  # The one with the most of its names said. Git and GitHub share some.
  defp named(said) do
    {kit, hits} =
      all()
      |> Enum.map(&{&1, Enum.count(said, fn word -> word in &1["names"] end)})
      |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)

    if hits > 0, do: kit
  end

  defp closest(request) do
    {name, _} = Router.build(Router.known(Models.all()) ++ known()) |> Router.pick(request)
    if name in Enum.map(all(), & &1["name"]), do: name
  end

  defp known,
    do:
      for(
        k <- all(),
        not Capabilities.settled?(k),
        [text, pick] <- k["examples"],
        pick != "none",
        do: {text, k["name"]}
      )

  defp words(request), do: Regex.scan(~r/\w+/, String.downcase(request)) |> List.flatten()

  @doc "What will be run, as text."
  def shown(plan), do: plan[:shown] || "Whittle: #{plan.command["about"]}"

  @doc "Runs a plan. One with `raw: true` gives what the program gave, not laid out to read."
  def go(plan, run \\ &run/2)
  def go(%{action: action}, _), do: Actions.run(action)

  def go(%{command: %{"read" => names}}, run) do
    {:ok,
     names |> Readings.each(&Readings.read(&1, [], fn p, a -> elem(run.(p, a), 0) end)) |> Enum.map_join("\n", &lines/1) |> none()}
  end

  def go(%{own: own, data: data, command: %{"name" => name}}, run), do: own.go(name, data, run)

  def go(%{web: true} = plan, run) do
    case Curl.run(plan.argv, plan[:key], run) do
      {:needs_key, host} -> {:error, Curl.needs_key(host)}
      {:error, why} -> {:error, why}
      {out, 0} -> came(plan, out, run)
      {out, _} -> {:error, Curl.trouble(out, plan[:key])}
    end
  end

  def go(%{argv: [program | args]} = plan, run) do
    # Some programs use these numbers for bad news, such as a failed check.
    fine = plan.command["ok"] || []
    says = if plan[:counted], do: plan.says
    raw = plan[:raw] == true
    {out, code} = run.(Share.program(program), args)
    out = Output.tidy(out, program, plan.command, plan.request)

    case {out, if(out != "" and code in fine, do: 0, else: code)} do
      {out, 0} when says != nil ->
        {:ok, "#{says}\t#{String.trim(out)}"}

      {out, 0} when raw ->
        with {:ok, out} <- chain(plan.command, out, run), do: {:ok, out |> String.trim() |> String.slice(0, @most)}

      {out, 0} ->
        with {:ok, out} <- chain(plan.command, out, run),
             do: {:ok, out |> hide(plan.command) |> String.trim() |> String.slice(0, @most) |> none(plan.command)}

      {out, _} ->
        {:error, trouble(plan.kit, out)}
    end
  end

  @doc "The places whose time now `plan` gives, with their zones (`Whittle.Clock.live/3`). `[]` for any other plan."
  def clocks(plan, run \\ &run/2)
  def clocks(%{own: Clock, data: data, command: %{"name" => name}}, run), do: Clock.live(name, data, run)
  def clocks(_, _), do: []

  # What came back from the web, picked apart if it's JSON.
  defp came(%{command: %{"curl" => "save"}}, _, _), do: {:ok, "Saved in Downloads."}

  # As it came, for another program or the next step of a chain.
  defp came(%{command: %{"curl" => kind}, raw: true}, out, _) when kind in ["get", "send"],
    do: {:ok, out |> String.trim() |> String.slice(0, @most)}

  defp came(%{command: %{"curl" => kind}} = plan, out, run) do
    out = Curl.tidy(kind, out, Date.utc_today())
    asked = plan.request |> Curl.without() |> String.replace(~r/\b(with|using) (my|the) (key|token|login)\b/i, "")

    if kind in ["get", "send"] and match?({:ok, x} when is_map(x) or is_list(x), JSON.decode(out)) do
      # Getting it isn't asking for part of it.
      wants = if kind == "get" and asked =~ ~r/[a-z]/i and not (asked =~ plain()), do: asked, else: "everything"
      with {:ok, _, out} <- Jq.ask(wants, out, run), do: {:ok, out |> Jq.shown() |> none()}
    else
      {:ok, out |> String.trim() |> String.slice(0, @most) |> none()}
    end
  end

  defp came(plan, out, run) do
    with {:ok, out} <- chain(plan.command, out, run) do
      out = Output.tidy(out, "curl", plan.command, plan.request)
      {:ok, if(plan[:raw], do: String.trim(out), else: none(out))}
    end
  end

  # A second program, which picks out what matters.
  defp chain(%{"then" => ["jq", filter]}, out, run) do
    case Jq.run(filter, out, run, ["-c", "-r"]) do
      {:error, _} -> {:error, Curl.trouble(out, nil)}
      ok -> ok
    end
  end

  defp chain(_, out, _), do: {:ok, out}

  defp plain,
    do:
      ~r/\A\s*(please\s+)?(can you\s+)?(get|fetch|call|open|show|read|curl|load|what does|what's at|what is at|what's|see)?(\s+(me|the|what's at|what is at|json|contents?|of|from|at))*(\s+(say|says|return|returns|have|look like))?[\s?.!]*\z/i

  ## Choosing

  # What you're to be reminded of is never done, only said.
  defp allowed(request, kit) do
    case Capabilities.uses?(kit, "jobs") || Regex.run(@never, Curl.without(request)) do
      [word | _] -> {:error, "Whittle won't do anything that says “#{String.downcase(word)}”."}
      _ -> :ok
    end
  end

  defp kit(request, nil) do
    said = words(request)
    hits = for k <- all(), n = Enum.count(said, &(&1 in k["words"])), n > 0, do: {n, k["name"]}
    known = for k <- all(), [text, _] <- k["examples"], do: {text, k["name"]}
    router = Router.build(known)

    # A model's own words settle it. The examples are for anything else, and ties.
    best = hits |> Enum.max(fn -> {0, nil} end) |> elem(0)

    case for({^best, name} <- hits, do: name) do
      [name] -> name
      _ -> Router.nearest(router, request)
    end
    |> case do
      nil -> {:error, "Whittle has no commands for that."}
      name -> kit(request, name)
    end
  end

  defp kit(_, name) do
    case Enum.find(all(), &(&1["name"] == name)) do
      nil -> {:error, "#{name} doesn't run commands."}
      kit -> {:ok, kit}
    end
  end

  # A question is never a reason to change something, so those aren't offered.
  @question ~r/\A\W*(what|which|how|is|are|am|was|were|why|when|who|where|does|did|has|have)\b/i

  defp only_looking(kit) do
    {changes, reads} = Enum.split_with(kit["commands"], & &1["change"])
    without(kit, reads, changes)
  end

  defp without(kit, kept, gone) do
    gone = Enum.map(gone, & &1["name"])
    %{kit | "commands" => kept, "examples" => Enum.reject(kit["examples"], fn [_, name] -> name in gone end)}
  end

  # Naming an issue means something about that one. Not naming one can't.
  defp suited(kit, request) do
    issue = issue(%{target: nil, request: request}) != nil
    text = looked_for(request) != nil
    elsewhere = elsewhere(request)

    {gone, kept} =
      Enum.split_with(kit["commands"], fn c ->
        sent = JSON.encode!(c["send"])
        about_one = String.contains?(sent, "\"{issue}\"")

        (elsewhere != nil and c["where"] == elsewhere) or (c["send"] != nil and issue != about_one) or
          (String.contains?(sent, "\"{text}\"") and not text) or
          (c["when"] != nil and not Enum.any?(c["when"], &(&1 in words(request))))
      end)

    if kept == [], do: kit, else: without(kit, kept, gone)
  end

  @here ~r/\b(local|locally|localhost|here|(?:on|in) (?:my|this) (?:mac|macbook|laptop|machine|computer|docker))\b/i
  @online ~r/\b(hosted|online|cloud|remote|remotely|deployed|on the (?:web|internet|platform)|in the dashboard)\b/i

  # The kind of place that isn't meant, when a request says which one is.
  defp elsewhere(request) do
    case {request =~ @here, request =~ @online} do
      {true, false} -> "online"
      {false, true} -> "here"
      _ -> nil
    end
  end

  defp place(request) do
    case elsewhere(request) do
      "online" -> " on this Mac"
      "here" -> " online"
      nil -> ""
    end
  end

  # For a model that changes nothing, these are only ever a misunderstanding.
  @changing ~r/\A\W*(?:please\s+)?(?:(?:can|could) you\s+)?(create|make|add|new|close|assign|mark|move|set|comment|reply|post|rename|edit|update|start|stop|cancel|archive|file|raise|reopen|finish|complete)\b/i
  # A model that only reads can't do what's asked of something: it says so, rather than show a reading.
  @doing ~r/\A\W*(?:please\s+)?(?:(?:can|could|would) you\s+)?(turn|switch|lock|unlock|set|open|close|play|pause|resume|skip|next|previous|delete|remove|send|call|text|message|start|stop|take|log|add|create|make|enable|disable|mute|unmute|dim|brighten|change)\b/i

  defp changing?(kit, request) do
    (request =~ @changing and Enum.all?(kit["commands"], &(&1["send"] != nil and !&1["change"]))) or
      (request =~ @doing and Enum.all?(kit["commands"], &(&1["read"] != nil)))
  end

  # One picked earlier, and now agreed to, or else the model's choice.
  defp command(kit, request, opts) do
    # One chosen by hand needs no guarding against a wrong pick.
    kit = if opts[:look] || (opts[:command] == nil and request =~ @question), do: only_looking(kit), else: kit
    kit = if opts[:command], do: kit, else: suited(kit, request)

    {name, read} =
      case opts[:command] || if(changing?(kit, request), do: "none") || hint(kit, request) do
        nil -> guess(kit, request, opts) |> or_named(kit, request)
        name -> {name, nil}
      end

    case Enum.find(kit["commands"], &(&1["name"] == name)) do
      nil ->
        place = if Enum.any?(kit["commands"], & &1["where"]), do: place(request), else: ""

        {:none,
         "The #{kit["name"]} model has no command for that#{place}. It can show or do: #{Enum.map_join(kit["commands"], ", ", & &1["name"])}."}

      command ->
        {:ok, command, read}
    end
  end

  # When the model picks no command, as it may for "battery and storage", which is two, what
  # the request names that one of this model's commands reads settles it. `together/3` adds the rest.
  defp or_named({name, read}, kit, request) do
    # Only for no pick at all: a pick the checks removed stays refused.
    if name in [nil, "none"],
      do: {named_reading(kit, request) || name, read},
      else: {name, read}
  end

  defp named_reading(kit, request) do
    said = Readings.mentioned(request)

    if said != [] do
      Enum.find_value(kit["commands"] || [], fn
        %{"name" => name, "read" => reads} when is_list(reads) -> if Enum.any?(reads, &(&1 in said)), do: name
        _ -> nil
      end)
    end
  end

  # With no words that settle it, a model that reads curl requests says which, and what
  # with, if it reads them as something its checks let through. Otherwise it's picked.
  defp guess(kit, request, opts) do
    with true <- Capabilities.uses?(kit, "curl") and Reads.of(kit) != nil,
         {:ok, said} <- (opts[:read] || (&Reads.ask/2)).(kit, Curl.reading(request)),
         {:ok, kind, _, _} <- Curl.planned(said, request),
         %{"name" => name} <- Enum.find(kit["commands"], &(&1["curl"] == kind)) do
      {name, said}
    else
      _ -> {(opts[:pick] || (&pick/2)).(kit, request), nil}
    end
  end

  # Some words leave no doubt, for what Whittle works out itself.
  @hints %{"curl" => Curl, "clock" => Clock, "jobs" => Jobs, "calc" => Calc}
  defp hint(%{"commands" => commands} = kit, request) when is_list(commands) do
    case Enum.find(Capabilities.of(kit), &is_map_key(@hints, &1)) do
      nil ->
        one_send(commands)

      cap ->
        said = @hints[cap].hint(request)
        Enum.find_value(commands, &if(&1["curl"] == said or (&1["own"] == cap and &1["name"] == said), do: &1["name"]))
    end
  end

  defp hint(_, _), do: nil

  # Only one thing can be said about the issue that's named.
  defp one_send([%{"send" => _, "name" => name}]), do: name
  defp one_send(_), do: nil

  @doc "The command a model would pick, by name. Runs nothing."
  def picked(kit, request, pick) do
    with :ok <- allowed(request, kit),
         {:ok, command, _} <- command(kit, request, pick: pick),
         do: command["name"],
         else: (_ -> "none")
  end

  # With few enough ways to say it, being close to an example is enough.
  @doc "Picks by the examples alone, with no model."
  def by_examples(kit, request) do
    known = for [text, name] <- kit["examples"], do: {text, if(name != "none", do: name)}
    {name, _} = known |> Router.build() |> Router.pick(request)
    name || "none"
  end

  defp pick(%{"pick" => "examples"} = kit, request), do: by_examples(kit, request)

  defp pick(kit, request) do
    case Worker.with(&ask(&1, kit, request)) do
      {:ok, name} -> name
      _ -> "none"
    end
  end

  @doc "What a model that's open already would pick."
  def ask(port, kit, request) do
    list = Enum.map_join(kit["commands"], "\n", &"#{&1["name"]}: #{&1["about"]}")
    h = Harness.of(kit)

    fields = %{
      model: Models.base(kit),
      adapter: Models.adapter(kit),
      instructions:
        "Choose the command that does what's asked, about #{kit["about"]}. Reply with one name from this list:\n#{list}\nnone: anything else#{if h.hint, do: "\n" <> h.hint}",
      examples: kit["examples"]
    }

    names = Enum.map(kit["commands"], & &1["name"])
    run = fn -> Harness.run(h, request, Harness.asking(port, fields), names: names) end

    case Whittle.Stats.span("run", fn _ -> [model: kit["name"], size: "tiny"] end, run) do
      {:ok, name, _} -> {:ok, name}
      {:wrong, _, _, _} -> {:ok, "none"}
      error -> error
    end
  end

  ## Filling in

  # A model that uses this Mac's controls has whatever it picks understood by their rules too.
  defp filled_in(%{kit: kit, command: command} = plan, run) do
    if Capabilities.uses?(kit, "actions"), do: mac(plan, command, run), else: fill(plan, run)
  end

  defp fill(%{command: %{"read" => _}} = plan, _), do: {:ok, plan}

  defp fill(%{command: %{"own" => own, "name" => name}} = plan, run) do
    module = Capabilities.module(own)

    case timed(plan, module, :plan, [name, plan.request, plan.target, run]) do
      {:unsure, why} -> read(plan, module, why, run) |> owned(plan, module)
      said -> owned(said, plan, module)
    end
  end

  defp fill(%{command: %{"curl" => kind}, said: %{} = said} = plan, _) do
    case Curl.planned(said, plan.request) do
      {:ok, ^kind, argv, more} -> web(plan, argv, more)
      _ -> fill(%{plan | said: nil}, nil)
    end
  end

  defp fill(%{command: %{"curl" => kind}} = plan, _) do
    case Curl.build(kind, plan.request) do
      {:ok, argv, more} ->
        web(plan, argv, more)

      {:unsure, why} ->
        with {:ok, said} <- read(plan, Curl, why, nil),
             {:ok, ^kind, argv, more} <- Curl.planned(said, plan.request) do
          web(plan, argv, more)
        else
          {:error, why} -> {:error, why}
          _ -> {:error, why}
        end

      error ->
        error
    end
  end

  defp fill(%{command: %{"search" => kind} = command} = plan, run) do
    repo = plan.repo && (slug?(plan.repo) || Repos.slug(local_path(plan.repo, run), run))
    found = Search.build(kind, plan.request, run, repo: repo)
    counted = found.count != nil and Search.counting?(plan.request)
    argv = if counted, do: found.count, else: found.run
    command = if counted, do: Map.put(command, "columns", ["name", "value"]), else: Map.put(command, "run", argv)

    {:ok,
     Map.merge(plan, %{
       command: command,
       argv: argv,
       says: found.says,
       counted: counted,
       shown: Enum.map_join(argv, " ", &quoted/1)
     })}
  end

  defp fill(plan, run) do
    with {:ok, plan} <- local(plan, run),
         {:ok, plan} <- repo(plan, run),
         {:ok, plan} <- count(plan),
         {:ok, plan} <- target(plan, run),
         {:ok, plan} <- text(plan) do
      plan = web_plan(plan)
      argv = plan[:argv] || Enum.map(plan.command["run"], &put(&1, plan))

      plan =
        Map.merge(plan, %{
          argv: argv,
          shown: if(plan[:web], do: shown_web(argv), else: Enum.map_join(argv, " ", &quoted/1) <> title(plan))
        })

      {if(plan.command["change"], do: :ask, else: :ok), plan}
    end
  end

  defp owned(said, plan, module) do
    case said do
      {:ok, data} -> {:ok, Map.merge(plan, %{own: module, data: data})}
      {:ask, data, shown} -> {:ask, Map.merge(plan, %{own: module, data: data, shown: shown})}
      {:choose, names} -> {:choose, plan, names}
      {:unsure, why} -> {:error, why}
      error -> error
    end
  end

  # When the words don't settle it, a model that reads requests is asked, if it has one, and
  # what it read is checked as strictly as the words would be. If it can't say, or what it
  # says doesn't pass, it's what the words said: `why`.
  defp read(plan, module, why, run) do
    with %{} <- Reads.of(plan.kit),
         {:ok, said} <- (plan[:read] || (&Reads.ask/2)).(plan.kit, module.reading(plan.request)) do
      if module == Curl, do: {:ok, said}, else: timed(plan, module, :planned, [plan.command["name"], said, plan.request, run])
    else
      _ -> {:error, why}
    end
  end

  # A planner that works out times (the scheduler) can be given the time it is, so a
  # test doesn't depend on today's date. Without `now:` it uses the clock.
  defp timed(%{now: %NaiveDateTime{} = now}, module, fun, args) do
    if Code.ensure_loaded?(module) and function_exported?(module, fun, length(args) + 1),
      do: apply(module, fun, args ++ [now]),
      else: apply(module, fun, args)
  end

  defp timed(_, module, fun, args), do: apply(module, fun, args)

  defp web(plan, argv, more) do
    {if(plan.command["change"], do: :ask, else: :ok),
     Map.merge(plan, %{argv: argv, web: true, key: more[:key], shown: shown_web(argv)})}
  end

  # Without the settings that are always the same.
  defp shown_web([_ | args]), do: "curl " <> (args |> Curl.brief() |> Enum.map_join(" ", &quoted/1))

  # A model's own address, such as Linear's, with what to send it.
  defp web_plan(%{command: %{"run" => ["curl", url]}} = plan) do
    Map.merge(plan, site(url, plan.command["send"], plan))
  end

  defp web_plan(plan), do: plan

  defp site(url, send, plan) do
    url = Regex.replace(~r/\{\w+\}/, url, &(&1 |> put(plan) |> URI.encode(fn c -> URI.char_unreserved?(c) end)))
    header = Whittle.Connectors.header(plan.kit)
    %{web: true, argv: Curl.call(url, filled(send, plan), header), key: header && URI.parse(url).host}
  end

  defp filled(%{} = m, plan), do: Map.new(m, fn {k, v} -> {k, filled(v, plan)} end)
  defp filled(list, plan) when is_list(list), do: Enum.map(list, &filled(&1, plan))
  defp filled("{" <> _ = word, plan), do: put(word, plan)
  defp filled(x, _), do: x

  # What to look for, or which issue, when the request must say.
  defp text(plan) do
    sent = JSON.encode!(plan.command["send"])
    plan = Map.put(plan, :text, plan[:text] || looked_for(plan.request))

    cond do
      String.contains?(sent, "\"{text}\"") and plan.text == nil -> {:error, "Say what to look for, such as: issues about login."}
      String.contains?(sent, "\"{issue}\"") and issue(plan) == nil -> {:error, "Say which issue, such as ABC-123."}
      true -> {:ok, plan}
    end
  end

  defp looked_for(request) do
    case Regex.run(~r/\b(?:about|for|mentioning|matching|containing|with the words?|called)\s+["“']?(.+?)["”'?.!]*\z/i, request) do
      [_, text] -> text
      nil -> nil
    end
  end

  defp issue(plan) do
    case Regex.run(~r/\b([A-Za-z][A-Za-z0-9]{0,9}-\d{1,6})\b/, plan.target || plan.request) do
      [_, id] -> String.upcase(id)
      nil -> nil
    end
  end

  # A number alone doesn't say which pull request or run it is.
  defp title(plan) do
    if "{id}" in plan.command["run"], do: "\n\n" <> String.replace(plan.target, ~r/[\p{Cc}\p{Cf}]/u, ""), else: ""
  end

  # With no number there's nothing to set the volume to, so they're asking what it is.
  defp mac(plan, %{"own" => "actions", "name" => "volume"}, run) do
    reads = Enum.find(plan.kit["commands"], &("volume" in (&1["read"] || [])))

    if plan.request =~ ~r/\d/ or match?({:ok, _}, Actions.parse(plan.request)) or reads == nil,
      do: fill_mac(plan),
      else: mac(%{plan | command: reads}, reads, run)
  end

  defp mac(plan, _, _), do: fill_mac(plan)

  # The volume and the like: rules must understand it too, whatever the model picked.
  defp fill_mac(plan) do
    case {Actions.parse(plan.request), plan.command["change"]} do
      {{:ok, action}, true} -> {:ok, Map.merge(plan, %{action: action, shown: Actions.describe(action)})}
      {{:ok, action}, _} -> {:ask, Map.merge(plan, %{action: action, shown: Actions.describe(action)})}
      {error, true} -> error
      {_, _} -> {:ok, plan}
    end
  end

  # Kubernetes settings often list other people's clusters. Only one on this Mac is used.
  defp local(plan, run) do
    if uses?(plan, ["{context}"]), do: local_cluster(plan, run), else: {:ok, plan}
  end

  defp local_cluster(plan, run) do
    kubectl = "/usr/local/bin/kubectl"
    {names, _} = run.(kubectl, ["config", "get-contexts", "-o", "name"])

    names
    |> String.split("\n", trim: true)
    |> Enum.find(fn name ->
      {server, _} =
        run.(kubectl, ["--context", name, "config", "view", "--minify", "-o", "jsonpath={.clusters[0].cluster.server}"])

      server =~ ~r{\Ahttps?://(127\.0\.0\.1|localhost|\[::1\]|k8s\.orb\.local|kubernetes\.docker\.internal)(:\d+)?/?\z}
    end)
    |> case do
      nil -> {:error, "There's no Kubernetes cluster set up on this Mac."}
      name -> {:ok, Map.put(plan, :context, name)}
    end
  end

  defp uses?(plan, places) do
    list = plan.command["target"] && plan.kit["lists"][plan.command["target"]]
    list = if is_map(list), do: list["run"], else: list
    Enum.any?(plan.command["run"] ++ (list || []), fn word -> Enum.any?(places, &String.contains?(word, &1)) end)
  end

  # A repository on GitHub, as owner/name.
  defp slug?(text), do: if(text =~ ~r{\A[A-Za-z0-9][\w-]*/[\w.-]*\w\z}, do: text)
  defp local_path(name, run), do: Enum.find_value(Repos.all(run), name, fn {n, path} -> if n == name, do: path end)

  # The one that's named, or else the one this was started from. One given as
  # owner/name is that one or none: never another in its place.
  defp repo(plan, run) do
    said = if plan.repo, do: List.wrap(slug?(plan.repo)), else: Repos.said(plan.request)

    cond do
      said == [] or not uses?(plan, ["{repo}", "{slug}"]) -> find_repo(plan, run)
      uses?(plan, ["{repo}"]) -> on_mac(plan, said, run)
      match?([_], said) -> {:ok, Map.put(plan, :slug, hd(said))}
      true -> {:error, one_at_a_time(said)}
    end
  end

  # A command in the repository's folder needs it to be on this Mac.
  defp on_mac(plan, said, run) do
    repos = Repos.all(run, plan.kit["holds"])
    here = Repos.here(run)
    known = if here, do: [{Path.basename(here), here} | repos], else: repos
    rest = Enum.reduce(said, plan.request, &String.replace(&2, &1, " "))

    paths =
      for name <- said,
          path = Enum.find_value(repos, fn {n, p} -> if n == name, do: p end) || Repos.local(known, name, run),
          uniq: true,
          do: path

    cond do
      match?([_], paths) -> slug(%{plan | repo: hd(paths)}, run)
      paths != [] -> {:error, one_at_a_time(said)}
      plan.repo == nil and Repos.named(repos, rest) != [] -> find_repo(%{plan | request: rest}, run) |> asked(plan)
      plan.repo == nil and here != nil and Enum.all?(said, &inside?(here, &1, run)) -> find_repo(plan, run)
      true -> {:error, "#{hd(said)} isn't in the folders Whittle looks in. To add one: whittle folders ~/code"}
    end
  end

  defp asked({:choose, found, names}, plan), do: {:choose, %{found | request: plan.request}, names}
  defp asked({:ok, found}, plan), do: {:ok, %{found | request: plan.request}}
  defp asked(error, _), do: error

  # "lib/app" can be a folder in this repository, and "ana/login" a branch.
  defp inside?(here, name, run) do
    File.exists?(Path.join(here, name)) or
      match?({_, 0}, run.(Share.program("git"), ["-C", here, "rev-parse", "--verify", "--quiet", "refs/heads/" <> name]))
  end

  defp one_at_a_time(said), do: "Ask about one repository at a time: #{Enum.join(said, " or ")}."

  defp find_repo(plan, run) do
    if uses?(plan, ["{repo}", "{slug}"]) do
      repos = Repos.all(run, plan.kit["holds"])
      here = Repos.here(run)
      here = if plan.kit["holds"] && not Enum.any?(repos, fn {_, path} -> path == here end), do: nil, else: here

      found =
        if plan.repo do
          for {name, path} <- repos, plan.repo in [name, path], do: path
        else
          # A repository called supabase isn't what "supabase status" is about.
          for {name, path} <- Repos.named(repos, plan.request),
              name not in plan.kit["names"] or plan.request =~ ~r/\brepo/i,
              do: path
        end

      case {Enum.uniq(found), repos} do
        {[path], _} -> slug(%{plan | repo: path}, run)
        {_, _} when here != nil and plan.repo in [nil, here] and found == [] -> slug(%{plan | repo: here}, run)
        {_, []} -> {:error, "Say where your Git repositories are: whittle folders ~/code"}
        {[], _} -> {:choose, Map.put(plan, :choosing, "repo"), repos |> Enum.map(&elem(&1, 0)) |> Enum.sort()}
        {some, _} -> {:choose, Map.put(plan, :choosing, "repo"), for({name, path} <- repos, path in some, do: name)}
      end
    else
      {:ok, plan}
    end
  end

  defp slug(plan, run) do
    if uses?(plan, ["{slug}"]) do
      case Repos.slug(plan.repo, run) do
        nil -> {:error, "#{Path.basename(plan.repo)} isn't on GitHub."}
        slug -> {:ok, Map.put(plan, :slug, slug)}
      end
    else
      {:ok, plan}
    end
  end

  defp count(%{command: %{"count" => true}, count: nil} = plan) do
    words = Regex.scan(~r/\w+/, String.downcase(plan.request)) |> List.flatten()
    digits = for w <- words, w =~ ~r/^\d+$/, do: String.to_integer(w)
    spelled = for w <- words, i = Enum.find_index(@counts, &(&1 == w)), do: i
    count(%{plan | count: List.first(digits ++ spelled) || -1})
  end

  defp count(%{command: %{"count" => true}, count: n}) when n not in 0..20, do: {:error, "How many? From 0 to 20."}
  defp count(plan), do: {:ok, plan}

  # A number is enough to look at something. Only a change needs to know it's there.
  defp target(%{command: %{"change" => change} = command, target: target} = plan, run) when change != true do
    number =
      if target,
        do: Regex.run(~r/\A#?(\d+)\b/, target),
        else: Regex.run(~r/(?:\bprs?|\bpull requests?|\bissues?|\bruns?|#)\s*#?(\d+)\b/i, plan.request)

    cond do
      number && "{id}" in (command["run"] || []) ->
        {:ok, %{plan | target: Enum.at(number, 1)}}

      String.contains?(JSON.encode!(command["send"]), "\"{issue}\"") && issue(plan) ->
        {:ok, %{plan | target: issue(plan)}}

      true ->
        target(%{plan | command: Map.put(command, "change", true)}, run) |> put_back(command)
    end
  end

  # It must be one that's really there, so nothing else can be slipped in.
  defp target(%{command: %{"target" => kind}} = plan, run) do
    case listed(plan.kit["lists"][kind], plan, run) do
      {out, 0} ->
        names =
          out
          |> Output.lines()
          |> String.split("\n", trim: true)
          |> Enum.map(&(&1 |> String.split() |> Enum.join(plan.kit["join"] || " ")))

        case if(plan.target, do: Enum.filter(names, &(plan.target in [&1, id(&1)])), else: mentioned(names, subject(plan))) do
          [name] -> {:ok, %{plan | target: name}}
          _ when names == [] -> {:error, "There's nothing to choose from."}
          [] -> {:choose, plan, Enum.sort(names)}
          some -> {:choose, plan, Enum.sort(some)}
        end

      {out, _} ->
        {:error, trouble(plan.kit, out)}
    end
  end

  defp target(plan, _), do: {:ok, plan}

  defp listed(%{"run" => ["curl", url]} = list, plan, run) do
    with {:ok, out} <- go(Map.merge(plan, site(url, list["send"], plan)) |> Map.put(:command, list), run),
         do: {out, 0},
         else: ({:error, why} -> {why, 1})
  end

  defp listed(argv, plan, run) do
    [program | args] = Enum.map(argv, &put(&1, plan))
    run.(Share.program(program), args)
  end

  defp put_back({ok, plan}, command) when is_map(plan), do: {ok, %{plan | command: command}}
  defp put_back({:choose, plan, names}, command), do: {:choose, %{plan | command: command}, names}
  defp put_back(error, _), do: error

  defp id(name), do: name |> String.split() |> hd()

  # "Supabase backups" isn't only about projects with supabase in their name.
  defp subject(plan) do
    (plan.kit["names"] || []) |> Enum.reduce(String.downcase(plan.request), &String.replace(&2, ~r/\b#{Regex.escape(&1)}\b/, " "))
  end

  # Those with the most of the request's words in their name.
  defp mentioned([only], _), do: [only]

  defp mentioned(names, request) do
    words =
      Regex.scan(~r/[\w.-]+/, String.downcase(request))
      |> List.flatten()
      |> Enum.filter(&(&1 =~ ~r/^\d+$/ or String.length(&1) > 1))

    scored =
      for name <- names,
          short = name |> String.split("/") |> List.last() |> String.downcase(),
          id = name |> String.split() |> hd() do
        {name,
         Enum.sum_by(
           words,
           &cond(
             do: (
               &1 in [short, id] -> 10
               &1 in String.split(short, ~r/[-_.:\s]+/) -> 2
               String.length(&1) > 2 and String.starts_with?(short, &1) -> 1
               true -> 0
             )
           )
         )}
      end

    best = scored |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)
    if best > 0, do: for({name, ^best} <- scored, do: name), else: []
  end

  defp put("{socket}", _), do: "unix://" <> Path.expand("~/.orbstack/run/docker.sock")
  defp put("{context}", plan), do: plan.context
  defp put("{repo}", plan), do: plan.repo
  defp put("{slug}", plan), do: plan.slug
  # The number at the start, such as a pull request's.
  defp put("{id}", plan), do: Regex.run(~r/\A\d+/, plan.target) |> hd()
  # A Supabase project's id.
  defp put("{ref}", plan), do: Regex.run(~r/\A[a-z]{20}\b/, plan.target) |> hd()
  defp put("{text}", plan), do: plan.text
  defp put("{issue}", plan), do: issue(plan)
  defp put("{key}", plan), do: id(plan.target)
  defp put("{target}", plan), do: plan.target
  defp put("{namespace}", plan), do: plan.target |> String.split("/") |> hd()
  defp put("{name}", plan), do: plan.target |> String.split("/") |> List.last()
  defp put("{count}", plan), do: "--replicas=#{plan.count}"
  defp put("repos/{slug}/" <> rest, plan), do: "repos/#{plan.slug}/#{rest}"
  defp put(word, _), do: word

  ## Showing

  defp lines({:numbers, item}), do: "#{item.title}: #{item.value}"
  defp lines({:list, items}), do: Enum.map_join(items, "\n", &"#{&1.title}: #{&1.value}")
  defp lines({:status, title, subtitle}), do: String.trim("#{title} #{subtitle}")

  # Some commands can't leave out the lines nobody asked for, so it's done here.
  defp hide(out, %{"hide" => pattern, "empty" => empty}) do
    case out |> String.split("\n", trim: true) |> Enum.reject(&(&1 =~ Regex.compile!(pattern))) do
      [_header, _ | _] = lines -> Enum.join(lines, "\n")
      _ -> empty
    end
  end

  defp hide(out, _), do: out

  defp none("", %{"empty" => said}), do: said
  defp none(text, _), do: none(text)
  defp none(""), do: "Nothing to show."
  defp none(text), do: text

  defp trouble(kit, out) do
    if out =~ "Metrics API not available",
      do: "This cluster doesn't measure CPU and memory. That needs the Kubernetes metrics-server add-on.",
      else: failed(kit, out)
  end

  defp failed(kit, out) do
    if out =~
         ~r/supabase start|No such container: supabase|connect to the docker|docker daemon|was refused|no such host|Unable to connect|i\/o timeout/i,
       do: kit["off"] || out,
       else: out |> reason() |> String.trim() |> String.slice(0, 500)
  end

  # GitHub gives its reasons as JSON.
  defp reason(out) do
    case Regex.run(~r/\A\{"message":"([^"]+)"/, out) do
      [_, message] -> message
      nil -> out
    end
  end

  defp quoted(word), do: if(word =~ ~r/\A[\w@%+=:,.\/-]+\z/, do: word, else: "'" <> String.replace(word, "'", "'\\''") <> "'")

  # Where there are no programs to start, such as an iPhone, the app answers for the ones it
  # can (`config :whittle, :programs`, a function of program and args giving {out, status},
  # or nil for one it can't). Elsewhere it's never set.
  defp run(program, args) do
    case Application.get_env(:whittle, :programs) do
      nil -> start(program, args)
      programs -> programs.(program, args) || start(program, args)
    end
  end

  # With something only that program should know.
  defp start({program, env}, args) do
    System.cmd(program, args, stderr_to_stdout: true, env: env)
  rescue
    _ -> {"#{Path.basename(program)} isn't installed.", 1}
  end

  # Git, whatever the repository's own settings say. Repos runs it through here too.
  defp start(@git, args), do: start({@git, Share.git_env()}, Share.git(args))

  # Supabase's tool leaves a folder wherever it's run, so that's somewhere of Whittle's own.
  defp start("supabase" = program, args) do
    dir = Path.join(Models.home(), "tmp")
    File.mkdir_p!(dir)
    System.cmd(program, args, stderr_to_stdout: true, cd: dir)
  rescue
    _ -> {"supabase isn't installed.", 1}
  end

  defp start(program, args) do
    System.cmd(program, args, stderr_to_stdout: true)
  rescue
    _ -> {"#{Path.basename(program)} isn't installed.", 1}
  end
end
