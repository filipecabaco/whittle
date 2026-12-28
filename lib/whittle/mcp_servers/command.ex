defmodule Whittle.MCPServers.Command do
  @moduledoc """
  `whittle servers`: the person's MCP servers (`Whittle.MCPServers`). Adding
  one, or bringing it from Claude Code, is read and agreed to first: in a
  terminal, or, for an app, shown with `--json` and then added with `--agree`.
  """
  alias Whittle.{ACP.MCPClient, MCPServers}
  alias Whittle.MCPServers.{ClaudeCode, SignIn}

  @try "Try: whittle servers, servers add NAME ADDRESS, servers add NAME -- PROGRAM ARGS, servers import, servers login NAME, servers logout NAME, servers test NAME or servers remove NAME"

  @doc "Runs it. `ask` puts a question to the person and says whether they agreed, or is nil when nobody's there."
  def run([], _) do
    mine =
      case Enum.sort(MCPServers.all()) do
        [] ->
          "No MCP servers. Add one with: whittle servers add NAME ADDRESS, or whittle servers add NAME -- PROGRAM ARGS"

        all ->
          Enum.map_join(all, "\n", fn {name, s} ->
            way = MCPServers.way_in(s)
            "#{String.pad_trailing(name, 16)} #{MCPServers.shown(s)}#{if way, do: " (#{way})"}"
          end)
      end

    theirs =
      case with({:ok, all} <- ClaudeCode.all(), do: for(%{server: %{}} = c <- all, do: c.name)) do
        [] -> ""
        {:error, why} -> "\n\n#{why}"
        names -> "\n\nIn Claude Code, and not here: #{Enum.join(names, ", ")}. To choose which to add: whittle servers import"
      end

    {:ok, mine <> theirs}
  end

  def run(["--json"], _),
    do:
      json(
        for {name, s} <- Enum.sort(MCPServers.all()),
            do: Map.merge(s, %{name: name, shown: MCPServers.shown(s), in: MCPServers.way_in(s)})
      )

  def run(["add", name | rest], ask), do: add(name, rest, %{}, ask)

  def run(["import", "--json"], _) do
    with {:ok, all} <- ClaudeCode.all() do
      json(
        for c <- all do
          base = %{name: c.name, needs: c.needs, why: c.why}
          if c.server, do: Map.merge(shown(c.name, c.server), base), else: base
        end
      )
    end
  end

  def run(["import", name, "--agree", agree], _) do
    with {:ok, all} <- ClaudeCode.all() do
      case Enum.find(all, &(&1.name == name)) do
        %{server: %{} = server} = c -> with({:ok, said} <- agreed(name, server, agree), do: {:ok, said <> next(c)})
        %{why: why} -> {:error, why}
        nil -> {:error, "Claude Code has no server called #{name} that isn't here already."}
      end
    end
  end

  def run(["import" | names], ask) do
    with {:ok, all} <- ClaudeCode.all(), do: import_some(for(c <- all, names == [] or c.name in names, do: c), names, ask)
  end

  def run(["login", name | rest], _) when rest in [[], ["--all"]] do
    with {:ok, server} <- one(name) do
      if server["url"],
        do: SignIn.open(name, server["url"], &IO.puts(:stderr, &1), all: rest != []),
        else:
          {:error,
           "#{name} is a program, so there's nowhere to sign in. If it needs a token: whittle secret add NAME --server #{name}"}
    end
  end

  def run(["logout", name], _) do
    with {:ok, server} <- one(name) do
      case server["url"] && Whittle.Login.out(server["url"]) do
        :ok -> {:ok, "Signed out of #{name}."}
        :only_here -> {:ok, "#{name} is forgotten here, but it couldn't be told. You can remove Whittle's access on its site."}
        _ -> {:error, "#{name} isn't signed in to."}
      end
    end
  end

  def run(["remove", name], _), do: with(:ok <- MCPServers.remove(name), do: {:ok, "Removed #{name}."})

  def run(["test", name], _) do
    with {:ok, server} <- one(name),
         {:ok, connected} <- MCPClient.connect(MCPServers.given(name, server)) do
      tools = Enum.map_join(connected.tools, "\n", &"  #{&1["name"]}")
      MCPClient.close(connected)
      {:ok, "#{name} answers, with #{length(connected.tools)} tools:\n#{tools}"}
    end
  end

  def run(_, _), do: {:error, @try}

  defp import_some(found, names, ask) do
    cond do
      Enum.any?(names, &String.starts_with?(&1, "-")) -> {:error, @try}
      found == [] -> {:ok, "Claude Code has no servers for all your projects that aren't here already."}
      ask == nil -> {:error, "Do it in a terminal, so you can read what each one does first."}
      true -> {:ok, Enum.map_join(found, "\n", &chosen(&1, ask))}
    end
  end

  defp one(name) do
    case MCPServers.all()[name] do
      %{} = server -> {:ok, server}
      nil -> {:error, "There's no server called #{name}. See them: whittle servers"}
    end
  end

  # Options come before "--"; what follows is the program's own.
  defp add(name, ["--json" | rest], opts, ask), do: add(name, rest, Map.put(opts, :json, true), ask)
  defp add(name, ["--agree", agree | rest], opts, ask), do: add(name, rest, Map.put(opts, :agree, agree), ask)
  defp add(name, ["--" | given], opts, ask), do: adding(name, given, opts, ask)
  defp add(name, given, opts, ask), do: adding(name, given, opts, ask)

  defp adding(name, given, opts, ask) do
    with {:ok, server} <- MCPServers.preview(name, given) do
      cond do
        opts[:agree] -> agreed(name, server, opts.agree)
        opts[:json] -> json(shown(name, server))
        ask == nil -> {:error, "Add it in a terminal, so you can read what it does first."}
        ask.(question(name, server)) -> with(:ok <- MCPServers.add(name, server), do: {:ok, "Added #{name}."})
        true -> {:ok, "Not added."}
      end
    end
  end

  defp agreed(name, server, agree) do
    if agree == MCPServers.agreement(name, server),
      do: with(:ok <- MCPServers.add(name, server), do: {:ok, "Added #{name}."}),
      else: {:error, "That isn't what was shown, so it wasn't added. Look again."}
  end

  defp shown(name, server),
    do:
      Map.merge(server, %{
        name: name,
        shown: MCPServers.shown(server),
        about: runs(server),
        agree: MCPServers.agreement(name, server)
      })

  defp question(name, server),
    do: "#{runs(server)}\n\n  #{MCPServers.shown(server)}\n\nOnly add servers from people you trust. Add #{name}? [y/N] "

  defp runs(%{"command" => _}), do: "Whittle will run this, as you, whenever the large model is in a session:"
  defp runs(_), do: "Whittle will connect to:"

  defp chosen(%{server: nil} = c, _), do: "#{c.name} can't be added: #{c.why}"

  defp chosen(c, ask) do
    if ask.("\n" <> question(c.name, c.server)) do
      MCPServers.add(c.name, c.server)
      "Added #{c.name}." <> next(c)
    else
      "Not added: #{c.name}."
    end
  end

  # What Claude Code has for it that wasn't copied, by name.
  defp next(%{needs: []}), do: ""

  defp next(c) do
    s = c.server

    how =
      if s["command"],
        do: "Save each it needs: whittle secret add #{hd(c.needs)} --server #{c.name}",
        else: "Sign in with: whittle servers login #{c.name}. Or, with a token: whittle secret add NAME --server #{c.name}"

    " Claude Code gives it #{Enum.join(c.needs, ", ")}, which wasn't copied, as it may be a key. #{how}"
  end

  defp json(data), do: {:ok, JSON.encode!(data)}
end
