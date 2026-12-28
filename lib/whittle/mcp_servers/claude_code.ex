defmodule Whittle.MCPServers.ClaudeCode do
  @moduledoc """
  The MCP servers the person has in Claude Code for all their projects, to add
  to Whittle's without typing them again (`whittle servers import`). Each is
  still shown and agreed to, as any other.

  Claude Code's file has much else in it, so `plutil` is asked for that one
  key. A server there may have keys in its settings or headers: only their names
  are taken, to say what has to be saved for it. A setting that can't be one, a
  path that is there, a number, or true or false, is part of what's run, so it's shown too.
  """
  alias Whittle.MCPServers

  @doc """
  Each as `%{name, server, needs, why}`: `server` as `MCPServers.preview/3`
  gives it, or nil, with `why` it can't be added, and `needs`, the names of
  the settings or headers it has there. Those Whittle has already are left out.
  """
  def all do
    for {name, s} <- Enum.sort(read()), is_map(s), not own?(s), one = one(name, s), do: one
  end

  defp read do
    file = Path.join(Application.get_env(:whittle, :home, System.user_home!()), ".claude.json")

    with {out, 0} <-
           System.cmd("/usr/bin/plutil", ["-extract", "mcpServers", "json", "-o", "-", "--", file], stderr_to_stdout: true),
         {:ok, %{} = servers} <- JSON.decode(out) do
      servers
    else
      _ -> %{}
    end
  rescue
    # There's no plutil but on a Mac.
    ErlangError -> %{}
  end

  # Whittle's own server would be the large model asking itself.
  defp own?(%{"command" => c}) when is_binary(c), do: Path.basename(c) == "whittle"
  defp own?(_), do: false

  defp one(name, s) do
    called = name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-") |> String.slice(0, 32)
    {plain, needs} = settings(s)
    given = given(s, plain)

    case given && MCPServers.preview(called, given, taken: true) do
      nil ->
        %{name: called, server: nil, needs: [], why: "It's of a kind Whittle doesn't speak to."}

      {:error, why} ->
        %{name: called, server: nil, needs: [], why: why}

      {:ok, server} ->
        had = MCPServers.all()

        cond do
          Enum.any?(had, fn {_, h} -> Map.take(h, ["url", "command"]) == Map.take(server, ["url", "command"]) end) ->
            nil

          is_map_key(had, called) ->
            %{name: called, server: nil, needs: [], why: "Whittle has another server called #{called}."}

          filled?(given) ->
            %{
              name: called,
              server: nil,
              needs: [],
              why: "Claude Code fills in part of it, such as ${NAME}, which Whittle doesn't."
            }

          true ->
            %{name: called, server: server, needs: needs ++ names(s["headers"]), why: nil}
        end
    end
  end

  defp given(%{"command" => c} = s, plain) when is_binary(c) do
    command = [c | for(a <- List.wrap(s["args"]), do: to_string(a))]
    if plain == [], do: command, else: ["/usr/bin/env" | for({k, v} <- plain, do: "#{k}=#{v}")] ++ command
  end

  defp given(%{"url" => url} = s, _) when is_binary(url), do: if(s["type"] != "sse", do: [url])
  defp given(_, _), do: nil

  # `{those that can't be a key, the names of the rest}`.
  defp settings(%{"env" => %{} = env}) do
    {plain, rest} =
      env |> Enum.sort() |> Enum.split_with(fn {k, v} -> not (k =~ ~r/key|token|secret|pass|auth|cred/i) and plain?(v) end)

    {plain, Enum.map(rest, &elem(&1, 0))}
  end

  defp settings(_), do: {[], []}

  defp plain?(v), do: is_binary(v) and (v =~ ~r/\A(?:\d{1,6}|true|false)\z/i or (String.starts_with?(v, "/") and File.exists?(v)))

  defp filled?(given), do: Enum.any?(given, &String.contains?(&1, "${"))

  defp names(%{} = m), do: m |> Map.keys() |> Enum.sort()
  defp names(_), do: []
end
