defmodule Whittle.TUI.Effects do
  @moduledoc """
  What `whittle tui`'s effects do (see `Whittle.TUI.State`), each by the code
  its command uses: removing is `whittle remove`, teaching, starting a model
  and forgetting are `whittle retro teach`, `new` and `forget`, run through
  `Whittle.CLI.command/1`, and adding is `whittle add`'s own steps, in
  `Whittle.Share`, with the same summary and question.

  A setting is changed with what its command calls (see `set/2`), so it's
  checked the same way and says the same.

  Adding a model with a lab shows all `whittle add` shows about what its lab
  runs, to scroll through, and asks the same question. A chain whose steps
  aren't added shows and asks about them with it.

  Once models have changed, `offers/3` says what could be done next, each a
  question that's only acted on with a yes: installing what a lab needs, with
  mise or Homebrew, or what it uses, with npm; getting the shared adapters
  again, if they failed; and teaching the orchestrator, which trains on this Mac, so it's only offered with whether the Mac is fit for it
  now, and only starts if it is.

  Long work reports how far it's got with `Whittle.Progress`, which
  `Whittle.TUI.View` shows. Each returns what `Whittle.TUI.State.got/2` takes.
  """
  alias Whittle.{CLI, Jobs, Lab, Models, Orchestrator, Preflight, Progress, Projects, Share}
  alias Whittle.TUI.Data

  def run({:load, :installed}), do: {:installed, Data.installed()}
  def run({:load, :index}), do: {:index, Whittle.Index.all()}
  def run({:load, :retro}), do: {:retro, Data.retro()}

  def run({:load, :settings}) do
    {:settings, Data.settings()}
  rescue
    e -> {:settings, {:error, "Couldn't read the settings: #{Exception.message(e)}"}}
  end

  # Only read, through the eval store, which doesn't make evals.db if there's none.
  def run({:load, :evals}) do
    {:evals, Data.evals()}
  rescue
    e -> {:evals, {:error, "Couldn't read evals.db: #{Exception.message(e)}"}}
  end

  def run({:load, :memory}) do
    case Whittle.Memory.all() do
      {:ok, memories} -> {:memory, memories}
      {:error, why} -> {:memory, {:error, why}}
    end
  rescue
    e -> {:memory, {:error, "Couldn't read memory.db: #{Exception.message(e)}"}}
  end

  def run({:load, :jobs}) do
    {:jobs, Data.jobs()}
  rescue
    e -> {:jobs, {:error, "Couldn't read the jobs: #{Exception.message(e)}"}}
  end

  def run({:load, :projects}), do: {:projects, Data.projects()}

  # What was typed comes back with it, so it isn't lost when it can't be kept.
  def run({:save_project, input, given}) do
    given = Map.update!(given, "folders", &String.split(&1, "\n"))
    {:saved_project, input, if(input.project == :new, do: Projects.add(given), else: Projects.put(input.project, given))}
  end

  def run({:remove_project, id}) do
    said =
      with {:ok, p} <- Projects.remove(id), do: {:ok, "#{p["name"]} is removed. Its chats, folders and memories are still there."}

    {:done, "Removing a project", said, [:projects, :chat]}
  end

  def run(:their_projects), do: {:their_projects, Projects.theirs()}

  def run({:bring_projects, projects}) do
    said = with {:ok, new} <- Projects.bring(projects), do: {:ok, "Brought over #{Enum.map_join(new, ", ", & &1["name"])}."}
    {:done, "Whittle Assistant's projects", said, [:projects, :chat]}
  end

  def run({:mouse, on}) do
    Whittle.TUI.mouse(on)
    {:flash, if(on, do: "Clicks work again.", else: "The mouse selects text again. /mouse to click.")}
  end

  def run({:open_picture, picture}),
    do: {:flash, with(:ok <- Whittle.ACP.Picture.open(picture), do: "Opened it.", else: ({:error, why} -> why))}

  # What a command that only reads says.
  def run({:read, title, args}), do: {:done, title, CLI.command(args), []}

  def run({:load, :chat}), do: {:chats, Data.chats(File.cwd!())}

  def run({:job, :pause, id}), do: {:job_said, Jobs.pause(id)}
  def run({:job, :resume, id}), do: {:job_said, Jobs.resume(id)}
  def run({:job, :cancel, id}), do: {:job_said, Jobs.cancel(id)}

  def run({:draft_job, [at, what, folder]}),
    do: {:drafted_job, Jobs.draft(%{"when" => at, "what" => what, "folder" => if(folder != "", do: Path.expand(folder))})}

  def run({:set_job, job}),
    do: {:job_said, with({:ok, job} <- Jobs.set(job), do: {:ok, "Set for #{job["when"]["says"]}."})}

  def run({:job_now, id}) do
    case Jobs.get(id) do
      nil -> {:done, "That didn't work", {:error, "That job is gone."}, [:jobs]}
      job -> {:job_ran, Jobs.now(job)}
    end
  end

  def run({:forget_memory, id}) do
    said = with :ok <- Whittle.Memory.forget(id), do: {:ok, "Forgotten."}
    {:done, "Forgetting memory #{id}", said, [:memory]}
  end

  # A setting, changed as its command changes it. `:tui_set` is for tests, as a setting may stop a server.
  def run({:setting, key, value}) do
    set = Application.get_env(:whittle, :tui_set, &set/2)
    {:set, key, value, set.(key, value)}
  end

  def run({:load, :stats}) do
    # Only what the Stats screen shows: what might take a missed request is the Retro screen's.
    summary = Whittle.Stats.Query.summary(days: 7, limit: 20, suggest: fn _ -> nil end)
    {:stats, {:ok, Map.put(summary, :sessions, Whittle.Stats.Query.sessions(days: 7))}, System.os_time(:second)}
  rescue
    e -> {:stats, {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}, System.os_time(:second)}
  end

  def run({:session, id}) do
    case Whittle.Stats.Query.session(id) do
      nil -> {:session, id, {:error, "It isn't kept any more."}}
      session -> {:session, id, {:ok, session}}
    end
  rescue
    e -> {:session, id, {:error, "Couldn't read Whittle's stats: #{Exception.message(e)}"}}
  end

  def run({:details, name}), do: {:details, name, with({:ok, m} <- Models.find(name), do: {:ok, details(m)})}

  def run({:fetch, name, :details}) do
    {:details, name,
     with({:ok, [model]} <- one(Share.fetch(name)), do: {:ok, "Not added yet. To add it: a\n\n" <> details(model)})}
  end

  def run({:fetch, name, :add}) do
    {:prepared, name,
     with {:ok, [model]} <- one(Share.fetch(name)),
          {:ok, steps} <- steps(model) do
       models = steps ++ [model]
       asked = Enum.map(models, &Share.asking/1)
       about = Enum.map_join(asked, "\n\n", &elem(&1, 0))

       question =
         case models do
           [_] ->
             asked |> hd() |> elem(1)

           _ ->
             "Only add models from people you trust. Add #{name}, and #{Enum.map_join(steps, ", ", & &1["name"])}, which it uses?"
         end

       {:ok, %{models: models, about: about, question: question}}
     end}
  end

  def run({:add, models}) when is_list(models) do
    {added, said} =
      Enum.reduce_while(models, {[], []}, fn model, {added, said} ->
        Progress.line("Adding #{model["name"]}…")

        case Share.add(model, lab: :agreed) do
          {:ok, message} -> {:cont, {[model["name"] | added], [message | said]}}
          {:error, why} -> {:halt, {added, ["#{model["name"]}: #{why}" | said]}}
        end
      end)

    added = Enum.reverse(added)
    adapters = Share.after_adding(added)
    lines = Enum.reverse(said) ++ adapters
    result = if length(added) == length(models), do: {:ok, Enum.join(lines, "\n")}, else: {:error, Enum.join(lines, "\n")}
    {:done, "Adding #{List.last(models)["name"]}", result, [:installed], offers(added, adapters)}
  end

  def run({:remove, name}), do: {:done, "Removing #{name}", unsaid(CLI.command(["remove", name])), [:installed], offers([])}

  # Whether to teach the orchestrator is asked once teaching's done on Retro (see `Whittle.TUI.State`), not after each.
  def run({:teach, name, ids}) do
    {:done, "Teaching #{name}", unsaid(CLI.command(["retro", "teach", name | Enum.map(ids, &to_string/1)])), [:retro, :installed],
     offers([], [], teach: false)}
  end

  def run(:teach_offers), do: {:offered, offers([])}
  def run(:retrain_offers), do: {:offered, retrain_offers()}
  def run(:stop_models), do: {:flash, Application.get_env(:whittle, :tui_stop, &Whittle.Engine.stop_everything/0).()}

  # The large model's suggestion for a model, as `whittle retro NAME` asks for it. `:tui_suggest` is for tests.
  def run({:suggest, name}) do
    suggest = Application.get_env(:whittle, :tui_suggest, &Whittle.Retro.suggestion/2)
    {:suggested, name, suggest.(name, &Progress.line/1)}
  end

  # What was kept of it, as `whittle retro NAME` keeps it on a yes, and what wasn't, as it notes a no.
  def run({:keep, name, change, scores}) do
    Whittle.Stats.training("retro #{name}", scores: scores, kept: true)

    said =
      with :ok <- Whittle.Retro.keep(name, change),
           do:
             {:ok,
              "Kept. #{name} uses them from its next answer. To put it back: u on #{name} here, or whittle retro undo #{name}"}

    {:done, "#{name}'s new words", said, [:retro]}
  end

  def run({:not_kept, name, scores}) do
    Whittle.Stats.training("retro #{name}", scores: scores, kept: false)
    :noted
  end

  def run({:undo, name}), do: {:done, "Putting #{name} back", Whittle.Retro.undo(name), [:retro]}

  def run(:stats_on), do: {:done, "Noting what Whittle does", CLI.command(["stats", "on"]), [:stats]}

  def run({:new, name, about, ids}),
    do:
      {:done, "Starting #{name}", CLI.command(["retro", "new", name | Enum.map(ids, &to_string/1)] ++ ["--about", about]),
       [:retro, :installed]}

  def run({:forget, ids}) do
    said =
      case CLI.command(["retro", "forget" | Enum.map(ids, &to_string/1)]) do
        :ok -> {:ok, "Forgotten."}
        other -> other
      end

    {:done, "Forgetting", said, [:retro]}
  end

  ## What's offered, once someone's said yes to it

  def run({:get_runtime, need, names}) do
    said = Lab.get(need)
    {:done, "Installing #{named(need)}", said, [:installed], if(match?({:ok, _}, said), do: offers(names), else: [])}
  end

  def run({:setup_lab, name}) do
    said = Share.install(name)
    {:done, "Installing what #{name}'s lab uses", said, [:installed], if(match?({:ok, _}, said), do: offers([name]), else: [])}
  end

  def run(:update) do
    lines = Whittle.Shared.sync(:all)

    said =
      cond do
        lines == [] -> {:ok, "The shared adapters pinned for your models are here, and up to date."}
        Enum.any?(lines, &String.starts_with?(&1, "Couldn't")) -> {:error, Enum.join(lines, "\n")}
        true -> {:ok, Enum.join(lines, "\n")}
      end

    {:done, "Getting the shared adapters", said, [:installed]}
  end

  # Teaching trains on this Mac, so it's only started if the Mac is fit for it now, whatever was said before.
  def run({:on_battery, effect}) do
    Preflight.on_battery(true)

    try do
      run(effect)
    after
      Preflight.on_battery(false)
    end
  end

  def run(:teach_orchestrator) do
    teach = Application.get_env(:whittle, :tui_teach_orchestrator, &Orchestrator.Teach.run/1)

    {:done, "Teaching the orchestrator", if_fit(fn -> teach.(say: &Progress.line/1, apply: false, write: false) end),
     [:installed]}
  end

  defp if_fit(teach) do
    case unfit() do
      [] -> teach.()
      failed -> {:error, "It didn't start, as the Mac isn't fit for it now. " <> because(failed)}
    end
  end

  @doc """
  Changes a setting on the Settings screen with what its command calls, so it's
  checked the same way and says the same: `whittle auto on|off`, `orchestrator on|off`, `mcp
  web`, `serve specialists`, `stats on|off` and `keep DAYS`, `engine idle
  MINUTES`, `large default NAME`, `large effort NAME LEVEL` (the default's) and `websearch URL|parallel`.
  """
  def set(:auto, on) when is_boolean(on), do: Whittle.Auto.set(on)
  def set(:orchestrator, on) when is_boolean(on), do: Orchestrator.set(on)
  def set(:serve_specialists, on) when is_boolean(on), do: Whittle.Service.Specialists.set(on)
  def set(:stats, on) when is_boolean(on), do: Whittle.Stats.set(on)
  def set(:stats_keep, days), do: Whittle.Stats.keep(days)
  def set(:engine_idle, minutes), do: Whittle.Engine.idle(minutes)
  def set(:large_default, name), do: Whittle.Teacher.make_default(name)
  def set(:large_effort, level), do: Whittle.Teacher.effort(Whittle.Teacher.default(), level)
  def set(:websearch, :parallel), do: Whittle.ACP.Web.use(nil)
  def set(:websearch, url) when is_binary(url), do: Whittle.ACP.Web.use(url)
  def set(key, _), do: {:error, "That's changed in a terminal: whittle settings says how. (#{key})"}

  @teachable [
    {"orchestrator", "up to 90 minutes", :teach_orchestrator}
  ]

  @doc "What the details of a model say: what `whittle show` does, and what it can do, as `whittle add` shows it."
  def details(%{"draft" => true} = m), do: CLI.Models.shown(m)

  def details(m) do
    can =
      case m |> Share.summary() |> String.split("\n") do
        [_about | rest] when rest != [] -> ["What it can do" | rest]
        _ -> []
      end

    Enum.join([CLI.Models.shown(m) | if(can == [], do: [], else: [Enum.join(can, "\n")])], "\n\n")
  end

  ## What's offered

  @doc """
  What could be done next, now that the models `names` were added, or others
  changed, each `{:confirm, question}` to answer with y or n, or `{:message,
  what}` for what can't be done now, as `Whittle.TUI.State` shows them:

    * what a lab needs, such as Elixir, isn't on this Mac: install it with
      mise, or else Homebrew, naming the command, if either is here
    * what a lab uses isn't installed yet: install it from its lockfile with npm
    * a shared adapter couldn't be got (`adapters`, what `Share.after_adding/1`
      said): try again, as `whittle update` does
    * the orchestrator is out of date: teach it, saying whether the Mac is fit
      for it now, and roughly how long it takes; if it isn't fit,
      only why not

  `teach: false` leaves out teaching the orchestrator. `:status`, as `Whittle.Lab.status/1`, `:installer`, as `Whittle.Lab.installer/1`,
  `:unfit`, the Preflight checks that fail, and `:changed`, what
  `Whittle.CLI.Terminal.changed/0` says, are for tests.
  """
  def offers(names, adapters \\ [], opts \\ []) do
    models = for name <- names, {:ok, %{"lab" => _} = m} <- [Models.find(name)], do: {m, (opts[:status] || (&Lab.status/1)).(m)}

    needs =
      for {m, {:needs, need}} <- models, reduce: %{} do
        acc -> Map.update(acc, need, [m["name"]], &(&1 ++ [m["name"]]))
      end

    runtimes = for {need, names} <- needs, offer = runtime_offer(need, names, opts), do: offer
    labs = for {m, :uninstalled} <- models, do: lab_offer(m["name"])
    again = if Enum.any?(adapters, &(&1 =~ "whittle update")), do: [update_offer()], else: []
    changed = if opts[:teach] == false, do: [], else: Keyword.get_lazy(opts, :changed, &CLI.Terminal.changed/0)

    teach =
      @teachable
      |> Enum.filter(fn {what, _, _} -> Enum.any?(changed, &(&1 =~ "whittle #{what} teach")) end)

    unfit = if teach == [], do: [], else: Keyword.get_lazy(opts, :unfit, &unfit/0)
    runtimes ++ labs ++ again ++ Enum.map(teach, &teach_offer(&1, unfit))
  end

  defp runtime_offer(need, names, opts) do
    with %{shown: shown, takes: takes} <- (opts[:installer] || (&Lab.installer/1)).(need) do
      {:confirm,
       %{
         title: "Install #{named(need)} now?",
         lines: [
           "Whittle didn't find #{need} for #{Enum.join(names, " and ")}'s lab: not on PATH, nor where mise, asdf or Homebrew put it.",
           "",
           "Whittle runs:  #{shown}",
           "It takes #{takes}, and what it prints is shown as it goes. Then it looks for #{need} again."
         ],
         yes: "install it",
         effect: {:get_runtime, need, names},
         doing: "Installing #{named(need)}",
         job: true
       }}
    end
  end

  defp lab_offer(name) do
    {:confirm,
     %{
       title: "Install what #{name}'s lab uses?",
       lines: [
         "#{name}'s lab uses packages its package-lock.json pins, which aren't installed yet.",
         "",
         "Whittle runs:  npm ci --ignore-scripts",
         "Only what the lockfile pins is installed, into Whittle's copy of #{name}, and nothing it installs is run while that's done, as whittle setup #{name} does."
       ],
       yes: "install them",
       effect: {:setup_lab, name},
       doing: "Installing what #{name}'s lab uses",
       job: true
     }}
  end

  defp update_offer do
    {:confirm,
     %{
       title: "Try getting the shared adapters again?",
       lines: [
         "Models work by their rules without them. They're downloaded again and checked against the index, as whittle update does."
       ],
       yes: "try again",
       effect: :update,
       doing: "Getting the shared adapters",
       job: true
     }}
  end

  @doc """
  Teaching the orchestrator again, whenever it's asked for: what it would take, whether it's out of date, and whether the Mac is fit now.
  The same options as `offers/3` for tests.
  """
  def retrain_offers(opts \\ []) do
    changed = Keyword.get_lazy(opts, :changed, &CLI.Terminal.changed/0)
    unfit = Keyword.get_lazy(opts, :unfit, &unfit/0)

    for {what, takes, effect} <- @teachable do
      stale? = Enum.any?(changed, &(&1 =~ "whittle #{what} teach"))
      offer = teach_offer({what, takes, effect}, unfit)
      if stale?, do: offer, else: again(offer, what)
    end
  end

  # Up to date, it's taught again only because they asked: said so.
  defp again({:confirm, c}, what) do
    {:confirm,
     %{
       c
       | title: if(c.title =~ "on battery", do: "Teach the #{what} again, on battery?", else: "Teach the #{what} again?"),
         lines: ["The #{what} is up to date: teaching it again only helps if what it's taught from changed." | tl(c.lines)]
     }}
  end

  defp again({:message, m}, what),
    do: {:message, %{m | title: "The #{what} can't be taught now", lines: tl(m.lines)}}

  defp teach_offer({what, takes, effect}, []) do
    {:confirm,
     %{
       title: "Teach the #{what} now?",
       lines: [
         "The #{what} is out of date: what it chooses between has changed since it was taught.",
         "",
         "Teaching it trains a model on this Mac, for #{takes}. The Mac is fit for it now: plugged in, charged, with enough memory free and no other large model running.",
         "It stops if that changes, and what it learns is only used if it scores at least as well. Esc hides it while it runs.",
         "Or later, in a terminal: whittle #{what} teach"
       ],
       yes: "teach it",
       effect: effect,
       doing: "Teaching the #{what}",
       job: true
     }}
  end

  defp teach_offer({what, takes, effect}, unfit) when is_list(unfit) and unfit != [] do
    if Preflight.only_unplugged?(unfit), do: battery_offer(what, takes, effect), else: unfit_offer(what, takes, unfit)
  end

  # Unplugged is all that's in the way: it's theirs to say.
  defp battery_offer(what, takes, effect) do
    {:confirm,
     %{
       title: "Teach the #{what} on battery?",
       lines: [
         "The #{what} is out of date: what it chooses between has changed since it was taught.",
         "",
         "The Mac is unplugged. Teaching it trains a model on this Mac, for #{takes}, which drains the battery and runs slower than plugged in.",
         "It still needs enough charge to start, and stops below 30%. What it learns is only used if it scores at least as well.",
         "Or later, plugged in, or in a terminal: whittle #{what} teach --on-battery"
       ],
       yes: "teach on battery",
       effect: {:on_battery, effect},
       doing: "Teaching the #{what}",
       job: true
     }}
  end

  defp unfit_offer(what, takes, unfit) do
    {:message,
     %{
       title: "The #{what} is out of date",
       lines:
         [
           "What it chooses between has changed since it was taught. Teaching it trains a model on this Mac, for #{takes}, and it can't start now:",
           ""
         ] ++
           Enum.map(unfit, &"  #{&1.name}: #{&1.detail}. #{&1.next}.") ++
           ["", "Once it can: whittle #{what} teach, in a terminal. Or teach, add or remove a model here, to be asked again."]
     }}
  end

  # The Preflight checks that fail now. `:tui_preflight` is for tests.
  defp unfit, do: Enum.reject(Application.get_env(:whittle, :tui_preflight, &Preflight.checks/0).(), & &1.ok)

  defp because(failed), do: Enum.map_join(failed, " ", &"#{&1.name}: #{String.downcase(&1.detail)}.")

  @doc "What a lab needs, as it's called."
  def named("node"), do: "Node"
  def named("elixir"), do: "Elixir"
  def named("rustc"), do: "Rust"
  def named("swiftc"), do: "Xcode"
  def named(need), do: need

  # Without the line saying the orchestrator is out of date, as it's offered instead.
  defp unsaid({:ok, text}) when is_binary(text) do
    changed = CLI.Terminal.changed()
    {:ok, text |> String.split("\n") |> Enum.reject(&(&1 in changed)) |> Enum.join("\n") |> String.trim_trailing()}
  end

  defp unsaid(other), do: other

  defp one({:ok, [_]} = one), do: one
  defp one({:ok, _}), do: {:error, "It's more than one model. Add it from the command line: whittle add NAME"}
  defp one(error), do: error

  # A chain's steps that aren't added yet, from the index, so they're read and agreed to with it.
  defp steps(%{"kind" => "chain"} = m) do
    Whittle.Chain.missing(m)
    |> Enum.reduce_while({:ok, []}, fn name, {:ok, acc} ->
      case one(Share.fetch(name)) do
        {:ok, [step]} -> {:cont, {:ok, acc ++ [step]}}
        {:error, why} -> {:halt, {:error, "#{m["name"]} uses #{name}, which couldn't be found: #{why}"}}
      end
    end)
  end

  defp steps(_), do: {:ok, []}
end
