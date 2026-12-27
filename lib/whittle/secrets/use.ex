defmodule Whittle.Secrets.Use do
  @moduledoc """
  Uses a saved token (see `Whittle.Secrets`) for the large model: in a command,
  or in a request to a site.

  It goes ahead in auto mode for what the token is for, and asks for anything
  else, saying what. In a command, that's one program the person named, run on its
  own: with a pipe, a variable or a second command, something else could get the
  token too, so that asks. What `Whittle.Danger` asks about still asks.

  A request is made by Whittle's own curl: https only, to the address as it's
  given, following no redirect, with the token in one header.
  """
  alias Whittle.{Curl, Danger, Host, Secrets}

  @kept 100_000

  @path ~S"(?:/[\w.~%!$&'()*+,;=:@/\[\]-]*)?(?:\?[\w.~%!$&'()*+,;=:@/?\[\]-]*)?"
  @methods ~w(GET HEAD POST PUT PATCH DELETE)
  @own ~w(authorization proxy-authorization host cookie content-length transfer-encoding connection)

  @doc "The tokens of those names, or why not."
  def named(names) when is_list(names) and names != [] do
    Enum.reduce_while(names, {:ok, []}, fn name, {:ok, got} ->
      case is_binary(name) && Secrets.get(name) do
        %{} = s -> {:cont, {:ok, got ++ [s]}}
        _ -> {:halt, {:error, missing(name)}}
      end
    end)
  end

  def named(_), do: {:error, "Give the names of saved tokens, as a list."}

  defp missing(name) do
    name = if is_binary(name) and Secrets.name?(name), do: name, else: "NAME"

    "There's no saved token called #{name}. Ask the person to save it, in a terminal: whittle secret add #{name} --program PROGRAM, or --site HOST. " <>
      "Never ask for the token itself."
  end

  ## Commands

  @doc "Why a command shouldn't have these tokens without asking, or nil."
  def outside(command, secrets) do
    case Danger.one(command) do
      nil ->
        "it does more than run one program, and all of it could read #{listed(secrets)}"

      program ->
        with %{} = s <- Enum.find(secrets, &(program not in &1.programs)), do: "#{s.name} isn't for #{program}"
    end
  end

  @doc "Runs a line with the tokens in its environment: `{how it ended, what it said}`, with them hidden in it."
  def run(command, secrets, folder), do: ran("/bin/sh", ["-c", command], secrets, folder, env(secrets))

  @doc "The same, for a program and its arguments, which no shell reads."
  def exec([program | args], secrets, folder), do: ran(program, args, secrets, folder, env(secrets))

  defp env(secrets), do: for(s <- secrets, do: {s.name, s.value})

  defp ran(program, args, secrets, folder, env) do
    case opened(program, args, folder, env) do
      nil -> {:unstarted, "It couldn't be started."}
      port -> over(port, secrets)
    end
  end

  # What goes wrong here would say the environment, token and all, so it isn't passed on.
  defp opened(program, args, folder, env) do
    env = for {name, value} <- env, do: {String.to_charlist(name), String.to_charlist(value)}
    Host.open(program, args, env: env, port: [:stderr_to_stdout, cd: folder])
  rescue
    _ -> nil
  end

  defp over(port, secrets) do
    timer = Process.send_after(self(), :stop, Application.get_env(:whittle, :command_wait, 300_000))
    {ended, out, cut} = Host.collect(port, @kept)

    late? =
      if Process.cancel_timer(timer) == false do
        receive do
          :stop -> false
        after
          0 -> true
        end
      end

    out = Secrets.hide(out, secrets)
    # A value cut in two can't be found to hide, and there's none with a space in it.
    out = if cut, do: "[the start was cut]\n" <> String.replace(out, ~r|\A[!-~]{1,2100}|, ""), else: out

    {if(late? == true, do: :timeout, else: ended), out}
  end

  ## Requests

  @doc "A request as it would be made, `%{method, url, host, headers, body}`, or why not."
  def request(args) do
    method = String.upcase(to_string(args["method"] || "GET"))
    url = to_string(args["url"])
    body = body(args["body"])
    headers = args["headers"] || %{}

    cond do
      method not in @methods ->
        {:error, "method is one of #{Enum.join(@methods, ", ")}."}

      not (url =~ ~r/\Ahttps:\/\/[a-z0-9.-]+#{@path}\z/) or not Secrets.site?(URI.parse(url).host || "") ->
        {:error, "Give a whole https address, with the site's name in small letters."}

      not is_map(headers) or not Enum.all?(headers, &header?/1) ->
        {:error, "headers has a name and a value for each. Whittle adds the token's itself."}

      body != nil and method in ["GET", "HEAD"] ->
        {:error, "#{method} sends no body."}

      true ->
        {:ok, %{method: method, url: url, host: URI.parse(url).host, headers: headers, body: body}}
    end
  end

  defp body(nil), do: nil
  defp body(text) when is_binary(text), do: text
  defp body(json), do: JSON.encode!(json)

  # One that says another method would hide what's really asked for.
  defp header?({name, value}) do
    low = String.downcase(name)

    name =~ ~r/\A[A-Za-z][A-Za-z0-9-]{0,60}\z/ and low not in @own and not (low =~ "method") and is_binary(value) and
      value =~ ~r/\A[^\x00-\x1f\x7f]+\z/
  end

  @doc "Why a request shouldn't be made with this token without asking, or nil."
  def outside_site(r, secret) do
    cond do
      r.host not in secret.sites -> "#{secret.name} isn't for #{r.host}"
      r.method in ~w(PUT PATCH DELETE) -> "it changes something online"
      r.method == "POST" and removes?(r.url <> " " <> (r.body || "")) -> "it says it deletes or cancels something"
      true -> nil
    end
  end

  # deleteIssue is two words.
  defp removes?(text), do: text |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2") |> Danger.says?()

  @doc "Makes a request: `{status or nil, what came back}`, with the token hidden in it."
  def send(r, secret, folder) do
    word = if secret.header, do: "", else: "Bearer "

    headers = Enum.flat_map(r.headers, fn {k, v} -> ["-H", "#{k}: #{v}"] end)
    json? = r.body != nil and not Enum.any?(r.headers, fn {k, _} -> String.downcase(k) == "content-type" end)

    # The value is never in what's run, only in its environment. --data-raw has no way to read a file.
    [curl | args] =
      Curl.safe() ++
        ["--max-redirs", "0", "--variable", "%WHITTLE_KEY"] ++
        ["--expand-header", "#{secret.header || "Authorization"}: #{word}{{WHITTLE_KEY}}"] ++
        headers ++
        if(json?, do: ["-H", "Content-Type: application/json"], else: []) ++
        if(r.body, do: ["--data-raw", r.body], else: []) ++
        if(r.method == "HEAD", do: ["--head"], else: ["-X", r.method]) ++
        ["-w", "\n[HTTP %{http_code}]", r.url]

    {ended, out} = ran(curl, args, [secret], folder, [{"WHITTLE_KEY", secret.value}])

    case {ended, Regex.run(~r/\n\[HTTP (\d{3})\]\z/, out)} do
      {%{"exitCode" => 0}, [_, status]} -> {String.to_integer(status), out}
      _ -> {nil, String.replace(out, ~r/\n\[HTTP \d{3}\]/, "")}
    end
  end

  @doc "Tokens' names, for a sentence."
  def listed(secrets), do: Enum.map_join(secrets, " and ", & &1.name)
end
