defmodule Whittle.Curl do
  @moduledoc """
  Gets things from the web with curl. The curl model picks what to do; the
  address, the data and everything else come from the request's own words.

  A key is kept in the Mac's Keychain under the site it's for, so it can't be
  sent anywhere else. It's never shown, and never in what's run.
  """

  @curl "/usr/bin/curl"
  @always ~w(-q -sS --globoff --connect-timeout 8 --max-time 25 --max-filesize 8000000)
  # Files and the like, which curl can also read, are out of reach.
  @web ~w(--proto =http,https --proto-redir =http,https)
  @follow ~w(--location --max-redirs 6)
  @host ~S"(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}"
  @said_key ~r/\b(?:with|using)\s+(?:my|the)\s+(?:key|token|login)\b/i

  ## From a request

  @doc "The address in a request, or nil."
  def address(request) do
    case match(request) do
      nil -> nil
      {_, url} -> url
    end
  end

  @doc "The request without its address."
  def without(request) do
    case match(request) do
      nil -> request
      {said, _} -> String.replace(request, said, " ")
    end
  end

  # The data being sent may have addresses in it too.
  defp match(request) do
    {_, request} = data(request)

    cond do
      m = Regex.run(~r/\bhttps?:\/\/[^\s<>"'`|\\^\x7B\x7D]+/i, request) ->
        said = hd(m) |> String.replace(~r/[.,;:!?)\]]+\z/, "")
        if good?(said), do: {said, said}

      m =
          Regex.run(
            Regex.compile!("(?<![\\w/@.-])(?:localhost|127\\.0\\.0\\.1)(?::\\d{1,5})?(?:/[^\\s<>\"'`]*)?(?![\\w-])", "i"),
            request
          ) ->
        said = hd(m) |> String.replace(~r/[.,;!?)]+\z/, "")
        {said, "http://" <> said}

      m = Regex.run(~r/\bport (\d{2,5})\b/i, request) ->
        {hd(m), "http://localhost:#{Enum.at(m, 1)}"}

      m = Regex.run(Regex.compile!("(?<![\\w/@.-])#{@host}(?::\\d{1,5})?(?:/[^\\s<>\"'`]*)?(?![\\w-])", "i"), request) ->
        said = hd(m) |> String.replace(~r/[.,;!?)]+\z/, "")
        if file?(said), do: nil, else: {said, "https://" <> said}

      true ->
        nil
    end
  end

  # README.md and main.rs are names of files far more often than of sites.
  defp file?(said),
    do:
      not String.contains?(said, "/") and
        said =~ ~r/\.(md|rs|py|js|ts|ex|exs|json|txt|csv|html|css|yml|yaml|toml|zip|png|jpg|pdf|log|rb|go|sh|sql)\z/i

  defp good?(url) do
    case URI.new(url) do
      {:ok, %{host: host, userinfo: nil}} when is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  @doc "Whether a request is about a web address."
  def mine?(request), do: address(request) != nil

  @doc "The job that's plainly meant, or nil."
  def hint(request) do
    said = without(request)

    cond do
      address(request) == nil ->
        nil

      said =~ ~r/\b(certificate|cert|ssl|tls)\b/i ->
        "certificate"

      said =~ ~r/\b(headers?|what server)\b/i ->
        "headers"

      said =~ ~r/\b(redirects?|end up|ends up)\b|\bwhere (does|do|is|will)\b.*\b(go|goes|lead|leads|point|points|end)\b/i ->
        "redirects"

      said =~ ~r/\b(post|put|patch)\b/i or (said =~ ~r/\bsend\b/i and elem(data(request), 0) != nil) ->
        "send"

      said =~ ~r/\A\W*(please\s+)?(download|save)\b/i ->
        "save"

      said =~
          ~r/\b(is|are)\b.*\b(up|down|online|working|reachable)\b|\bstatus code\b|\bhow (fast|slow|quick)\b|\bresponse time\b|\A\W*ping\b/i ->
        "up"

      # Asking for anything else there means reading it, unless it means changing it.
      said =~ ~r/\b(buy|order me|log ?in|sign (in|up)|subscribe|book|register|who owns)\b/i ->
        nil

      request =~ ~r{\bhttps?://}i ->
        "get"

      true ->
        nil
    end
  end

  @doc "A command without the settings that are always there."
  def brief(args), do: args -- (@always ++ @web ++ @follow ++ ["--fail-with-body", "--proto", "=https"])

  @doc "The command for one kind of job, as `{:ok, argv, more}` or `{:error, why}`."
  def build(kind, request) do
    case address(request) do
      nil -> {:error, "Say which address, such as example.com."}
      url -> job(kind, url, request)
    end
  end

  defp job("get", url, request), do: get(url, request, headers(request))

  defp job("up", url, _) do
    says =
      "Status\t%{http_code}\nTime\t%{time_total} s\nAddress\t%{remote_ip}\nRedirects\t%{num_redirects}\nEnds at\t%{url_effective}\n"

    {:ok, [@curl | @always ++ @web ++ @follow ++ ["-o", "/dev/null", "-w", says, url]], %{}}
  end

  defp job("headers", url, _), do: {:ok, [@curl | @always ++ @web ++ ["--head", url]], %{}}

  defp job("redirects", url, _) do
    says = "Ends at\t%{url_effective}\nRedirects\t%{num_redirects}\nStatus\t%{http_code}\n"
    {:ok, [@curl | @always ++ @web ++ @follow ++ ["-o", "/dev/null", "-w", says, url]], %{}}
  end

  defp job("certificate", url, _) do
    host = URI.parse(url).host
    {:ok, [@curl | @always ++ ["-v", "--head", "-o", "/dev/null", "https://#{host}"]], %{}}
  end

  defp job("send", url, request) do
    case data(request) do
      {"" <> body, rest} ->
        method = if m = Regex.run(~r/\b(put|patch)\b/i, rest), do: m |> hd() |> String.upcase(), else: "POST"
        sending(url, request, method, body, headers(rest))

      # The words don't say it as JSON or name=value, which a model may read: see `planned/2`.
      {nil, _} ->
        {:unsure, ~s(Say what to send, such as {"name":"ana"} or name=ana.)}
    end
  end

  # Into Downloads, and never over a file that's there.
  defp job("save", url, _) do
    path = URI.parse(url).path || ""

    case Regex.run(~r/\A[\w][\w .()+-]*\z/, path |> Path.basename() |> URI.decode()) do
      [name] ->
        {:ok,
         [
           @curl
           | (@always -- ["--max-filesize", "8000000", "--max-time", "25"]) ++
               ["--max-time", "600"] ++
               @web ++ @follow ++ ["--fail", "--no-clobber", "-o", Path.expand("~/Downloads/#{name}"), url]
         ], %{}}

      nil ->
        {:error, "That address doesn't end in a file's name."}
    end
  end

  defp get(url, request, headers) do
    with {:ok, auth, host} <- key(url, request) do
      # With a key, it goes to that site alone.
      follow = if host, do: [], else: @follow
      {:ok, [@curl | @always ++ @web ++ follow ++ headers ++ auth ++ ["--fail-with-body", url]], %{key: host}}
    end
  end

  defp sending(url, request, method, body, headers) do
    with {:ok, auth, host} <- key(url, request) do
      {:ok, [@curl | @always ++ @web ++ ["-X", method] ++ headers ++ auth ++ ["--fail-with-body", "--json", body, url]],
       %{key: host}}
    end
  end

  # "With header Accept: text/csv". Anything that's a key belongs in the Keychain.
  defp headers(request) do
    for [_, name, value] <-
          Regex.scan(~r/\bheader\s+([A-Za-z][\w-]*)\s*[:=]\s*(?:"([^"]*)"|\S+)?/i, request, capture: :all) |> Enum.map(&header/1),
        name not in ["authorization", "cookie", "proxy-authorization", "host"],
        word <- ["-H", "#{name}: #{value}"],
        do: word
  end

  defp header([said, name]),
    do: [said, String.downcase(name), said |> String.split(~r/[:=]/, parts: 2) |> List.last() |> String.trim()]

  defp header([said, name, value]), do: [said, String.downcase(name), value]

  defp key(url, request) do
    uri = URI.parse(url)

    cond do
      not (request =~ @said_key) -> {:ok, [], nil}
      uri.scheme != "https" -> {:error, "A key is only sent over https."}
      true -> {:ok, ["--variable", "%WHITTLE_KEY", "--expand-header", "Authorization: Bearer {{WHITTLE_KEY}}"], uri.host}
    end
  end

  # What's to be sent, as JSON or nil, and the request without it.
  defp data(request) do
    case json(request) do
      {said, body} -> {body, String.replace(request, said, " ", global: false)}
      nil -> pairs(request)
    end
  end

  # The longest JSON that's there, from its first bracket.
  defp json(request) do
    with [[{from, _}] | _] <- Regex.scan(~r/[\x7B\[]/, request, return: :index) do
      rest = binary_part(request, from, byte_size(request) - from)

      Regex.scan(~r/[\x7D\]]/, rest, return: :index)
      |> Enum.reverse()
      |> Enum.find_value(fn [{to, _}] ->
        said = binary_part(rest, 0, to + 1)
        with {:ok, value} <- JSON.decode(said), do: {said, JSON.encode!(value)}, else: (_ -> nil)
      end)
    else
      _ -> nil
    end
  end

  defp pairs(request) do
    bare = Regex.replace(~r<\S*(://|\?)\S*>, request, " ")

    case Regex.scan(~r/(?<![\w?&\/])([A-Za-z_]\w*)=(?:"([^"]*)"|([^\s,]+))/, bare) do
      [] ->
        {nil, request}

      found ->
        body = Map.new(found, fn [_, name | values] -> {name, values |> List.last() |> value()} end)
        {JSON.encode!(body), Enum.reduce(found, request, &String.replace(&2, hd(&1), " "))}
    end
  end

  defp value(text) do
    case JSON.decode(text) do
      {:ok, v} when is_number(v) or is_boolean(v) -> v
      _ -> text
    end
  end

  ## What a model read

  @doc "What the model's given to read: the request as it is."
  def reading(request), do: request

  @forbidden ~w(authorization cookie proxy-authorization host)

  @doc """
  The command for what a model read a request as, `{:ok, kind, argv, more}`,
  checked as strictly as the words are:

      {"do": "send", "url": "https://...", "method": "PUT", "body": {...}, "headers": {...}}

  `do` is one of #{Enum.join(~w(get up headers redirects certificate send save), ", ")}. The address must be
  the one in the request, and everything sent, the method and every header must
  have been said in it, so a model can't send anything, or anywhere, it wasn't
  asked to. A key only ever comes from the Keychain, as for the words. Anything
  else is turned down with `{:error, why}`.
  """
  def planned(said, request) do
    url = address(request)
    kind = said["do"]

    cond do
      not is_map(said) or Map.keys(said) -- ~w(do url method body headers) != [] ->
        {:error, "Whittle couldn't tell what to do."}

      kind not in ~w(get up headers redirects certificate send save) ->
        {:error, "Whittle couldn't tell what to do."}

      url == nil ->
        {:error, "Say which address, such as example.com."}

      not same?(said["url"], url) ->
        {:error, "Whittle couldn't tell which address."}

      kind != "send" and (said["body"] != nil or said["method"] not in [nil, "GET"]) ->
        {:error, "Whittle couldn't tell what to do."}

      kind not in ["get", "send"] and said["headers"] not in [nil, %{}] ->
        {:error, "Whittle couldn't tell what to do."}

      true ->
        with {:ok, headers} <- said_headers(said["headers"], request), do: planned(kind, said, url, request, headers)
    end
  end

  defp planned("get", _, url, request, headers),
    do: with({:ok, argv, more} <- get(url, request, headers), do: {:ok, "get", argv, more})

  defp planned("send", said, url, request, headers) do
    method = said["method"] || "POST"

    cond do
      method not in ["POST", "PUT", "PATCH"] or (method != "POST" and not (without(request) =~ ~r/\b#{method}\b/i)) ->
        {:error, "Whittle couldn't tell how to send it."}

      not body?(said["body"], request) ->
        {:error, ~s(Say what to send, such as {"name":"ana"} or name=ana.)}

      true ->
        with {:ok, argv, more} <- sending(url, request, method, JSON.encode!(said["body"]), headers),
             do: {:ok, "send", argv, more}
    end
  end

  defp planned(kind, _, url, request, _), do: with({:ok, argv, more} <- job(kind, url, request), do: {:ok, kind, argv, more})

  defp same?(said, url) when is_binary(said), do: normal(said) == normal(url)
  defp same?(_, _), do: false

  defp normal(url) do
    case URI.new(url) do
      {:ok, %{scheme: scheme, host: host} = uri} when is_binary(host) ->
        %{
          uri
          | scheme: String.downcase(scheme || ""),
            host: String.downcase(host),
            path: String.trim_trailing(uri.path || "", "/")
        }
        |> URI.to_string()

      _ ->
        nil
    end
  end

  # Only what was said: every name and value, at the top, and nothing that's a key.
  defp body?(body, request) when is_map(body) and map_size(body) in 1..20 do
    asked = String.downcase(without(request))

    Enum.all?(body, fn {k, v} ->
      String.contains?(asked, String.downcase(k)) and
        case v do
          v when is_binary(v) -> v != "" and String.contains?(asked, String.downcase(v))
          v when is_number(v) -> String.contains?(asked, to_string(v))
          v when is_boolean(v) -> asked =~ ~r/\b(#{v}|yes|no|on|off)\b/
          nil -> asked =~ ~r/\b(null|nothing|none|empty)\b/
          _ -> false
        end
    end)
  end

  defp body?(_, _), do: false

  defp said_headers(nil, _), do: {:ok, []}

  defp said_headers(headers, request) when is_map(headers) and map_size(headers) <= 5 do
    asked = String.downcase(request)

    if Enum.all?(headers, fn {k, v} ->
         k =~ ~r/\A[A-Za-z][\w-]{0,40}\z/ and String.downcase(k) not in @forbidden and is_binary(v) and v != "" and
           not (v =~ ~r/[\r\n]/) and String.contains?(asked, String.downcase(k)) and String.contains?(asked, String.downcase(v))
       end),
       do: {:ok, Enum.flat_map(headers, fn {k, v} -> ["-H", "#{String.downcase(k)}: #{v}"] end)},
       else: {:error, "Whittle couldn't tell which headers."}
  end

  defp said_headers(_, _), do: {:error, "Whittle couldn't tell which headers."}

  ## For models

  @doc "Why a model's own use of curl isn't allowed, or nil. It's only an address, always over https."
  def wrong(%{"run" => ["curl", url]} = c) do
    cond do
      not (url =~ Regex.compile!("\\Ahttps://#{@host}(/[A-Za-z0-9_.~%/{}-]*)?(\\?[A-Za-z0-9_.~%&=+{}-]*)?\\z")) ->
        "goes to an address that isn't allowed"

      c["send"] != nil and not is_map(c["send"]) ->
        "sends something Whittle doesn't know"

      true ->
        nil
    end
  end

  def wrong(_), do: "uses curl for more than getting an address"

  @doc "Whether it only looks. A GraphQL query can't change anything."
  def look?(%{"run" => ["curl", _], "send" => %{"query" => query} = send}),
    do:
      is_binary(query) and Map.keys(send) -- ["query", "variables"] == [] and query =~ ~r/\A\s*(query\b|\{)/ and
        not (query =~ ~r/\b(mutation|subscription)\b/)

  def look?(%{"send" => _}), do: false
  def look?(%{"run" => ["curl", _]}), do: true
  def look?(_), do: false

  @doc "curl, with no config, time and size limits, and only `protocols` (https by default)."
  def safe(protocols \\ "=https"), do: [@curl | @always ++ ["--proto", protocols, "--proto-redir", protocols]]

  @doc "The command for a model's address, with a key if it needs one."
  def call(url, send, key) do
    auth = if key, do: ["--variable", "%WHITTLE_KEY", "--expand-header", "#{key}{{WHITTLE_KEY}}"], else: []
    data = if send, do: ["--json", JSON.encode!(send)], else: []
    [@curl | @always ++ ["--proto", "=https"] ++ auth ++ ["--fail-with-body"] ++ data ++ [url]]
  end

  ## Keys

  @doc "Runs curl, with the key for a site if one's needed."
  def run([curl | args], nil, run), do: run.(curl, args)

  def run([curl | args], host, run) do
    case Whittle.Login.token(host, run: run) do
      {:ok, token} -> login(curl, args, host, token, run)
      {:error, why} -> {:error, why}
      :none -> key(curl, args, host, run)
    end
  end

  defp key(curl, args, host, run) do
    case run.("/usr/bin/security", ["find-generic-password", "-s", "whittle", "-a", host, "-w"]) do
      {out, 0} -> run.({curl, [{"WHITTLE_KEY", String.trim(out)}]}, args)
      _ -> {:needs_key, host}
    end
  end

  # A key is sent as it is, and this with a word before it.
  defp login(curl, args, host, token, run) do
    word = if Enum.any?(args, &(&1 =~ "Bearer {{")), do: "", else: "Bearer "
    {out, code} = result = run.({curl, [{"WHITTLE_KEY", word <> token}]}, args)
    if code != 0 and refused?(out), do: Whittle.Login.refused(host, token, run)
    result
  end

  defp refused?(out), do: out =~ ~r/returned error: 401|"AUTHENTICATION_ERROR"/

  @doc "How to save a key."
  def needs_key(host),
    do: "#{Whittle.Connect.name(host)} isn't connected. Connect it with: #{Whittle.Connect.command(host)}"

  ## What came back

  @doc "Only what was asked for, out of all curl says."
  def tidy("headers", out, _) do
    out
    |> String.split(~r/\r?\n/, trim: true)
    |> Enum.map_join("\n", fn line ->
      case String.split(line, ": ", parts: 2) do
        [name, value] -> "#{name}\t#{if name =~ ~r/cookie|authorization/i, do: "(hidden)", else: value}"
        _ -> "Status\t#{line}"
      end
    end)
  end

  def tidy("certificate", out, today) do
    get = fn name ->
      case Regex.run(~r/^\*\s+#{name}: (.+)$/m, out) do
        [_, value] -> String.trim(value)
        nil -> nil
      end
    end

    if until = get.("expire date") do
      left = if date = day(until), do: "#{Date.diff(date, today)} days"
      issuer = get.("issuer")
      issuer = issuer && (Regex.run(~r/O=([^;]+)/, issuer) || [nil, issuer]) |> List.last()

      for(
        {name, value} <- [{"Expires", until}, {"Left", left}, {"Started", get.("start date")}, {"From", issuer}],
        value,
        do: "#{name}\t#{value}"
      )
      |> Enum.join("\n")
    else
      out |> String.split("\n") |> Enum.filter(&(&1 =~ ~r/\Acurl:/)) |> Enum.join("\n")
    end
  end

  def tidy(_, out, _), do: out

  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
  defp day(text) do
    with [_, m, d, y] <- Regex.run(~r/\A(\w{3})\s+(\d+) [\d:]+ (\d{4})/, text),
         i when i != nil <- Enum.find_index(@months, &(&1 == m)),
         {:ok, date} <- Date.new(String.to_integer(y), i + 1, String.to_integer(d)),
         do: date,
         else: (_ -> nil)
  end

  @doc "Why a site said no, in its own words if it gave any."
  def trouble(out, host) do
    said =
      case JSON.decode(Regex.replace(~r/^curl: .*\n?/m, out, "")) do
        {:ok, %{"errors" => [%{"message" => m} = e | _]}} -> e["extensions"]["userPresentableMessage"] || m
        {:ok, %{"message" => m}} when is_binary(m) -> m
        {:ok, %{"error" => m}} when is_binary(m) -> m
        {:ok, %{"error" => %{"message" => m}}} -> m
        _ -> nil
      end

    code = Regex.run(~r/returned error: (\d+)/, out)

    cond do
      host && (refused?(out) || (code && Enum.at(code, 1) == "403")) ->
        "#{Whittle.Connect.name(host)} didn't let you in. Connect it again with: #{Whittle.Connect.command(host)}"

      said ->
        said

      code ->
        "The site said no, with code #{Enum.at(code, 1)}."

      m = Regex.run(~r/curl: \(\d+\) (.+)/, out) ->
        Enum.at(m, 1)

      true ->
        String.slice(out, 0, 300)
    end
  end
end
