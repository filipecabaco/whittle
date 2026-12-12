defmodule Whittle.Decider do
  @moduledoc """
  What decides which helper a request is for, once the plain rules in
  `Whittle.Decide` haven't. By default it's the medium model, asked by
  `Whittle.Decide.sort/2`. It can be instead:

    * `laya`: Laya (convaiinnovations/laya, Apache 2.0), a small decision
      model, taught on this Mac the models you have (`whittle decider teach`).
      Whittle starts `laya-serve` when a decision needs it, as it starts its
      own engines (see `Whittle.Engine`): offline, at its own address on this
      Mac, with a key of its own, and stopped after 15 idle minutes. It's only
      switched on once it scores at least as well as what's in use, with the
      rules, on the same requests.
    * `systemone`: a SystemOne-compatible server you run on this Mac, such as
      Clef, trusted as it is.

  If it can't answer, or says something that isn't offered, the medium model
  decides instead, and why is noted for `whittle retro`.

  Everything is kept in `~/.whittle/decider`: Laya's English checkpoint in
  `base/`, the taught one in `model/` with what it scored, the date and what it
  was taught on (`model/whittle.json`), what to use (`settings.json`), the
  last teaching (`last.json`), and the rules learned here (`rules.json`).
  """
  alias Whittle.{Decide, Decider.Data, Decider.Generate, Decider.Rules, Engine, Engine.Served, Host, Models, Preflight, Worker}

  @repo "convaiinnovations/laya"
  @revision "ed6524f5ce8961e6b8dbd25004fa9b8ac8e80ec5"
  # Only the English checkpoint, at the top of the repository.
  @english ["model.safetensors", "rl_agent_config.json", "encoder/*", "tokenizer/*"]
  @sizes "Laya, about 0.8 GB, and PyTorch, about 600 MB"
  @ports [8090 | Enum.to_list(8100..8199)]
  @no_network "(version 1)(allow default)(deny network*)"
  # A wrong helper costs more than leaving it to the large model.
  @wrong 2

  def dir, do: Path.join(Models.home(), "decider")
  def base, do: Path.join(dir(), "base")
  def model_dir, do: Path.join(dir(), "model")
  defp settings_file, do: Path.join(dir(), "settings.json")
  defp record_file, do: Path.join(model_dir(), "whittle.json")
  defp last_file, do: Path.join(dir(), "last.json")
  defp failed_file, do: Path.join(dir(), "failed.jsonl")
  defp downloaded_file, do: Path.join(base(), ".whittle")

  @doc "How big setting it up is, in words."
  def sizes, do: @sizes

  ## Set up

  @doc """
  Whether it's been asked for. Once it has, every `uv sync` of Whittle's own
  Python keeps it: see `Whittle.Setup.extras/0`.
  """
  def wanted?, do: File.exists?(Path.join(dir(), "wanted"))

  @doc "Notes that it's wanted, or, with false, that it isn't."
  def want(true), do: Models.write(Path.join(dir(), "wanted"), "")
  def want(false), do: File.rm(Path.join(dir(), "wanted"))

  @doc "Whether `laya-serve` and `laya-train` are in Whittle's own Python."
  def installed?, do: match?({:ok, _}, File.lstat(Engine.laya_serve()))

  @doc "Whether the English checkpoint is downloaded."
  def downloaded?, do: File.read(downloaded_file()) == {:ok, @revision}

  def set_up?, do: installed?() and downloaded?()

  @doc "What `hf download` is given: only the English checkpoint, at a known revision."
  def download_args do
    includes = Enum.flat_map(@english, &["--include", &1])
    ["hf", "download", "--quiet", @repo, "--revision", @revision] ++ includes ++ ["--local-dir", base()]
  end

  @doc "Notes that the checkpoint is downloaded."
  def downloaded, do: Models.write(downloaded_file(), @revision)

  ## What's in use

  @doc "What's in `settings.json`."
  def settings, do: Models.read_json(settings_file(), %{})

  defp save(settings), do: Models.write_json(settings_file(), settings)

  @doc "What decides: `laya`, `systemone`, or `off` for the medium model."
  def using do
    case settings()["use"] do
      "laya" -> if taught(), do: "laya", else: "off"
      "systemone" -> "systemone"
      _ -> "off"
    end
  end

  @doc "The taught model's record: when, what it scored, its cut-off and fingerprint. Nil until there is one."
  def taught do
    case Models.read_json(record_file(), %{}) do
      %{"date" => _} = record -> if File.exists?(Path.join(model_dir(), "rl_agent_config.json")), do: record
      _ -> nil
    end
  end

  @doc "The last teaching: what it scored, and whether it's in use. Nil if there's been none."
  def last, do: with(%{"date" => _} = last <- Models.read_json(last_file(), %{}), do: last, else: (_ -> nil))

  @doc "The server Whittle starts for the Laya in use, as an engine. Nil when Laya isn't in use."
  def engine do
    s = settings()
    if s["use"] == "laya" and is_integer(s["port"]), do: laya(model_dir(), s["port"])
  end

  defp laya(dir, port), do: %{"kind" => "laya", "model" => dir, "port" => port}

  # A port no other engine uses, and, if it's given, not `but`.
  defp free_port(but \\ nil) do
    taken = Engine.ports(:decider)
    Enum.find(@ports, &(&1 not in taken and &1 != but))
  end

  @doc "Uses the Laya taught here. Only one that scored as well as what was in use is kept to be used."
  def use_laya do
    cond do
      not set_up?() -> {:error, "The decider isn't set up. Run: whittle setup decider"}
      taught() == nil -> {:error, "Laya hasn't been taught yet, or didn't score well enough. Run: whittle decider teach"}
      true -> on()
    end
  end

  defp on do
    port = settings()["port"]
    port = if is_integer(port) and port not in Engine.ports(:decider), do: port, else: free_port()
    save(%{"use" => "laya", "port" => port})
    {:ok, "Laya decides which helper a request is for. Whittle starts it when it's wanted."}
  end

  @doc """
  Uses a SystemOne-compatible server you run on this Mac. Options: `:key_from`,
  a file with its key, and `:model`, its name for the model.
  """
  def use_systemone(at, opts \\ []) do
    key_from = if opts[:key_from], do: Path.expand(opts[:key_from])

    cond do
      not Engine.local?(at) ->
        {:error, "Give an address on this Mac, such as --at http://127.0.0.1:8000. What you type is never sent anywhere else."}

      key_from != nil and not File.regular?(key_from) ->
        {:error, "There's no file at #{key_from}."}

      true ->
        stop()

        %{"use" => "systemone", "at" => at, "key_from" => key_from, "model" => opts[:model]}
        |> Map.reject(fn {_, v} -> v in [nil, ""] end)
        |> save()

        {:ok, "The server at #{at} decides which helper a request is for."}
    end
  end

  @doc "Back to the medium model. It stays so, however well it's taught, till `whittle decider laya`."
  def off do
    stop()
    save(settings() |> Map.take(["port"]) |> Map.put("off", true))
    {:ok, "The medium model decides which helper a request is for."}
  end

  defp stop, do: if(e = engine(), do: Served.stop(e))

  ## Deciding

  @doc """
  Which helper `request` is for, as `{:ok, name}`, `{:ok, nil}` for none or
  not sure, or `:off` when the medium model should be asked: it isn't in use,
  or it couldn't say, which is noted.
  """
  def decide(request) do
    case target() do
      nil ->
        :off

      {how, cutoff} ->
        case ask(how, request) do
          {:ok, choice, confidence} ->
            {:ok, decision(choice, confidence, cutoff)}

          {:error, why} ->
            failed(why)
            :off
        end
    end
  end

  defp target do
    case using() do
      "laya" -> {{:laya, engine()}, taught()["cutoff"] || 0}
      "systemone" -> {{:systemone, settings()}, 0}
      _ -> nil
    end
  end

  @doc "What its answer comes to: a helper, or nil for none or not sure enough."
  def decision("none", _, _), do: nil
  def decision(_, confidence, cutoff) when confidence < cutoff, do: nil
  def decision(choice, _, _), do: choice

  @doc """
  Asks it which of `offered` a request is for: `{:ok, choice, confidence}` or
  `{:error, why}`. `how` is `{:laya, engine}`, started if need be, or
  `{:systemone, settings}`.
  """
  def ask(how, request, offered \\ Decide.offered())

  def ask({:laya, engine}, request, offered) do
    with {:ok, url} <- Served.ready(engine),
         do: post(url <> "/systemone", Engine.auth(engine), "whittle", request, offered)
  end

  def ask({:systemone, s}, request, offered) do
    url = if String.ends_with?(s["at"], "/systemone"), do: s["at"], else: String.trim_trailing(s["at"], "/") <> "/v1/systemone"
    auth = Engine.auth(%{"key_from" => s["key_from"]})
    post(url, auth, s["model"], request, offered)
  end

  defp post(url, auth, model, request, offered) do
    body =
      Map.reject(
        %{"model" => model, "state" => request, "questions" => %{"helper" => Data.question(offered)}},
        &(elem(&1, 1) == nil)
      )

    names = Enum.map(offered, &elem(&1, 0))

    case Req.post(
           url,
           [json: body, retry: false, redirect: false, receive_timeout: 10_000, connect_options: [timeout: 1000]] ++ auth
         ) do
      {:ok, %{status: 200, body: %{"answers" => %{"helper" => %{"choice" => choice} = answer}}}} ->
        confidence = answer["answer_confidence"] || answer["confidence"] || 1

        if choice in names and is_number(confidence),
          do: {:ok, choice, confidence},
          else: {:error, "it chose something that wasn't offered"}

      {:ok, %{status: status}} ->
        {:error, "it said #{status}"}

      {:error, e} ->
        {:error, "it didn't answer (#{Exception.message(e)})"}
    end
  rescue
    e -> {:error, "it didn't answer (#{Exception.message(e)})"}
  end

  # Noted for whittle retro, without the request.
  defp failed(why) do
    line = JSON.encode!(%{at: System.os_time(:second), why: why}) <> "\n"
    lines = troubles() |> Enum.map(&(JSON.encode!(&1) <> "\n")) |> Enum.take(-49)
    Models.write(failed_file(), lines ++ [line], private: true)
  rescue
    _ -> :ok
  end

  @doc "Each time it couldn't answer lately, as `%{\"at\", \"why\"}`."
  def troubles do
    case File.read(failed_file()) do
      {:ok, text} -> for line <- String.split(text, "\n", trim: true), {:ok, t} <- [JSON.decode(line)], do: t
      _ -> []
    end
  end

  @doc "What `whittle retro` says of it, or nil if all's well."
  def retro do
    case troubles() do
      [] ->
        nil

      list ->
        "The decider couldn't answer #{length(list)} times lately, so the medium model did. Last: #{List.last(list)["why"]}."
    end
  end

  ## What it chooses between

  @doc """
  A fingerprint of what it chooses between: each offered model's name, what
  it's for, and the requests and examples it's taught from. When it differs
  from the one it was taught with, it's out of date, though it still works.
  """
  def fingerprint(offered \\ Decide.offered()) do
    for {name, about, said} <- offered do
      model = with({:ok, m} <- Models.find(name), do: m, else: (_ -> %{}))
      [name, about, said, model["examples"] || [], if(model == %{}, do: [], else: Models.requests(name))]
    end
    |> Enum.sort()
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "Whether the Laya taught here was taught on other models than there are now."
  def stale?, do: (t = taught()) != nil and t["fingerprint"] != fingerprint()

  @doc """
  Whether teaching it again is worth it: it's set up, it was taught before (or
  tried), what it chooses between has changed since, and it isn't turned off
  or a server of your own.
  """
  def out_of_date? do
    taught = last() || taught()

    set_up?() and taught != nil and using() != "systemone" and settings()["off"] != true and
      taught["fingerprint"] != fingerprint()
  end

  @doc """
  What to say once the models it chooses between have changed (added,
  removed, made, or taught more with `whittle retro`), or nil. Call it after
  any of those. Skills, large models and harness connections don't change
  what it chooses between.
  """
  def changed, do: if(out_of_date?(), do: "The decider is out of date: whittle decider teach")

  ## Teaching

  @doc """
  Teaches Laya the models that are installed, and has it decide only if it
  then scores at least as well as what's in use, with the rules: as many
  helpers right, and as many left to none. Requests are written first for
  models that are new or changed (see `Whittle.Decider.Generate`), and then
  `plainly` rules are learned from them (see `Whittle.Decider.Rules`), which
  count for both, as they do in use. After
  `whittle decider off`, it's kept, but stays off. Options, for tests:

    * `:write` asks the model that writes requests, as `Generate.refresh/3`
      does, nil for none
    * `:say` prints a line, `:ready` checks the Mac is fit for heavy work, and
      `:unsafe` says why to stop partway (see `Whittle.Preflight`)
    * `:train` teaches it, given the training and held-out files and where to put it
    * `:candidate` and `:current` each take a function, and call it with a
      sort for `Whittle.Decide.pick/2`: the new one's, and what's in use's.
      `:candidate` is also given where the new one is, and gives
      `{:ok, choice, confidence}`.
  """
  def teach(opts \\ []) do
    say = opts[:say] || fn _ -> :ok end
    offered = Decide.offered()

    with :ok <- (set_up?() && :ok) || {:error, "The decider isn't set up. Run: whittle setup decider"},
         :ok <- (length(offered) > 1 && :ok) || {:error, "There are no helpers for it to choose between. Add some: whittle setup"},
         :ok <- (opts[:ready] || (&ready/0)).() do
      {items, learned} =
        if Keyword.has_key?(opts, :write),
          do: prepare(offered, opts[:write], say),
          else: Generate.with_writer(fn ask, _ -> prepare(offered, ask, say) end)

      data = Path.join(dir(), "data")
      for file <- ["train.jsonl", "eval.jsonl"], do: File.rm(Path.join(data, file))
      counts = Data.write(data, items, Data.question(offered))
      new = Path.join(dir(), "new")
      File.rm_rf!(new)
      say.("Teaching Laya #{counts.train} requests, with #{counts.eval} held out to score it on. It takes about 5 to 8 minutes…")
      unsafe = opts[:unsafe] || (&Preflight.unsafe/0)
      train = opts[:train] || (&train(&1, &2, &3, say, unsafe))

      case train.(Path.join(data, "train.jsonl"), Path.join(data, "eval.jsonl"), new) do
        :ok ->
          say.("Scoring it against #{against()}…")
          gate(items, offered, new, learned, opts)

        {:error, _} = error ->
          File.rm_rf(new)
          error
      end
    end
  end

  # Requests written, then rules learned from them while the writer's at hand.
  # Rules are kept whatever Laya scores, as each is never wrong.
  defp prepare(offered, ask, say) do
    Generate.refresh(offered, ask, say)
    items = Data.items(offered)
    {items, Rules.learn(offered, ask, labelled(items, offered), say)}
  end

  @doc """
  Every request there's an answer for, as `{text, name}` with nil for none: what
  the gate scores on, what's taught, and everything written or said for a
  model, even what was left out for being said for two. A learned rule must
  never be wrong on any of them.
  """
  def labelled(items, offered) do
    label = fn l -> if l == "none", do: nil, else: l end
    scored = for {_, rows} <- sets(items), row <- rows, do: row
    taught = for i <- items, do: {i.text, label.(i.label)}
    said = for {text, l, _} <- Data.sources(offered), do: {text, label.(l)}
    Enum.uniq(scored ++ taught ++ said)
  end

  defp ready do
    case Enum.reject(Preflight.checks(), & &1.ok) do
      [] -> :ok
      failed -> {:error, "Not started. " <> Enum.map_join(failed, " ", &"#{&1.name}: #{String.downcase(&1.detail)}.")}
    end
  end

  defp against, do: if(using() == "laya", do: "the Laya in use", else: "the medium model")

  # laya-train, offline, as a program that can't outlive Whittle. It stops if the Mac stops being fit for it.
  defp train(data, eval, out, say, unsafe) do
    args =
      ~w(--device mps --shuffle-options --epochs 6) ++ ["--data", data, "--eval", eval, "--out", out, "--base", base()]

    trainer = Path.join(Path.dirname(Engine.laya_serve()), "laya-train")

    port =
      Host.open("/usr/bin/sandbox-exec", ["-p", @no_network, trainer | args],
        port: [:stderr_to_stdout],
        env: [{~c"HF_HUB_OFFLINE", ~c"1"}, {~c"TORCH_DISABLE_NATIVE_JIT", ~c"1"}]
      )

    # Checked first thing, then every half minute.
    trained(port, "", unsafe, say, System.monotonic_time(:millisecond) - 30_000)
  end

  defp trained(port, said, unsafe, say, checked) do
    {why, checked} =
      if System.monotonic_time(:millisecond) - checked >= 30_000,
        do: {unsafe.(), System.monotonic_time(:millisecond)},
        else: {nil, checked}

    if why do
      Host.close(port)
      {:error, "Stopped to be safe, as #{why}. Nothing changed."}
    else
      receive do
        {^port, {:data, text}} ->
          for line <- String.split(text, ~r/[\r\n]+/, trim: true), line =~ ~r/\bepoch\b/i, do: say.("  " <> String.trim(line))
          trained(port, String.slice(said <> text, -2000, 2000), unsafe, say, checked)

        {^port, {:exit_status, 0}} ->
          :ok

        {^port, {:exit_status, _}} ->
          {:error,
           "Teaching Laya stopped: " <> (said |> String.split(~r/[\r\n]+/, trim: true) |> Enum.take(-3) |> Enum.join("\n"))}
      after
        30_000 -> trained(port, said, unsafe, say, checked)
      end
    end
  end

  # Scores the new one and what's in use on the same requests, and keeps the new one only if it's as good.
  defp gate(items, offered, new, learned, opts) do
    sets = sets(items)
    texts = sets |> Enum.flat_map(fn {_, rows} -> Enum.map(rows, &elem(&1, 0)) end) |> Enum.uniq()
    candidate = opts[:candidate] || (&serve(&1, &2, offered))

    result =
      candidate.(new, fn ask ->
        answers = Map.new(texts, &{&1, ask.(&1)})
        cutoff = cutoff(Enum.filter(items, & &1.eval), answers)

        sort = fn r ->
          case answers[r] || ask.(r) do
            {:ok, choice, confidence} -> decision(choice, confidence, cutoff)
            _ -> nil
          end
        end

        {cutoff, score(sets, sort, learned)}
      end)

    with {cutoff, laya} when is_map(laya) <- result || {:error, "Laya couldn't be started to score it."},
         current when is_map(current) <-
           (opts[:current] || current()).(&score(sets, &1, learned)) || {:error, "Couldn't score what's in use."} do
      record(new, cutoff, laya, current, offered, learned)
    else
      {:error, _} = error ->
        File.rm_rf(new)
        error
    end
  end

  @doc """
  The requests it's scored on, by set, as `{text, name}` with nil for none: the
  held-out ones, `priv/router/tests.txt` and `none.txt`, and the hand-written
  `fresh.txt`, of those for models that are installed.
  """
  def sets(items) do
    installed = Enum.map(Models.all(), & &1["name"])

    fresh =
      for line <- Data.lines("fresh.txt"),
          [label, text] <- [String.split(line, "\t", parts: 2)],
          label == "none" or label in installed,
          do: {text, if(label == "none", do: nil, else: label)}

    [
      {"held-out", for(i <- items, i.eval, do: {i.text, if(i.label == "none", do: nil, else: i.label)})},
      {"none", Enum.map(Data.lines("tests.txt") ++ Data.lines("none.txt"), &{&1, nil})},
      {"fresh", fresh}
    ]
  end

  @doc """
  How the whole of `Whittle.Decide.pick/2` does on each set, with `sort` and
  the `learned` rules: helpers right of those for a helper, and none right of
  those for none. The decider in use isn't asked.
  """
  def score(sets, sort, learned \\ []) do
    scored =
      for {name, rows} <- sets, into: %{} do
        got =
          for {text, want} <- rows,
              do: {want, Decide.pick(text, sort: sort, learned: learned, decider: fn _ -> :off end).model}

        {helpers, none} = Enum.split_with(got, fn {want, _} -> want != nil end)

        {name,
         %{
           "helpers" => [Enum.count(helpers, fn {w, g} -> w == g end), length(helpers)],
           "none" => [Enum.count(none, fn {_, g} -> g == nil end), length(none)]
         }}
      end

    total =
      for key <- ["helpers", "none"], into: %{} do
        {key, Enum.reduce(Map.values(scored), [0, 0], fn s, [r, of] -> [r + hd(s[key]), of + List.last(s[key])] end)}
      end

    Map.put(scored, "total", total)
  end

  @doc """
  Below what confidence it's left to the large model: the one that costs least
  on the held-out requests, where a wrong helper costs #{@wrong} and one left
  to none costs 1. The lowest of those that cost as little.
  """
  def cutoff(held_out, answers) do
    for t <- [0.0 | Enum.map(6..19, &Float.round(&1 * 0.05, 2))] do
      cost =
        Enum.sum_by(held_out, fn i ->
          want = if i.label == "none", do: nil, else: i.label

          case answers[i.text] do
            {:ok, choice, confidence} ->
              case decision(choice, confidence, t) do
                ^want -> 0
                nil -> 1
                _ -> @wrong
              end

            _ ->
              1
          end
        end)

      {cost, t}
    end
    |> Enum.min()
    |> elem(1)
  end

  # A Laya at a port of its own on `dir`, for as long as it's scored.
  defp serve(dir, use, offered) do
    engine = laya(dir, free_port(settings()["port"]))

    try do
      case Served.ready(engine) do
        {:ok, _} -> use.(fn r -> ask({:laya, engine}, r, offered) end)
        _ -> nil
      end
    after
      Served.stop(engine)
    end
  end

  # What's in use now: the Laya taught before, or the medium model.
  defp current do
    case {using(), engine()} do
      {"laya", %{} = e} ->
        cutoff = taught()["cutoff"] || 0

        fn use ->
          use.(fn r ->
            case ask({:laya, e}, r) do
              {:ok, choice, confidence} -> decision(choice, confidence, cutoff)
              _ -> nil
            end
          end)
        end

      _ ->
        fn use ->
          case Worker.with(fn port -> use.(&Decide.sort(port, &1)) end) do
            {:error, _} -> nil
            scored -> scored
          end
        end
    end
  end

  defp record(new, cutoff, laya, current, offered, learned) do
    {l, c} = {laya["total"], current["total"]}
    passed = hd(l["helpers"]) >= hd(c["helpers"]) and hd(l["none"]) >= hd(c["none"])

    record = %{
      "date" => Date.to_iso8601(Date.utc_today()),
      "fingerprint" => fingerprint(offered),
      "cutoff" => cutoff,
      "scores" => %{"laya" => laya, "against" => current},
      "against" => against(),
      "learned" => Enum.sum_by(learned, &length(elem(&1, 1))),
      "passed" => passed
    }

    Models.write_json(last_file(), record)

    if passed do
      stop()
      File.rm_rf!(model_dir())
      File.rm_rf(Path.join(new, "checkpoint_latest"))
      File.rename!(new, model_dir())
      Models.write_json(record_file(), record)

      cond do
        using() == "systemone" ->
          {:ok, said_scores(record) <> "\nIt's kept, but the server you set still decides. To use it: whittle decider laya"}

        settings()["off"] == true ->
          {:ok, said_scores(record) <> "\nTaught; still off (whittle decider laya to use it)."}

        true ->
          with {:ok, _} <- on(), do: {:ok, said_scores(record) <> "\nLaya decides from now on."}
      end
    else
      File.rm_rf(new)
      {:ok, said_scores(record) <> "\nIt scored lower, so #{against()} still decides. Nothing changed."}
    end
  end

  ## Saying it

  @doc "Its scores, for someone to read."
  def said_scores(%{"scores" => %{"laya" => laya, "against" => against}} = r) do
    width = String.length(r["against"]) + 2

    rows =
      for {who, s} <- [{"Laya", laya}, {String.capitalize(r["against"]), against}] do
        sets = for set <- ["held-out", "none", "fresh"], s[set], do: "#{set} #{shown(s[set])}"
        "  #{String.pad_trailing(who, width)}#{shown(s["total"])}  (#{Enum.join(sets, "; ")})"
      end

    learned = if (r["learned"] || 0) > 0, do: " and #{r["learned"]} learned ones", else: ""
    Enum.join(["With the rules#{learned}, on the same requests (taught #{r["date"]}):" | rows], "\n")
  end

  defp shown(%{"helpers" => [h, ho], "none" => [n, no]}), do: "helpers #{h} of #{ho}, none #{n} of #{no}"

  @doc "Where it stands, in a few words, and what to run next: `{ok, detail, next}`."
  def state do
    taught = taught()
    last = last()

    cond do
      using() == "systemone" ->
        {true, "The server at #{settings()["at"]} decides", nil}

      not set_up?() ->
        {false, "Not set up. The medium model decides. #{@sizes}", "whittle setup decider"}

      using() == "laya" and stale?() ->
        {false, "Laya, taught #{taught["date"]}, in use but out of date: the models changed since", "whittle decider teach"}

      using() == "laya" ->
        {true, "Laya, taught #{taught["date"]}, in use", nil}

      last && last["passed"] == false ->
        {false, "Kept off: Laya scored lower than #{last["against"]} on #{last["date"]}", "whittle decider teach"}

      taught ->
        {false, "Laya, taught #{taught["date"]}, not in use", "whittle decider laya"}

      true ->
        {false, "Set up, not taught", "whittle decider teach"}
    end
  end

  # The rules learned here, which settle a request before it's decided.
  defp learned do
    case Rules.count() do
      {0, _} ->
        "Learned rules: none yet. Teaching proposes them."

      {n, m} ->
        "Learned rules: #{n}, for #{m} #{if m == 1, do: "model", else: "models"}. To forget them: whittle decider rules remove [NAME]"
    end
  end

  @doc "What `whittle decider` says."
  def said do
    {_, detail, next} = state()

    Enum.join(
      [
        "Decider: #{detail}." <> if(next, do: "\nNext: #{next}", else: ""),
        last() && said_scores(last()),
        learned(),
        "To change it: whittle decider laya, whittle decider systemone --at URL [--key-from FILE], or whittle decider off"
      ]
      |> Enum.filter(&is_binary/1),
      "\n\n"
    )
  end
end
