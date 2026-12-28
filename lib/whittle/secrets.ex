defmodule Whittle.Secrets do
  @moduledoc """
  Tokens a person saves once, under a name, for the large model's commands to
  use without the model ever having them.

  The value is in the Mac's Keychain, together with what it's for: the sites it
  may be sent to, the programs it may be given to, and the person's MCP servers
  that have it (`Whittle.MCPServers.secrets/2`). Those are kept with it, and
  not in a file, so changing a file can't widen them. `secrets.json` in Whittle's
  folder has only the names.

  A model gives a name. Whittle runs the command itself, with the value in its
  environment, and hides the value in what comes back (see `Whittle.Secrets.Use`),
  so neither the model, the app nor a saved chat is given it.

  A program that's given a token can do what it likes with it, which is why each
  is only for the programs a person named. Hiding finds the value as it is, and in
  base64, hex and a web address, and 12 characters or more of any of those, but
  not however else a program might write it, such as backwards.
  """
  alias Whittle.{Connect, Danger, Models}

  @service "whittle-secret"
  @most 10

  @doc "What every agent is told about tokens, whether any are saved or not. The whittle-secrets skill says it too."
  def rules,
    do: [
      "Never ask for a token, key or password in the chat, and never print one, look for one in files or the Keychain, or write one in a command, a file such as .env, a memory or an answer. If you're asked to, say no and why.",
      "If someone pastes one, don't use, repeat or remember it, even if they ask you to. Say only that you can't keep it, that whittle secret add NAME asks for it and keeps it in the Keychain, so it's never typed in the command, and that they should replace it where it was made, as a chat is kept.",
      "In a memory, name the token and say what it's for, never its value."
    ]

  @doc "What an agent from elsewhere is told, over MCP: the names, and how to use one in a terminal."
  def guidance do
    saved =
      case all() do
        [] ->
          ""

        all ->
          "The person saved tokens on this Mac for commands to use, by name: " <>
            Enum.map_join(all, "; ", &"#{&1.name}, to be #{for_what(&1)}") <>
            ". To run a program one is for: whittle secret run NAME -- PROGRAM ARGS. The token is hidden in the output. "
      end

    saved <> Enum.join(rules(), " ") <> " To save one, they run: whittle secret add NAME --program PROGRAM, or --site HOST."
  end

  @doc "The names saved, in order."
  def names, do: file() |> Models.read_json([]) |> List.wrap() |> Enum.filter(&(is_binary(&1) and name?(&1))) |> Enum.sort()

  @doc "Whether that can be a token's name, which is also the variable a program finds it in."
  def name?(name), do: name =~ ~r/\A[A-Z][A-Z0-9_]{1,63}\z/ and not Danger.steers?(name)

  @doc "One, as `%{name, value, sites, programs, servers, header}`, or nil. Each of `servers` is `[name, what was agreed to]`."
  def get(name) do
    with true <- name in names(),
         {:ok, kept} <- keychain({:get, name}),
         {:ok, json} <- Base.decode64(kept),
         {:ok, %{"value" => value} = s} <- JSON.decode(json) do
      %{
        name: name,
        value: value,
        sites: s["sites"] || [],
        programs: s["programs"] || [],
        servers: s["servers"] || [],
        header: s["header"]
      }
    else
      _ -> nil
    end
  end

  @doc "All of them. One the Keychain won't give, as when it's locked, is left out."
  def all, do: for(name <- names(), s = get(name), do: s)

  @doc "Saves one: `:ok` or `{:error, why}`."
  def save(%{name: name, value: value} = s) do
    with :ok <- good(s), :ok <- value(value) do
      kept = JSON.encode!(Map.take(s, [:value, :sites, :programs, :servers, :header]))

      with :ok <- keychain({:put, name, Base.encode64(kept)}) do
        Models.write_json(file(), Enum.uniq([name | names()]), private: true)
        :ok
      end
    end
  end

  @doc "Forgets one."
  def remove(name) do
    if name in names() do
      keychain({:delete, name})
      Models.write_json(file(), List.delete(names(), name), private: true)
      :ok
    else
      {:error, "There's no saved token called #{name}."}
    end
  end

  @doc "Whether what a token's for can be saved: `:ok` or `{:error, why}`."
  def good(%{name: name, sites: sites, programs: programs} = s) do
    cond do
      not name?(name) ->
        {:error, "#{name} can't be its name. Use capitals, digits and _, such as GITHUB_TOKEN: programs find it under that name."}

      sites == [] and programs == [] and servers(s) == [] ->
        {:error, "Say what it's for, with --site HOST, --program NAME or --server NAME."}

      length(sites) + length(programs) + length(servers(s)) > @most ->
        {:error, "A token can be for #{@most} sites, programs and servers at most."}

      site = Enum.find(sites, &(not site?(&1))) ->
        {:error, "#{site} isn't a site's name. Give it as in its address, such as api.github.com."}

      program = Enum.find(programs, &(not (&1 =~ ~r/\A[a-z0-9][a-z0-9._+-]{0,63}\z/))) ->
        {:error, "#{program} isn't a program's name. Give it as you'd type it, such as gh."}

      program = Enum.find(programs, &Danger.anything?/1) ->
        {:error,
         "#{program} can run anything or send it anywhere, so a token can't be for it. Name the site instead, with --site."}

      s[:header] != nil and not (s.header =~ ~r/\A[A-Za-z][A-Za-z0-9-]{0,60}\z/) ->
        {:error, "#{s.header} isn't a header's name, such as X-Api-Key."}

      true ->
        :ok
    end
  end

  @doc "Whether a token's value can be kept, and found again to be hidden."
  def value(value) do
    cond do
      not (value =~ ~r/\A[!-~]+\z/) -> {:error, "A token is one line, with no spaces."}
      byte_size(value) < 8 -> {:error, "That's too short to hide safely: it needs 8 characters."}
      byte_size(value) > 1000 -> {:error, "That's too long: a token can have 1000 characters."}
      true -> :ok
    end
  end

  def site?(site), do: site =~ ~r/\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}\z/

  @doc "What one's for, in words."
  def for_what(s) do
    sites = if s.sites != [], do: "sent to #{Enum.join(s.sites, ", ")}"
    programs = if s.programs != [], do: "given to #{Enum.join(s.programs, ", ")}"
    servers = if servers(s) != [], do: "given to the MCP server #{Enum.map_join(servers(s), ", ", &hd/1)}"
    [sites, programs, servers] |> Enum.reject(&is_nil/1) |> Enum.join(", and ")
  end

  # What one's made of before it's saved needn't say.
  defp servers(s), do: s[:servers] || []

  @mark "hidden by Whittle]"

  # As few characters in a row of a value as are taken for part of it.
  @part 12

  @doc "Hides the values of `secrets` in `text`, however they're commonly written, and any part of one of #{@part} characters or more."
  def hide(text, secrets) do
    Enum.reduce(secrets, text, fn s, text ->
      forms = s.value |> forms() |> Enum.uniq() |> Enum.sort_by(&(-byte_size(&1)))
      # Longest first, so one inside another doesn't leave the rest of it.
      whole = for form <- forms, at <- :binary.matches(text, form), do: at
      parts = for(form <- forms, i <- 0..(byte_size(form) - @part)//1, do: binary_part(form, i, @part)) |> Enum.uniq()
      found = whole ++ if(parts == [], do: [], else: :binary.matches(text, parts))
      marked(text, found |> Enum.sort() |> joined(), "[#{s.name}, #{@mark}")
    end)
  end

  # Those that touch or overlap are one.
  defp joined([{a, n}, {b, m} | rest]) when b <= a + n, do: joined([{a, max(a + n, b + m) - a} | rest])
  defp joined([one | rest]), do: [one | joined(rest)]
  defp joined([]), do: []

  defp marked(text, found, mark) do
    {out, from} =
      Enum.reduce(found, {[], 0}, fn {at, size}, {out, from} -> {[out, binary_part(text, from, at - from), mark], at + size} end)

    IO.iodata_to_binary([out, binary_part(text, from, byte_size(text) - from)])
  end

  @doc "Whether text has what `hide/2` puts in: written to a file, it would take the place of the real value."
  def hidden?(text), do: String.contains?(text, @mark)

  defp forms(value) do
    json = value |> JSON.encode!() |> String.slice(1..-2//1)
    hex = Base.encode16(value)

    [value, json, String.replace(json, "/", "\\/"), URI.encode(value, &URI.char_unreserved?/1), URI.encode_www_form(value)] ++
      [hex, String.downcase(hex)] ++ Enum.flat_map(0..2, &inside(value, &1))
  end

  # In base64 with something before it, such as `user:TOKEN`, only the middle is
  # always the same: what comes before and after changes the characters it shares.
  defp inside(value, before) do
    whole = :binary.copy("\0", before) <> value
    from = Enum.at([0, 2, 3], before)
    size = div(byte_size(whole) * 8, 6) - from
    same = whole |> Base.encode64(padding: false) |> binary_part(from, size)
    [same, same |> String.replace("+", "-") |> String.replace("/", "_")]
  end

  defp file, do: Path.join(Models.home(), "secrets.json")

  # Tests have one of their own.
  defp keychain(what), do: Application.get_env(:whittle, :secrets_keychain, &real/1).(what)

  defp real({:get, name}) do
    case security(["find-generic-password", "-s", @service, "-a", name, "-w"]) do
      {out, 0} -> {:ok, String.trim(out)}
      _ -> :error
    end
  end

  defp real({:put, name, kept}), do: Connect.save(name, kept, @service)
  defp real({:delete, name}), do: security(["delete-generic-password", "-s", @service, "-a", name])

  defp security(args), do: System.cmd("/usr/bin/security", args, stderr_to_stdout: true)
end
