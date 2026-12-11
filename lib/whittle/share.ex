defmodule Whittle.Share do
  @moduledoc """
  Models as single files, which people can pass to each other.

  A model someone else wrote could ask for anything, so adding one shows every
  command it has. It can only use the programs below. Looking is only what
  Whittle itself knows to be looking; every other command asks first, whatever
  the model says. If its file changes later, it stops working until it's added again.
  """
  alias Whittle.{Curl, Jq, Models}

  @programs %{
    "git" => "/usr/bin/git",
    "gh" => "gh",
    "docker" => "/usr/local/bin/docker",
    "kubectl" => "/usr/local/bin/kubectl",
    "orb" => "/usr/local/bin/orb",
    "supabase" => "supabase",
    "curl" => "/usr/bin/curl"
  }
  @readings Whittle.Readings.names() ++ ~w(paired signal bluetooth)
  @never ~r/\A(rm|rmi|prune|exec|delete|destroy|reset|clean|gc|alias|extension|config|secrets?|auth|(?-i:-c|-f|-d|-D)|--force.*|--hard|--no-backup|--db-url.*|--linked|--password.*|--delete|--mirror|--exec.*|--upload-pack.*|--receive-pack.*|--output.*|-o.+)\z/i
  @places ~w({repo} {slug} {id} {ref} {target} {socket} {context} {namespace} {name} {count})
  @biggest 64_000

  @doc "Where a program is."
  def program(name), do: @programs[name] || name

  ## Adding

  @doc "Models in a file, or in a GitHub repository such as `someone/their-models`."
  def fetch(source, run \\ &System.cmd/3) do
    cond do
      File.regular?(source) -> {:ok, [source]}
      source =~ ~r{\A[A-Za-z0-9][\w-]*/[A-Za-z0-9_][\w.-]*\z} -> clone(source, run)
      true -> {:error, "Give a file, or a GitHub repository such as someone/their-models."}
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
    args = ["-c", "core.symlinks=false", "clone", "--quiet", "--depth", "1", "--", "https://github.com/#{repo}", dir]

    case run.(@programs["git"], args, stderr_to_stdout: true, env: [{"GIT_TERMINAL_PROMPT", "0"}]) do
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
      with {:ok, %{size: size}} when size <= @biggest <- File.lstat(file),
           {:ok, text} <- File.read(file),
           {:ok, model} <- check(text) do
        {:cont, {:ok, done ++ [model]}}
      else
        {:ok, %{size: _}} -> {:halt, {:error, "#{Path.basename(file)} is too big for a model."}}
        {:error, why} when is_binary(why) -> {:halt, {:error, why}}
        _ -> {:halt, {:error, "Couldn't read #{Path.basename(file)}."}}
      end
    end)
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
                    ~w(name about run read target count hide empty ok columns rows key search fields narrow send then when where)
                  )
                  |> Map.put("change", not looking?(c))

          {:ok,
           m
           |> Map.take(~w(name kind about examples off lists join holds key))
           |> Map.merge(%{"commands" => commands, "words" => m["words"] || [], "names" => m["names"] || []})}

        "text" ->
          {:ok, Map.take(m, ~w(name kind about examples instructions only))}
      end
    else
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "That isn't a Whittle model."}
    end
  end

  defp valid(m) do
    cond do
      not plain?(m) ->
        {:error, "That model has hidden characters in it."}

      not (is_binary(m["name"]) and m["name"] =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/) ->
        {:error, "That model needs a short name like git-helper."}

      m["name"] in ["none", "router"] or built_in?(m["name"]) ->
        {:error, "Whittle already comes with a model called #{m["name"]}."}

      not is_binary(m["about"]) or not examples?(m["examples"]) ->
        {:error, "That isn't a Whittle model."}

      m["kind"] == "text" and is_binary(m["instructions"]) ->
        :ok

      m["kind"] == "cli" and is_list(m["commands"]) and words?(m["words"]) and words?(m["names"]) and holds?(m["holds"]) and
        key?(m["key"]) and
          lists?(m["lists"]) ->
        commands(m)

      true ->
        {:error, "That isn't a Whittle model that can be shared."}
    end
  end

  defp built_in?(name), do: File.exists?(Path.join([Models.priv(), "models", name]))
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

    if bad, do: {:error, "The #{m["name"]} model #{bad}."}, else: :ok
  end

  defp wrong(%{"name" => name, "about" => about} = c, lists) when is_binary(name) and is_binary(about) do
    cond do
      not (name =~ ~r/\A[a-z][a-z-]{0,29}\z/) or name == "none" ->
        "has a badly named command"

      c["target"] && not is_map_key(lists, c["target"]) ->
        "doesn't say how to list each #{c["target"]}"

      not Enum.all?([c["columns"], c["rows"], c["key"], c["fields"], c["narrow"], c["when"]], &words?/1) ->
        "has a badly written command"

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

  def read?(["orb", sub]), do: sub in ~w(status list)
  def read?(_), do: false

  ## Keeping

  @doc "What a model would be able to do, for someone to check."
  def summary(%{"kind" => "text"} = m), do: "#{m["name"]}: #{m["about"]}\n  Only writes text. It runs nothing."

  def summary(m) do
    {asks, looks} = Enum.split_with(m["commands"], & &1["change"])

    show = fn c ->
      "    #{c["name"]}: " <>
        what(c)
    end

    part = fn title, list -> if list == [], do: "", else: "\n  #{title}\n" <> Enum.map_join(list, "\n", show) end
    key = if m["key"], do: "\n  Uses the key you've saved for #{m |> hosts() |> Enum.join(", ")}."

    "#{m["name"]}: #{m["about"]}#{key}" <>
      part.("Runs straight away, as it only looks:", looks) <> part.("Asks you each time:", asks)
  end

  defp hosts(m),
    do: for(%{"run" => ["curl", url]} <- m["commands"] ++ Map.values(m["lists"] || %{}), uniq: true, do: URI.parse(url).host)

  defp what(%{"run" => ["curl", url]} = c), do: "curl #{url}#{if c["send"], do: ", sending " <> JSON.encode!(c["send"])}"
  defp what(%{"run" => run}), do: Enum.map_join(run, " ", &quoted/1)
  defp what(%{"search" => kind}), do: "searches GitHub for #{kind}"
  defp what(%{"read" => names}), do: "Whittle's own reading of #{Enum.join(names, ", ")}"
  defp quoted(word), do: if(word =~ ~r/\s|["'|]/, do: "'#{word}'", else: word)

  @doc "Keeps a model that someone has agreed to."
  def add(%{"name" => name} = model) do
    case Models.find(name) do
      {:ok, %{"draft" => true}} ->
        {:error, "You're building a model called #{name}. Finish or remove that first."}

      _ ->
        text = JSON.encode!(model)
        file = Models.work(name, "model.json")
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, text)
        save(Map.put(agreed(), name, hash(text)))
        {:ok, "Added #{name}."}
    end
  end

  def remove(name) do
    if is_map_key(agreed(), name) do
      File.rm(Models.work(name, "model.json"))
      save(Map.delete(agreed(), name))
      {:ok, "Removed #{name}."}
    else
      {:error, "#{name} isn't a model you added."}
    end
  end

  @doc "Whether a model is one that was agreed to, and hasn't changed since."
  def agreed?(model) do
    case File.read(Path.join(model["dir"], "model.json")) do
      {:ok, text} ->
        agreed()[model["name"]] == hash(text) and model["dir"] == Path.dirname(Models.work(model["name"], "model.json"))

      _ ->
        false
    end
  end

  defp hash(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
  defp agreed, do: with({:ok, text} <- File.read(file()), {:ok, %{} = m} <- JSON.decode(text), do: m, else: (_ -> %{}))

  defp save(m) do
    File.mkdir_p!(Models.home())
    File.write!(file(), JSON.encode!(m))
  end

  defp file, do: Path.join(Models.home(), "added.json")

  ## Sharing

  @doc """
  A model as text to give someone. Your own requests, which may be private, are
  left out: only what's in its model.json goes.
  """
  def export(name) do
    with {:ok, m} <- Models.find(name) do
      if m["kind"] in ["cli", "text"] and name != "mac" do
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

  defp bare(%{"run" => [program | args]} = c), do: %{c | "run" => [Path.basename(program) | args]}
  defp bare(c), do: c
end
