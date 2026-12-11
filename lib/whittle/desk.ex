defmodule Whittle.Desk do
  @moduledoc """
  Decides what becomes of what's said in Pi, and Pi does as it's told.

  Pi says what was typed, and is given one step: show this, choose one of these,
  run this Git command where you are, wait, or pass it to the large model. After
  some steps it comes back with `again`, and whatever was asked for.

  Beside a sandboxed Pi (`guarded`), what's said may come from its agent, and so
  may any answer. So what isn't
  plainly harmless is asked first, and only an answer from Pi itself counts: see
  `Whittle.Consent`.
  """
  alias Whittle.{Cleaner, Connect, Consent, Decide, Jq, Kit, Large, Look, Models, Router, Runner, Screen, Widgets}

  # These need nothing but this Mac.
  @on_this_mac ~w(mac bluetooth docker k8s timezone git schedule)

  # Work for a large model, whatever else it mentions.
  @work ~r/\b(fix|implement|write|draft|refactor|edit|tests?|debug|explain|cod(e|ing)|files?|functions?|class|modules?|bugs?|why|should|(?<!my )review|docs?|document|readme|design|plan|change|add|create|make|update|build|install|remove|rename|compare|summari[sz]e|help|improve|how (to|do|does|can|would|could|should)|(this|the|our|my) (project|app|library|codebase)|and then|script|dockerfile|compose|yaml|manifest)\b/i

  @reminding ~r/\A\W*(please\s+|can you\s+)?(remind|notify) me\b|\bset (a|an) (reminder|alarm)\b|\bmy (reminders|alarms|scheduled)\b/i
  @hiding ~r/\b(hide|redact|mask|clean|strip)\b.*\b(private|secrets?|personal|names)\b/i
  @written ~r/\bemojis?\b|\b(names?|call)\b.*\b(project|app|bot|tool|database|service)\b|\b(jq|curl) (command|one-liner)\b|\bcommand\b.*\b(jq|curl)\b/i
  @words %{"clean" => "leak-guard", "widget" => "widget-maker"}

  @doc "Whether a request is short and plain enough that a small model may be all it needs."
  def quick?(request) do
    length(String.split(request)) in 2..14 and String.length(request) <= 120 and
      not String.contains?(request, ["\n", "`"]) and not (request =~ @work)
  end

  @doc """
  The next step, as a map with `do`. `said` has string keys:

    * `text`, and `folder`, where Pi is
    * `want`, "small" or "large" if they said which
    * `from`, "model" if a model asked, and not a person
    * `ui`, whether Pi can ask anything
    * whatever was in `again`, and `data`, `target` or `repo` if that was asked for

  Options: `:guarded`, and `:trusted`, when it's surely Pi. The rest are for tests.
  """
  def turn(said, opts \\ []) do
    s = Map.merge(%{"want" => nil, "from" => "user", "folder" => nil, "ui" => true}, said)
    opts = Keyword.merge(defaults(), opts)
    # From anywhere else in the sandbox, these could be its agent answering for you.
    s = if opts[:guarded] and (not opts[:trusted] or s["from"] == "model"), do: Map.drop(s, ~w(yes allow online connect)), else: s

    case s["want"] do
      "large" -> large(s, opts)
      want -> with({:large, why} <- small(s, opts), do: if(want == "small", do: stop(why), else: large(s, opts)))
    end
  end

  defp defaults do
    [
      guarded: false,
      get: &Models.get/1,
      claim: &Kit.claim/1,
      sort: &Runner.sort/1,
      plan: &Kit.plan/2,
      go: &Kit.go/1,
      ask: &ask/2,
      trusted: false,
      allowed?: &Consent.allowed?/1,
      allow: &Consent.allow/2,
      connected?: &Connect.connected?/1,
      connect: &Connect.open/1,
      needed: &needed/1,
      status: &Large.status/0,
      start: &Large.start/0,
      stop: &Large.stop/0
    ]
  end

  defp needed(name), do: Kit.all() |> Enum.find(%{}, &(&1["name"] == name)) |> Connect.needed()

  ## Steps

  defp show(text), do: %{do: "show", text: text}
  defp stop(text), do: %{do: "stop", text: text}

  # What Pi sends back, with what it was asked for.
  defp again(s, more), do: Map.merge(Map.take(s, ~w(text want model command target repo count file)), more)

  ## The large model

  # Outside a sandbox, Pi has a model of its own.
  defp large(s, opts), do: if(opts[:guarded], do: larger(s, opts), else: pass(s))

  defp larger(%{"text" => "stop", "want" => "large"}, opts) do
    case opts[:stop].() do
      %{stopping: true} -> stop("The large model is stopping.")
      %{state: :up} -> stop("The large model was started elsewhere, so it's still running.")
      _ -> stop("The large model isn't running.")
    end
  end

  defp larger(%{"text" => "", "want" => "large"}, opts) do
    stop(
      "The large model is #{case opts[:status].().state do
        :up -> "running"
        :starting -> "starting"
        _ -> "not running"
      end}."
    )
  end

  defp larger(s, opts) do
    now = if s["start"] == true, do: opts[:start].(), else: opts[:status].()

    cond do
      now.state == :up -> pass(s)
      now.state == :starting -> %{do: "wait", text: "Starting the large model…", again: again(s, %{"started" => true})}
      s["started"] == true -> stop(String.trim("The large model didn't start.\n#{now[:why]}"))
      not now.can_start -> stop("The large model isn't running.")
      true -> start(s)
    end
  end

  defp start(s) do
    if s["ui"] == false,
      do: stop("The large model isn't running."),
      else: %{
        do: "confirm",
        title: "Start the large model?",
        text: "This needs it, and it isn't running. It takes a minute, and a lot of memory.",
        again: again(s, %{"start" => true})
      }
  end

  defp pass(s), do: %{do: "pass", text: s["text"]}

  ## The small ones

  defp small(s, opts) do
    if text = s["model"] == nil && Look.asked(s["text"]), do: show(text), else: asked(s, opts)
  end

  defp asked(s, opts) do
    {name, text} = which(s, opts)
    s = %{s | "text" => text}

    case name && opts[:get].(name) do
      nil ->
        {:large, "No small model does that. Try /large."}

      _ when name == "jq" ->
        file(s, name, &pick/2, opts)

      _ when name == "leak-guard" ->
        file(s, name, &clean/2, opts)

      _ when name == "widget-maker" ->
        widget(s, opts)

      _ when name == "screen-maker" ->
        stop("The screen-maker model lays out answers in Raycast. There's nothing for it to do in Pi.")

      {:ok, %{"kind" => "cli"}} ->
        kit(name, s, opts)

      {:ok, _} ->
        written(name, s, opts)

      _ ->
        {:large, "No small model does that. Try /large."}
    end
  end

  # Settled already, or the one they named, or the one it looks to be for.
  defp which(%{"model" => name, "text" => text}, _) when is_binary(name), do: {name, text}

  defp which(%{"want" => "small", "text" => text} = s, opts) do
    case String.split(text, ~r/\s+/, parts: 2) do
      [first, rest] ->
        name = @words[String.downcase(first)] || first
        # "Docker logs for web" says it with the rest. "Emoji a party" doesn't.
        named = match?({:ok, _}, opts[:get].(name))

        cond do
          not named -> {guess(s, opts), text}
          opts[:claim].(text) == name -> {name, text}
          true -> {name, rest}
        end

      _ ->
        {guess(s, opts), text}
    end
  end

  defp which(%{"text" => text} = s, opts), do: {guess(s, opts), text}

  defp guess(%{"text" => text, "want" => want}, opts) do
    cond do
      text =~ @hiding and named_file(text) != nil -> "leak-guard"
      text =~ ~r/\braycast widget\b/i or (want == "small" and text =~ ~r/\bwidget\b/i) -> "widget-maker"
      text =~ @reminding -> "schedule"
      short?(text) and text =~ ~r/\b(jq|curl) (command|one-liner)\b/i -> "shell-helper"
      short?(text) and text =~ @written -> text_model(text)
      json?(text) and (want == "small" or quick?(text)) -> "jq"
      want == "small" -> opts[:claim].(text) || Decide.pick(text, opts).model || text_model(text)
      true -> opts |> Keyword.take([:claim, :sort]) |> then(&Decide.pick(text, &1)) |> small_enough()
    end
  end

  # Beside a larger model, what'd need one is left to it.
  defp small_enough(%{needs: "large"}), do: nil
  defp small_enough(%{model: name}), do: name

  defp short?(text), do: String.length(text) <= 160 and not String.contains?(text, "\n")
  defp json?(text), do: String.ends_with?(String.downcase(named_file(text) || ""), ".json")

  defp text_model(text) do
    {name, _} = Router.pick(Router.build(), text)
    name
  end

  ## Those about a file

  defp named_file(text) do
    case Regex.run(~r"(?<![\w/:])(~?[\w@./-]*[\w-]\.(?!com\b|org\b|io\b|dev\b)[A-Za-z]\w{0,9})(?![\w/])", text) do
      [_, file] -> file
      nil -> nil
    end
  end

  # Pi reads it, in its sandbox, as only that knows what it may.
  defp file(s, name, fun, opts) do
    file = s["file"] || named_file(s["text"])

    cond do
      is_binary(s["data"]) ->
        fun.(s, s["data"])

      file == nil ->
        stop("Say which file, such as: #{if name == "jq", do: "how many users in users.json", else: "clean notes.txt"}.")

      opts[:guarded] ->
        %{do: "read", file: file, again: again(s, %{"model" => name, "file" => file})}

      true ->
        read(s, name, file, fun)
    end
  end

  defp read(s, name, file, fun) do
    case File.read(Path.expand(file, s["folder"] || ".")) do
      {:ok, data} -> fun.(%{s | "text" => s["text"]} |> Map.put("file", file), data)
      # Packed into one file, Whittle only sees the folder it's run from.
      _ -> %{do: "read", file: file, again: again(s, %{"model" => name, "file" => file})}
    end
  end

  defp pick(s, data) do
    request = s["text"] |> String.replace(~r/\s*\b(in|from|of)?\s*#{Regex.escape(s["file"] || "")}/i, " ") |> String.trim()

    case Jq.ask(request, data, &System.cmd(&1, &2, stderr_to_stdout: true)) do
      {:ok, _, out} -> show(out |> Jq.shown() |> String.slice(0, 20_000))
      {:error, why} -> stop(why)
    end
  end

  defp clean(_, data) do
    found = Cleaner.clean(String.slice(data, 0, 100_000))
    hidden = Enum.map_join(found.hidden, ", ", fn {kind, n} -> "#{n} #{String.downcase(kind)}" end)

    show(
      "#{found.text}\n\nHidden: #{if hidden == "", do: "nothing", else: hidden}. #{found.warning} Check it before you share it."
      |> String.trim()
    )
  end

  ## Those that write a little text

  defp written(name, s, opts) do
    case opts[:ask].(s["text"], name) do
      {:ok, %{answer: answer}} -> show(answer)
      {:error, why} -> if s["want"] == "small", do: stop(why), else: {:large, why}
    end
  end

  defp ask(text, name) do
    # It stays, so the model needn't load again for the next.
    Runner.started()
    Runner.ask(text, model: name)
  end

  ## Widgets

  defp widget(s, opts) do
    text = String.replace(s["text"], ~r/\A(make|create|add|show|a|the|me|raycast|widget|of|for|with|\s)+/i, "")

    agreed(s, "A Raycast widget that shows: #{text}", opts, fn ->
      case Widgets.make(text) do
        {:ok, slot, names} -> show("Whittle #{slot} in Raycast now shows #{names |> List.wrap() |> Enum.join(", ")}.")
        {:choose, _, names} -> stop("Say which: #{names |> Enum.take(30) |> Enum.join(", ")}")
        {:error, why} -> stop(why)
      end
    end)
  end

  ## Those that run commands

  defp kit(name, s, opts) do
    cond do
      opts[:guarded] && name == "git" ->
        git(s, opts)

      opts[:guarded] && name == "curl" && s["from"] == "model" ->
        {:large, "Only the user can have that fetched. They can type: /small #{s["text"]}"}

      opts[:guarded] && not near?(name, s) && not online?(s, opts) ->
        going_online(s, opts)

      (host = opts[:needed].(name)) && not opts[:connected?].(host) ->
        connecting(host, s, opts)

      true ->
        planned(name, s, opts)
    end
  end

  # Supabase on this Mac isn't online.
  defp near?(name, s), do: name in @on_this_mac or name == "curl" or (name == "supabase" and s["text"] =~ ~r/\blocal(ly)?\b/i)

  defp online?(s, opts) do
    case {s["online"], opts[:allowed?].("online")} do
      {_, true} -> true
      {"Until Pi closes", _} -> opts[:allow].("online", :now) == :ok
      {"Always", _} -> opts[:allow].("online", :always) == :ok
      _ -> false
    end
  end

  # A model can't raise the question. Whoever it's working for can.
  defp going_online(%{"from" => "model"} = s, _),
    do: {:large, "That's online, and the user hasn't allowed it. They can type: /small #{s["text"]}"}

  defp going_online(%{"online" => _}, _), do: stop("")

  defp going_online(s, opts) do
    asking(s, opts, fn ->
      %{
        do: "choose",
        text: "Let Whittle look at your GitHub, Linear and Supabase? It never changes them. Pi's agent can look too.",
        names: ["Until Pi closes", "Always", "Not now"],
        key: "online",
        again: again(s, %{})
      }
    end)
  end

  # Whether there's anyone to ask, and it'd be them who answered.
  defp asking(s, opts, step) do
    cond do
      s["ui"] == false -> stop("That needs a yes, and there's nobody to ask. Nothing changed.")
      opts[:guarded] and not opts[:trusted] -> stop("That needs a yes, so ask for it in Pi.")
      true -> step.()
    end
  end

  ## Keys

  defp connecting(host, %{"from" => "model"} = s, _),
    do: {:large, "#{Connect.name(host)} isn't connected. The user can connect it by typing: /small #{s["text"]}"}

  defp connecting(host, %{"connect" => host} = s, opts) do
    case opts[:connect].(host) do
      :ok -> s |> Map.delete("connect") |> turn(Keyword.put(opts, :connected?, &(&1 == host or opts[:connected?].(&1))))
      {:error, why} -> stop(why)
    end
  end

  defp connecting(host, s, opts) do
    asking(s, opts, fn ->
      %{
        do: "confirm",
        title: "Connect #{Connect.name(host)}?",
        text: "You sign in on its site, in your browser. It's kept in your Keychain, and Pi never sees it.",
        busy: "Connecting #{Connect.name(host)}, in your browser…",
        again: again(s, %{"connect" => host})
      }
    end)
  end

  defp planned(name, s, opts) do
    chosen =
      for key <- [:command, :target, :repo, :count], value = s["#{key}"], is_binary(value) or is_integer(value), do: {key, value}

    # A repository that isn't named is the one Pi's in.
    if folder?(s["folder"]), do: Process.put(:whittle_folder, s["folder"])
    look = if s["from"] == "model", do: [look: true], else: []

    case opts[:plan].(s["text"], [model: name] ++ look ++ chosen) do
      {:ok, plan} -> ready(name, plan, s, opts)
      {:ask, plan} -> changing(plan, s, opts)
      {:choose, plan, names} -> choose(name, plan, names, s)
      {:none, why} -> {:large, why}
      # What's missing from these, they can say.
      {:error, why} when name in ["schedule", "curl"] -> stop(why)
      {:error, why} -> {:large, why}
    end
  end

  defp ready(name, plan, s, opts) do
    cond do
      plan[:key] && not opts[:connected?].(plan.key) -> connecting(plan.key, s, opts)
      not opts[:guarded] -> go(plan, opts)
      name == "supabase" and online_plan?(plan) -> if online?(s, opts), do: go(plan, opts), else: going_online(s, opts)
      harmless?(name, plan) -> go(plan, opts)
      true -> changing(plan, s, opts)
    end
  end

  defp online_plan?(%{command: %{"change" => true}}), do: false

  defp online_plan?(%{command: %{"run" => [program | _]}} = plan),
    do: program not in ["docker", "/usr/local/bin/docker"] and not inside?(plan)

  defp online_plan?(_), do: true

  # A folder of Pi's own could have a program do other things.
  defp inside?(%{command: %{"run" => run}}), do: Enum.any?(run, &String.contains?(&1, "{repo}"))
  defp inside?(_), do: false

  # Only this Mac's volume and the like, which are easily put back.
  defp harmless?(_, %{action: _}), do: true
  defp harmless?(_, %{command: %{"change" => true}}), do: false
  defp harmless?("curl", _), do: false
  defp harmless?(_, plan), do: not inside?(plan)

  defp changing(plan, s, opts) do
    key = if plan[:key], do: "\n(with your saved key for #{plan[:key]}, if there is one)", else: ""
    agreed(s, shown(plan) <> key, opts, fn -> go(plan, opts) end, plan)
  end

  defp shown(%{web: true, argv: argv, command: command} = plan) do
    url = Enum.find(argv, &(&1 =~ ~r{\Ahttps?://}))
    if url && !command["change"], do: "Fetch #{url}", else: Kit.shown(plan)
  end

  defp shown(plan), do: Kit.shown(plan)

  # Outside a sandbox, anyone can answer. Beside one, only Pi itself.
  defp agreed(s, shown, opts, fun, plan \\ nil) do
    site = if opts[:guarded], do: site(plan)

    cond do
      s["from"] == "model" and opts[:guarded] ->
        {:large, "That changes something, so only the user can ask. They can type: /small #{s["text"]}"}

      opts[:guarded] && easy?(plan) ->
        fun.()

      s["yes"] == true or s["allow"] == "Just once" or (site != nil and opts[:allowed?].(site)) ->
        fun.()

      site != nil and s["allow"] == "Always for #{site}" ->
        opts[:allow].(site, :always)
        fun.()

      s["allow"] != nil ->
        stop("")

      site ->
        asking(s, opts, fn ->
          names = ["Just once", "Always for #{site}", "Not now"]
          %{do: "choose", text: "#{shown}?", names: names, key: "allow", again: again(s, settled(plan))}
        end)

      true ->
        asking(s, opts, fn ->
          %{do: "confirm", title: "Run this?", text: shown, again: again(s, Map.merge(settled(plan), %{"yes" => true}))}
        end)
    end
  end

  # Reminders, clocks and Raycast's widgets only show things, and are easily put back.
  defp easy?(nil), do: true
  defp easy?(%{kit: %{"name" => "timezone"}}), do: true
  defp easy?(%{kit: %{"name" => "schedule"}, command: %{"name" => "remind"}}), do: true
  defp easy?(_), do: false

  # Somewhere that could be always allowed. Not with a key, or to send it something.
  defp site(%{web: true, argv: argv, command: command} = plan) do
    url = Enum.find(argv, &(&1 =~ ~r{\Ahttps://}))
    if url && !command["change"] && !plan[:key], do: URI.parse(url).host
  end

  defp site(_), do: nil

  # Agreeing to one thing mustn't become agreeing to another, so it's pinned down.
  defp settled(nil), do: %{"model" => "widget-maker"}

  defp settled(plan) do
    %{
      "model" => plan.kit["name"],
      "command" => plan.command["name"],
      "target" => plan[:target],
      "repo" => plan[:repo],
      "count" => plan[:count]
    }
  end

  defp choose(name, plan, names, s) do
    about = plan[:choosing] || "target"

    if s["from"] == "model" or s["ui"] == false,
      do: stop("It could be any of these, so say which: #{names |> Enum.take(30) |> Enum.join(", ")}"),
      else: %{
        do: "choose",
        text: "Which one?",
        names: names,
        key: about,
        again: again(s, %{"model" => name, "command" => plan.command["name"]})
      }
  end

  defp go(plan, opts) do
    case opts[:go].(plan) do
      {:ok, out} -> show(Screen.text(plan.command, out))
      {:error, why} -> stop(why)
    end
  end

  ## Git

  # A repository's own settings can have Git run programs. Pi's are written by its
  # agent, so a command is only chosen here, and run in there.
  defp git(s, opts) do
    folder = s["folder"]
    chosen = for key <- [:command], value = s["#{key}"], is_binary(value), do: {key, value}

    if folder?(folder) do
      case opts[:plan].(s["text"], [model: "git", run: here(folder)] ++ chosen) do
        {:ok, %{command: %{"change" => true}}} ->
          {:large, "Only looking is done here."}

        {:ok, plan} ->
          %{do: "run", argv: safe(plan.argv)}

        {:ask, %{command: %{"name" => name}}} when name in ["push", "pull", "fetch"] ->
          stop("Pi is offline, so run this yourself: git #{name}")

        {:ask, _} ->
          {:large, "That changes something. Try /large."}

        {:choose, _, _} ->
          {:large, "That changes something. Try /large."}

        {_, why} ->
          {:large, why}
      end
    else
      stop("Say which folder you're in.")
    end
  end

  # Pi runs it, so what keeps the repository from running programs goes with it.
  defp safe(["git" | args]), do: ["git" | Whittle.Share.git(args)]

  defp here(folder) do
    fn _program, args -> if List.last(args) == "--show-toplevel", do: {folder, 0}, else: {"", 1} end
  end

  defp folder?(folder), do: is_binary(folder) and Path.type(folder) == :absolute
end
