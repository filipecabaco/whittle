defmodule Whittle.Secrets.Command do
  @moduledoc """
  `whittle secret`: tokens saved for commands to use (see `Whittle.Secrets`). The
  value is only ever pasted into a page in the person's browser, never given as
  an argument, which other programs and the shell's history can see.

  For an app: `--json` lists them, `add --stdin` reads the value from one line of
  its input, from a field the person typed it in, and `allow --yes` is for once
  the person has agreed. A value is never given back.
  """
  alias Whittle.{Connect, Login, MCPServers, Memory, Secrets}
  alias Whittle.Secrets.Use

  @flags [
    site: :keep,
    program: :keep,
    server: :keep,
    header: :string,
    only: :boolean,
    json: :boolean,
    stdin: :boolean,
    yes: :boolean
  ]
  @try "Try: whittle secret, whittle secret add NAME --site HOST --program PROGRAM --server SERVER, secret allow NAME --site HOST, secret remove NAME or secret run NAME -- PROGRAM ARGS"

  @doc """
  Runs it. `ask` puts a question to the person and says whether they agreed, or
  is nil when nobody's there. `open` opens the page, for tests.
  """
  def run(args, ask, open \\ nil)

  def run(["run", name, "--" | [_ | _] = argv], _, _), do: ran(name, argv)

  def run(args, ask, open) do
    case OptionParser.parse(args, strict: @flags) do
      {opts, words, []} -> does(words, opts, ask, open)
      {_, _, [{flag, _} | _]} -> {:error, "whittle secret doesn't take #{flag}. #{@try}"}
    end
  end

  defp does([], [json: true], _, _) do
    {:ok,
     JSON.encode!(
       for name <- Secrets.names() do
         s = Secrets.get(name)

         %{
           name: name,
           sites: (s && s.sites) || [],
           programs: (s && s.programs) || [],
           servers: Enum.map((s && s.servers) || [], &hd/1),
           header: s && s.header,
           locked: s == nil
         }
       end
     )}
  end

  defp does([], [], _, _) do
    case Secrets.names() do
      [] ->
        {:ok, "No tokens are saved. Save one with: whittle secret add GITHUB_TOKEN --program gh --site api.github.com"}

      names ->
        {:ok,
         Enum.map_join(names, "\n", fn name ->
           s = Secrets.get(name)

           "#{String.pad_trailing(name, 24)} #{if s, do: Secrets.for_what(s), else: "(the Keychain won't give it: is it locked?)"}"
         end)}
    end
  end

  defp does(["add", name], opts, _, open) do
    s =
      with(%{} = had <- Secrets.get(name), do: had, else: (_ -> %{name: name, sites: [], programs: [], servers: [], header: nil}))

    # Given anew, what it's for takes the place of what it was for. An app that only knows of sites
    # and programs doesn't mean to take it from a server.
    with {:ok, servers} <- servers(opts),
         s =
           if(opts[:site] || opts[:program] || opts[:server],
             do:
               Map.merge(s, %{
                 sites: sites(opts),
                 programs: programs(opts),
                 servers: if(opts[:server], do: servers, else: s.servers)
               }),
             else: s
           ),
         s = if(opts[:header], do: %{s | header: opts[:header]}, else: s),
         :ok <- Secrets.good(s),
         :ok <- if(opts[:stdin], do: given(s), else: Connect.token(s, open)) do
      for [server, _] <- servers, do: MCPServers.use_secret(server, name)

      {:ok, "#{name} is saved in your Keychain, to be #{Secrets.for_what(s)}.#{remembered(name)}#{signs_in(s.sites)}"}
    end
  end

  # Whatever's after the name could be the token itself, so it isn't said back.
  defp does(["add", _ | _], _, _, _),
    do:
      {:error,
       "Give only its name: whittle secret add NAME --site HOST. The token goes in the page that opens, never in the command."}

  defp does(["allow", name], opts, ask, _) do
    with %{} = s <- Secrets.get(name) || {:error, "There's no saved token called #{name}."},
         {:ok, servers} <- servers(opts),
         had = if(opts[:only], do: %{s | sites: [], programs: [], servers: if(opts[:server], do: [], else: s.servers)}, else: s),
         s = %{
           had
           | sites: Enum.uniq(had.sites ++ sites(opts)),
             programs: Enum.uniq(had.programs ++ programs(opts)),
             servers: Enum.uniq(had.servers ++ servers)
         },
         :ok <- Secrets.good(s),
         ask = if(opts[:yes], do: fn _ -> true end, else: ask),
         true <- ask != nil || {:error, "Only you can allow that: run it in a terminal."},
         true <-
           ask.("#{name} would be #{Secrets.for_what(s)}, without asking you each time.#{runs(servers)} Go ahead? (y/n) ") ||
             {:ok, "Nothing changed."},
         :ok <- Secrets.save(s) do
      for [server, _] <- servers, do: MCPServers.use_secret(server, name)
      {:ok, "#{name} can now be #{Secrets.for_what(s)}."}
    end
  end

  defp does(["remove", name], [], _, _) do
    with :ok <- Secrets.remove(name),
         do: {:ok, "#{name} is forgotten here. It still works where it was made, until you revoke it there."}
  end

  defp does(_, _, _, _), do: {:error, @try}

  # Nobody can be asked here, so it's only for the programs it's for.
  defp ran(name, [program | _] = argv) do
    case Secrets.get(name) do
      nil ->
        {:error, "There's no saved token called #{name}."}

      s ->
        if program in s.programs do
          case Use.exec(argv, [s], File.cwd!()) do
            {%{"exitCode" => 0}, out} -> {:ok, String.trim_trailing(out)}
            {:timeout, out} -> {:error, out <> "\nIt took too long, so it was stopped."}
            {_, out} -> {:error, String.trim_trailing(out)}
          end
        else
          {:error, "#{name} isn't for #{program}. To allow it: whittle secret allow #{name} --program #{program}"}
        end
    end
  end

  defp given(s) do
    case IO.gets("") do
      line when is_binary(line) ->
        with :ok <- Secrets.value(String.trim(line)), do: Secrets.save(Map.put(s, :value, String.trim(line)))

      _ ->
        {:error, "No token was given."}
    end
  end

  # An agent may have kept it before it was saved here.
  defp remembered(name) do
    case File.exists?(Memory.file()) and Memory.hide(Secrets.get(name)) do
      n when is_integer(n) and n > 0 -> " It was in #{n} of the memories agents share, and is hidden there now."
      _ -> ""
    end
  end

  defp sites(opts),
    do:
      for(s <- Keyword.get_values(opts, :site), do: s |> String.downcase() |> String.replace(~r"\Ahttps://|/.*\z", ""))
      |> Enum.uniq()

  # Each with exactly what it is now, so the token isn't given to it once it's changed.
  defp servers(opts) do
    Enum.reduce_while(Keyword.get_values(opts, :server), {:ok, []}, fn name, {:ok, got} ->
      case MCPServers.all()[name] do
        %{} = server -> {:cont, {:ok, Enum.uniq(got ++ [[name, MCPServers.bound(name, server)]])}}
        nil -> {:halt, {:error, "There's no MCP server called #{name}. Add it first: whittle servers add #{name}"}}
      end
    end)
  end

  defp runs(servers) do
    Enum.map_join(servers, fn [name, _] ->
      server = MCPServers.all()[name]

      if server["command"],
        do: " #{name} runs #{MCPServers.shown(server)}, which can do what it likes with it.",
        else: " It's sent to #{server["url"]}."
    end)
  end

  defp programs(opts), do: opts |> Keyword.get_values(:program) |> Enum.uniq()

  defp signs_in(sites) do
    case Enum.find(sites, &Login.offered?/1) do
      nil -> ""
      host -> " Whittle can also sign in to #{Connect.name(host)} with no token to look after: #{Connect.command(host)}"
    end
  end
end
