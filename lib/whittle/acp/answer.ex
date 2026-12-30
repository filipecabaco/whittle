defmodule Whittle.ACP.Answer do
  @moduledoc "Works out the answer to one message from an editor or app."
  alias Whittle.{
    ACP,
    ACP.Folders,
    ACP.Open,
    ACP.Picture,
    ACP.Servers,
    ACP.Together,
    ACP.Tools,
    Auto,
    Capabilities,
    Connect,
    Coordinator,
    Engine.Lease,
    Jq,
    Kit,
    Long,
    Models,
    Orchestrator,
    Runner,
    Scan,
    Screen,
    Teacher
  }

  alias Whittle.Coordinator.Trail
  alias Whittle.FileFacts
  alias Whittle.Engine.OpenAI
  alias Whittle.Large.Fit
  alias Whittle.Orchestrator.Advice
  alias Whittle.Progress
  alias Whittle.Shell.Trial

  @most 50
  # Why what the orchestrator found in a follow-up isn't the answer.
  @follows "it came partway through a chat, and the orchestrator sees only the last message"
  # Times the large model is asked, in one turn, before it's stopped.
  @steps 100
  # And a sub-agent's.
  @task_steps 15
  # How long servers still starting are waited for before one is chosen, in milliseconds.
  @servers_wait 5000

  # What the large model's told when agents did parts of the request first.
  @unite "The request was split between agents, and each `task` result is what one of them found. They've done the " <>
           "looking up, with the same tools as you: don't read again a file or page they read, nor check what they say. " <>
           "Write one answer to the whole request now, from what they found, not a report from each. " <>
           "Use a tool only when one failed, two disagree, or something the request asks for is missing, and only for that. " <>
           "If it's still missing, say so: never fill it in from memory without saying so. Keep the addresses of the pages " <>
           "they used. Don't hand their jobs out again, and don't mention the agents."

  @doc """
  Sends `main` what to show along the way. `pending` is what was asked last
  time, if anything, and `decision` which model takes it, as
  `Whittle.ACP.route/2` decided, so it isn't decided again here. `task` is
  the turn's, for `Whittle.Coordinator`, and `coordinator` more of what it's
  given.

  When the model decided on can't answer, the prompt goes to `escalate`,
  `{large, work}`, the session's large model and what it's given, told what
  was tried. Without one, what went wrong is said.
  """
  def give(%{prompt: prompt} = work, main) do
    Process.put({__MODULE__, :auto}, work[:auto])
    {words, files} = read(prompt)
    say = &send(main, {:update, self(), &1})

    case {words, work.pending} do
      {"", _} -> say.(ACP.text("Ask for something, such as: which containers are running."))
      {_, nil} -> ask(words, files, work, main)
      {_, pending} -> chosen(words, files, pending, work, main)
    end
  end

  @doc """
  Has the large model answer, as it writes, given what the app adds to its
  instructions and what was said earlier in the session. `work.model` names
  one; nil is the default. With the tools the app lends it (`work.tools`: see
  `Whittle.ACP.Tools`), it works in steps: each time it asks for tools, they're
  run and it carries on, for up to #{@steps}. The model is held all turn
  long (`Whittle.Engine.Lease`), so another isn't loaded in its place while a
  tool runs or the person is asked.

  When the orchestrator split the request (`work.jobs`), each job goes to an
  agent first (`Whittle.ACP.Together`), and the model is given what they said as
  if it had called `task` for each, so it writes the one answer, and can still
  look up what they left out.

  With the orchestrator on, and skills in the session, the medium model chooses
  the one that suits what was asked (`work.wanted`), if any does
  (`Whittle.Orchestrator.Advice`), and it's read before the model starts, as if
  it had called `skill` for it. The MCP server that suits it is chosen in the
  same way, when the person's have too many tools to show them all, and what
  its tools take is given as if by `mcp_tools`.
  """
  def large(work, main) do
    model = work[:model]

    cond do
      Teacher.all() == %{} ->
        say(main, "No small model here does that. To have a large model take the rest: whittle large add NAME mlx MODEL")

      Teacher.engine(model) == nil ->
        say(main, "There's no large model called #{String.slice(to_string(model), 0, 40)}. See: whittle large")

      work[:skill] != nil and not Teacher.tools?(model) ->
        say(
          main,
          "#{model || Teacher.default()} can't use tools, so it can't read a skill. Pick another large model for this chat."
        )

      true ->
        telling(main, fn -> turn(work, model, main) end)
    end
  end

  defp turn(%{message: message} = work, model, main) do
    tools =
      if Teacher.tools?(model), do: Tools.new(work[:tools] && Map.merge(work.tools, %{model: model, task: work[:task]}), main)

    tools = tools && Map.put(tools, :wanted, first_asked(work))
    jobs = if tools && "task" in tools.builtin, do: work[:jobs] || [], else: []
    told = told(work, tools, model)
    # What's only so for this turn comes with it, as what's above the chat stays the same all through.
    notes = List.wrap(told.changed) ++ if(jobs == [], do: [], else: [@unite])
    asked = seen(Enum.join(notes ++ [message], "\n\n"), work[:images] || [], model)
    # Kept as it was sent, pictures too, so the next turn starts the same way.
    send(main, {:given, self(), asked})
    send(main, {:told, self(), Map.delete(told, :changed)})
    history = if Teacher.sees?(model), do: work[:history] || [], else: Picture.unseen(work[:history] || [])
    messages = [%{role: "system", content: told.system} | history] ++ [%{role: "user", content: asked}]

    opts = %{model: model, effort: work[:effort], steps: @steps, said: streamed(main), day: told.day}

    {advice, tools} = advised(work, tools)
    {found, tools} = agents(jobs, tools, model, work[:helped] == true)
    found = advice ++ found
    step = if found == [], do: 1, else: 2

    Teacher.engine(model)
    |> Lease.hold("an ACP turn", fn -> loop(messages, found, tools, opts, step) end)
    |> over(main)
  end

  # Runs `fun`, telling the person when a large model is on hold for want of room, and why. It's marked, so
  # an app that doesn't show thoughts can still show it.
  defp telling(main, fun),
    do: Progress.with(Progress.held_only(&thought(main, &1 <> "\n", %{_meta: %{whittle: %{on_hold: true}}})), fun)

  defp thought(main, t, more \\ %{}),
    do: send(main, {:update, self(), Map.merge(%{sessionUpdate: "agent_thought_chunk", content: %{type: "text", text: t}}, more)})

  # What's above the chat: `%{system:, now:, day:, for:, changed:}`. It's what the chat was first told, to the
  # letter, with what changed since in `changed`, for this turn's message. A chat that's new, on another model or
  # with other tools is told afresh, as all of it is read again anyway.
  defp told(work, tools, model) do
    # What was said before the chat was handed over comes before what the app adds.
    now =
      Tools.sections(tools) ++
        [{"what was said before this chat", work[:earlier] || ""}, {"the app's instructions", work[:system] || ""}]

    here = {model || Teacher.default(), tools && {tools.builtin, tools.lent |> Map.keys() |> Enum.sort()}}

    case work[:told] do
      %{for: ^here, now: was} = told ->
        Map.merge(told, %{now: now, changed: Tools.changed(was, now)})

      _ ->
        system = Enum.join([Tools.system(tools)] ++ List.wrap(work[:earlier]) ++ List.wrap(work[:system]), "\n\n")

        %{
          system: system,
          now: now,
          day: Date.to_iso8601(NaiveDateTime.to_date(NaiveDateTime.local_now())),
          for: here,
          changed: nil
        }
    end
  end

  # How the turn ended, said if it isn't that it was done.
  defp over({:ok, new, _}, main), do: kept(main, new)

  defp over({:stopped, new, _}, main) do
    say(main, "\n\nWhittle stopped it there: that was #{@steps} steps. Say go on, and it carries on.")
    send(main, {:stop_reason, self(), "max_turn_requests"})
    kept(main, new)
  end

  defp over({:cut, new, _}, main) do
    say(main, "\n\nWhittle stopped it there: that's the most it writes at once. Say go on, and it carries on.")
    send(main, {:stop_reason, self(), "max_tokens"})
    kept(main, new)
  end

  # What it had written before it broke isn't the answer, so this starts apart from it.
  defp over({:error, why, _}, main), do: say(main, if(Process.get({__MODULE__, :wrote}), do: "\n\n#{why}", else: why))

  @doc """
  Has the large model do what was asked with the skill the person named,
  `work.skill`, which it's given as it starts, as if it had opened it. The name
  is only looked for here, as the session's skills may still have been being
  found. With none called that, it says so. `large` is `large/2`, or what stands in for it.
  """
  def skill(%{skill: name} = work, main, large \\ &large/2) do
    skills = Tools.found(work.tools.skills)
    same = &(String.downcase(&1) == String.downcase(name))

    case Enum.find(skills, &(&1.name == name)) || Enum.find(skills, &same.(&1.name)) do
      nil ->
        names = ["large" | Enum.map(skills, & &1.name)]

        near =
          case Enum.filter(names, &(String.jaro_distance(String.downcase(&1), String.downcase(name)) > 0.85)) do
            [] -> ""
            near -> " Did you mean: #{near |> Enum.uniq() |> Enum.take(3) |> Enum.map_join(", ", &"/#{&1}")}?"
          end

        say(main, "There's no command or skill called /#{name}.#{near}")

      %{name: name} ->
        large.(%{work | skill: name, tools: %{work.tools | skills: skills}}, main)
    end
  end

  # What the chat started with, which orders the skills listed. Not what's asked now: the list is at the
  # top of all the model reads, and were it in another order each time, all of it would be read again.
  defp first_asked(work) do
    first = Enum.find(work[:history] || [], &((&1[:role] || &1["role"]) == "user"))
    said = work[:first] || (first && (first[:content] || first["content"]))
    if is_binary(said), do: said, else: work[:wanted]
  end

  # The skill that suits what was asked, read, and the server's tools: `{the calls and what they gave, the tools}`.
  # One the person named is read whatever was read before, as they asked for it now, and none is chosen.
  defp advised(%{skill: name}, %{} = tools), do: given([{"advice-1", "skill", "name", name}], tools)

  defp advised(%{wanted: wanted} = work, %{builtin: builtin} = tools) when is_binary(wanted) do
    if Orchestrator.on?() do
      history = work[:history] || []
      skill = "skill" in builtin && Advice.of(wanted, tools.skills, read_already(history, "skill", "name"))
      server = "mcp_tools" in builtin && server(work, tools, read_already(history, "mcp_tools", "server"))
      given([{"advice-1", "skill", "name", skill}, {"advice-2", "mcp_tools", "server", server}], tools)
    else
      {[], tools}
    end
  end

  defp advised(_, tools), do: {[], tools}

  defp given(chosen, tools) do
    for {id, name, key, chosen} <- chosen, is_binary(chosen), reduce: {[], tools} do
      {found, tools} ->
        call = %{id: id, name: name, arguments: JSON.encode!(%{key => chosen})}
        {said, tools} = Tools.run(call, tools)
        asked = %{id: id, type: "function", function: Map.take(call, [:name, :arguments])}

        {found ++ [%{role: "assistant", content: "", tool_calls: [asked]}, %{role: "tool", tool_call_id: id, content: said}],
         tools}
    end
  end

  # Chosen already, when the orchestrator was asked first.
  defp server(%{server: name}, tools, read), do: if(is_map_key(tools.servers, name) and name not in read, do: name)
  defp server(%{wanted: wanted}, tools, read), do: Advice.server(wanted, Servers.described(tools.servers), read)

  # The skills a chat has read, or the servers it has seen the tools of, from the calls in it, as they are here or as they're kept.
  defp read_already(history, tool, key) do
    for m <- history,
        call <- m[:tool_calls] || m["tool_calls"] || [],
        f = call[:function] || call["function"] || %{},
        (f[:name] || f["name"]) == tool,
        {:ok, %{^key => name}} <- [JSON.decode(f[:arguments] || f["arguments"] || "")],
        do: name
  end

  # Each job done by an agent, before the model that writes the answer is held: `{what it's given, the tools}`.
  # Another model's agents are used when they're faster (`Teacher.helper/1`), unless a model was named; it makes
  # way for the one that writes. If it can't be readied, the agents run on the one that writes.
  # An agent is given its job and nothing else: when it was told the whole request too, each did all of it.
  defp agents([], tools, _, _), do: {[], tools}

  defp agents(jobs, tools, model, helped?) do
    calls =
      for {job, i} <- Enum.with_index(jobs, 1), do: %{id: "agent-#{i}", name: "task", arguments: JSON.encode!(%{prompt: job})}

    helper = if helped?, do: Teacher.helper(model)

    {said, tools} =
      with name when is_binary(name) <- helper,
           {:ok, said, tools} <- Lease.hold(Teacher.engine(name), "agents", fn -> together(calls, tools, name) end) do
        {said, tools}
      else
        _ ->
          case Lease.hold(Teacher.engine(model), "agents", fn -> together(calls, tools, model) end) do
            {:ok, said, tools} -> {said, tools}
            {:error, why} -> {Enum.map(calls, fn _ -> "The task failed: #{why}" end), tools}
          end
      end

    asked = for c <- calls, do: %{id: c.id, type: "function", function: Map.take(c, [:name, :arguments])}
    results = for {c, text} <- Enum.zip(calls, said), do: %{role: "tool", tool_call_id: c.id, content: text}
    {[%{role: "assistant", content: "", tool_calls: asked} | results], tools}
  end

  defp together(calls, tools, model) do
    with :ok <- Teacher.ready(model) do
      info = fn _ -> [model: model || Teacher.default(), size: "large"] end

      {said, after_them} =
        Whittle.Stats.inside("agents", info, fn -> Together.run(calls, %{tools | model: model}, Teacher.at_once(model)) end)

      {:ok, said, %{after_them | model: tools.model}}
    end
  end

  # What was asked, with the images that came with it, for a model that sees. One that doesn't is told
  # there were some, so it doesn't answer as if it had looked. The kept chat has only the words.
  defp seen(message, [], _), do: message

  defp seen(message, images, model) do
    if Teacher.sees?(model),
      do: [%{type: "text", text: message} | for(url <- images, do: %{type: "image_url", image_url: %{url: url}})],
      else: Enum.join([message | unseen(images)], "\n\n")
  end

  # The words in each, which macOS can read, for a model that can't look.
  defp unseen(images) do
    said = for "data:" <> _ = url <- images, {:ok, scan} <- [scan(url)], scan.text != "", do: Scan.unseen(scan)
    if said == [], do: ["[An image came with this, and you can't see images. Say so if it matters.]"], else: said
  end

  defp scan(url) do
    with [_, coded] <- String.split(url, ";base64,", parts: 2),
         {:ok, bytes} <- Base.decode64(coded),
         do: Scan.bytes("image", bytes),
         else: (_ -> {:error, "it isn't a picture"})
  end

  @doc """
  What the pictures in `work.images` say, when that's all that's asked: macOS
  reads them, with no model. If it isn't sure of a line, a large model that
  sees is shown them instead (`large`, as `large/2`); without one, its reading
  is given, with the lines it wasn't sure of.
  """
  def words(%{images: images} = work, main, large \\ &large/2) do
    scans = Enum.map(images, &scan/1)
    read = for {:ok, scan} <- scans, do: scan

    if Teacher.sees?(work[:model]) and not (length(read) == length(scans) and Enum.all?(read, &Scan.clear?/1)) do
      large.(work, main)
    else
      Whittle.Stats.request(:acp, work.message, [], fn ->
        say(
          main,
          Enum.map_join(scans, "\n\n", fn
            {:ok, s} -> Scan.said(s)
            {:error, why} -> "Whittle couldn't read that: #{why}."
          end)
        )

        Whittle.Stats.saw(:answered, model: "whittle")
      end)
    end
  end

  @doc """
  Opens `work.open`, the page, PDF or picture asked for (`Whittle.ACP.Open`), with
  no model: as the large model's `run_command` would, so it's shown, asked about
  and kept in the chat the same way. If it isn't a file in the session's folders,
  the large model has the request instead (`large`, as `large/2`).
  """
  def open(%{open: file} = work, main, large \\ &large/2) do
    # None of the person's servers are needed, so none is waited for.
    given = Map.merge(work.tools, %{mcp: %{}, own: [], broken: [], pending: [], skills: [], task: work[:task]})

    with %{} = tools <- Tools.new(given, main),
         {:ok, path} <- Folders.check(file, tools.roots, resolve: Folders.through(tools)),
         # A link can lead to another kind of file.
         true <- Open.opens?(path),
         {:ok, %{"exitCode" => 0}, _, _} <- Tools.exec(tools, ["/bin/sh", "-c", ~S([ -f "$1" ]), "sh", path], 100) do
      Whittle.Stats.request(:acp, work.message, [], fn -> opened(path, tools, main) end)
    else
      _ -> large.(work, main)
    end
  end

  defp opened(path, tools, main) do
    command = "open '" <> String.replace(path, "'", ~S('\'')) <> "'"
    call = %{id: "open-1", name: "run_command", arguments: JSON.encode!(%{command: command})}
    {said, _} = Tools.run(call, tools)

    answer =
      cond do
        String.ends_with?(said, "[exit code 0]") -> "Opened `#{path}`."
        said =~ ~r/\AThe person said no/ -> "It wasn't opened, as you said no."
        true -> "That couldn't be opened: #{said}"
      end

    say(main, answer)
    Whittle.Stats.saw(:answered, model: "whittle")
    asked = %{id: call.id, type: "function", function: Map.take(call, [:name, :arguments])}

    kept(main, [
      %{role: "assistant", content: "", tool_calls: [asked]},
      %{role: "tool", tool_call_id: call.id, content: said},
      %{role: "assistant", content: answer}
    ])
  end

  @doc """
  A sub-agent's answer to `prompt`: a fresh conversation on large model `model`
  (nil is the default), with `tools`, which are the session's but `task`. Its
  tool calls show as the session's do, and it's stopped after #{@task_steps}
  steps. `{:ok, text, allowed}`, with what the person has always allowed by
  now, or `{:error, why, allowed}`. A model other than the turn's isn't
  loaded in its place: see `Whittle.Engine.Served`.
  """
  def task(prompt, model, tools) do
    system =
      Tools.system(tools) <>
        "\n\nYou're a sub-agent, given one job. Do it, then give your answer in full: it's all that's passed back."

    messages = [%{role: "system", content: system}, %{role: "user", content: prompt}]

    day = Date.to_iso8601(NaiveDateTime.to_date(NaiveDateTime.local_now()))
    opts = %{model: model, steps: @task_steps, said: fn _ -> :ok end, day: day}

    case Lease.hold(Teacher.engine(model), "a sub-agent", fn -> loop(messages, [], tools, opts, 1) end) do
      {:ok, new, tools} ->
        {:ok, last(new), tools.allowed}

      {:stopped, new, tools} ->
        {:ok, last(new) <> "\n\n[The task was stopped after #{@task_steps} steps.]", tools.allowed}

      {:cut, new, tools} ->
        {:ok, last(new) <> "\n\n[It stopped here, at the most it writes at once: the rest is missing.]", tools.allowed}

      {:error, why, tools} ->
        {:error, why, tools.allowed}
    end
  end

  defp last(new),
    do: Enum.find_value(Enum.reverse(new), "", &(&1.role == "assistant" and &1.content not in [nil, ""] and &1.content))

  # What it writes goes to the app as it comes, in paragraphs of their own after a tool.
  defp streamed(main) do
    fn
      {:text, t} ->
        Process.put({__MODULE__, :wrote}, true)

        if t =~ ~r/\S/ and Process.delete({__MODULE__, :gap}), do: say(main, "\n\n" <> t), else: say(main, t)

      {:thought, t} ->
        thought(main, t)
    end
  end

  # Asks the model, runs the tools it asks for, and asks again, until it's done.
  defp loop(messages, new, tools, opts, n) do
    gap = Enum.any?(new, &(&1.role == "assistant" and (&1.content || "") =~ ~r/\S/))
    Process.put({__MODULE__, :gap}, gap)

    case sent(Picture.latest(messages ++ new), tools, opts) do
      {:ok, %{calls: [_ | _], text: text}} when n >= opts.steps ->
        {:stopped, new ++ [%{role: "assistant", content: text}], tools}

      # A call that was cut off may not say all it meant to, so none of them is run.
      {:ok, %{calls: [_ | _], text: text, cut: true}} when tools != nil ->
        asked =
          "That stopped at the most you can write at once, before your tool call was whole, so nothing was run. Do it in smaller steps."

        # Some models' templates take no empty message.
        text = if text =~ ~r/\S/, do: text, else: "(cut off)"
        loop(messages, new ++ [%{role: "assistant", content: text}, %{role: "user", content: asked}], tools, opts, n + 1)

      {:ok, %{calls: [_ | _] = calls, text: text}} when tools != nil ->
        calls = Enum.with_index(calls, fn c, i -> %{c | id: c.id || "call-#{n}-#{i}"} end)
        tool_calls = for c <- calls, do: %{id: c.id, type: "function", function: %{name: c.name, arguments: c.arguments || ""}}
        {results, tools} = called(calls, tools, Teacher.sees?(opts.model))
        loop(messages, new ++ [%{role: "assistant", content: text, tool_calls: tool_calls} | results], tools, opts, n + 1)

      {:ok, %{text: text} = said} ->
        {if(said.cut, do: :cut, else: :ok), new ++ [%{role: "assistant", content: text}], tools}

      {:error, why} ->
        {:error, why, tools}
    end
  end

  # Runs each call. The pictures they gave follow, for a model that sees; one that can't is given the words in them.
  defp called(calls, tools, sees?) do
    {results, {tools, pictures}} =
      Enum.map_reduce(calls, {tools, []}, fn c, {tools, pictures} ->
        {said, tools} = Tools.run(c, tools)
        {given, tools} = Map.pop(tools, :pictures, [])
        said = if sees? or given == [], do: said, else: Enum.join([said | unseen(Enum.map(given, &Picture.url/1))], "\n\n")
        {%{role: "tool", tool_call_id: c.id, content: said}, {tools, pictures ++ given}}
      end)

    {results ++ if(sees? and pictures != [], do: [Picture.message(pictures)], else: []), tools}
  end

  # Asks with what fits in what the model reads (see `Whittle.Large.Fit`). How much that is may only be
  # known once its server turns one away, so then it's asked once more, with less, by the server's own count.
  defp sent(messages, tools, opts) do
    offered = Tools.offered(tools)
    limit = Process.get({__MODULE__, :limit}) || Teacher.reads(opts.model)
    ask = fn messages -> Teacher.stream(messages, opts.said, offered, opts.model, opts[:effort], opts[:day]) end
    fitted = fitted(messages, tools, offered, limit, opts)

    with {:error, why} = error <- ask.(fitted), true <- OpenAI.too_long?(why) || error do
      guessed = Fit.tokens(fitted) + Fit.tokens(offered)

      less =
        case OpenAI.tokens_said(why) do
          {was, reads} when was > 0 -> trunc(reads * min(guessed / was, 1) * 0.9)
          _ -> div(min(guessed, limit), 2)
        end

      Process.put({__MODULE__, :limit}, less)

      with {:error, why} = error <- ask.(fitted(messages, tools, offered, less, opts)), true <- OpenAI.too_long?(why) || error do
        {:error,
         "That's more than the large model can read at once, even with everything older left out. Ask about a smaller piece, or start a new chat."}
      end
    end
  end

  # The person sees what was left out as a thought, once a turn, so it's never taken for the answer.
  defp fitted(messages, tools, offered, limit, opts) do
    {messages, left} = Fit.fit(messages, offered, limit, Teacher.most(), keep: tools != nil and "expand" in tools.builtin)

    if left && Process.get({__MODULE__, :left}) != left do
      Process.put({__MODULE__, :left}, left)
      opts.said.({:thought, left <> "\n"})
    end

    messages
  end

  # What it did with its tools is kept for next time, as well as what it said.
  defp kept(main, new) do
    # Room was made, so what the chat was told of a change may be gone. The next turn is told afresh.
    if Process.get({__MODULE__, :left}), do: send(main, {:told, self(), nil})
    if Enum.any?(new, &(&1.role == "tool")), do: send(main, {:kept, self(), new})
  end

  defp say(main, words), do: send(main, {:update, self(), ACP.text(words)})

  # What they asked, and the files they attached: never what came with it for
  # the agent, such as what was said before a hand-off (see `Whittle.ACP.Prompt`).
  defp read(blocks) do
    p = ACP.Prompt.split(blocks)
    files = for {uri, t} <- p.files, is_binary(t), do: {Path.basename(uri), t}
    {p.request, files}
  end

  # "Which one?" was the last thing said, so this may be which.
  defp chosen(words, files, %{plan: plan, names: names}, work, main) do
    said = String.downcase(words)

    found =
      case Enum.filter(names, &(String.downcase(&1) == said)) do
        [] -> Enum.filter(names, &(said in (&1 |> String.downcase() |> String.split(~r/[\s\/]+/))))
        exact -> exact
      end

    case found do
      [name] ->
        which = if plan[:choosing] == "repo", do: [repo: name, target: plan.target], else: [target: name, repo: plan.repo]

        plan.request
        |> Kit.plan([model: plan.kit["name"], command: plan.command["name"], count: plan.count] ++ which)
        |> act(plan.request, [], main)

      _ ->
        ask(words, files, work, main)
    end
  end

  # One request, noted with what was decided and what answered it (see `Whittle.Stats`).
  defp ask(words, files, work, main) do
    Whittle.Stats.request(:acp, words, [], fn ->
      if d = work[:decision], do: Whittle.Stats.saw(:decision, d)
      asking(words, files, work, main)
    end)
  end

  # One model, when `Whittle.MCP.Agent` said which. Nothing typed does.
  defp asking(words, files, %{named: name}, main) when is_binary(name) do
    cond do
      name == Capabilities.name("jq") -> pick(words, files, main, &say(&1, plain(&2)))
      Enum.any?(Kit.all(), &(&1["name"] == name)) -> words |> Kit.plan(model: name) |> act(words, files, main)
      true -> write(words, [model: name], files, main)
    end
  end

  defp asking(words, files, work, main) do
    case Whittle.Own.asked(words) do
      nil -> decided(words, files, work, main)
      said -> tap(say(main, said), fn _ -> Whittle.Stats.saw(:answered, model: "whittle") end)
    end
  end

  defp decided(words, files, work, main) do
    json = Enum.find(files, &json?/1)
    d = work[:decision] || Coordinator.decide(words, entry: :acp, data: json && elem(json, 1))

    cond do
      # What came with it can need the large model, whoever the words alone are for.
      why = !json && work[:escalate] && larger(files, d, work) ->
        escalate(work, why, main, known(files, work))

      !json and Orchestrator.takes?(d) ->
        orchestrate(words, files, work, main)

      Enum.any?(Kit.all(), &(&1["name"] == d.model)) ->
        words |> Kit.plan(model: d.model) |> planned(words, files, d, work, main)

      json ->
        pick(words, [json], main, &small_failed(work, words, Capabilities.name("jq"), &2, &1))

      true ->
        answer(words, d, files, work, main)
    end
  end

  defp larger(files, d, work), do: Enum.find_value(files, &FileFacts.larger(facts(&1, work), d.model))

  defp facts({name, text}, work) do
    with nil <- work[:facts][name] do
      {:ok, facts} = FileFacts.of(name, text)
      facts
    end
  end

  # What was found out about each file, before anyone was asked.
  defp known(files, work),
    do:
      "What Whittle found out about what's attached:\n" <>
        Enum.map_join(files, "\n", &"- #{elem(&1, 0)}: #{facts(&1, work).said}")

  # A model that has no command for it can't answer it.
  defp planned({:none, why}, words, _, d, work, main), do: small_failed(work, words, d.model, why, main)

  defp planned(plan, words, files, d, _, main), do: tap(act(plan, words, files, main), fn _ -> unanswered(d, main) end)

  # What else was asked, that the model decided on doesn't take, is said, never dropped.
  defp unanswered(d, main) do
    if note = Whittle.Asks.note(Map.get(d, :also, [])), do: say(main, "\n\n" <> plain(note))
  end

  defp answer(words, d, files, work, main) do
    start()
    ctx = [task: work[:task], entry: :acp, decision: d, data: data(files, work)] ++ (work[:coordinator] || [])

    case Coordinator.answer(words, ctx) do
      {:ok, %{proposal: nil} = r} ->
        again = &with({:ok, %{answer: answer}} <- Runner.ask(&1, model: r.by, data: data(files, work)), do: {:ok, answer})
        {answer, note} = tried(r.by, r.text, words, files, again)
        tap(say(main, noted(shaped(r.by, answer), note)), fn _ -> unanswered(d, main) end)

      {:ok, r} ->
        tap(act({:ask, r.proposal}, words, files, main), fn _ -> unanswered(d, main) end)

      {:escalate, _, why} ->
        escalate(work, why, main)

      {:error, why} ->
        escalate(work, why, main)
    end
  end

  # Not sure which model, so the medium model asks the specialists that fit (see
  # `Whittle.Orchestrator`). It answers from what was checked, Whittle puts
  # together what every part was answered with, or the large model's told what
  # was found. Each step shows as a tool call. It sees only what was just asked, so
  # partway through a chat, where that may lean on what came before ("which of those
  # three?"), what it found goes to the large model, which has the whole chat.
  #
  # What one of the person's MCP servers is for goes to the large model at once, as only
  # it has them: the specialists know nothing of an issue tracker, and one would answer all the same.
  defp orchestrate(words, files, work, main) do
    case served(work) do
      {nil, work} ->
        looked_into(words, files, work, main)

      {name, %{escalate: {large, big}}} ->
        Whittle.Stats.saw(:handed, why: "#{name}, an MCP server, is for that")
        large.(Map.put(big, :task, work[:task]), main)
    end
  end

  # The server that suits what was asked, if one does, kept for when its tools are listed.
  defp served(%{escalate: {large, %{wanted: wanted, tools: %{own: [_ | _] = own} = given} = big}} = work) do
    given = Tools.ready(given, @servers_wait)
    name = Advice.server(wanted, given.mcp |> Map.take(own) |> Servers.described())
    {name, %{work | escalate: {large, Map.merge(big, %{tools: given, server: name})}}}
  end

  defp served(work), do: {nil, work}

  defp looked_into(words, files, work, main) do
    coordinator = work[:coordinator] || []

    ctx =
      [task: work[:task], entry: :acp, data: data(files, work), coordinator: coordinator, on_step: &step(main, &1)] ++
        if(work[:choose_large], do: [], else: [large: []]) ++
        if(work[:choose_effort] == false, do: [effort: false], else: []) ++
        (coordinator[:orchestrator] || []) ++ [agents: agents?(work, words)]

    o = Orchestrator.run(words, ctx)

    cond do
      o.kind == :answer and follows?(work) ->
        escalate(work, @follows, main, Orchestrator.note(o))

      # Put together, each line is kept as it is.
      o.kind == :answer and o.composed ->
        say(main, o.text |> plain() |> String.replace(~r/\n(?!\n)/, "  \n"))

      o.kind == :answer ->
        say(main, plain(o.text))

      true ->
        escalate(work |> chosen_large(o.large) |> chosen_effort(o.effort) |> split(o.jobs), o.why, main, Orchestrator.note(o))
    end
  end

  # Whether a large model has something said earlier in the chat, here or before it was handed over.
  defp follows?(%{escalate: {_, big}}), do: big[:history] not in [nil, []] or big[:earlier] not in [nil, "", []]
  defp follows?(_), do: false

  # Agents need tools to look things up with. They see only their jobs, so there are none partway through
  # a chat, nor when anything came with what was asked, such as a file.
  defp agents?(%{escalate: {_, big}}, words) do
    Orchestrator.Split.on?() and Tools.lent?(big[:tools]) and big[:history] in [nil, []] and big[:earlier] in [nil, "", []] and
      big[:images] in [nil, []] and String.trim(big.message) == String.trim(words)
  end

  defp agents?(_, _), do: false

  defp split(%{escalate: {large, big}} = work, [_ | _] = jobs),
    do: %{work | escalate: {large, Map.merge(big, %{jobs: jobs, helped: work[:choose_large] == true})}}

  defp split(work, _), do: work

  # The large model the orchestrator chose takes it, in place of the session's default.
  defp chosen_large(%{escalate: {large, big}} = work, name) when is_binary(name),
    do: %{work | escalate: {large, %{big | model: name}}}

  defp chosen_large(work, _), do: work

  # And how much it thinks first, if the orchestrator said, where the session didn't.
  defp chosen_effort(%{escalate: {large, big}} = work, level) when is_binary(level),
    do: %{work | escalate: {large, Map.put_new(big, :effort, nil) |> Map.update!(:effort, &(&1 || level))}}

  defp chosen_effort(work, _), do: work

  defp step(main, s) do
    id = "orchestrator-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    title = "Orchestrator: " <> Orchestrator.title(s)

    tool = %{
      sessionUpdate: "tool_call",
      toolCallId: id,
      title: title,
      kind: "think",
      status: "in_progress",
      rawInput: s.args || %{}
    }

    send(main, {:update, self(), tool})

    how = %{
      model: s.model || "orchestrator",
      size: Trail.size(s[:size] || "medium"),
      source: "orchestrator",
      verified: s.outcome == :passed,
      ms: s.ms,
      step: s.n
    }

    status = if s.outcome == :error, do: "failed", else: "completed"
    done = %{sessionUpdate: "tool_call_update", toolCallId: id, status: status, rawOutput: %{whittle: how}}
    send(main, {:update, self(), if(s.said, do: Map.put(done, :content, content(s.said)), else: done)})
  end

  defp small_failed(work, words, model, why, main) do
    Trail.note(work[:task], %{request: words, model: model, size: nil, outcome: :error, why: why})
    escalate(work, why, main)
  end

  # To the session's large model, told what was tried, and any facts found. Without one, what went wrong is said.
  defp escalate(work, why, main, facts \\ nil)

  defp escalate(%{escalate: {large, big}} = work, why, main, facts) do
    Whittle.Stats.saw(:handed, why: why)
    tried = Coordinator.summary(work[:task])
    note = "Whittle's small models couldn't answer this, so it's yours. Tried: #{if tried == "", do: why, else: tried}"
    system = Enum.join(List.wrap(big.system) ++ [note] ++ List.wrap(facts), "\n\n")
    large.(%{big | system: system} |> Map.put(:task, work[:task]), main)
  end

  defp escalate(_, why, main, facts) do
    Whittle.Stats.saw(:handed, why: why)
    say(main, plain(Enum.join([why | List.wrap(facts)], "\n\n")))
  end

  defp json?({_, text}), do: match?({:ok, x} when is_list(x) or is_map(x), JSON.decode(text))

  # Attached JSON goes straight to jq.
  defp pick(_, [], main, _), do: say(main, "Attach some JSON, and say what to pick out of it.")

  defp pick(words, [{name, text} | _], main, fail) do
    call(main, "Picking from #{name}", "jq", "read", words)

    case Jq.ask(words, text, &System.cmd(&1, &2, stderr_to_stdout: true)) do
      {:ok, filter, out} ->
        done(main, "completed", "jq '#{filter}'")
        say(main, shown(%{}, out |> Jq.shown()))

      {:error, why} ->
        done(main, "failed", why)
        fail.(main, why)
    end
  end

  # What it's about, for whoever decides or looks into it: what each file is like.
  defp data([], _), do: nil

  defp data(files, work),
    do:
      Enum.map_join(files, "\n\n", fn {name, text} = file ->
        "#{name} (#{facts(file, work).said}) contains: #{Long.sample(text)}"
      end)

  # The model named, so the runner doesn't decide.
  defp write(words, which, files, main) do
    start()

    name = which[:model]

    case written(words, which, files) do
      # What a writer writes is meant to look as it wrote it, and a command is one to run.
      {:ok, answer, note} ->
        again = &with({:ok, answer, _} <- written(&1, which, files), do: {:ok, answer})
        {answer, tried} = tried(name, answer, words, files, again)
        say(main, shaped(name, answer) |> noted(note) |> noted(tried))

      {:error, why} ->
        say(main, plain(why))
    end
  end

  defp written(words, which, files) do
    ask = fn data -> with {:ok, %{answer: answer}} <- Runner.ask(words, [data: data] ++ which), do: {:ok, answer} end

    case {files, Models.get(which[:model])} do
      {[], _} -> with {:ok, answer} <- ask.(nil), do: {:ok, answer, nil}
      # One that writes it again would write its name too.
      {[{_, text}], {:ok, %{"only" => "text"} = model}} -> Long.ask(model, text, ask)
      {files, {:ok, model}} -> Long.ask(model, Enum.map_join(files, "\n\n", fn {n, text} -> "#{n} contains: #{text}" end), ask)
      {_, error} -> error
    end
  end

  # A command about a file they attached is tried on it before they're given it.
  defp tried(name, answer, words, files, again) do
    with {:ok, model} <- Models.get(name), {:ok, answer, note} <- Trial.of(model, answer, words, files, again) do
      {answer, note && plain(note)}
    else
      _ -> {answer, nil}
    end
  end

  defp noted(text, note), do: Enum.join([text | List.wrap(note)], "\n\n")

  defp shaped(name, answer) do
    case Models.get(name) do
      {:ok, %{"kind" => "command"}} -> fenced(answer, "sh")
      {:ok, %{"kind" => "writer"}} -> answer
      _ -> plain(answer)
    end
  end

  # It outlives this answer, so the model needn't load again for the next.
  defp start do
    if Process.whereis(Runner) == nil, do: GenServer.start(Runner, [], name: Runner)
  end

  ## Doing it

  defp act({:ok, plan}, _, _, main), do: run(plan, main)

  defp act({:ask, plan}, _, _, main),
    do: if(Process.get({__MODULE__, :auto}) != false and Auto.goes?(plan), do: run(plan, main), else: asked(plan, main))

  defp act({:choose, plan, names}, _, _, main) do
    # The next thing that's said may be one of these.
    send(main, {:pending, self(), %{plan: plan, names: names}})
    more = if length(names) > 20, do: "\n\nAnd #{length(names) - 20} more. You can name any of them.", else: ""
    say(main, "Which one?\n\n" <> (names |> Enum.take(20) |> Enum.map_join("\n", &"- #{plain(&1)}")) <> more)
  end

  defp act({_, why}, _, _, main), do: say(main, plain(why))

  defp asked(plan, main) do
    call(main, title(plan), plan.kit["name"], "execute", Kit.shown(plan), "pending")

    options = [
      %{optionId: "run", name: "Run it once", kind: "allow_once"},
      %{optionId: "no", name: "Don't run it", kind: "reject_once"}
    ]

    tool = %{
      toolCallId: id(),
      title: title(plan),
      kind: "execute",
      status: "pending",
      content: content(fenced(Kit.shown(plan), ""))
    }

    send(main, {:ask, self(), %{toolCall: tool, options: options}})

    said = Whittle.Stats.span("you", fn _ -> [] end, fn -> receive(do: ({:said, said} -> said)) end)

    # Only a clear yes is one.
    case {:said, said} do
      {:said, %{"outcome" => "selected", "optionId" => "run"}} ->
        progress(main, "in_progress")
        finish(plan, main)

      {:said, _} ->
        done(main, "failed", "Not run.")
        say(main, "Nothing changed.")
    end
  end

  defp run(plan, main) do
    call(main, title(plan), plan.kit["name"], kind(plan), Kit.shown(plan))
    finish(plan, main)
  end

  defp finish(plan, main) do
    case connected(plan[:key], plan, main) do
      :ok -> finished(plan, main)
      {:error, why} -> failed(main, why)
    end
  end

  # A site that needs a key has a page for it.
  defp connected(nil, _, _), do: :ok

  defp connected(host, plan, main) do
    if Connect.connected?(host) do
      :ok
    else
      options = [
        %{optionId: "run", name: "Connect #{Connect.name(host)} in my browser", kind: "allow_once"},
        %{optionId: "no", name: "Not now", kind: "reject_once"}
      ]

      tool = %{
        toolCallId: id(),
        title: "#{title(plan)}. #{Connect.name(host)} isn't connected.",
        kind: "fetch",
        status: "pending"
      }

      send(main, {:ask, self(), %{toolCall: tool, options: options}})

      receive do
        {:said, %{"outcome" => "selected", "optionId" => "run"}} -> Connect.open(host)
        {:said, _} -> {:error, "#{Connect.name(host)} wasn't connected."}
      end
    end
  end

  defp finished(plan, main) do
    case Kit.go(plan) do
      {:ok, out} ->
        done(main, "completed", nil)
        say(main, shown(plan.command, out))

      {:error, why} ->
        failed(main, why)
    end
  end

  defp failed(main, why) do
    done(main, "failed", why)
    say(main, plain(why))
  end

  defp title(plan), do: "#{plan.kit["name"]}: #{plan.command["about"]}"

  # Only a hint, for which picture to show.
  defp kind(%{command: %{"change" => true}}), do: "execute"
  defp kind(%{web: true}), do: "fetch"
  defp kind(%{command: %{"search" => _}}), do: "search"
  defp kind(_), do: "read"

  ## Saying so

  defp id, do: "call-" <> (self() |> :erlang.pid_to_list() |> to_string() |> String.replace(~r/\D+/, "-") |> String.trim("-"))

  defp call(main, title, name, kind, shown, status \\ "in_progress") do
    send(
      main,
      {:update, self(),
       %{
         sessionUpdate: "tool_call",
         toolCallId: id(),
         title: title,
         name: name,
         kind: kind,
         status: status,
         rawInput: %{command: shown}
       }}
    )
  end

  defp progress(main, status),
    do: send(main, {:update, self(), %{sessionUpdate: "tool_call_update", toolCallId: id(), status: status}})

  defp done(main, status, nil), do: progress(main, status)

  defp done(main, status, words),
    do:
      send(
        main,
        {:update, self(),
         %{sessionUpdate: "tool_call_update", toolCallId: id(), status: status, content: content(fenced(words, ""))}}
      )

  defp content(words), do: [%{type: "content", content: %{type: "text", text: words}}]

  @doc "Words, as what a tool call shows."
  def words(text), do: content(text)

  @doc "An answer as Markdown: a table if it's a list, or as it came."
  def shown(command, out) do
    case out != "Nothing to show." && Screen.table(command, out) do
      {["name", "value"], rows} ->
        Enum.map_join(rows, "\n", &"- **#{cell(&1["name"])}**: #{cell(&1["value"])}")

      {fields, rows} ->
        table(fields, rows)

      _ ->
        if command["run"] != nil or String.contains?(out, "\n") or String.length(out) > 200,
          do: fenced(Long.first(out, 8000), ""),
          else: plain(out)
    end
  end

  defp table(fields, rows) do
    link = Enum.find(fields, &(&1 in ["url", "link"]))
    title = Enum.find(fields, &(&1 in ["title", "name", "identifier"])) || hd(fields)
    fields = Enum.reject(fields, &(&1 == link)) |> Enum.filter(fn f -> Enum.any?(rows, &(&1[f] not in [nil, ""])) end)

    body =
      for row <- Enum.take(rows, @most) do
        "| " <>
          Enum.map_join(fields, " | ", fn f -> if f == title, do: linked(cell(row[f]), row[link]), else: cell(row[f]) end) <> " |"
      end

    head = [
      "| " <> Enum.map_join(fields, " | ", &(&1 |> String.replace(~r/[_-]/, " ") |> cell())) <> " |",
      "|" <> String.duplicate(" --- |", length(fields))
    ]

    more = if length(rows) > @most, do: ["", "And #{length(rows) - @most} more."], else: []
    Enum.join(head ++ body ++ more, "\n")
  end

  # Only to places already known to be fine.
  defp linked(words, url) do
    if is_binary(url) and url =~ ~r{\Ahttps://(github\.com|linear\.app)/[^\s()<>]*\z}, do: "[#{words}](#{url})", else: words
  end

  defp cell(nil), do: ""
  defp cell(text), do: text |> String.replace(~r/\s+/, " ") |> String.slice(0, 100) |> plain()

  # Titles and the like are other people's words, so none of it counts as
  # Markdown. An image in one could otherwise tell its owner it was seen.
  defp plain(text), do: Regex.replace(~r/([\\`*_\[\]()<>#|!~])/, text, "\\\\\\1")

  defp fenced(text, language) do
    longest = ~r/`+/ |> Regex.scan(text) |> List.flatten() |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)
    fence = String.duplicate("`", max(3, longest + 1))
    "#{fence}#{language}\n#{text}\n#{fence}"
  end
end
