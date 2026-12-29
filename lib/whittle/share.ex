defmodule Whittle.Share do
  @moduledoc """
  Models as single files, which people can pass to each other.

  A model someone else wrote could ask for anything, so adding one shows every
  command it has. It can only use the programs below. Looking is only what
  Whittle itself knows to be looking; every other command asks first, whatever
  the model says. If its file changes later, it stops working until it's added again.
  What of Whittle's own it can use, such as its clock, is in `Whittle.Capabilities`.

  A model can be a folder, with a lab that runs what it writes, its own skills
  and tests: see `Whittle.Folder`. Adding one shows what its lab runs, and is
  only done once someone's said yes in a terminal. What's agreed to is every
  file in it, so a change to any means adding it again.
  """
  alias Whittle.{Capabilities, Chain, Curl, Folder, Harness, Jq, Lab, Models, Plainly}

  @programs %{
    "git" => "/usr/bin/git",
    "gh" => "gh",
    "docker" => "/usr/local/bin/docker",
    "kubectl" => "/usr/local/bin/kubectl",
    "orb" => "/usr/local/bin/orb",
    "supabase" => "supabase",
    "curl" => "/usr/bin/curl"
  }
  @readings Whittle.Readings.everywhere() ++ ~w(paired signal bluetooth)
  @never ~r/\A(rm|rmi|prune|exec|delete|destroy|reset|clean|gc|alias|extension|config|secrets?|auth|(?-i:-c|-f|-d|-D)|--force.*|--hard|--no-backup|--db-url.*|--linked|--password.*|--delete|--mirror|--exec.*|--upload-pack.*|--receive-pack.*|--output.*|-o.+)\z/i
  @places ~w({repo} {slug} {id} {ref} {target} {socket} {context} {namespace} {name} {count})
  # Notes take up most of it.
  @biggest 500_000

  # Keys as sites write them, one that's being sent, and one in an address.
  @secret [
    ~r/-----BEGIN [A-Z ]*PRIVATE KEY-----/,
    ~r/\beyJ[\w-]{8,}\.[\w-]{8,}\./,
    ~r/\b(?:sk|pk|rk)[-_][\w-]{16,}|\bgh[pousr]_\w{20,}|\bgithub_pat_\w{20,}|\bglpat-[\w-]{16,}|\bxox[a-z]-[\w-]{10,}|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\bAIza[\w-]{30,}/,
    ~r/\blin_(?:api|oauth)_\w{16,}|\bsbp_\w{20,}|\bsb_secret_\w{10,}|\bhf_\w{20,}|\bnpm_\w{20,}/,
    ~r/\b(?:bearer|basic)\s+[\w.~+\/=-]{16,}/i,
    ~r{://[^\s/@]+@},
    ~r/[?&](?:api[_-]?key|(?:access|auth)[_-]?token|token|secret|password)=/i
  ]
  @secret_name ~r/\A(?:api[_-]?key|(?:access|auth|refresh)[_-]?token|token|(?:client[_-]?)?secret|password|authorization)\z/i

  @doc "Where a program is."
  def program(name), do: @programs[name] || name

  # A repository's own settings can have Git run programs, and a folder may not
  # be one you trust. These switch that off, whatever it says. With diff.external
  # empty, a plain `git diff` fails instead of running something: use --no-ext-diff.
  @git_safe ["-c", "core.fsmonitor=false", "-c", "core.pager=cat", "-c", "diff.external=", "-c", "core.hooksPath=/dev/null"]

  @doc "Git's arguments, with what keeps a repository from running programs put first."
  def git(args), do: @git_safe ++ args

  @doc "What's added to Git's environment: no settings from outside your own."
  def git_env, do: [{"GIT_CONFIG_NOSYSTEM", "1"}]

  ## Adding

  @doc """
  Models in a file, a folder (given with a `/`), the index of shared models, or a
  GitHub repository such as `someone/their-models`. One whose folder has a lab,
  skills or tests has them in `"files"`, as `Whittle.Folder.read/2` gives.
  """
  def fetch(source, run \\ &System.cmd/3) do
    cond do
      File.regular?(source) -> {:ok, [source]}
      String.contains?(source, "/") and File.dir?(source) -> {:ok, [Path.join(source, "model.json")]}
      source =~ ~r{\A[A-Za-z0-9][\w-]*/[A-Za-z0-9_][\w.-]*\z} -> clone(source, run)
      source =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/ -> with({:ok, file, _} <- Whittle.Index.fetch(source), do: {:ok, [file]})
      true -> {:error, "Give a shared model's name, a file, or a GitHub repository such as someone/their-models."}
    end
    |> case do
      {:ok, files} -> check_all(files)
      error -> error
    end
  end

  defp clone(repo, run) do
    dir = Path.join([Models.home(), "tmp", "add"])
    File.rm_rf!(dir)
    File.mkdir_p!(Path.dirname(dir))

    # Links aren't made, so a file can't lead anywhere else.
    args = git(["-c", "core.symlinks=false", "clone", "--quiet", "--depth", "1", "--", "https://github.com/#{repo}", dir])

    case run.(@programs["git"], args, stderr_to_stdout: true, env: [{"GIT_TERMINAL_PROMPT", "0"} | git_env()]) do
      {_, 0} ->
        case Enum.flat_map(["model.json", "models/*/model.json"], &Path.wildcard(Path.join(dir, &1))) do
          [] -> {:error, "#{repo} has no models. They go in models/NAME/model.json."}
          files -> {:ok, files}
        end

      {out, _} ->
        {:error, "Couldn't get #{repo}: #{out |> String.trim() |> String.slice(0, 300)}"}
    end
  end

  defp check_all(files) do
    Enum.reduce_while(files, {:ok, []}, fn file, {:ok, done} ->
      dir = Path.dirname(file)

      case if(folder?(dir), do: folder(dir), else: one_file(file)) do
        {:ok, model} -> {:cont, {:ok, done ++ [model]}}
        error -> {:halt, error}
      end
    end)
  end

  # Only a folder with more than a model.json in it is read as one.
  defp folder?(dir), do: Enum.any?(~w(lab skills tests.json), &match?({:ok, _}, File.lstat(Path.join(dir, &1))))

  defp folder(dir) do
    with {:ok, files} <- Folder.read(dir),
         {:ok, model} <- check(files["model.json"]),
         :ok <- Folder.check(model, files) do
      extra = Folder.extra(files)
      {:ok, if(extra == %{}, do: model, else: Map.put(model, "files", extra))}
    else
      {:error, why} -> {:error, "#{Path.basename(dir)}: #{why}"}
    end
  end

  defp one_file(file) do
    with {:ok, %{size: size}} when size <= @biggest <- File.lstat(file),
         {:ok, text} <- File.read(file),
         {:ok, model} <- check(text) do
      {:ok, model}
    else
      {:ok, %{size: _}} -> {:error, "#{Path.basename(file)} is too big for a model."}
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "Couldn't read #{Path.basename(file)}."}
    end
  end

  @doc "A model from its text, with only what Whittle understands, or why not."
  def check(text) do
    with {:ok, %{} = m} <- JSON.decode(text), :ok <- valid(m) do
      case m["kind"] do
        "cli" ->
          commands =
            for c <- m["commands"],
                do:
                  c
                  |> Map.take(
                    ~w(name about run read own curl target count hide empty ok columns rows key search fields narrow send then when where)
                  )
                  |> Map.put("change", not looking?(c))

          {:ok,
           m
           |> Map.take(~w(name kind about examples off lists join holds key connector pick harness route reads score))
           |> Map.merge(%{"commands" => commands, "words" => m["words"] || [], "names" => m["names"] || []})
           |> then(&Map.put(&1, "access", Whittle.Connectors.access(&1)))}

        "text" ->
          {:ok, Map.take(m, ~w(name kind about examples instructions only size ladder harness route score requests))}

        "writer" ->
          {:ok, Map.take(m, ~w(name kind about examples instructions size ladder notes harness lab needs route score))}

        "tool" ->
          {:ok, Map.take(m, ~w(name kind about own use examples instructions labels field fields route))}

        "command" ->
          {:ok, Map.take(m, ~w(name kind about own examples size route requests))}

        "chain" ->
          {:ok, Map.take(m, ~w(name kind about examples steps route requests))}
      end
    else
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "That isn't a Whittle model."}
    end
  end

  defp valid(m) do
    cond do
      # First, as a newer format could mean what this Whittle can't check. None is the first.
      is_integer(m["format"]) and m["format"] > Whittle.Index.model_version() ->
        {:error,
         "#{if is_binary(m["name"]) and m["name"] =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/, do: m["name"], else: "That model"} is written for a newer Whittle (format #{m["format"]}, " <>
           "and this one reads up to #{Whittle.Index.model_version()}). #{Whittle.Index.update_hint()}"}

      not (m["format"] == nil or (is_integer(m["format"]) and m["format"] >= 1)) ->
        {:error, "That model's format should be a number, such as 1."}

      why = Whittle.Device.wrong(m, m["format"] || 1) ->
        {:error, "#{if is_binary(m["name"]), do: "The #{m["name"]} model", else: "That model"} #{why}."}

      not plain?(written(m)) ->
        {:error, "That model has hidden characters in it."}

      secret?(m) ->
        {:error, "That model has what looks like a key or password in it. Models never do: see whittle guide."}

      not (is_binary(m["name"]) and m["name"] =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/) ->
        {:error, "That model needs a short name like git-helper."}

      m["name"] in ["none", "router"] ->
        {:error, "A model can't be called #{m["name"]}."}

      not is_binary(m["about"]) or not examples?(m["examples"] || if(m["kind"] in ["writer", "command", "chain"], do: [])) ->
        {:error, "That isn't a Whittle model."}

      why = Capabilities.wrong_model(m) ->
        {:error, "The #{m["name"]} model #{why}."}

      why = route_wrong(m) ->
        {:error, "The #{m["name"]} model #{why}."}

      why = Whittle.Ladder.wrong(m) ->
        {:error, "The #{m["name"]} model #{why}."}

      why = Harness.wrong(m["harness"], m["kind"]) ->
        {:error, "The #{m["name"]} model #{why}."}

      why = lab_wrong(m) ->
        {:error, "The #{m["name"]} model #{why}."}

      why = reads_wrong(m) ->
        {:error, "The #{m["name"]} model #{why}."}

      m["kind"] == "writer" and is_binary(m["instructions"]) and m["size"] in [nil | Models.sizes()] and notes?(m["notes"]) ->
        :ok

      m["kind"] == "text" and is_binary(m["instructions"]) and m["size"] in [nil | Models.sizes()] and
          m["only"] in [nil, "emoji", "text"] ->
        :ok

      m["kind"] == "tool" and is_binary(m["use"]) and (m["instructions"] == nil or is_binary(m["instructions"])) and
        (m["field"] == nil or is_binary(m["field"])) and (m["fields"] == nil or examples?(m["fields"])) and labels?(m["labels"]) ->
        :ok

      # whittle test scores these with the worker, which only runs the small ones.
      m["kind"] == "command" and m["size"] not in [nil, "tiny", "medium"] ->
        {:error, "The #{m["name"]} model should be tiny or medium."}

      m["kind"] == "command" ->
        :ok

      m["kind"] == "chain" ->
        if why = Chain.wrong(m), do: {:error, "The #{m["name"]} model #{why}."}, else: :ok

      m["kind"] == "cli" and is_list(m["commands"]) and words?(m["words"]) and words?(m["names"]) and holds?(m["holds"]) and
        key?(m["key"]) and m["pick"] in [nil, "examples"] and
          lists?(m["lists"]) ->
        commands(m)

      true ->
        {:error, "That isn't a Whittle model that can be shared."}
    end
  end

  # Only a model of Whittle's own clock, scheduler, curl or calculator has a small model read requests,
  # as only they check what it read: see `Whittle.Reads`.
  defp reads_wrong(%{"reads" => reads} = m) do
    cond do
      m["kind"] != "cli" ->
        "reads requests, and only a model that runs commands can"

      not Enum.any?(~w(clock jobs curl calc), &Capabilities.uses?(m, &1)) ->
        "reads requests, and only Whittle's clock, jobs, curl or calc check what it read"

      true ->
        Whittle.Reads.wrong(reads)
    end
  end

  defp reads_wrong(_), do: nil

  # What runs its lab must be what it says it needs, and it's for code.
  defp lab_wrong(m) do
    entry = m["lab"]
    needs = m["needs"]
    checked = is_map(m["harness"]) and "lab" in List.wrap(m["harness"]["check"])

    cond do
      entry == nil and needs == nil ->
        if checked, do: "is checked in its lab, and has none"

      entry == nil ->
        "says what its lab needs, and not which file in lab/ to run, as \"lab\": \"run.mjs\""

      m["kind"] != "writer" ->
        "has a lab, and only a model that writes code has one"

      not (is_binary(entry) and entry =~ ~r/\A[a-z][a-z0-9_-]{0,39}\.(mjs|js|cjs|exs)\z/) ->
        "has a lab Whittle can't run. It's a .mjs, .js, .cjs or .exs file in lab/"

      not (is_list(needs) and needs != [] and Enum.all?(needs, &(&1 in Lab.needs()))) ->
        "needs what Whittle doesn't know. A lab can need: #{Enum.join(Lab.needs(), ", ")}"

      "swiftc" in needs and (m["format"] || 1) < 4 ->
        "needs swiftc, so it needs \"format\": 4, which older Whittles refuse"

      Lab.runs(entry) not in needs ->
        "has its lab run by #{Lab.runs(entry)}, and doesn't say it needs it"

      not checked ->
        "has a lab, and its harness doesn't check with it: \"check\": [\"lab\"]"

      true ->
        nil
    end
  end

  @groups ~w(look-up online words data code)

  # How a request finds it: its group, what the sorter's told, and words that leave no doubt
  # (see `Whittle.Plainly`).
  # Its requests and score are only ever shown, or learned from.
  defp route_wrong(m) do
    r = m["route"]

    cond do
      not (m["score"] == nil or match?([a, b] when is_integer(a) and is_integer(b) and a >= 0 and a <= b, m["score"])) ->
        "has a score that isn't two numbers, how many were right of how many"

      not (m["requests"] == nil or (words?(m["requests"]) and length(m["requests"]) <= 200)) ->
        "has requests that aren't a list of lines"

      r == nil ->
        nil

      not is_map(r) or Map.keys(r) -- ~w(group about examples asks plainly) != [] ->
        "has a route Whittle doesn't know. It can have: group, about, examples, asks and plainly"

      r["group"] not in [nil | @groups] ->
        "has a route to a group Whittle doesn't have. There's: #{Enum.join(@groups, ", ")}"

      not (r["about"] == nil or (is_binary(r["about"]) and String.length(r["about"]) in 1..200)) ->
        "has a route whose about isn't a short line"

      not (r["examples"] == nil or (words?(r["examples"]) and length(r["examples"]) <= 10)) ->
        "has route examples that aren't a few requests"

      not (r["asks"] == nil or
               (is_list(r["asks"]) and length(r["asks"]) <= 20 and
                  Enum.all?(r["asks"], &(is_binary(&1) and &1 =~ ~r/\A[a-z][a-z -]{1,59}\z/)))) ->
        "has route asks that aren't a few plain words each"

      why = r["plainly"] != nil && Plainly.wrong(r["plainly"]) ->
        why

      true ->
        nil
    end
  end

  defp labels?(nil), do: true

  defp labels?(list),
    do: is_list(list) and Enum.all?(list, &(is_map(&1) and is_binary(&1["name"]) and is_binary(&1["description"])))

  # A file that a folder must have in it, such as supabase/config.toml.
  defp holds?(nil), do: true
  defp holds?(path), do: is_binary(path) and path =~ ~r{\A[a-z][a-z/._-]*\z} and not (path =~ "..")
  # How a key is sent, such as "Authorization: Bearer ".
  defp key?(nil), do: true
  defp key?(header), do: is_binary(header) and header =~ ~r/\A[A-Za-z][A-Za-z-]{0,40}: ?([A-Za-z]{1,20} )?\z/
  defp words?(nil), do: true
  defp words?(list), do: is_list(list) and Enum.all?(list, &is_binary/1)
  defp lists?(nil), do: true
  defp lists?(m), do: is_map(m) and Enum.all?(Map.values(m), &(is_map(&1) or (words?(&1) and &1 != [])))
  defp examples?(list), do: is_list(list) and Enum.all?(list, &match?([a, b] when is_binary(a) and is_binary(b), &1))

  # Everything that isn't a model's own field could be sent somewhere.
  defp secret?(m), do: holds_secret?(m) or Enum.any?(commands_of(m), &named_secret?(&1["send"]))

  defp commands_of(m) do
    commands = if is_list(m["commands"]), do: m["commands"], else: []
    lists = if is_map(m["lists"]), do: Map.values(m["lists"]), else: []
    Enum.filter(commands ++ lists, &is_map/1)
  end

  defp holds_secret?(x) when is_binary(x), do: Enum.any?(@secret, &(x =~ &1))
  defp holds_secret?(x) when is_list(x), do: Enum.any?(x, &holds_secret?/1)
  defp holds_secret?(x) when is_map(x), do: Enum.any?(x, fn {k, v} -> holds_secret?(k) or holds_secret?(v) end)
  defp holds_secret?(_), do: false

  defp named_secret?(x) when is_map(x),
    do: Enum.any?(x, fn {k, v} -> (k =~ @secret_name and is_binary(v)) or named_secret?(v) end)

  defp named_secret?(x) when is_list(x), do: Enum.any?(x, &named_secret?/1)
  defp named_secret?(_), do: false

  defp notes?(nil), do: true

  defp notes?(list),
    do:
      is_list(list) and
        Enum.all?(list, &(is_map(&1) and is_binary(&1["title"]) and is_binary(&1["words"]) and is_binary(&1["text"])))

  # What's only ever read by a model that writes can be in lines. What's run can't.
  defp written(%{"kind" => "writer"} = m),
    do: Map.new(m, fn {k, v} -> {k, if(k in ~w(instructions examples notes harness tests), do: lines(v), else: v)} end)

  defp written(%{"kind" => "tool"} = m),
    do: Map.new(m, fn {k, v} -> {k, if(k in ~w(instructions examples field fields), do: lines(v), else: v)} end)

  # What a model reads is told in lines, and its examples have the time on a line of its own.
  defp written(%{"kind" => "cli", "reads" => %{} = reads} = m), do: Map.put(m, "reads", lines(reads))
  defp written(m), do: m
  defp lines(x) when is_binary(x), do: String.replace(x, ["\n", "\t"], " ")
  defp lines(x) when is_list(x), do: Enum.map(x, &lines/1)
  defp lines(x) when is_map(x), do: Map.new(x, fn {k, v} -> {k, lines(v)} end)
  defp lines(x), do: x

  # Nothing that could make what's shown differ from what's run.
  defp plain?(x) when is_binary(x), do: String.valid?(x) and not (x =~ ~r/(?!\x{200D})[\p{Cc}\p{Cf}]/u)
  defp plain?(x) when is_list(x), do: Enum.all?(x, &plain?/1)
  defp plain?(x) when is_map(x), do: Enum.all?(x, fn {k, v} -> plain?(k) and plain?(v) end)
  defp plain?(_), do: true

  defp commands(m) do
    lists = m["lists"] || %{}

    bad =
      Enum.find_value(m["commands"], &wrong(&1, lists)) ||
        Enum.find_value(lists, fn
          {_, %{} = c} ->
            Curl.wrong(c) || chained(c) || if(not Curl.look?(c), do: "lists things in a way that isn't known to be safe")

          {_, argv} ->
            if not read?(argv), do: "lists things with “#{Enum.join(argv, " ")}”, which isn't known to be safe"
        end)

    cond do
      bad -> {:error, "The #{m["name"]} model #{bad}."}
      why = Whittle.Connectors.wrong(m) -> {:error, "The #{m["name"]} model #{why}."}
      m["key"] && length(hosts(m)) != 1 -> {:error, "The #{m["name"]} model uses a key, so it must go to one site."}
      true -> :ok
    end
  end

  defp wrong(%{"name" => name, "about" => about} = c, lists) when is_binary(name) and is_binary(about) do
    cond do
      not (name =~ ~r/\A[a-z][a-z-]{0,29}\z/) or name == "none" ->
        "has a badly named command"

      c["target"] && not is_map_key(lists, c["target"]) ->
        "doesn't say how to list each #{c["target"]}"

      not Enum.all?([c["columns"], c["rows"], c["key"], c["fields"], c["narrow"], c["when"]], &words?/1) ->
        "has a badly written command"

      c["own"] != nil or c["curl"] != nil ->
        Capabilities.wrong(c)

      c["search"] ->
        if (c["search"] not in Whittle.Search.kinds() or c["run"]) || c["read"], do: "searches for something Whittle doesn't know"

      is_list(c["read"]) and c["run"] == nil ->
        if c["read"] -- @readings != [], do: "reads something Whittle doesn't know"

      is_list(c["run"]) and c["run"] != [] and words?(c["run"]) ->
        if(hd(c["run"]) == "curl", do: Curl.wrong(c), else: argv(c["run"])) || chained(c)

      true ->
        "has a command that does nothing"
    end
  end

  defp wrong(_, _), do: "has a badly written command"

  defp chained(%{"then" => ["jq", filter]}) when is_binary(filter),
    do: if(not Jq.safe?(filter), do: "uses jq for something that isn't allowed")

  defp chained(%{"then" => _}), do: "uses something after it that isn't allowed"
  defp chained(_), do: nil

  defp argv([program | args]) do
    odd = Enum.find(args, &(&1 =~ @never))

    place =
      args |> Enum.join(" ") |> then(&Regex.scan(~r/(?<!@)\{[a-z]+\}/, &1)) |> List.flatten() |> Enum.find(&(&1 not in @places))

    cond do
      not is_map_key(@programs, program) -> "uses #{program}, and can only use #{Enum.join(Map.keys(@programs), ", ")}"
      odd -> "uses “#{odd}”, which isn't allowed"
      place -> "uses #{place}, which Whittle doesn't know"
      program == "kubectl" and not match?(["--context", "{context}" | _], args) -> "could reach a cluster that isn't on this Mac"
      program == "docker" and not match?(["--host", "{socket}" | _], args) -> "could reach Docker somewhere else"
      program == "supabase" and not match?(["--agent", "no" | _], args) -> "doesn't say who it's for"
      program == "git" and not match?(["-C", "{repo}" | _], args) -> "doesn't say which folder to use"
      true -> nil
    end
  end

  ## Looking

  defp looking?(%{"own" => _} = c), do: Capabilities.looks?(c)
  defp looking?(%{"curl" => _} = c), do: Capabilities.looks?(c)
  defp looking?(%{"read" => list}) when is_list(list), do: true
  defp looking?(%{"search" => _} = c), do: !c["run"]
  defp looking?(%{"run" => ["curl" | _]} = c), do: Curl.look?(c)
  defp looking?(%{"run" => argv}), do: read?(argv)

  @git %{
    "status" => ~w(-s -b -sb --short),
    "log" =>
      ~w(--oneline --decorate --graph --all --date=relative --since=midnight @{upstream}..HEAD HEAD..@{upstream} origin/HEAD..HEAD --since=1.week --author-date-order HEAD),
    "diff" => ~w(--diff-filter=U --stat --no-ext-diff --no-textconv --name-only --cached HEAD),
    "shortlog" => ~w(-sn HEAD),
    "show" => ~w(--stat --oneline --no-ext-diff --no-textconv HEAD),
    "ls-files" => ~w(--others --exclude-standard),
    "rev-list" => ~w(--count HEAD),
    "count-objects" => ~w(-vH),
    "branch" => ~w(-v -vv -a --merged --no-merged --sort=-committerdate),
    "tag" => ~w(--sort=-creatordate),
    "for-each-ref" => ["--format=%(refname:short)", "--sort=-committerdate", "refs/heads", "refs/remotes"]
  }
  # These look at a database on this Mac, never one online.
  @supabase [~w(status -o env), ~w(migration list --local), ~w(db lint --local), ~w(db advisors --local)]
  @gh [
        ~w(pr list),
        ~w(pr view),
        ~w(pr checks),
        ~w(pr diff),
        ~w(pr status),
        ~w(issue list),
        ~w(issue view),
        ~w(run list),
        ~w(run view)
      ] ++
        [
          ~w(label list),
          ~w(gist list),
          ~w(repo view),
          ~w(cache list),
          ~w(release view),
          ~w(release list),
          ~w(repo list),
          ~w(workflow list),
          ~w(search prs),
          ~w(search issues)
        ]

  @doc "Whether a command is known to change nothing."
  def read?(["git", "-C", "{repo}", sub, "list"]) when sub in ["stash", "worktree"], do: true

  def read?(["git", "-C", "{repo}", sub | args]),
    do:
      is_map_key(@git, sub) and
        Enum.all?(
          args,
          &(&1 in @git[sub] or &1 =~ ~r/\A-\d{1,3}\z/ or (sub in ["log", "for-each-ref"] and String.starts_with?(&1, "--format=")))
        )

  # With no other options, gh only ever gets.
  def read?(["gh", "api", path, "--jq", _]),
    do: path == "notifications" or path =~ ~r{\Arepos/\{slug\}/(contributors|dependabot/alerts)\z}

  def read?(["gh", a, b | args]), do: [a, b] in @gh and not Enum.any?(args, &(&1 =~ ~r/\A(--web|-w)/))

  def read?(["docker", "--host", "{socket}" | args]),
    do: match?([sub | _] when sub in ~w(ps images stats logs), args) or args == ~w(system df)

  def read?(["supabase", "--agent", "no", "--workdir", "{repo}" | args]),
    do: args in @supabase or match?(["inspect", "db", _, "--local"], args)

  def read?(["supabase", "--agent", "no", what, "list", "--project-ref", "{ref}", "-o", "json"]),
    do: what in ~w(functions branches backups)

  def read?(["supabase", "--agent", "no" | args]),
    do: args in [~w(projects list -o json), ~w(orgs list -o json), ~w(services -o json)]

  # Only what gets, shows or reads output, and never waits for more.
  def read?(["kubectl", "--context", "{context}" | args]) do
    args = args -- ["--request-timeout=10s"]

    match?([sub | _] when sub in ~w(get top logs), args) and
      not Enum.any?(args, &(&1 in ~w(-w --watch -f --follow) or &1 =~ ~r/\A--(watch|follow)/))
  end

  def read?(["orb", sub]), do: sub in ~w(status list)
  def read?(_), do: false

  ## Keeping

  @doc "What a model would be able to do, for someone to check."
  def summary(m) do
    case Plainly.said(m) do
      nil -> summed(m)
      line -> summed(m) <> "\n  " <> line
    end
  end

  defp summed(%{"kind" => "chain"} = m), do: Chain.said(m)

  defp summed(%{"kind" => kind} = m) when kind in ["tool", "command"] do
    Enum.join(["#{m["name"]}: #{m["about"]}", Capabilities.said_model(m), "Only writes text. It runs nothing."], "\n  ")
  end

  defp summed(%{"kind" => kind} = m) when kind in ["text", "writer"] do
    runs = if m["lab"], do: [], else: ["Only writes text. It runs nothing."]
    Enum.join(["#{m["name"]}: #{m["about"]}" | runs ++ Folder.said(m, m["files"] || %{})], "\n  ")
  end

  defp summed(m) do
    {asks, looks} = Enum.split_with(m["commands"], & &1["change"])

    show = fn c ->
      "    #{c["name"]}: " <>
        what(c)
    end

    part = fn title, list -> if list == [], do: "", else: "\n  #{title}\n" <> Enum.map_join(list, "\n", show) end
    key = "\n  " <> Whittle.Connectors.said(m)

    "#{m["name"]}: #{m["about"]}#{key}" <>
      part.("Runs straight away, as it only looks:", looks) <> part.("Asks you each time:", asks)
  end

  @doc "What whoever's building a model should know, or nil."
  def advice(m) do
    host = m["kind"] == "cli" && Whittle.Connectors.of(m)

    cond do
      !host ->
        nil

      Whittle.Connectors.get(host) == nil ->
        "There's no connector for #{host} yet. Draft one, which finds out if it has OAuth with PKCE: whittle connector draft #{host}"

      m["connector"] == nil ->
        "Name its connector, \"connector\": \"#{host}\", rather than a key header."

      Whittle.Connectors.ways(host) == [:key] ->
        "It needs a key someone makes for #{host}. If #{host} has OAuth with PKCE, find out with: whittle connector draft #{host}"

      true ->
        nil
    end
  end

  defp hosts(m),
    do: for(%{"run" => ["curl", url]} <- m["commands"] ++ Map.values(m["lists"] || %{}), uniq: true, do: URI.parse(url).host)

  defp what(%{"run" => ["curl", url]} = c), do: "curl #{url}#{if c["send"], do: ", sending " <> JSON.encode!(c["send"])}"
  defp what(%{"run" => run}), do: Enum.map_join(run, " ", &quoted/1)
  defp what(%{"own" => _} = c), do: Capabilities.said(c)
  defp what(%{"curl" => _} = c), do: Capabilities.said(c)
  defp what(%{"search" => kind}), do: "searches GitHub for #{kind}"
  defp what(%{"read" => names}), do: "Whittle's own reading of #{Enum.join(names, ", ")}"
  defp quoted(word), do: if(word =~ ~r/\s|["'|]/, do: "'#{word}'", else: word)

  @doc """
  What someone reads before a model is added, and what they're asked, as
  `{about, question}`: the same for `whittle add` and `whittle tui`.
  """
  def asking(model) do
    about = Enum.join([summary(model) | Harness.news(model)], "\n")
    name = model["name"]

    {about,
     "Only add models from people you trust. " <> if(model["lab"], do: "Add #{name}, and let its lab run?", else: "Add #{name}?")}
  end

  @doc """
  Once models are added: the adapters shared with those that have a tiny
  model reading requests, weights only, checked against the index, so their
  readers work from the first request. A line for each thing that happened.
  """
  def after_adding(names) do
    if Enum.any?(names, &match?({:ok, %{"reads" => _}}, Models.find(&1))), do: Whittle.Shared.sync(names), else: []
  end

  @doc """
  Keeps a model that someone has agreed to, with what's in its folder. One with
  a lab is only kept with `lab: :agreed`, given once someone's read what it runs
  and said yes; what its lab uses is then installed. `:run` is for tests.
  """
  def add(%{"name" => name} = model, opts \\ []) do
    files = model["files"] || %{}
    agreed = opts[:lab] == :agreed

    elsewhere = Whittle.Device.elsewhere(model)

    case Models.find(name) do
      _ when is_binary(elsewhere) ->
        {:error, "#{elsewhere}, so it isn't added here."}

      {:ok, %{"draft" => true}} ->
        {:error, "You're building a model called #{name}. Finish or remove that first."}

      _ when is_map_key(model, "lab") and not agreed ->
        {:error,
         "#{name} has a lab, which runs code on this Mac, so it's only added once you've read what it runs and said yes, in a terminal: whittle add"}

      _ ->
        text = model |> Map.delete("files") |> JSON.encode!()
        file = Models.work(name, "model.json")
        File.mkdir_p!(Path.dirname(file))
        Folder.write(Path.dirname(file), files)
        File.write!(file, text)
        save(Map.put(agreed(), name, fingerprint(Map.put(files, "model.json", text))))

        said =
          case model["lab"] && install(name, opts) do
            {:error, why} -> why
            _ -> with({:ok, m} <- Models.find(name), {:unready, why} <- ready(m), do: why, else: (_ -> nil))
          end

        {:ok, Enum.join(["Added #{name}." | List.wrap(said)], " ")}
    end
  end

  @doc """
  Installs what a model's lab uses, from its package-lock.json and nothing else,
  into Whittle's copy of it. Nothing it installs is run while that's done. It's
  only for a model that's been agreed to, as it is now. `:run` and `:npm` are for tests.
  """
  def install(name, opts \\ []) do
    run = opts[:run] || (&System.cmd/3)

    with {:ok, model} <- Models.find(name),
         lab = Path.join(model["dir"], "lab"),
         true <- File.exists?(Path.join(lab, "package.json")) || {:ok, "Its lab is ready."},
         true <- agreed?(model) || {:error, "#{name} has changed since it was agreed to. Add it again: whittle add"},
         {:ok, npm} <- (opts[:npm] || (&npm/1)).(name) do
      File.rm_rf!(Path.join(lab, "node_modules"))
      Whittle.Progress.line("Installing what #{name}'s lab uses: npm ci --ignore-scripts")
      # npm is run by the node beside it, which may be a version manager's, off PATH.
      path = "#{Path.dirname(npm)}:#{System.get_env("PATH", "/usr/bin:/bin")}"

      # Through env, as packed, Whittle may only start the programs it's allowed, and env is one.
      case run.("/usr/bin/env", [npm | ~w(ci --ignore-scripts --no-bin-links --no-audit --no-fund)],
             cd: lab,
             stderr_to_stdout: true,
             into: Whittle.Progress.lines(),
             env: [{"npm_config_ignore_scripts", "true"}, {"PATH", path}]
           ) do
        {_, 0} ->
          {:ok, "Its lab is ready."}

        {out, _} ->
          {:error, "npm couldn't install what its lab uses: #{out |> printed() |> String.trim() |> String.slice(-300, 300)}"}
      end
    end
  end

  defp printed(%Whittle.Progress.Lines{} = lines), do: Whittle.Progress.text(lines)
  defp printed(out), do: out

  defp ready(%{"lab" => _} = m), do: Lab.ready(m)
  defp ready(_), do: :ok

  # The npm beside the node a lab would run with.
  defp npm(name) do
    with {:ok, %{program: node}} <- Lab.runtime("node"),
         npm = Path.join(Path.dirname(node), "npm"),
         # Looked for on the Mac itself, as packed, Whittle doesn't see it.
         true <- Lab.where(npm) == npm do
      {:ok, npm}
    else
      _ -> {:error, "Its lab needs node. #{Lab.install("node")} Then run: whittle setup #{name}"}
    end
  end

  def remove(name) do
    linked = Harness.linked(name)

    if linked != [] and is_map_key(agreed(), name) do
      {:error, "#{Enum.map_join(linked, ", ", & &1["name"])} gets its harness from #{name}. Remove that first."}
    else
      drop(name)
    end
  end

  defp drop(name) do
    if is_map_key(agreed(), name) do
      File.rm(Models.work(name, "model.json"))
      Folder.write(Path.dirname(Models.work(name, "model.json")), %{})
      save(Map.delete(agreed(), name))
      # The shared adapter it was downloaded with goes with it. One taught here is kept.
      if Path.basename(name) == name, do: File.rm_rf(Whittle.Reads.Adapter.shared_dir(name))
      {:ok, "Removed #{name}."}
    else
      {:error, "#{name} isn't a model you added."}
    end
  end

  @doc "Whether a model is one that was agreed to, and hasn't changed since: none of its files."
  def agreed?(model) do
    dir = Path.dirname(Models.work(model["name"], "model.json"))

    with true <- model["dir"] == dir,
         {:ok, files} <- Folder.read(dir, installed: true) do
      agreed()[model["name"]] == fingerprint(files)
    else
      _ -> false
    end
  end

  @doc "What agreeing to add `model` agrees to: the fingerprint of exactly what `add/2` would keep."
  def agreement(model) do
    files = model["files"] || %{}
    fingerprint(Map.put(files, "model.json", model |> Map.delete("files") |> JSON.encode!()))
  end

  # A model that's only a model.json has the SHA-256 of that, as it always had.
  defp fingerprint(%{"model.json" => text} = files) when map_size(files) == 1, do: Folder.sha256(text)
  defp fingerprint(files), do: Folder.digest(files)
  @doc "Whether it's a model that was added, so `remove/1` can take it out."
  def added?(name), do: is_map_key(agreed(), name)

  defp agreed, do: Models.read_json(file(), %{})
  defp save(m), do: Models.write_json(file(), m)

  defp file, do: Path.join(Models.home(), "added.json")

  ## Sharing

  @doc """
  A model as text to give someone. Your own requests, which may be private, are
  left out: only what's in its model.json goes.
  """
  def export(name) do
    with {:ok, m} <- Models.find(name) do
      if m["kind"] in ["cli", "text", "writer", "tool", "command", "chain"] do
        m = if(m["kind"] == "writer", do: Map.put(m, "notes", Whittle.Writer.notes(m)), else: m)
        # Whoever gets it may not have what its harness is linked to.
        m = if(m["harness"], do: m |> Harness.flat() |> Map.update!("harness", &Map.delete(&1, "missing")), else: m)
        m = m |> Map.drop(~w(dir base draft)) |> Map.replace_lazy("commands", fn cs -> Enum.map(cs, &bare/1) end)

        m =
          Map.replace_lazy(m, "lists", fn ls ->
            Map.new(ls, fn
              {k, [p | args]} -> {k, [Path.basename(p) | args]}
              other -> other
            end)
          end)

        {:ok, m |> JSON.encode!() |> :json.decode() |> :json.format() |> IO.iodata_to_binary()}
      else
        {:error, "#{name} depends on parts of Whittle, so it can't be shared."}
      end
    end
  end

  @doc """
  A model as the files to give someone: its model.json, as `export/1` gives it,
  and its lab, skills and tests, checked as they would be when they're added.
  """
  def export_files(name) do
    with {:ok, text} <- export(name),
         {:ok, m} <- Models.find(name),
         {:ok, files} <- Folder.read(m["dir"], installed: true),
         files = Map.put(files, "model.json", text),
         {:ok, model} <- check(text),
         :ok <- Folder.check(model, files) do
      {:ok, files}
    end
  end

  defp bare(%{"run" => [program | args]} = c), do: %{c | "run" => [Path.basename(program) | args]}
  defp bare(c), do: c
end
