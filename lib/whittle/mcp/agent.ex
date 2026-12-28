defmodule Whittle.MCP.Agent do
  @moduledoc """
  The `local_agent` tool: another model hands Whittle a whole task, the way an
  editor does over ACP, so it spends none of its own tokens on it.

  It's `Whittle.ACP` underneath, run in this process. A small model takes the
  task if one does it, in the folder given. What it would change, or a look
  online or at your accounts, is put to the person through MCP elicitation, and
  a client that can't ask them gets a no.

  The rest goes to the large model, which is given the task's words and nothing
  else: no folder, no tools. It only answers, so there's nothing to ask first.
  """
  alias Whittle.{ACP, Capabilities, Coordinator, Kit, Orchestrator, Runner, Teacher}

  @doc """
  Runs one task. `io` has `:elicit`, given a message and returning whether the
  person agreed, `:progress`, given a line about what's happening, and `:line`,
  given what the client says meanwhile, which returns `:cancel` to stop. Options
  are for tests: `:sort`, `:claim`, `:answer`, `:large` and
  `:coordinator`.
  """
  def run(args, io, opts \\ [])

  def run(%{"task" => task, "folder" => "/" <> _ = folder} = args, io, opts) when is_binary(task) do
    sort = Keyword.get(opts, :sort, &Runner.sort/1)

    with {:ok, folder} <- place(folder),
         {:ok, model, left} <- model(args["model"], task, [sort: sort] ++ Keyword.take(opts, [:claim])) do
      # "large" is the default. The others go by name.
      named = if model not in [nil, "large"] and is_map_key(Teacher.all(), model), do: model
      large? = model in [nil, "large"] or named != nil

      cond do
        # Not sure which, so ACP decides again and the orchestrator looks into it (see `Whittle.Orchestrator`).
        model == :orchestrator ->
          prompt = String.trim_leading(task, "/")
          work(acp(opts, sort, nil), folder, prompt, io, "orchestrator")

        not large? and not match?({:ok, _}, Whittle.Models.find(model)) ->
          {:error, "There's no small model called #{String.slice(model, 0, 50)}."}

        large? and Teacher.engine(named) == nil ->
          {:error,
           "No small model does that, and there's no large model for the rest. Do it yourself. " <>
             "The person can add one with: whittle large add NAME mlx MODEL"}

        # Whoever asks is another model, so going online, using an account or running Git in the folder is for the person to agree to.
        not large? and kit?(model) and not io.elicit.(asked(model, task, folder)) ->
          {:error, "The person said no to the #{model} model doing that."}

        true ->
          prompt = if large?, do: "/large#{if named, do: ":" <> named} " <> task, else: task

          acp(opts, sort, if(large?, do: nil, else: model))
          |> work(folder, prompt, io, if(large?, do: named || "large", else: model))
          |> unanswered(left)
      end
    end
  end

  def run(_, _, _), do: {:error, "Say the task, and the full path of the folder it's in."}

  defp acp(opts, sort, small) do
    me = self()

    ACP.new(&send(me, {:acp, &1}), Keyword.get(opts, :answer, &ACP.Answer.give/2),
      sort: sort,
      named: small,
      large: opts[:large],
      coordinator: opts[:coordinator]
    )
  end

  # Decided once, here. The model's then named to ACP, so it isn't decided again,
  # unless the orchestrator is to look into it. With it, what else the task asks,
  # that the model decided on doesn't take, to be said.
  defp model(nil, task, ctx) do
    d = Coordinator.decide(task, [entry: :local_agent] ++ ctx)

    if Orchestrator.takes?(d),
      do: {:ok, :orchestrator, nil},
      else: {:ok, d.model, if(d.model, do: Whittle.Asks.note(d.also))}
  end

  defp model(name, _, _) when is_binary(name), do: {:ok, name, nil}
  defp model(_, _, _), do: {:error, "Say which model by its name, or leave it out."}

  # Models that run commands, unless they need nothing but this Mac, and nothing of the folder's.
  defp kit?(model) do
    case Enum.find(Kit.all(), &(&1["name"] == model)) do
      nil -> false
      kit -> not Capabilities.local?(kit)
    end
  end

  # Never dropped: what was left is said after the answer.
  defp unanswered({:ok, text, said}, left) when is_binary(left) do
    text = String.trim(text <> "\n\n" <> left)
    {:ok, text, Map.merge(said, %{answer: text, unanswered: left})}
  end

  defp unanswered(done, _), do: done

  @doc """
  The folder as it really is, with links followed, if the agent may work there:
  not the whole Mac or the home folder, nor where keys and settings are kept.
  """
  def place(folder) do
    home = System.user_home!()
    real = real(folder)
    inside = if String.starts_with?(real, home <> "/"), do: real |> Path.relative_to(home) |> Path.split() |> hd()

    cond do
      folder =~ ~r/[\p{Cc}\p{Cf}]/u ->
        {:error, "That isn't a folder's name."}

      real == "/" or real == home or String.starts_with?(home, real <> "/") ->
        {:error, "#{real} is too wide. Give the project's own folder."}

      inside && (String.starts_with?(inside, ".") or inside == "Library") ->
        {:error, "The local agent doesn't work in #{real}."}

      true ->
        {:ok, real}
    end
  end

  # Each link on the way is followed, so what's shown is where it works.
  defp real(path), do: path |> Path.expand() |> Path.split() |> tl() |> follow("/", 0)

  defp follow([], at, _), do: at
  defp follow(rest, at, 40), do: Path.join([at | rest])

  defp follow([part | rest], at, n) do
    next = Path.join(at, part)

    case :file.read_link_all(next) do
      {:ok, to} -> to |> to_string() |> Path.expand(at) |> Path.split() |> tl() |> Kernel.++(rest) |> follow("/", n + 1)
      _ -> follow(rest, next, n)
    end
  end

  defp asked(model, task, folder) do
    "Another agent wants Whittle's #{model} model to do this, in #{folder}. " <>
      "It can go online, use your accounts, or run programs there. The task:\n\n#{shown(task)}"
  end

  # Another model's words, so nothing in them can pass for what Whittle says.
  defp shown(task),
    do: task |> String.slice(0, 600) |> String.replace(~r/\p{Cf}|(?![\n\t])\p{Cc}/u, "") |> String.replace(~r/\n{3,}/, "\n\n")

  defp work(acp, folder, prompt, io, by) do
    acp = say(acp, 1, "initialize", %{protocolVersion: 1, clientCapabilities: %{}})
    {_, acp, _} = until(acp, 1, io, [])
    acp = say(acp, 2, "session/new", %{cwd: folder, mcpServers: []})

    case until(acp, 2, io, []) do
      {%{"result" => %{"sessionId" => session}}, acp, _} ->
        acp = say(acp, 3, "session/prompt", %{sessionId: session, prompt: [%{type: "text", text: prompt}]})
        {done, acp, updates} = until(acp, 3, io, [])
        acp = say(acp, 4, "session/close", %{sessionId: session})
        until(acp, 4, io, [])
        answer(done, Enum.reverse(updates), by)

      {%{"error" => %{"message" => why}}, _, _} ->
        {:error, why}
    end
  end

  defp say(acp, id, method, params), do: said(acp, %{id: id, method: method, params: params})

  # As the client would say it.
  defp said(acp, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0"))}, acp)

  # Runs the engine until it answers `id`, passing on what it asks the person.
  defp until(acp, id, io, updates) do
    receive do
      {:acp, line} ->
        case JSON.decode!(line) do
          %{"id" => ^id} = m when not is_map_key(m, "method") ->
            {m, acp, updates}

          %{"method" => "session/update", "params" => %{"update" => u}} ->
            if u["sessionUpdate"] == "tool_call", do: io.progress.(u["title"])
            until(acp, id, io, [u | updates])

          %{"method" => "session/request_permission", "id" => asked, "params" => p} ->
            outcome = outcome(p, io.elicit.(permission(p)))
            acp = said(acp, %{id: asked, result: %{outcome: outcome}})
            until(acp, id, io, updates)

          _ ->
            until(acp, id, io, updates)
        end

      # What the client said while the person was being asked comes back as `:later`.
      {kind, line} when kind in [:line, :later] ->
        if io.line.(line) == :cancel, do: until(cancel(acp), id, io, updates), else: until(acp, id, io, updates)

      message when is_tuple(message) and elem(message, 0) in [:update, :ask, :pending, :EXIT] ->
        until(ACP.handle(message, acp), id, io, updates)
    after
      # Nothing at all for this long, and it's stuck.
      600_000 -> {%{"error" => %{"message" => "The local agent stopped answering."}}, acp, updates}
    end
  end

  defp cancel(acp) do
    case Map.keys(acp.sessions) do
      [session | _] -> said(acp, %{method: "session/cancel", params: %{sessionId: session}})
      [] -> acp
    end
  end

  defp permission(%{"toolCall" => call}) do
    said = for %{"content" => %{"text" => t}} <- List.wrap(call["content"]), do: t
    Enum.join(["Whittle's local agent asks: #{call["title"]}" | said], "\n\n")
  end

  defp outcome(%{"options" => options}, yes) do
    want = if yes, do: "allow", else: "reject"
    pick = Enum.find(options, &String.starts_with?(&1["kind"] || "", want)) || if(!yes, do: nil, else: hd(options))
    if pick, do: %{outcome: "selected", optionId: pick["optionId"]}, else: %{outcome: "cancelled"}
  end

  defp answer(done, updates, by) do
    text = for(%{"sessionUpdate" => "agent_message_chunk", "content" => %{"text" => t}} <- updates, do: t) |> Enum.join()
    tools = for %{"sessionUpdate" => "tool_call", "title" => t} <- updates, do: t

    case done do
      %{"result" => %{"stopReason" => "cancelled"}} -> {:error, "It was stopped."}
      %{"result" => %{"_meta" => %{"whittle/broke" => true}}} -> {:error, "Something went wrong in the local agent."}
      %{"result" => _} -> {:ok, String.trim(text), %{by: by, answer: String.trim(text), did: tools}}
      %{"error" => %{"message" => why}} -> {:error, why}
    end
  end
end
