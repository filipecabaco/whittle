defmodule Whittle.CLI.Answer do
  @moduledoc "`whittle run`: which model takes a request, and what it says."
  import Whittle.CLI.Terminal
  import Whittle.CLI.Given
  alias Whittle.CLI.Handed
  alias Whittle.FileFacts
  alias Whittle.Shell.Trial

  alias Whittle.{
    Capabilities,
    Chain,
    Cleaner,
    Connect,
    Coordinator,
    Decide,
    Jq,
    Kit,
    Long,
    Look,
    Models,
    Orchestrator,
    Runner,
    Scan,
    Screen,
    Service,
    Stats,
    Teacher
  }

  @efforts Whittle.Large.Effort.scale()

  @settled [:command, :target, :repo, :count]

  def run(["run" | rest]) do
    case OptionParser.parse(rest,
           strict: [
             model: :string,
             file: :string,
             json: :boolean,
             raw: :boolean,
             why: :boolean,
             yes: :boolean,
             command: :string,
             target: :string,
             repo: :string,
             count: :integer,
             effort: :string
           ]
         ) do
      {opts, [request], []} ->
        # Stdin is only read when it's asked for: what starts Whittle may leave it open.
        with :ok <- effort_given(opts[:effort]), {:ok, facts} <- given(opts[:file]) do
          text = facts && facts.text
          opts = if facts, do: Keyword.put(opts, :facts, facts), else: opts
          # Noted as one request, whatever answers it (see `Whittle.Stats`). --why only looks.
          picks = if json?(text), do: Capabilities.name("jq")
          # Only a model named with --model is "named": JSON going to the one that picks from it is a rule.
          noted = [model: opts[:model] || picks, source: if(!opts[:model] and picks, do: :rule), stats: opts[:why] != true]

          Stats.request(:run, request, noted, fn ->
            cond do
              opts[:why] -> why(request, text, opts)
              is_binary(opts[:file]) and Scan.kind(opts[:file]) != nil and Scan.only_words?(request) -> own(text, opts)
              # What a command runs on, once it's settled, is only for a model that runs commands.
              Enum.any?(@settled, &opts[&1]) -> request |> Kit.plan(opts) |> raw(opts) |> doing(opts[:yes], opts[:json])
              jq = Capabilities.name("jq") -> jq(request, text, jq, opts)
              true -> running(request, text, opts)
            end
          end)
        end

      _ ->
        {:error, ~s(Try: whittle run "REQUEST")}
    end
  end

  def run([word | _]), do: Whittle.CLI.unknown(word)

  # JSON is for the jq model, when there is one.
  defp jq(request, text, jq, opts) do
    cond do
      opts[:model] in [nil, jq] and json?(text) -> picked(request, text, jq, opts)
      opts[:model] == jq -> {:error, ~s(#{jq} needs JSON. Try: whittle run "how many" --file data.json)}
      true -> running(request, text, opts)
    end
  end

  defp picked(request, text, jq, opts) do
    with {:ok, filter, out} <- Jq.ask(request, text, &System.cmd(&1, &2, stderr_to_stdout: true)) do
      answer = if opts[:raw], do: String.trim(out), else: Jq.shown(out)

      if opts[:json] do
        {:ok, JSON.encode!(%{model: jq, filter: filter, answer: answer})}
      else
        IO.puts(:stderr, "jq '#{filter}'")
        {:ok, answer}
      end
    end
  end

  defp running(request, text, opts) do
    case !opts[:model] && Whittle.Own.asked(request) do
      said when is_binary(said) -> own(said, opts)
      _ -> deciding(request, text, opts)
    end
  end

  # About Whittle itself, or what it never does: said at once, and nothing's run.
  defp own(said, opts) do
    Stats.saw(:answered, model: "whittle")
    if opts[:json], do: {:ok, JSON.encode!(%{model: "whittle", answer: said})}, else: {:ok, said}
  end

  defp deciding(request, text, opts) do
    d = run_decision(request, opts)

    cond do
      why = larger(d, opts) -> Handed.at_once(request, why, opts)
      d && Orchestrator.takes?(d) -> Handed.orchestrated(request, opts)
      true -> request |> picked_one(text, d, opts) |> unanswered(d, opts)
    end
  end

  # What came with it can need the large model, whoever the words alone are for. A model that was named is asked.
  defp larger(d, opts), do: if(opts[:facts] && !opts[:model], do: FileFacts.larger(opts[:facts], d && d.model))

  # What else it asked, that the model picked doesn't take, is said, never dropped.
  defp unanswered({:ok, answer}, %{also: [_ | _] = also}, opts) when is_binary(answer) do
    note = Whittle.Asks.note(also)

    case opts[:json] && JSON.decode(answer) do
      {:ok, %{} = said} -> {:ok, JSON.encode!(Map.merge(said, %{"unanswered" => also, "note" => note}))}
      _ -> {:ok, answer <> "\n\n" <> note}
    end
  end

  defp unanswered(said, _, _), do: said

  defp effort_given(level) when level in [nil | @efforts], do: :ok
  defp effort_given(_), do: {:error, "Say how much the large model thinks first with --effort: #{Enum.join(@efforts, ", ")}."}

  defp picked_one(request, text, d, opts) do
    name = opts[:model] || (d && d.model)
    named? = opts[:model] != nil

    # A model that runs commands may have one for it. If not, the others are asked.
    case {Models.find(name || ""), commanded(request, name, opts)} do
      {{:ok, %{"kind" => "chain"} = m}, _} -> chained(m, request, text, opts)
      {{:ok, %{"kind" => "tool", "own" => "clean"}}, _} when is_binary(text) -> cleaned(name, text, opts)
      {_, nil} -> answered(request, name, text, Keyword.put(opts, :decision, d))
      # Picked, not named, and it has no command for it: that's the pick being wrong, so it
      # moves up, never stops at "no command".
      {_, {:none, why}} when not named? -> moved_up(request, opts, name, why)
      {_, plan} -> plan |> raw(opts) |> doing(opts[:yes], opts[:json])
    end
  end

  defp moved_up(request, opts, name, why) do
    cond do
      Orchestrator.on?() ->
        unless opts[:json], do: IO.puts(:stderr, "#{name} had no command for it, so the orchestrator took it")
        Handed.orchestrated(request, opts)

      Teacher.all() != %{} ->
        unless opts[:json], do: IO.puts(:stderr, "#{name} had no command for it, so the large model took it")
        said = Handed.large(request, %Orchestrator.Outcome{request: request}, opts)
        if opts[:json], do: with({:ok, a} <- said, do: {:ok, JSON.encode!(%{model: "large", answer: a})}), else: said

      true ->
        {:error, why}
    end
  end

  defp raw({ok, plan}, opts) when ok in [:ok, :ask], do: {ok, Map.put(plan, :raw, opts[:raw] == true)}
  defp raw({:choose, plan, names}, opts), do: {:choose, Map.put(plan, :raw, opts[:raw] == true), names}
  defp raw(other, _), do: other

  # What's piped in is what the leak guard hides things in.
  defp cleaned(name, text, opts) do
    with :ok <- Cleaner.fits(text) do
      found = Cleaner.clean(text)
      # Names it didn't check are said: without that, it looks as if they were.
      note = if found.warning, do: %{note: found.warning}, else: %{}
      if note != %{} and !opts[:json], do: IO.puts(:stderr, found.warning)
      if opts[:json], do: {:ok, JSON.encode!(Map.merge(%{model: name, answer: found.text}, note))}, else: {:ok, found.text}
    end
  end

  # Each step as it would run alone, asking before a change unless --yes said to go ahead.
  defp chained(m, request, text, opts) do
    io = %{
      go: fn plan -> with :ok <- connected(plan, opts[:json]), do: Kit.go(plan) end,
      ask: &ask/2,
      # An app is told what would ask, and decides: a widget asks again on its own.
      goes: &(!opts[:json] and Whittle.Auto.goes?(&1)),
      agree: fn shown -> opts[:yes] == true or (!opts[:json] and yes?("#{shown}\nRun it? [y/N] ")) end,
      say: &IO.puts(:stderr, &1),
      raw: opts[:raw] == true
    }

    json = opts[:json] == true

    case Chain.run(m, request, text, io) do
      {:ok, out} when json -> {:ok, JSON.encode!(%{model: m["name"], status: "done", answer: out})}
      {:ok, out} -> {:ok, out}
      {:declined, s} when json -> {:ok, JSON.encode!(Map.merge(s, %{model: m["name"], status: "ask"}))}
      {:declined, _} -> {:ok, "Nothing changed."}
      error -> error
    end
  end

  @doc false
  # Which model would take it, and why, without running it.
  def why(request, text, opts) do
    d =
      cond do
        opts[:model] ->
          Map.merge(Decide.of(opts[:model]), %{model: opts[:model], why: "It was named."})

        (jq = Capabilities.name("jq")) && json?(text) ->
          Map.merge(Decide.of(jq), %{model: jq, why: "It's about JSON, which #{jq} picks from."})

        Look.asked(request) ->
          %{model: nil, needs: "none", why: "It asks about the looks, which Whittle lists itself."}

        Whittle.Own.asked(request) ->
          %{model: "whittle", needs: "none", why: "Whittle answers it itself, with no model, and runs nothing."}

        true ->
          chosen(request, opts[:sort])
      end

    cond do
      why = is_map_key(d, :source) && larger(d, opts) ->
        if opts[:json],
          do: {:ok, JSON.encode!(%{model: nil, by: "large", needs: "large", why: why, plain: true, also: []})},
          else: tap({:ok, "large"}, fn _ -> IO.puts(:stderr, "#{why} It needs the large model.") end)

      is_map_key(d, :source) and Orchestrator.takes?(d) ->
        Handed.looked(request, d, opts)

      opts[:json] ->
        {:ok, JSON.encode!(%{model: d.model, needs: d.needs, why: d.why, plain: plain?(d), also: Map.get(d, :also, [])})}

      true ->
        tap({:ok, d.model || "none"}, fn _ -> IO.puts(:stderr, "#{d.why} It needs #{needs(d.needs)}.#{also(d)}") end)
    end
  end

  # Whether the words alone settled it, and all of it, rather than a small model's guess: an app partway through
  # a chat with the large model can then leave a guess to that, as only it has the chat.
  defp plain?(%{also: [_ | _]}), do: false
  defp plain?(%{source: source}), do: source in [:rule, :learned]
  defp plain?(_), do: true

  defp also(%{also: [_ | _] = also}), do: " Not for it: " <> Enum.map_join(also, "; ", &~s("#{&1}"))
  defp also(_), do: ""

  defp needs("none"), do: "no model"
  defp needs(size), do: "a #{size} model"

  @doc false
  # Which model `run` hands a request to: --model, or else as `run --why` says.
  # Looks are left for the runner to list.
  def run_model(request, opts \\ []) do
    opts[:model] || with(%{} = d <- run_decision(request, opts), do: d.model)
  end

  # What's decided, unless a model was named, or it's about the looks.
  defp run_decision(request, opts) do
    if !opts[:model] and !Look.asked(request), do: chosen(request, opts[:sort])
  end

  # What run picks, and run --why explains. A small model sorts what isn't plain: the one
  # `whittle serve` has open, if it's running.
  defp chosen(request, sort) do
    sort =
      sort ||
        fn r ->
          case Service.sort(r) do
            {:ok, name} -> name
            :not_serving -> Runner.sort(r)
          end
        end

    Coordinator.decide(request, entry: :run, sort: sort)
  end

  # With a file, it's data for a model that answers, not for one that runs commands.
  defp commanded(request, name, opts) do
    if name in Enum.map(Kit.all(), & &1["name"]) and (opts[:model] || !opts[:file]),
      do: Kit.plan(request, model: name)
  end

  defp answered(request, name, text, opts) do
    with {:ok, result} <- asked(request, name, text, opts) do
      if opts[:json] do
        {:ok, JSON.encode!(result)}
      else
        if opts[:model] == nil, do: IO.puts(:stderr, result.model)
        if result[:note], do: IO.puts(:stderr, result.note)
        {:ok, result.answer}
      end
    end
  end

  # With a file, it's given as suits the model (see `Whittle.Long`), and `note` says what of it wasn't read.
  defp asked(request, name, text, opts) do
    ask = fn words, data -> ask(words, model: name, data: data, decision: opts[:decision]) end

    case {opts[:file], Models.get(name || "")} do
      {nil, _} ->
        ask.(request, nil)

      {file, {:ok, model}} ->
        # One that writes it again would write the label too.
        about = if model["only"] == "text", do: & &1, else: &"#{named(file)} contains: #{&1}"

        # What's piped in has no name a command could read it by, so there's nothing to try one on.
        files = if file == "-", do: [], else: [{file, text}]

        with {:ok, short} <- shortened(file, text),
             say = fn words -> Long.ask(model, short, &with({:ok, r} <- ask.(words, about.(&1)), do: {:ok, r.answer})) end,
             {:ok, answer, unread} <- say.(request),
             again = &with({:ok, answer, _} <- say.(&1), do: {:ok, answer}),
             {:ok, answer, tried} <- Trial.of(model, answer, request, files, again) do
          note = unread || tried
          {:ok, Map.merge(%{model: name, answer: answer}, if(note, do: %{note: note}, else: %{}))}
        end

      {file, _} ->
        with {:ok, data} <- sample(file, opts[:facts]), do: ask.(request, data)
    end
  end

  defp doing({:ok, plan}, _, json), do: did(plan, json)
  defp doing({:ask, plan}, true, json), do: did(plan, json)
  # `auto` says auto mode would have let it go ahead. It's the app that knows whether a person just asked for it.
  defp doing({:ask, plan}, _, true),
    do: {:ok, JSON.encode!(Map.merge(told(plan), %{status: "ask", auto: Whittle.Auto.goes?(plan)}))}

  defp doing({:ask, plan}, _, _) do
    if Whittle.Auto.goes?(plan) do
      did(plan, nil)
    else
      case IO.gets("#{Kit.shown(plan)}\nRun it? [y/N] ") do
        "y" <> _ -> did(plan, nil)
        _ -> {:ok, "Nothing changed."}
      end
    end
  end

  defp doing({:choose, plan, names}, _, true), do: {:ok, JSON.encode!(Map.merge(told(plan), %{status: "choose", names: names}))}

  defp doing({:choose, plan, names}, _, _),
    do: {:error, "Which one? Ask again with --#{plan[:choosing] || "target"} and one of:\n  #{Enum.join(names, "\n  ")}"}

  defp doing({:none, why}, _, _), do: {:error, why}
  defp doing({:error, _} = error, _, _), do: error

  # Somewhere it can be asked, so it's asked.
  defp connected(plan, json) do
    host = plan[:key]

    if json || host == nil || Connect.connected?(host) do
      :ok
    else
      case IO.gets("#{Connect.name(host)} isn't connected. Connect it in your browser? [Y/n] ") do
        said when is_binary(said) ->
          if String.trim(said) =~ ~r/\A(y(es)?)?\z/i, do: Connect.open(host), else: {:error, "Nothing was looked up."}

        _ ->
          :ok
      end
    end
  end

  defp did(plan, json) do
    with :ok <- connected(plan, json), {:ok, output} <- Kit.go(plan) do
      text = if plan[:raw], do: output, else: Screen.text(plan.command, output)

      if json do
        {:ok,
         JSON.encode!(
           plan
           |> told()
           |> Map.merge(%{status: "done", output: text, view: Screen.view(plan, output)})
           |> Map.merge(clocks(plan))
         )}
      else
        IO.puts(:stderr, "#{plan.kit["name"]}: #{Kit.shown(plan)}")
        {:ok, text}
      end
    end
  end

  # Enough to ask for the same thing again, once it's agreed to.
  # The time somewhere, with its zones, so an app can keep it going.
  defp clocks(plan), do: with([_ | _] = clocks <- Kit.clocks(plan), do: %{clocks: clocks}, else: (_ -> %{}))

  defp told(plan) do
    %{
      model: plan.kit["name"],
      command: plan.command["name"],
      target: plan.target,
      repo: plan.repo,
      choosing: plan[:choosing] || "target",
      count: plan.count,
      request: plan.request,
      shown: Kit.shown(plan)
    }
  end

  # If Whittle is already serving, use its loaded model. When it was decided
  # that none takes it, that's said here, without deciding again.
  defp ask(request, opts) do
    if opts[:model] == nil and opts[:decision] do
      Runner.ask(request, opts)
    else
      case Service.ask(request, opts) do
        :not_serving -> with {:ok, _} <- start_runner(), do: Runner.ask(request, opts)
        result -> result
      end
    end
  end

  defp start_runner do
    Process.flag(:trap_exit, true)

    # Sorting may have started one already.
    case Runner.start_link() do
      {:error, {:already_started, pid}} -> {:ok, pid}
      started -> started
    end
  end
end
