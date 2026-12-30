defmodule Whittle.ACP.Tools do
  @moduledoc """
  The tools the app lends the large model in an ACP session. Whittle reads,
  writes and runs nothing itself, but for what uses a saved token: each is asked
  of the app, over ACP, or of the app's MCP servers. Commands run in the app's
  terminal are built by Whittle, as a program and its arguments, except
  `run_command`, which the person approves.

    * `read_file`, `list_files`, `search` and `skill` read, so they go ahead.
      `write_file` and `edit_file` (one edit or several) ask first, with the
      whole change, and warn if what the model wrote looks like it has a key
      or token in it. See `Whittle.ACP.Files`.
    * `run_command` asks first.
    * `run_command` with `secrets`, and `web_request`, use a token the person
      saved, by its name. Whittle runs these itself, so the app isn't given the
      token either, and hides it in what comes back. In auto mode they go ahead
      only for what the token is for: see `Whittle.Secrets.Use`.
    * `web_fetch` asks first for each site, and `web_search` for each search,
      with what's searched for, as either leaves this Mac. See `Whittle.ACP.Web`.
    * `update_plan` shows the plan in the app.
    * `specialist` hands a narrow step to one of Whittle's small models, as
      `Whittle.Coordinator.answer/2` does, under the turn's task. What only
      looks runs; a command that changes something, or goes online, asks
      first. `small_model` is another name for it.
    * `calculate` works out a sum exactly, with the Mac's bc, through
      `Whittle.Calc`, so the model never does arithmetic itself. It only
      looks, so it goes ahead.
    * `task` hands a job to a sub-agent with the same tools but `task`.
    * `question` asks the person, in a form, as choices, or in the chat.
    * `expand` reads more of a result too big to give in full, which the model
      was given as a ref (see `Whittle.Refs`). It reads only what was already
      given, so it goes ahead.
    * `memory_search` and `memory_recent` read the memory every agent on this
      Mac shares, so they go ahead. `memory_save` and `memory_forget` change
      it, so they ask first. Each takes the session's effort if it's given none
      (see `effort/1`). A sub-agent only reads it. The memory is Whittle's
      own, kept on this Mac: see `Whittle.Memory`.
    * `jobs` lists what's scheduled on this Mac, so it goes ahead. `job_set`
      sets one, so it asks first, with all it does. See `Whittle.Jobs.Tools`.
    * Each MCP server's tools, as `server__tool`. Those that don't say they
      only read ask first. When the person's own servers have too many,
      `mcp_tools` says how one's are used, and `mcp_call` uses one: see
      `Whittle.ACP.Servers`.

  A scheduled job has nobody to ask, so `only`, the tools it may have, and
  `unattended`, which judges what would ask, are given: see `Whittle.Jobs.Agent`.

  In auto mode what asks first goes ahead, but for what could lose something or
  show a key, which still asks: see `Whittle.Auto`.

  Each call shows in the app as it happens. File tools use the app's `fs`, or,
  where it lends none, its terminal (see `Whittle.ACP.Files`); commands,
  listing, searching and the web need its terminal. With neither, and no MCP
  servers, the model has no tools.
  """
  alias Whittle.{
    ACP.Answer,
    ACP.Files,
    Auto,
    ACP.MCPClient,
    ACP.Picture,
    ACP.Searches,
    ACP.Servers,
    ACP.Tools.Told,
    ACP.Web,
    Calc,
    Coordinator,
    Jobs,
    Kit,
    MCP,
    Refs,
    Scan,
    Screen,
    Secrets
  }

  alias Whittle.Coordinator.Trail

  # What the model's given of each result, and what the terminal keeps.
  @most 20_000
  # And of a skill, which is only of use whole.
  @most_skill 30_000
  @bytes 100_000

  @doc """
  What the model can use, given what the turn was given (`caps`, `cwd`,
  `folders`, `roots`, `mcp`, `own`, `pending`, `broken`, `allowed`, `skills`, `model`, and
  `task`, the turn's, with `coordinator`, what `Whittle.Coordinator.answer/2`
  is also given), or nil if nothing.
  """
  def new(nil, _), do: nil

  defdelegate offered(t), to: Told
  defdelegate system(t), to: Told
  defdelegate sections(t), to: Told
  defdelegate changed(was, now), to: Told

  def new(given, main) do
    fs = given.caps["fs"] || %{}
    read? = fs["readTextFile"] == true
    write? = read? and fs["writeTextFile"] == true
    terminal? = given.caps["terminal"] == true
    {late, broken} = waited(given.pending, 15_000)

    slow =
      for name <- given.pending,
          not is_map_key(late, name),
          not List.keymember?(broken, name, 0),
          do: {name, "It's still starting, and may be there for the next message."}

    broken = broken ++ slow
    mcp = Map.merge(given.mcp, late)
    own = Map.take(mcp, given[:own] || [])
    # The app's are offered as they are: its own words may name them.
    {servers, mcp} = if Servers.many?(own), do: {own, Map.drop(mcp, Map.keys(own))}, else: {%{}, mcp}
    skills = found(given[:skills])
    secrets = if terminal?, do: Secrets.all(), else: []

    lent =
      for {name, server} <- Enum.sort(mcp), tool <- server.tools, into: %{} do
        {String.slice(safe(name) <> "__" <> safe(tool["name"]), 0, 64), {server, tool}}
      end

    if read? or terminal? or lent != %{} or servers != %{} do
      builtin =
        for {name, yes} <- [
              {"read_file", read? or terminal?},
              {"write_file", write? or terminal?},
              {"edit_file", write? or terminal?},
              {"list_files", terminal?},
              {"search", terminal?},
              {"run_command", terminal?},
              {"web_fetch", terminal?},
              {"web_search", terminal?},
              {"web_request", Enum.any?(secrets, &(&1.sites != []))},
              {"update_plan", true},
              {"specialist", true},
              {"calculate", true},
              {"task", true},
              {"question", true},
              {"memory_search", true},
              {"memory_recent", true},
              {"memory_save", true},
              {"memory_forget", true},
              {"jobs", true},
              {"job_set", true},
              {"expand", true},
              {"skill", (read? or terminal?) and skills != []},
              {"mcp_tools", servers != %{}},
              {"mcp_call", servers != %{}}
            ],
            yes,
            given[:only] == nil or name in given.only,
            do: name

      Map.merge(
        %{skills: [], model: nil, prefix: "", task: nil, coordinator: []},
        Map.merge(given, %{
          main: main,
          builtin: builtin,
          lent: lent,
          servers: servers,
          # A sub-agent's count with the turn's.
          searches: Searches.request(),
          broken: Enum.sort((given[:broken] || []) ++ broken),
          skills: skills,
          secrets: for_what(secrets)
        })
      )
    end
  end

  # Never the values, nor those only a server has, as there's nothing to do with them.
  defp for_what(secrets), do: for(s <- secrets, s.sites != [] or s.programs != [], do: {s.name, Secrets.for_what(s)})

  @doc "Whether an app lends anything to look things up with, before its servers are waited for."
  def lent?(%{caps: caps} = given),
    do: caps["terminal"] == true or get_in(caps, ["fs", "readTextFile"]) == true or given.mcp != %{} or given.pending != []

  def lent?(_), do: false

  defp safe(name), do: String.replace(name, ~r/[^A-Za-z0-9_-]/, "_")

  @doc "What a turn was given, with those of its MCP servers that connect within `wait`, for the medium model to choose from before the tools are made."
  def ready(given, wait) do
    {late, broken} = waited(given.pending, wait)
    left = given.pending -- (Map.keys(late) ++ Enum.map(broken, &elem(&1, 0)))
    %{given | mcp: Map.merge(given.mcp, late), pending: left, broken: given.broken ++ broken}
  end

  # Servers still connecting have a moment to be ready: a program takes some seconds to start.
  # `{those that are, by name, those that aren't, with why}`.
  defp waited(pending, wait), do: waited(pending, {%{}, []}, System.monotonic_time(:millisecond) + wait)
  defp waited([], got, _), do: got

  defp waited(pending, {ready, broken} = got, until) do
    receive do
      {:mcp, name, {:ok, server}} -> waited(pending -- [name], {Map.put(ready, name, server), broken}, until)
      {:mcp, name, {:error, why}} -> waited(pending -- [name], {ready, [{name, why} | broken]}, until)
    after
      max(until - System.monotonic_time(:millisecond), 0) -> got
    end
  end

  @doc "A session's skills. Those still being found, through the app, have a moment more."
  def found(skills) when is_list(skills), do: skills

  def found(:finding) do
    receive do
      {:skills, skills} -> skills
    after
      Application.get_env(:whittle, :skills_wait, 5000) -> []
    end
  end

  def found(_), do: []

  @doc """
  The same tools for a sub-agent: all but `task`, and the memory only to read,
  with what it does shown as the task's.
  """
  def nested(t, about),
    do: %{
      t
      | builtin: t.builtin -- ["task", "memory_save", "memory_forget", "job_set"],
        prefix: "#{t.prefix}Task (#{String.slice(about, 0, 40)}): "
    }

  @doc """
  The effort a session's memories are about when the model names none, as a
  tag: what the app said it's about (`topic`, "" for nothing in particular), or
  the name of the git repository the session's folder is in, or else the folder's
  own name.
  """
  def effort(%{topic: topic}) when is_binary(topic), do: tag(topic)
  def effort(%{cwd: "/" <> _ = cwd}), do: cwd |> repository() |> Path.basename() |> tag()
  def effort(_), do: nil

  defp tag(name) do
    tag =
      name
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\p{N}._-]+/u, "-")
      |> String.slice(0, 60)
      |> String.replace(~r/\A[^\p{L}\p{N}]+|[^\p{L}\p{N}]+\z/u, "")

    if tag != "", do: tag
  end

  # The folder holding .git, at or above `dir`; `dir` itself if there's none.
  defp repository(dir), do: repository(dir, dir)
  defp repository("/", start), do: start

  defp repository(dir, start) do
    if File.exists?(Path.join(dir, ".git")), do: dir, else: repository(Path.dirname(dir), start)
  end

  ## Running one

  @doc """
  Runs one call the model made, `%{name, arguments}`: shows it in the app, asks
  the person if it needs to, and does it. Returns what the model's told, and
  the tools, which remember what's always allowed.
  """
  def run(call, t) do
    call = %{call | name: once(call.name, t)}
    # Only its name is kept, and how it went: never what it was given, or gave back.
    known = call.name in t.builtin or is_map_key(t.lent, call.name)
    kind = if call.name == "task", do: "agent", else: "tool"
    info = fn _ -> [tool: if(known, do: call.name, else: "unknown"), outcome: Process.delete({__MODULE__, :status})] end
    Whittle.Stats.inside(kind, info, fn -> ran(call, t) end)
  end

  # Some models write a tool's name twice, as skill.skill: it's that tool they mean.
  defp once(name, t) when is_binary(name) do
    case String.split(name, ".") do
      [same, same] -> if same in t.builtin or is_map_key(t.lent, same), do: same, else: name
      _ -> name
    end
  end

  defp once(name, _), do: name

  defp ran(call, t) do
    id = "tool-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

    args =
      case JSON.decode(call.arguments || "") do
        {:ok, %{} = args} -> args
        _ -> if call.arguments in [nil, ""], do: %{}, else: :bad
      end

    plan = if args == :bad, do: {:error, "Those arguments aren't JSON."}, else: plan(call.name, args, t)
    shown = with {:ok, p} <- plan, do: p, else: (_ -> %{title: call.name || "tool", kind: "other", locations: []})
    title = t.prefix <> shown.title

    unless shown[:quiet] do
      update(t, %{
        sessionUpdate: "tool_call",
        toolCallId: id,
        title: title,
        kind: shown.kind,
        status: "pending",
        locations: shown.locations,
        rawInput: if(args == :bad, do: %{}, else: args)
      })
    end

    {status, content, said, t, raw} =
      with {:ok, p} <- plan,
           {:ok, t} <- allowed(t, id, %{p | title: title}) do
        with_raw(go(p, t, id))
      else
        {:error, why} ->
          {"failed", words(why), why, t, nil}

        # Why a token had to be asked about, so the next try is one it's for.
        :no ->
          why = if shown[:outside], do: " Whittle had to ask, as #{shown.outside}.", else: ""
          {"refused", words("The person said no."), "The person said no." <> why, t, nil}
      end

    # A saved token can turn up anywhere, such as in a file it was also written to.
    {said, content} = without(t, said, content)

    # Set once it's over, so it's this tool's and not that of one run inside it.
    Process.put({__MODULE__, :status}, status)
    status = if status == "refused", do: "failed", else: status

    unless shown[:quiet] do
      update(
        t,
        Map.merge(
          %{sessionUpdate: "tool_call_update", toolCallId: id, status: status, content: content},
          if(raw, do: %{rawOutput: raw}, else: %{})
        )
      )
    end

    # What an agent found is all the model has of it, so it's given in full.
    {if(t[:together] && call.name == "task", do: cut(said), else: referred(said, call.name)), t}
  end

  defp without(%{secrets: [_ | _]}, said, content) do
    secrets = Secrets.all()

    {Secrets.hide(said, secrets),
     Enum.map(content, fn
       %{content: %{text: text} = c} = shown -> %{shown | content: %{c | text: Secrets.hide(text, secrets)}}
       shown -> shown
     end)}
  end

  defp without(_, said, content), do: {said, content}

  # A result too big for the model's context is kept whole, and it's given a
  # ref to expand (see `Whittle.Refs`). What expand gives back is already
  # short, and if a result can't be kept, its head and tail are given.
  # A file read stays whole in its turn, as before, since an edit needs its
  # exact text; it becomes a ref only in the chat kept on disk (see `Whittle.ACP`).
  # What mcp_tools says is short already, or was asked for by name, and is needed whole to use a tool.
  defp referred(said, name) when name in ["expand", "read_file", "mcp_tools"], do: cut(said)
  # A skill is steps to follow, and a model shown only how one starts skips the rest. So it's given whole,
  # and only a very long one becomes a ref.
  defp referred(said, "skill") do
    said = Refs.maybe(said, source: "skill", threshold: @most_skill)
    if String.length(said) <= @most_skill, do: said, else: cut(said)
  end

  defp referred(said, name), do: cut(Refs.maybe(said, source: name))

  defp words(text), do: [%{type: "content", content: %{type: "text", text: text}}]

  # What the app is told about how a tool's answer came about, when there's more than its text.
  defp with_raw({status, content, said, t}), do: {status, content, said, t, nil}
  defp with_raw({_, _, _, _, _} = all), do: all

  defp cut(text) when byte_size(text) <= @most, do: text

  defp cut(text) do
    if String.length(text) <= @most,
      do: text,
      else: String.slice(text, 0, div(@most, 2)) <> "\n[… cut …]\n" <> String.slice(text, -div(@most, 2), div(@most, 2))
  end

  # What a call would do, before it's asked or done.
  defp plan("small_model", args, t), do: plan("specialist", args, t)

  defp plan(name, args, t) do
    cond do
      name in ["write_file", "edit_file"] and Secrets.hidden?(JSON.encode!(args)) ->
        {:error,
         "That has a hidden token in it, which would take the place of the real one. Change only the lines around it, with edit_file."}

      name in t.builtin ->
        builtin(name, args, t)

      Map.has_key?(t.lent, name) ->
        use_tool(name, t.lent[name], args)

      true ->
        {:error, "There's no tool called #{name}."}
    end
  end

  defp builtin("run_command", %{"command" => command, "secrets" => names}, _)
       when is_binary(command) and command != "" and names not in [nil, []] do
    with {:ok, secrets} <- Secrets.Use.named(names) do
      names = Enum.map(secrets, & &1.name)
      listed = Secrets.Use.listed(secrets)

      {:ok,
       %{
         do: {:with_secrets, command, names},
         title: "Run with #{listed}: " <> String.slice(command, 0, 200),
         kind: "execute",
         locations: [],
         # Allowing every command isn't allowing it a token.
         ask: "run_command with #{listed}",
         secrets: names,
         outside: Secrets.Use.outside(command, secrets),
         content: words("```sh\n#{command}\n```\n\nIt's given #{listed}, from your Keychain.")
       }}
    end
  end

  defp builtin("web_request", args, _) do
    with {:ok, r} <- Secrets.Use.request(args),
         {:ok, [secret]} <- Secrets.Use.named([args["secret"]]) do
      sends = if r.body, do: "\n\nIt sends:\n\n```\n#{r.body}\n```", else: ""
      headers = Enum.map_join(r.headers, fn {k, v} -> "\n#{k}: #{v}" end)

      {:ok,
       %{
         do: {:web_request, r, secret.name},
         title: "#{r.method} #{String.slice(r.url, 0, 200)}",
         kind: "other",
         locations: [],
         ask: "web_request with #{secret.name}",
         secrets: [secret.name],
         outside: Secrets.Use.outside_site(r, secret),
         content: words("#{r.method} #{r.url}#{headers}\n\nIt's sent with #{secret.name}, from your Keychain.#{sends}")
       }}
    end
  end

  defp builtin("run_command", %{"command" => command}, _) when is_binary(command) and command != "" do
    {:ok,
     %{
       do: {:run, command},
       title: "Run " <> String.slice(command, 0, 200),
       kind: "execute",
       locations: [],
       ask: "run_command",
       content: words("```sh\n#{command}\n```")
     }}
  end

  defp builtin("update_plan", %{"steps" => steps}, _) when is_list(steps) do
    entries =
      for %{"content" => c} = step <- steps, is_binary(c) do
        status = if step["status"] in ~w(pending in_progress completed), do: step["status"], else: "pending"
        %{content: c, priority: "medium", status: status}
      end

    {:ok, %{do: {:plan, entries}, title: "Plan", kind: "think", locations: [], ask: false, quiet: true}}
  end

  # What it runs is put to the person first if it changes something: see go/3.
  defp builtin("specialist", %{"request" => request} = args, _) when is_binary(request) and request != "" do
    model = if is_binary(args["model"]) and args["model"] != "", do: args["model"]
    data = if is_binary(args["data"]), do: args["data"]

    cond do
      not MCP.fits?(request, data) ->
        {:error, "That's too much for a specialist."}

      model != nil and not MCP.askable?(model) ->
        {:error, "There's no specialist called #{String.slice(model, 0, 50)}."}

      true ->
        title = "Ask #{model || "a specialist"}: #{String.slice(request, 0, 100)}"
        {:ok, %{do: {:specialist, request, model, data}, title: title, kind: "think", locations: [], ask: false}}
    end
  end

  defp builtin("calculate", %{"expression" => e}, _) when is_binary(e) and e != "" do
    {:ok, %{do: {:calculate, e}, title: "Work out #{String.slice(e, 0, 100)}", kind: "think", locations: [], ask: false}}
  end

  defp builtin("task", %{"prompt" => prompt} = args, t) when is_binary(prompt) and prompt != "" do
    model = if is_binary(args["model"]) and args["model"] != "", do: args["model"], else: t.model

    {:ok,
     %{
       do: {:task, prompt, model},
       title: "Task: #{String.slice(prompt, 0, 100)}",
       kind: "think",
       locations: [],
       ask: false
     }}
  end

  defp builtin("question", %{"question" => q} = args, _) when is_binary(q) and q != "" do
    options = for o <- List.wrap(args["options"]), is_binary(o), o != "", do: String.slice(o, 0, 200)

    {:ok,
     %{
       do: {:question, String.slice(q, 0, 2000), Enum.take(Enum.uniq(options), 20)},
       title: "Ask: #{String.slice(q, 0, 100)}",
       kind: "think",
       locations: [],
       ask: false
     }}
  end

  # The memory: reading goes ahead, changing it asks, with what's kept or forgotten.
  defp builtin(name, args, t) when name in ["memory_search", "memory_recent"] do
    args = if Map.has_key?(args, "effort"), do: args, else: Map.put(args, "effort", effort(t))
    of = if args["effort"] in [nil, ""], do: "", else: " (#{args["effort"]})"

    {title, kind} =
      if name == "memory_search",
        do: {"Search memory#{of}: #{String.slice(to_string(args["query"]), 0, 100)}", "search"},
        else: {"Recent memories#{of}", "read"}

    {:ok, %{do: {:memory, name, args}, title: title, kind: kind, locations: [], ask: false}}
  end

  defp builtin("memory_save", args, t) do
    args =
      if Map.has_key?(args, "efforts") or Map.has_key?(args, "effort"),
        do: args,
        else: Map.put(args, "efforts", List.wrap(effort(t)))

    text = if is_binary(args["text"]), do: args["text"], else: ""
    efforts = List.wrap(args["efforts"] || args["effort"])
    tags = if efforts == [], do: "", else: " [#{Enum.map_join(efforts, ", ", &to_string/1)}]"
    what = if args["id"], do: "Change memory #{args["id"]}", else: "Remember"

    {:ok,
     %{
       do: {:memory, "memory_save", args},
       title: "#{what}#{tags}: #{String.slice(text, 0, 100)}",
       kind: "edit",
       locations: [],
       ask: "memory_save",
       content: words("#{args["kind"] || "note"}#{tags}:\n\n#{text}")
     }}
  end

  defp builtin("memory_forget", args, _) do
    case Whittle.Memory.get(args["id"]) do
      nil ->
        {:error, "There's no memory #{inspect(args["id"])}."}

      m ->
        {:ok,
         %{
           do: {:memory, "memory_forget", %{"id" => m.id}},
           title: "Forget memory #{m.id}: #{String.slice(m.text, 0, 100)}",
           kind: "delete",
           locations: [],
           ask: "memory_forget",
           content: words("Forget this, for every agent:\n\n#{m.text}")
         }}
    end
  end

  defp builtin("jobs", args, _), do: {:ok, %{do: {:jobs, args}, title: "Scheduled jobs", kind: "read", locations: [], ask: false}}

  defp builtin("job_set", args, _) do
    with {:ok, job, shown} <- Jobs.Tools.draft(args) do
      {:ok,
       %{
         do: {:job, job},
         title: "Schedule: #{String.slice(job["what"], 0, 100)}",
         kind: "edit",
         locations: [],
         ask: "job_set",
         content: words(shown)
       }}
    end
  end

  # It reads only what was given already, so it goes ahead.
  defp builtin("expand", %{"ref" => ref} = args, _) when is_binary(ref) and ref != "" do
    asked = Map.take(args, ~w(question section lines jq))

    {:ok,
     %{do: {:expand, ref, asked}, title: "Read more of #{String.slice(ref, 0, 20)}", kind: "read", locations: [], ask: false}}
  end

  defp builtin("expand", _, _), do: {:error, "Say which ref, in ref."}

  defp builtin("mcp_tools", args, t) do
    with {:ok, server} <- server(args, t),
         {:ok, said} <- Servers.tools(server, for(name <- List.wrap(args["tools"]), is_binary(name), do: name)) do
      {:ok, %{do: {:say, said}, title: "What #{server.name} can do", kind: "read", locations: [], ask: false}}
    end
  end

  # Asked about, and allowed, as that one tool, not as every tool there is.
  defp builtin("mcp_call", args, t) do
    with {:ok, server} <- server(args, t),
         {:ok, given} <- arguments(args["arguments"]) do
      case Enum.find(server.tools, &(&1["name"] == args["tool"])) do
        nil ->
          with {:ok, _} <- Servers.tools(server, [to_string(args["tool"] || "(none given)")]),
               do: {:error, "Say which tool, in tool."}

        tool ->
          use_tool(safe(server.name) <> "__" <> safe(tool["name"]), {server, tool}, given)
      end
    end
  end

  defp builtin(name, args, t) when name in ["web_fetch", "web_search"], do: Web.plan(name, args, t[:searches])
  defp builtin(name, args, t), do: Files.plan(name, args, t)

  defp server(%{"server" => name}, t) when is_map_key(t.servers, name), do: {:ok, t.servers[name]}
  defp server(_, t), do: {:error, "Say which server, in server: #{t.servers |> Map.keys() |> Enum.sort() |> Enum.join(", ")}."}

  # Some models write them as text.
  defp arguments(nil), do: {:ok, %{}}
  defp arguments(%{} = args), do: {:ok, args}

  defp arguments(text) do
    with true <- is_binary(text),
         {:ok, %{} = args} <- JSON.decode(text),
         do: {:ok, args},
         else: (_ -> {:error, "arguments is an object, as mcp_tools shows it."})
  end

  defp use_tool(name, {server, tool}, args) do
    looks? = get_in(tool, ["annotations", "readOnlyHint"]) == true

    {:ok,
     %{
       do: {:mcp, server, tool["name"], args},
       title: "#{server.name}: #{tool["title"] || tool["name"]}",
       kind: if(looks?, do: "read", else: "other"),
       locations: [],
       ask: if(looks?, do: false, else: name),
       # It has to say so: a tool that says nothing, which is nil, may delete things.
       safe: with(says when is_boolean(says) <- get_in(tool, ["annotations", "destructiveHint"]), do: not says, else: (_ -> nil)),
       content: words("```json\n#{JSON.encode!(args)}\n```")
     }}
  end

  # The person says yes, once or always, or no.
  defp allowed(t, _, %{ask: false}), do: {:ok, t}

  # With nobody there, as in a scheduled job, it's judged and never asked.
  defp allowed(%{unattended: judge} = t, _, p), do: with(:ok <- judge.(p), do: {:ok, t}, else: ({:refuse, why} -> {:error, why}))

  # In auto mode it goes ahead, shown as not having asked, unless it could lose something (see `Whittle.Auto`).
  defp allowed(%{auto: true} = t, id, p) do
    case Auto.why(p, t.cwd) do
      nil ->
        update(t, %{
          sessionUpdate: "tool_call_update",
          toolCallId: id,
          title: p.title,
          kind: p.kind,
          status: "in_progress",
          content: p[:content] || [],
          _meta: %{whittle: Map.merge(%{auto: true}, about(p))}
        })

        {:ok, t}

      why ->
        # What was always allowed before doesn't cover these.
        p = Map.merge(p, %{content: (p[:content] || []) ++ words("Auto mode asks first, as #{why}."), why: why})
        asked(t, id, if(p.ask == "run_command" or p[:outside], do: %{p | ask: {p.ask, id}}, else: p))
    end
  end

  # What a token isn't for asks each time, whatever was always allowed before.
  defp allowed(t, id, %{outside: why} = p) when is_binary(why) do
    p = Map.merge(p, %{ask: {p.ask, id}, content: (p[:content] || []) ++ words("Whittle points out that #{why}."), why: why})
    asked(t, id, p)
  end

  defp allowed(t, id, p), do: asked(t, id, p)

  defp asked(t, id, p) do
    if MapSet.member?(t.allowed, p.ask) do
      {:ok, t}
    else
      tool = %{
        toolCallId: id,
        title: p.title,
        kind: p.kind,
        status: "pending",
        locations: p.locations,
        content: p[:content] || []
      }

      options = [
        %{optionId: "allow_once", name: "Allow", kind: "allow_once"},
        %{optionId: "allow_always", name: p[:always] || "Always allow #{said(p.ask)} here", kind: "allow_always"},
        %{optionId: "reject_once", name: "Don't allow", kind: "reject_once"}
      ]

      # Allowing one command that could lose something never allows the next.
      options = if is_tuple(p.ask), do: Enum.reject(options, &(&1.kind == "allow_always")), else: options
      more = Map.merge(if(p[:why], do: %{why: p.why}, else: %{}), about(p))
      tool = if more != %{}, do: Map.put(tool, :_meta, %{whittle: more}), else: tool

      # Agents working together say what for, so what's allowed for one isn't asked for another (see `Whittle.ACP.Together`).
      params = Map.merge(%{toolCall: tool, options: options}, if(t[:together], do: %{ask: p.ask}, else: %{}))

      case client(t, "session/request_permission", params, :infinity) do
        {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => "allow_once"}}} ->
          {:ok, t}

        {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => "allow_always"}}} ->
          send(t.main, {:allow, self(), p.ask})
          {:ok, %{t | allowed: MapSet.put(t.allowed, p.ask)}}

        _ ->
          :no
      end
    end
  end

  # Which saved tokens it's given, so an app doesn't take it for the same command without them.
  defp about(%{secrets: names}), do: %{secrets: names}
  # Which MCP tool it is, so an app can allow that one for longer than a session.
  defp about(%{do: {:mcp, _, _, _}, ask: name}) when is_binary(name), do: %{tool: name}
  defp about(_), do: %{}

  defp said({ask, _}), do: ask
  defp said(ask), do: ask

  # Each gives the call's status, what it shows, what the model's told, and the tools.
  defp go(%{do: {:read, at}}, t, _) do
    case look(t, at.path, Map.delete(at, :path)) do
      {:ok, %{"content" => content}} when is_binary(content) -> {"completed", [], content, t}
      other -> failed("Couldn't read #{at.path}", other, t)
    end
  end

  # With SKILL.md goes the skill's folder, as its steps can run what's in it.
  defp go(%{do: {:skill, path, folder}}, t, _) do
    case read(t, path) do
      {:ok, %{"content" => content}} when is_binary(content) ->
        said = Regex.replace(~r/\A---\r?\n.*?\r?\n---\r?\n/s, content, "")
        {"completed", [], if(folder, do: "This skill's folder is #{folder}\n\n" <> said, else: said), t}

      other ->
        failed("Couldn't read #{path}", other, t)
    end
  end

  defp go(%{do: {:write, path, content}} = p, t, _) do
    case write(t, path, content) do
      {:ok, _} -> {"completed", p.content, Enum.join(["Done: #{p.title}." | List.wrap(p[:warning])], " "), t}
      other -> failed("Couldn't write #{path}", other, t)
    end
  end

  defp go(%{do: {:run, command}}, t, id) do
    case terminal(t, "/bin/sh", ["-c", command], id) do
      {:ok, ended, output, shown} ->
        output = Whittle.Output.plain(output)

        case ended do
          :timeout -> {"failed", shown, output <> "\n[stopped: it took too long]", t}
          %{"exitCode" => 0} -> {"completed", shown, output <> "\n[exit code 0]", t}
          %{"exitCode" => code} when is_integer(code) -> {"failed", shown, output <> "\n[exit code #{code}]", t}
          %{"signal" => signal} -> {"failed", shown, output <> "\n[stopped by #{signal}]", t}
          _ -> {"failed", shown, output, t}
        end

      other ->
        failed("Couldn't run it", other, t)
    end
  end

  # Whittle runs these itself: the app is never given the token.
  defp go(%{do: {:with_secrets, command, names}}, t, _) do
    with {:ok, secrets} <- Secrets.Use.named(names) do
      {ended, out} = Secrets.Use.run(command, secrets, t.cwd)

      {status, how} =
        case ended do
          %{"exitCode" => 0} -> {"completed", "exit code 0"}
          %{"exitCode" => code} -> {"failed", "exit code #{code}"}
          :timeout -> {"failed", "stopped: it took too long"}
          :unstarted -> {"failed", "not run"}
          _ -> {"failed", "stopped"}
        end

      {status, words("```\n#{Whittle.Long.first(out, 4000)}\n```"), "#{out}\n[#{how}]", t}
    else
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  defp go(%{do: {:web_request, r, name}}, t, _) do
    with {:ok, [secret]} <- Secrets.Use.named([name]) do
      {status, out} = Secrets.Use.send(r, secret, t.cwd)
      {if(status in 200..299, do: "completed", else: "failed"), words("```\n#{Whittle.Long.first(out, 4000)}\n```"), out, t}
    else
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  # What's run can be worked out only once it's allowed, such as a web address
  # looked up, which leaves this Mac.
  defp go(%{do: {:exec, argv, then}} = p, t, id) when is_function(argv, 0) do
    case argv.() do
      {:ok, argv} -> go(%{p | do: {:exec, argv, then}}, t, id)
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  # What came back can ask for another run, worked out and checked again, such as a redirect's next hop.
  defp go(%{do: {:exec, [program | args], then}} = p, t, id) do
    case terminal(t, program, args, nil) do
      {:ok, :timeout, _, _} ->
        {"failed", words("It took too long."), "It took too long.", t}

      {:ok, ended, output, _} ->
        case then.(ended["exitCode"], output) do
          {:exec, argv, then} ->
            go(%{p | do: {:exec, argv, then}}, t, id)

          {status, said} ->
            {status, words(Whittle.Long.first(said, 4000)), said, t}
        end

      other ->
        failed("Couldn't run it", other, t)
    end
  end

  defp go(%{do: {:jobs, args}}, t, _) do
    case Jobs.Tools.look(args) do
      {:ok, text, _} -> {"completed", words(text), text, t}
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  defp go(%{do: {:job, job}}, t, _) do
    case Jobs.Tools.set(job) do
      {:ok, text, _} -> {"completed", words(text), text, t}
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  defp go(%{do: {:expand, ref, asked}}, t, _) do
    case Refs.expand(ref, asked) do
      {:ok, text} -> {"completed", [], text, t}
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  defp go(%{do: {:calculate, e}}, t, _) do
    case Calc.evaluate(e) do
      {:ok, r} -> {"completed", words(Calc.said(r)), Calc.calculated(r), t}
      {:error, why} -> {"failed", words(why), why, t}
    end
  end

  defp go(%{do: {:plan, entries}}, t, _) do
    update(t, %{sessionUpdate: "plan", entries: entries})
    {"completed", [], "The plan is shown.", t}
  end

  defp go(%{do: {:specialist, request, model, data}}, t, id) do
    ctx = [task: t.task, entry: :acp, data: data, model: model] ++ t.coordinator
    started = System.monotonic_time(:millisecond)

    case Coordinator.answer(request, ctx) do
      {:ok, %{proposal: nil} = r} ->
        {"completed", words(r.text), specialist(r, r.text), t, how(r, System.monotonic_time(:millisecond) - started)}

      {:ok, r} ->
        case proposed(r, t, id) do
          {status, content, said, t} -> {status, content, said, t, how(r, System.monotonic_time(:millisecond) - started)}
        end

      {:escalate, _, why} ->
        failed("No specialist could do it, so do it yourself", {:error, why}, t)

      {:error, why} ->
        {"failed", words(why), why, t}
    end
  end

  # Whatever goes wrong in a sub-agent is the task's failure, not the turn's.
  defp go(%{do: {:task, prompt, model}}, t, _) do
    said =
      try do
        Answer.task(prompt, model, nested(t, prompt))
      rescue
        e -> {:error, "it broke: " <> String.slice(Exception.message(e), 0, 500), t.allowed}
      catch
        kind, why -> {:error, "it broke: #{kind} #{String.slice(inspect(why), 0, 500)}", t.allowed}
      end

    case said do
      {:ok, text, allowed} ->
        text = if text =~ ~r/\S/, do: text, else: "The task gave no answer."
        {"completed", words(Whittle.Long.first(text, 4000)), text, %{t | allowed: allowed}}

      {:error, why, allowed} ->
        why = "The task failed: " <> why
        {"failed", words(why), why, %{t | allowed: allowed}}
    end
  end

  # In a form, if the app has forms (`elicitation.form`), or as choices, or,
  # with neither, in the model's answer.
  defp go(%{do: {:question, q, options}}, t, id) do
    cond do
      is_map(t.caps["elicitation"]) and is_map(t.caps["elicitation"]["form"]) ->
        answer =
          if options == [],
            do: %{type: "string", title: "Answer"},
            else: %{type: "string", title: "Answer", oneOf: for(o <- options, do: %{const: o, title: o})}

        schema = %{type: "object", properties: %{answer: answer}, required: ["answer"]}

        case client(t, "elicitation/create", %{toolCallId: id, mode: "form", message: q, requestedSchema: schema}, :infinity) do
          {:ok, %{"action" => "accept", "content" => %{"answer" => a}}} when is_binary(a) and a != "" ->
            answered("They answered: #{a}", t)

          {:ok, %{"action" => "decline"}} ->
            answered("They chose not to answer. Carry on without it, or ask in your answer.", t)

          {:ok, %{"action" => _}} ->
            answered("They closed the question without answering. Carry on without it, or ask in your answer.", t)

          other ->
            failed("Couldn't ask", other, t)
        end

      options != [] ->
        tool = %{toolCallId: id, title: q, kind: "think", status: "pending", content: words(q)}
        ids = options |> Enum.with_index() |> Map.new(fn {o, n} -> {"answer-#{n}", o} end)
        choices = for {o, n} <- Enum.with_index(options), do: %{optionId: "answer-#{n}", name: o, kind: "allow_once"}

        case client(t, "session/request_permission", %{toolCall: tool, options: choices}, :infinity) do
          {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => chosen}}} when is_map_key(ids, chosen) ->
            answered("They chose: #{ids[chosen]}", t)

          {:ok, _} ->
            answered("They didn't choose. Carry on without it, or ask in your answer.", t)

          other ->
            failed("Couldn't ask", other, t)
        end

      # Nothing to ask with, so the model asks in its answer, and the turn goes on.
      true ->
        said = "The app can't show a question. Ask it in your answer, and stop there: their reply comes as their next message."
        {"completed", [], said, t}
    end
  end

  defp go(%{do: {:say, said}}, t, _), do: answered(said, t)

  defp go(%{do: {:mcp, server, tool, args}}, t, _) do
    case MCPClient.call(server, tool, args) do
      # The model is shown them once its calls are done (`Whittle.ACP.Answer`).
      {:ok, text, pictures} ->
        {"completed", words(text) ++ Enum.map(pictures, &Picture.block/1), text,
         Map.update(t, :pictures, pictures, &(&1 ++ pictures))}

      {:error, why} ->
        {"failed", words(why), why, t}
    end
  end

  defp go(%{do: {:memory, name, args}}, t, _) do
    case MCP.Memory.call(name, args, "whittle acp") do
      %{isError: false, content: [%{text: text} | _]} -> {"completed", words(text), text, t}
      %{content: [%{text: why} | _]} -> {"failed", words(why), why, t}
    end
  rescue
    _ -> {"failed", words("Couldn't reach the memory."), "Couldn't reach the memory.", t}
  end

  defp answered(said, t), do: {"completed", words(said), said, t}

  # What a specialist said, for the model: who, at which size, whether a program checked it, and what was tried.
  defp specialist(r, text) do
    checked =
      case {r.verified, r.how} do
        {true, _} -> "verified: a program checked it"
        {_, :looked} -> "unverified: a command found it, and a small model chose which command"
        {_, :suggested} -> "unverified: it only wrote a command, which nothing has run, so check it before you use it"
        _ -> "unverified: nothing checked it, so check it yourself"
      end

    "#{r.by} (#{Trail.size(r.size)}, #{checked}) said:\n#{text}\n\nUse this in your work, or check your own against it." <>
      "\n\nTried: #{Trail.summary(r.tried)}"
  end

  # For the app: which model answered, how it was picked, whether it was checked, and how long it took.
  defp how(r, ms) do
    %{
      whittle: %{
        model: r.by,
        size: Trail.size(r.size),
        source: r.source && to_string(r.source),
        verified: r.verified,
        how: to_string(r.how),
        ms: ms,
        tried: Trail.summary(r.tried)
      }
    }
  end

  # A command a specialist would run that changes something, or goes online, runs only once the person agrees.
  defp proposed(%{proposal: plan} = r, t, id) do
    shown = Kit.shown(plan)

    ask = %{
      title: "#{t.prefix}#{r.by}: #{String.slice(shown, 0, 200)}",
      kind: "execute",
      locations: [],
      # "Always" covers this exact command only, not others the same model might run.
      ask: "#{r.by} #{shown}",
      content: words("```\n#{shown}\n```"),
      plan: plan
    }

    case allowed(t, id, ask) do
      {:ok, t} ->
        case (t.coordinator[:go] || (&Kit.go/1)).(plan) do
          {:ok, out} ->
            {"completed", words(out),
             specialist(
               r,
               "Ran #{shown}#{if(t[:auto], do: "", else: ", as the person agreed")}:\n" <> Screen.text(plan.command, out)
             ), t}

          {:error, why} ->
            failed("#{r.by} couldn't run it", {:error, why}, t)
        end

      {:error, why} ->
        {"failed", words(why), why, t}

      :no ->
        no = "The person said no, so #{r.by} ran nothing: #{shown}"
        {"failed", words(no), no, t}
    end
  end

  defp failed(what, {:error, why}, t), do: {"failed", words("#{what}: #{why}"), "#{what}: #{why}", t}
  defp failed(what, _, t), do: {"failed", words(what <> "."), what <> ".", t}

  @doc """
  Runs a program in the app's terminal, in the session's folder (`t.cwd`), and
  waits for it: `{:ok, exit or :timeout, output, what's shown}`. With `id`, the
  call shows the terminal as it runs.
  """
  def terminal(t, program, args, id) do
    with {:ok, ended, output, truncated, shown} <- opened(t, program, args, id, if(id, do: @bytes, else: 1_000_000)) do
      {:ok, ended, if(truncated, do: "[the start was cut]\n", else: "") <> output, shown}
    end
  end

  @doc """
  Runs an argv in the app's terminal, unshown, keeping at most `limit` bytes of
  its output: `{:ok, exit or :timeout, output, whether its start was cut}`.
  """
  def exec(t, [program | args], limit) do
    with {:ok, ended, output, truncated, _} <- opened(t, program, args, nil, limit),
         do: {:ok, ended, output, truncated == true}
  end

  defp opened(t, program, args, id, limit) do
    create = %{command: program, args: args, cwd: t.cwd, env: [], outputByteLimit: limit}

    with {:ok, %{"terminalId" => terminal}} <- client(t, "terminal/create", create) do
      shown = [%{type: "terminal", terminalId: terminal}]
      if id, do: update(t, %{sessionUpdate: "tool_call_update", toolCallId: id, status: "in_progress", content: shown})
      wait = Application.get_env(:whittle, :command_wait, 300_000)

      ended =
        case client(t, "terminal/wait_for_exit", %{terminalId: terminal}, wait) do
          {:ok, exit} ->
            exit

          _ ->
            client(t, "terminal/kill", %{terminalId: terminal})
            :timeout
        end

      {output, truncated} =
        with {:ok, %{"output" => o} = r} <- client(t, "terminal/output", %{terminalId: terminal}),
             do: {o, r["truncated"]},
             else: (_ -> {"", false})

      client(t, "terminal/release", %{terminalId: terminal})
      {:ok, ended, output, truncated, shown}
    end
  end

  @doc """
  Reads a file through the app, with `line` and `limit` if `at` gives them:
  with its `fs` if it lends reading, or else through its terminal.
  """
  def read(t, path, at \\ %{}) do
    if fs?(t, "readTextFile"),
      do: client(t, "fs/read_text_file", Map.put(at, :path, path)),
      else: Files.read_through(t, path, at)
  end

  @doc """
  Reads a file as `read/3` does, or, for a PDF or a picture, the words in it,
  which macOS reads in the app's terminal (`Whittle.Scan`). Only for looking:
  an edit reads what's really there.
  """
  def look(t, path, at \\ %{}) do
    kind = Scan.kind(path)

    if kind && Scan.here?() && t.caps["terminal"] == true do
      with {:ok, scan} <- Scan.through(t, kind, path),
           do: {:ok, %{"content" => Files.lines(if(kind == "image", do: Scan.unseen(scan), else: Scan.said(scan)), at)}}
    else
      read(t, path, at)
    end
  end

  @doc "Writes a file through the app: with its `fs` if it lends reading and writing, or else through its terminal."
  def write(t, path, content) do
    if fs_write?(t),
      do: client(t, "fs/write_text_file", %{path: path, content: content}),
      else: Files.write_through(t, path, content)
  end

  @doc "Whether the app writes files itself, through `fs`."
  def fs_write?(t), do: fs?(t, "readTextFile") and fs?(t, "writeTextFile")

  defp fs?(%{caps: %{"fs" => %{} = fs}}, what), do: fs[what] == true
  defp fs?(_, _), do: false

  @doc "Asks the app, through the ACP process (`t.main`), and waits for what it says."
  def client(t, method, params, wait \\ 60_000)

  # Only a person is waited for as long as it takes, which is noted apart from what the tool takes.
  def client(t, method, params, :infinity),
    do: Whittle.Stats.span("you", fn _ -> [] end, fn -> asked(t, method, params, :infinity) end)

  def client(t, method, params, wait), do: asked(t, method, params, wait)

  defp asked(t, method, params, wait) do
    ref = make_ref()
    send(t.main, {:call, self(), ref, method, params})

    receive do
      {:client, ^ref, said} -> said
    after
      wait -> {:error, "the app didn't answer"}
    end
  end

  defp update(t, update), do: send(t.main, {:update, self(), update})
end
