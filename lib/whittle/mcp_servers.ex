defmodule Whittle.MCPServers do
  @moduledoc """
  The MCP servers the person added, in `mcp-servers.json`. Every ACP session
  has their tools, beside what its app brings.

  One is either at a web address (`"url"`) or a program Whittle starts
  (`"command"`, the program and its arguments, with the `"path"` it was found
  on). Only this list makes Whittle start one, and only the person adds to it,
  once they've seen what it runs. No secrets are kept here: an address or a
  command with a key in it is turned down.
  """
  alias Whittle.{Cleaner, Models}

  @name ~r/^[a-z0-9][a-z0-9-]{0,31}$/

  defp file, do: Path.join(Models.home(), "mcp-servers.json")

  @doc "Every server, by name."
  def all, do: Models.read_json(file(), %{})

  @doc "What adding `name` would add: `{:ok, server}`, or `{:error, why}`. Nothing is kept."
  def preview(name, given, opts \\ [])

  def preview(name, [address], opts) do
    with :ok <- named(name) do
      if String.contains?(address, "://"), do: web(address), else: program([address], opts)
    end
  end

  def preview(name, [_ | _] = command, opts), do: with(:ok <- named(name), do: program(command, opts))
  def preview(_, _, _), do: {:error, "Say its address, or the program that runs it."}

  @doc "What `add/2` must be given to add exactly what was shown."
  def agreement(name, server),
    do: Whittle.Folder.sha256(JSON.encode!([name, server["url"], server["command"]]))

  @doc "Adds it. The person has read it and said yes."
  def add(name, server) do
    Models.write_json(file(), Map.put(all(), name, server))
    :ok
  end

  def remove(name) do
    if is_map_key(all(), name) do
      Models.write_json(file(), Map.delete(all(), name))
      :ok
    else
      {:error, "There's no server called #{name}. See them: whittle servers"}
    end
  end

  @doc "One as `Whittle.ACP.MCPClient.connect/1` takes it."
  def given(name, %{"url" => url}), do: %{"type" => "http", "name" => name, "url" => url}

  def given(name, %{"command" => command} = server),
    do: %{"type" => "stdio", "name" => name, "command" => command, "path" => server["path"]}

  @doc "What it is, in a line: its address, or what it runs."
  def shown(%{"url" => url}), do: url
  def shown(%{"command" => command}), do: Enum.map_join(command, " ", &quoted/1)

  defp quoted(arg), do: if(arg =~ ~r/^[\w@%+=:,.\/-]+$/, do: arg, else: "'" <> String.replace(arg, "'", "'\\''") <> "'")

  defp named(name) do
    cond do
      not (is_binary(name) and name =~ @name) ->
        {:error, "A name is lowercase letters, numbers and dashes, such as files."}

      is_map_key(all(), name) ->
        {:error, "There's already a server called #{name}. Remove it first: whittle servers remove #{name}"}

      true ->
        :ok
    end
  end

  defp web(url) do
    uri = URI.parse(url)
    local? = uri.host in ["127.0.0.1", "localhost", "::1"]

    cond do
      uri.scheme != "https" and not (uri.scheme == "http" and local?) -> {:error, "An address is https, or http on this Mac."}
      uri.host in [nil, ""] -> {:error, "That address has no site."}
      uri.userinfo != nil or secret?(url) -> {:error, "That address has a key or password in it, which isn't kept."}
      true -> {:ok, %{"url" => url}}
    end
  end

  defp program([program | args], opts) do
    path = opts[:path] || System.get_env("PATH", "/usr/bin:/bin")
    found = if Path.type(program) == :absolute, do: File.exists?(program) && program, else: find(program, path)

    cond do
      !found -> {:error, "#{program} isn't installed here."}
      secret?(Enum.join([program | args], " ")) -> {:error, "That command has a key or token in it, which isn't kept."}
      true -> {:ok, %{"command" => [found | args], "path" => path}}
    end
  end

  defp find(program, path), do: path |> String.split(":") |> Enum.map(&Path.join(&1, program)) |> Enum.find(&File.regular?/1)

  defp secret?(text), do: Cleaner.count_keys(text) > 0
end
