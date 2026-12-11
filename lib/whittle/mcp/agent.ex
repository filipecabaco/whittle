defmodule Whittle.MCP.Agent do
  @moduledoc """
  The `local_agent` tool: another model hands Whittle a whole task, the way an
  editor does over ACP, so it spends none of its own tokens on it.

  It's `Whittle.ACP` underneath, run in this process. A small model takes the
  task if one does it, and Pi with the local large model takes the rest, in the
  folder given. What would change something, or start the large model, is put
  to the person through MCP elicitation. A client that can't ask them gets a no.

  Here, unlike in `whittle acp`, the task comes from another model and nobody
  watches Pi work, so Pi only runs when `WHITTLE_PI` names a sandboxed one, such
  as `pi-local`. Plain `pi` isn't used.
  """
  alias Whittle.{ACP, ACP.Pi, Decide, Kit, Runner}

  # Models that run commands, yet need nothing but this Mac, and nothing of the folder's.
  @offline ~w(mac bluetooth docker k8s timezone schedule)

  @doc """
  Runs one task. `io` has `:elicit`, given a message and returning whether the
  person agreed, `:progress`, given a line about what's happening, and `:line`,
  given what the client says meanwhile, which returns `:cancel` to stop. Options
  are for tests: `:pi`, `:sort` and `:answer`.
  """
  def run(args, io, opts \\ [])

  def run(%{"task" => task, "folder" => "/" <> _ = folder} = args, io, opts) when is_binary(task) do
    sort = Keyword.get(opts, :sort, &Runner.sort/1)

    with {:ok, folder} <- place(folder),
         {:ok, folders} <- places(args["folders"]),
         {:ok, model} <- model(args["model"], task, sort) do
      cond do
        is_binary(args["model"]) and args["model"] != "large" and not match?({:ok, _}, Whittle.Models.find(args["model"])) ->
          {:error, "There's no small model called #{String.slice(args["model"], 0, 50)}."}

        # Another model chose the task, and nobody's watching Pi, so it only runs sandboxed.
        model in [nil, "large"] and System.get_env("WHITTLE_PI", "") == "" ->
          {:error,
           "That needs Pi, and here Pi only runs sandboxed: set WHITTLE_PI to a sandboxed Pi, such as pi-local. " <>
             "Plain pi isn't used for another agent's tasks."}

        # Only asked when it's needed, as it starts a program.
        model in [nil, "large"] and not Keyword.get_lazy(opts, :pi, &Pi.ready?/0) ->
          {:error, "No small model does that, and Pi isn't installed for the rest. Do it yourself."}

        model in [nil, "large"] and not io.elicit.(consent(task, folder, folders)) ->
          {:error, "The person said no to handing that to the local agent."}

        # Whoever asks is another model, so going online, using an account or running Git in the folder is for the person to agree to.
        model not in [nil, "large"] and kit?(model) and not io.elicit.(asked(model, task, folder)) ->
          {:error, "The person said no to the #{model} model doing that."}

        true ->
          large? = model in [nil, "large"]
          prompt = if large?, do: "/large " <> task, else: "/#{model} " <> task
          me = self()
          acp = ACP.new(&send(me, {:acp, &1}), Keyword.get(opts, :answer, &ACP.Answer.give/2), pi: large?, sort: sort)
          work(acp, folder, folders, prompt, io, if(large?, do: "pi", else: model))
      end
    end
  end

  def run(_, _, _), do: {:error, "Say the task, and the full path of the folder it's in."}

  defp model(nil, task, sort), do: {:ok, Decide.pick(task, sort: sort).model}
  defp model(name, _, _) when is_binary(name), do: {:ok, name}
  defp model(_, _, _), do: {:error, "Say which model by its name, or leave it out."}

  defp kit?(model), do: model not in @offline and Enum.any?(Kit.all(), &(&1["name"] == model))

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

  defp places(nil), do: {:ok, []}

  defp places(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn
      "/" <> _ = d, {:ok, done} ->
        case place(d) do
          {:ok, d} -> {:cont, {:ok, done ++ [d]}}
          error -> {:halt, error}
        end

      _, done ->
        {:cont, done}
    end)
  end

  defp places(_), do: {:error, "Give other folders as a list of full paths."}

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

  defp consent(task, folder, folders) do
    also = if folders == [], do: "", else: " It's also told of #{Enum.join(folders, ", ")}."

    "Another agent wants Whittle's local agent (Pi, with the large model on this Mac) to work in #{folder}.#{also} " <>
      "It can change files there. The task:\n\n#{shown(task)}"
  end

  defp asked(model, task, folder) do
    "Another agent wants Whittle's #{model} model to do this, in #{folder}. " <>
      "It can go online, use your accounts, or run programs there. The task:\n\n#{shown(task)}"
  end

  # Another model's words, so nothing in them can pass for what Whittle says.
  defp shown(task),
    do: task |> String.slice(0, 600) |> String.replace(~r/\p{Cf}|(?![\n\t])\p{Cc}/u, "") |> String.replace(~r/\n{3,}/, "\n\n")

  defp work(acp, folder, folders, prompt, io, by) do
    acp = say(acp, 1, "initialize", %{protocolVersion: 1, clientCapabilities: %{}})
    {_, acp, _} = until(acp, 1, io, [])
    acp = say(acp, 2, "session/new", %{cwd: folder, mcpServers: [], additionalDirectories: folders})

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

      {port, _} = message when is_port(port) ->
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
      %{"result" => _} -> {:ok, String.trim(text), %{by: by, answer: String.trim(text), did: tools}}
      %{"error" => %{"message" => why}} -> {:error, why}
    end
  end
end
