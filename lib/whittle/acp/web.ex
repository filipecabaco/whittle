defmodule Whittle.ACP.Web do
  @moduledoc """
  What the large model's `web_fetch` and `web_search` need, apart from running
  curl, which the app does in its terminal: which addresses it may fetch, the
  curl it runs, and what it got as text.

  Only https, and never this Mac, a private network or a link-local address.
  The name is looked up here, only once the person has said yes, and curl is
  told to use that address, so it can't be sent somewhere else after the
  check. A redirect within the same site (the same name, with or without www.)
  is followed by Whittle, hop by hop, each checked and pinned the same way, up
  to 5 hops; one to another site is told to the model, and fetching that is
  asked about and checked again. A page that isn't there, or a site that
  fails, is a failed fetch.

  Searches go to Parallel's search for agents, which is free for personal use
  and needs no account or key, or to your SearXNG, set with `whittle websearch
  URL` and kept in `~/.whittle/search.json`. Parallel gets the query and
  nothing else: not which chat or model it's for.

  A search that fails for a passing reason, such as a dropped connection or the
  service being busy, is tried twice more, after a second and then three.
  `Whittle.ACP.Searches` keeps what's searched for, and how often, within
  reason; when it refuses, the model is told what to do instead.
  """
  alias Whittle.ACP.Searches
  alias Whittle.{Curl, Models}

  @most 20_000
  @mark "\n[whittle] "
  @local ~r/(\A|\.)(localhost|local|internal|lan|home\.arpa)\z/i
  @hops 5
  @parallel "https://search.parallel.ai/mcp"
  # How long to wait before a search that failed is tried again, each time.
  @waits [1_000, 3_000]
  # What curl says when it couldn't connect, or lost it, or it took too long.
  @passing [5, 6, 7, 18, 28, 35, 52, 55, 56, 92]
  # How much of a result's text is given, so ten of them leave a local model room.
  @excerpt 300

  ## Where searches go

  @doc "Has searches go to SearXNG at `url`, with the key in `key_from` if it needs one, or to Parallel with nil."
  def use(url, key_from \\ nil)

  def use(nil, _) do
    File.rm(file())
    {:ok, "The agent searches with Parallel."}
  end

  def use(url, key_from) do
    key_from = key_from && Path.expand(key_from)

    cond do
      not searxng?(url) ->
        {:error, "Give the address of your SearXNG: https://…, or http://localhost:PORT on this Mac."}

      key_from && not File.regular?(key_from) ->
        {:error, "There's no file at #{key_from}."}

      true ->
        Models.write_json(
          file(),
          Map.reject(%{searxng: String.trim_trailing(url, "/"), key_from: key_from}, &(elem(&1, 1) == nil)),
          private: true
        )

        {:ok, "The agent searches with #{url}#{if key_from, do: ", with the key in #{key_from}", else: ""}."}
    end
  end

  defp searxng?(url) do
    case URI.new(url) do
      {:ok, %{scheme: "https", host: h, userinfo: nil, query: nil}} when h not in [nil, ""] -> true
      {:ok, %{scheme: "http", userinfo: nil, query: nil} = u} -> Whittle.Engine.local?(url) and u.host != nil
      _ -> false
    end
  end

  @doc "Where searches go: `%{\"searxng\" => url, \"key_from\" => file}`, or nil for Parallel."
  def searxng, do: with(%{"searxng" => _} = s <- Models.read_json(file(), %{}), do: s, else: (_ -> nil))

  defp file, do: Path.join(Models.home(), "search.json")

  ## Which addresses

  @doc """
  Whether `url` may be fetched, from the address alone, with nothing looked
  up: `{:ok, %{url, host, port, ip}}`, with `ip` nil for a name, or `{:error, why}`.
  """
  def allowed(url) do
    with {:ok, %{scheme: "https", host: host, userinfo: nil} = uri} when is_binary(host) and host != "" <- URI.new(url),
         host = host |> String.trim("[") |> String.trim("]") |> String.downcase() |> String.trim_trailing("."),
         {:ok, ip} <- literal(host) do
      {:ok, %{url: URI.to_string(%{uri | host: host}), host: host, port: uri.port || 443, ip: ip}}
    else
      {:ok, %{scheme: s}} when s != "https" -> {:error, "Only https addresses can be fetched."}
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "That isn't a web address."}
    end
  end

  @doc """
  Whether `url` may be fetched: `{:ok, %{url, host, port, ip}}`, with the
  address its name has now, or `{:error, why}`. `resolve` looks a name up, for
  tests. It's only called once the person has said yes, as a look-up leaves
  this Mac.
  """
  def check(url, resolve \\ Application.get_env(:whittle, :resolve, &resolve/1)) do
    with {:ok, at} <- allowed(url),
         {:ok, ips} <- if(at.ip, do: {:ok, [at.ip]}, else: looked_up(at.host, resolve)) do
      if Enum.any?(ips, &private?/1),
        do: {:error, "#{at.url} is on this Mac or a private network, which is off limits."},
        else: {:ok, %{at | ip: hd(ips)}}
    end
  end

  # An address as it is, nil for a name that may be looked up, or why neither.
  # Numbers such as 127.1 and 0x7f.0.0.1 are addresses too, to curl.
  defp literal(host) do
    cond do
      match?({:ok, _}, :inet.parse_address(String.to_charlist(host))) ->
        {:ok, ip} = :inet.parse_address(String.to_charlist(host))
        if private?(ip), do: {:error, "#{host} is on this Mac or a private network, which is off limits."}, else: {:ok, ip}

      host =~ @local or not String.contains?(host, ".") ->
        {:error, "#{host} is on this Mac or a private network, which is off limits."}

      # A name curl would read otherwise, such as with %, wouldn't be the one checked.
      not (host =~ ~r/\A[a-z0-9_-]+(\.[a-z0-9_-]+)+\z/) ->
        {:error, "#{host} isn't a name Whittle can check. Give it as plain letters, digits and dots (punycode for others)."}

      true ->
        {:ok, nil}
    end
  end

  defp looked_up(host, resolve) do
    with [_ | _] = ips <- resolve.(host), do: {:ok, ips}, else: (_ -> {:error, "#{host} can't be found."})
  end

  @doc false
  def resolve(host) do
    for family <- [:inet, :inet6], {:ok, ips} <- [:inet.getaddrs(String.to_charlist(host), family)], ip <- ips, do: ip
  end

  @doc "Whether an address is this Mac's, a private network's, link-local, or otherwise not out on the internet."
  def private?({a, b, _, _}) do
    a in [0, 10, 127] or a >= 224 or (a == 100 and b in 64..127) or (a == 169 and b == 254) or (a == 172 and b in 16..31) or
      (a == 192 and b == 168) or (a == 198 and b in 18..19) or (a == 192 and b == 0)
  end

  # IPv4 in IPv6 (::ffff:a.b.c.d, ::a.b.c.d, 6to4 and NAT64) is refused whatever it holds.
  def private?({0, 0, 0, 0, 0, w, _, _}) when w in [0, 0xFFFF], do: true
  def private?({0x2002, _, _, _, _, _, _, _}), do: true

  def private?({a, _, _, _, _, _, _, _}),
    do: a == 0 or a in 0xFC00..0xFDFF or a in 0xFE80..0xFEFF or a >= 0xFF00 or a == 0x64

  ## The tools

  @doc "What `web_fetch` or `web_search` would do, for `Whittle.ACP.Tools` to ask about and run in the app's terminal."
  # The name's looked up, and the key read, in `do`, which is only run after a yes.
  # `request` counts the turn's searches (`Whittle.ACP.Searches.request/0`), when there's one.
  def plan(name, args, request \\ nil)

  def plan("web_fetch", %{"url" => url} = args, _) when is_binary(url) do
    with {:ok, at} <- allowed(url) do
      {:ok,
       %{
         do: hop(at.url, 0, question(args)),
         title: "Fetch #{String.slice(short(at.url), 0, 200)}",
         kind: "fetch",
         locations: [],
         ask: "fetch:" <> at.host,
         always: "Always allow #{at.host} in this session",
         content: shown_as("Whittle fetches #{at.url}")
       }}
    end
  end

  def plan("web_search", %{"query" => query}, request) when is_binary(query) and query != "" do
    query = tidy(query)
    searx = searxng()
    title = "Search the web: #{String.slice(query, 0, 100)}"

    case Searches.kept(query, searx["searxng"]) do
      # Nothing leaves this Mac, so there's nothing to ask.
      {:ok, said} ->
        {:ok,
         %{do: {:say, "(From the same search a moment ago.)\n\n" <> said}, title: title, kind: "fetch", locations: [], ask: false}}

      nil ->
        with :ok <- Searches.may(request) do
          where =
            if searx, do: URI.parse(searx["searxng"]).host, else: "Parallel (parallel.ai), whose terms let it learn from searches"

          {:ok,
           %{
             do: attempt(query, searx, request),
             title: title,
             kind: "fetch",
             locations: [],
             ask: "web_search",
             always: "Always allow web searches in this session",
             content: shown_as("This is sent to #{where}:\n\n#{query}")
           }}
        end
    end
  end

  def plan(name, _, _), do: {:error, "#{name} needs #{if name == "web_fetch", do: "url", else: "query"}."}

  defp question(%{"question" => q}) when is_binary(q), do: if(String.trim(q) == "", do: nil, else: String.slice(q, 0, 500))
  defp question(_), do: nil

  # One fetch, checked and pinned on its own, so a redirect can't reach what the first address couldn't.
  defp hop(url, n, q),
    do: {:exec, fn -> with({:ok, at} <- check(url), do: {:ok, fetch(at)}) end, &fetched(&1, &2, url, n, q)}

  @doc """
  What a fetch of `url` came to, after `n` redirects: `{status, said}`, or
  `{:exec, argv, then}`, another fetch, of where it moved within the same site.
  With a `question`, only the parts of the page about it are said.
  """
  def fetched(code, out, url, n, question \\ nil)

  def fetched(0, out, url, n, q) do
    case moved(out, url, n) do
      {:hop, to} -> hop(to, n + 1, q)
      {:failed, why} -> {"failed", why}
      :elsewhere -> {"completed", page(out, url)}
      :ok -> {"completed", if(n > 0, do: "(Fetched from #{url}.)\n\n", else: "") <> said(out, url, q)}
      :failed -> {"failed", page(out, url)}
    end
  end

  def fetched(code, out, _, _, _), do: {"failed", stopped(code, out)}

  defp stopped(code, out), do: "curl stopped, with exit code #{code}: #{out |> String.trim() |> String.slice(-300, 300)}"

  # Where a fetch that worked leaves things: a hop within the same site, another site, or done.
  defp moved(out, url, n) do
    case got(out) do
      {status, _, moved, _} when status in 300..399 and moved != "" ->
        to =
          try do
            URI.merge(url, moved) |> URI.to_string()
          rescue
            _ -> nil
          end

        cond do
          to == nil or not same_site?(url, to) -> :elsewhere
          n >= @hops -> {:failed, "#{url} moved more than #{@hops} times, so Whittle stopped following it."}
          true -> {:hop, to}
        end

      {status, _, _, _} when status in 200..299 ->
        :ok

      _ ->
        :failed
    end
  end

  defp said(out, url, nil), do: page(out, url)
  defp said(out, url, q), do: relevant(readable(out, url), q)

  @doc """
  Fetches `url` here, as `whittle mcp`'s web_fetch does, rather than in an
  app's terminal, with the same checks: each hop is checked and pinned, only
  within the same site. `{:ok, %{url, title, text}}`, with the whole page as
  text and `url` where it was got from, or `{:error, why}`. A move to another
  site is said, not followed. Options `run` (curl) and `resolve` are for tests.
  """
  def get(url, opts \\ []) do
    run = opts[:run] || fn program, args -> System.cmd(program, args, stderr_to_stdout: true) end
    resolve = opts[:resolve] || Application.get_env(:whittle, :resolve, &resolve/1)
    get(url, 0, run, resolve)
  end

  defp get(url, n, run, resolve) do
    with {:ok, at} <- check(url, resolve) do
      [program | args] = fetch(at)
      {out, code} = run.(program, args)
      out = String.replace_invalid(out, "")

      case if(code == 0, do: moved(out, at.url, n), else: {:failed, stopped(code, out)}) do
        {:hop, to} -> get(to, n + 1, run, resolve)
        {:failed, why} -> {:error, why}
        :elsewhere -> {:ok, %{url: at.url, title: nil, text: page(out, at.url)}}
        :failed -> {:error, page(out, at.url)}
        :ok -> {:ok, %{url: at.url, title: title(out), text: readable(out, at.url)}}
      end
    end
  end

  # A fetched page's title, if it's HTML and has one.
  defp title(out) do
    with {_, type, _, body} <- got(out),
         true <- type =~ ~r/html/i or type == "",
         [_, t] <- Regex.run(~r/<title\b[^>]*>(.*?)<\/title>/is, body),
         t when t != "" <- words(t) do
      t
    else
      _ -> nil
    end
  end

  @doc """
  Whether this Mac has a network it could go online through: an interface
  that's up and running, not loopback, with an address that isn't link-local.
  Nothing is sent, so a fetch or search with none fails at once rather than
  waiting for curl to time out. `ifaddrs` is for tests.
  """
  def online?(ifaddrs \\ Application.get_env(:whittle, :ifaddrs, &:inet.getifaddrs/0)) do
    case ifaddrs.() do
      {:ok, ifs} -> Enum.any?(ifs, fn {_, opts} -> usable?(opts) end)
      _ -> true
    end
  end

  @offline "This Mac isn't online: it has no network connection, so nothing was fetched or searched."

  @doc false
  def offline, do: @offline

  defp usable?(opts) do
    flags = Keyword.get(opts, :flags, [])

    :up in flags and :running in flags and :loopback not in flags and
      Enum.any?(Keyword.get_values(opts, :addr), &routable?/1)
  end

  defp routable?({169, 254, _, _}), do: false
  defp routable?({_, _, _, _}), do: true
  defp routable?({w, _, _, _, _, _, _, _}) when Bitwise.band(w, 0xFFC0) == 0xFE80, do: false
  defp routable?({_, _, _, _, _, _, _, _}), do: true
  defp routable?(_), do: false

  @doc """
  Searches here, as `whittle mcp`'s web_search does, rather than in an app's
  terminal: Parallel's address is checked and pinned as a fetch is, and a
  SearXNG gets its key from a header file. `{:ok, results}` as text, or
  `{:error, why}`. Options `run` (curl) and `resolve` are for tests.
  """
  def search(query, opts \\ []) when is_binary(query) do
    run = opts[:run] || fn program, args -> System.cmd(program, args, stderr_to_stdout: true) end
    resolve = opts[:resolve] || Application.get_env(:whittle, :resolve, &resolve/1)
    query = tidy(query)
    searx = searxng()

    with :ok <- if(query == "", do: {:error, "Say what to search for, in query."}, else: :ok),
         nil <- Searches.kept(query, searx["searxng"]),
         :ok <- Searches.may(nil) do
      ran(attempt(query, searx, nil, resolve), run)
    end
  end

  # Here, what `Whittle.ACP.Tools` does in the app's terminal.
  defp ran({:exec, argv, then}, run) do
    with {:ok, [program | args]} <- argv.() do
      {out, code} = run.(program, args)

      case then.(code, String.replace_invalid(out, "")) do
        {:exec, _, _} = again -> ran(again, run)
        {"completed", said} -> {:ok, said}
        {_, why} -> {:error, why}
      end
    end
  end

  defp tidy(query), do: query |> String.replace(~r/\s+/u, " ") |> String.trim() |> String.slice(0, 400)

  # The same name, with or without www., and https still.
  defp same_site?(from, to) do
    with %{host: a} when is_binary(a) <- URI.parse(from), %{scheme: "https", host: b} when is_binary(b) <- URI.parse(to) do
      String.replace_prefix(String.downcase(a), "www.", "") == String.replace_prefix(String.downcase(b), "www.", "")
    else
      _ -> false
    end
  end

  # An address as the person reads it: without https:// or a lone /.
  defp short(url), do: url |> String.replace_prefix("https://", "") |> String.replace_suffix("/", "")

  # The curl that asks: `{:ok, argv}`, or why it can't.
  defp asking(query, nil, resolve), do: with({:ok, at} <- check(@parallel, resolve), do: {:ok, parallel(at, query)})

  defp asking(query, s, _),
    do: {:ok, searx(s["searxng"] <> "/search?" <> URI.encode_query(%{format: "json", q: query}), s)}

  # A search: the curl to run, worked out once it's allowed, and what to do with what came back, which may be to
  # try again. `n` is how many tries came before, and none of those after the first is another for the request.
  defp attempt(query, searx, request, resolve \\ Application.get_env(:whittle, :resolve, &resolve/1), n \\ 0) do
    waits = Application.get_env(:whittle, :search_waits, @waits)

    argv = fn ->
      if n > 0, do: Process.sleep(Enum.at(waits, n - 1))
      with {:ok, argv} <- asking(query, searx, resolve), :ok <- Searches.take(if(n == 0, do: request)), do: {:ok, argv}
    end

    then = fn code, out ->
      case came(code, out, searx) do
        {:ok, said} ->
          Searches.keep(query, searx["searxng"], said)
          {"completed", said}

        # One that took too long is tried only once more, as each can take 25 seconds.
        {:passing, _} when n < length(waits) and (code != 28 or n == 0) ->
          attempt(query, searx, request, resolve, n + 1)

        {:passing, :limited} ->
          {"failed", Searches.rest()}

        {:passing, why} ->
          {"failed", "#{why} It was tried #{n + 1} times, so don't search for it again now."}

        {:error, why} ->
          {"failed", why}
      end
    end

    {:exec, argv, then}
  end

  @doc """
  What a search came to: `{:ok, said}`, `{:passing, why}` when trying again may
  work (`:limited` when the service has had enough), or `{:error, why}`.
  """
  def came(0, out, searx) do
    {status, _, _, body} = got(out)

    case if(status == 200, do: results(body, searx), else: status) do
      {:ok, results} ->
        {:ok, listed(results)}

      {:error, why} ->
        if why =~ ~r/rate.?limit/i,
          do: {:passing, :limited},
          else: {:error, "The search didn't work: #{String.slice(why, 0, 300)}"}

      429 ->
        {:passing, :limited}

      status when status in [408, 500, 502, 503, 504] ->
        {:passing, "The search didn't work: it said #{status}."}

      status ->
        {:error, "The search didn't work: it said #{status}."}
    end
  end

  def came(code, out, _), do: {if(code in @passing, do: :passing, else: :error), stopped(code, out) <> "."}

  defp shown_as(text), do: [%{type: "content", content: %{type: "text", text: text}}]

  ## What's run

  @doc "The curl that gets a checked address, without following it elsewhere. It ends with what came back, after a mark."
  def fetch(%{url: url} = at) do
    pinned(at) ++
      ["-A", "Mozilla/5.0 (Macintosh) Whittle", "-H", "Accept: text/html,text/plain,application/json;q=0.9,*/*;q=0.5"] ++
      ["-w", @mark <> "%{http_code} %{content_type} %{redirect_url}", "--", url]
  end

  @doc "The curl for a search with Parallel, at its checked address: one call of its MCP server's `web_search`, which needs no session."
  def parallel(%{url: url} = at, query) do
    call = %{name: "web_search", arguments: %{objective: query, search_queries: [query]}}
    body = JSON.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: call})

    pinned(at) ++
      ["-A", "Whittle", "-H", "Content-Type: application/json", "-H", "Accept: application/json, text/event-stream"] ++
      ["--data-raw", body, "-w", @mark <> "%{http_code} %{content_type} %{redirect_url}", "--", url]
  end

  # A proxy from the app's environment would reach the address itself, past the pin.
  defp pinned(at) do
    pin = if literal?(at.host), do: [], else: ["--resolve", "#{at.host}:#{at.port}:#{shown(at.ip)}"]
    Curl.safe() ++ pin ++ ["--noproxy", "*"]
  end

  defp literal?(host), do: match?({:ok, _}, :inet.parse_address(String.to_charlist(host)))

  defp shown({_, _, _, _} = ip), do: ip |> :inet.ntoa() |> to_string()
  defp shown(ip), do: "[#{ip |> :inet.ntoa() |> to_string()}]"

  @doc """
  The curl for a SearXNG search. Your own instance can be on this Mac. Its key,
  if it wants one, goes in a header file only you can read, never on the
  command line, which the app shows.
  """
  def searx(url, s) do
    header =
      with file when is_binary(file) <- s["key_from"], {:ok, key} <- File.read(file) do
        at = Path.join(Models.home(), "search-header")
        Models.write(at, "Authorization: Bearer #{String.trim(key)}\n", private: true)
        ["-H", "@" <> at]
      else
        _ -> []
      end

    Curl.safe(if String.starts_with?(url, "http:"), do: "=http", else: "=https") ++
      header ++ ["-w", @mark <> "%{http_code} %{content_type} %{redirect_url}", "--", url]
  end

  ## What came back

  @doc "What curl printed, taken apart: `{status, type, moved_to, body}`."
  def got(output) do
    case :binary.matches(output, @mark) do
      [] ->
        {0, "", "", output}

      found ->
        {at, n} = List.last(found)
        body = binary_part(output, 0, at)
        # A type can have spaces, as in text/html; charset=utf-8, and an address can't.
        [status | rest] =
          binary_part(output, at + n, byte_size(output) - at - n) |> String.replace(~r/[\r\n]+\z/, "") |> String.split(" ")

        {type, moved} = if rest == [], do: {"", ""}, else: {Enum.join(Enum.drop(rest, -1), " "), List.last(rest)}
        {String.to_integer("0" <> String.replace(status, ~r/\D/, "")), String.trim(type), String.trim(moved), body}
    end
  end

  @doc "What the model's told of a fetched page."
  def page(output, url) do
    case got(String.replace_invalid(output, "")) do
      {status, _, moved, _} when status in 300..399 ->
        "#{url} moves to #{if moved == "", do: "another address", else: moved}. Fetch that if you want it."

      {status, _, _, _} ->
        if(status not in 200..299, do: "#{url} said #{status}#{reason(status)}.\n\n", else: "") <> cap(readable(output, url))
    end
  end

  @doc "A fetched page's body as text, all of it: HTML made readable, other text as it is."
  def readable(output, url) do
    {_, type, _, body} = got(String.replace_invalid(output, ""))

    cond do
      type =~ ~r/html/i or (type == "" and body =~ ~r/<html|<body|<p\b/i) -> text(body, url)
      type == "" or type =~ ~r/\A(text\/|application\/(json|xml|[\w.+-]*\+(json|xml)))/i -> body
      true -> "It's #{type}, not text."
    end
  end

  defp reason(404), do: " (not found)"
  defp reason(410), do: " (gone)"
  defp reason(403), do: " (not allowed)"
  defp reason(429), do: " (too many requests)"
  defp reason(s) when s >= 500, do: " (the site failed)"
  defp reason(_), do: ""

  @doc "A search's results, from Parallel's answer or SearXNG's JSON: `{:ok, [%{title, url, snippet}]}`, or `{:error, why}`."
  def results(body, nil) do
    with {:ok, %{"result" => %{"content" => [%{"text" => text} | _]} = result}} <- JSON.decode(event(body)),
         {false, _} <- {result["isError"] == true, text},
         {:ok, %{"results" => results}} when is_list(results) <- JSON.decode(text) do
      {:ok,
       for(
         %{"url" => "http" <> _ = url} = r <- results,
         do: found(secure(url), r["title"], Enum.join(List.wrap(r["excerpts"]), " … "))
       )}
    else
      {true, why} -> {:error, why}
      {:ok, %{"error" => %{"message" => why}}} when is_binary(why) -> {:error, why}
      _ -> {:error, "Parallel's answer can't be read."}
    end
  end

  def results(body, _) do
    case JSON.decode(body) do
      {:ok, %{"results" => results}} when is_list(results) ->
        {:ok, for(%{"url" => "http" <> _ = url} = r <- results, do: found(url, r["title"], r["content"]))}

      _ ->
        {:error, "SearXNG's answer isn't the JSON it gives when that's turned on, in its settings under search, formats."}
    end
  end

  # Many come as http, which web_fetch won't get, though nearly every site has https.
  defp secure(url), do: String.replace_prefix(url, "http://", "https://")
  defp found(url, title, snippet), do: %{title: flat(title), url: url, snippet: flat(snippet)}
  defp flat(text), do: text |> to_string() |> String.replace(~r/\s+/u, " ") |> String.trim()

  # An MCP server may answer as an event stream, with the answer in its data.
  defp event(body), do: with([_, data] <- Regex.run(~r/^data: ?(\{.*)$/m, body), do: data, else: (_ -> body))

  @doc "Results as the model's told them."
  def listed([]), do: "Nothing found."

  def listed(results) do
    results
    |> Enum.take(10)
    |> Enum.with_index(1)
    |> Enum.map_join("\n\n", fn {r, n} ->
      String.trim("#{n}. #{String.slice(r.title, 0, 200)}\n   #{String.slice(r.url, 0, 500)}\n   #{excerpt(r.snippet)}")
    end)
  end

  defp excerpt(text) do
    case String.length(text) - @excerpt do
      over when over > 0 -> "#{String.slice(text, 0, @excerpt)}… [#{over} more characters]"
      _ -> text
    end
  end

  ## HTML as text

  @doc """
  A page as readable text: its title, headings as `#`, links as
  `[words](address)`, paragraphs and list items on lines of their own. Scripts,
  styles and the like are dropped. `base` makes links full addresses.
  """
  def text(html, base \\ nil) do
    html = String.replace_invalid(html, "")
    title = with [_, t] <- Regex.run(~r/<title\b[^>]*>(.*?)<\/title>/is, html), do: words(t), else: (_ -> "")

    # One that's never closed goes to the end.
    body =
      html
      |> String.replace(~r/<!--.*?(-->|\z)/s, "")
      |> String.replace(~r/<(script|style|noscript|template|svg|head|iframe|form)\b.*?(<\/\1\s*>|\z)/is, "")
      |> String.replace(~r/<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>(.*?)<\/a\s*>/is, fn whole ->
        [_, d, s, inner] = Regex.run(~r/<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>(.*?)<\/a\s*>/is, whole)
        link(words(inner), entities(d <> s), base)
      end)
      |> String.replace(~r/<h([1-6])\b[^>]*>(.*?)<\/h\1\s*>/is, fn whole ->
        [_, n, inner] = Regex.run(~r/<h([1-6])\b[^>]*>(.*?)<\/h\1\s*>/is, whole)
        "\n\n#{String.duplicate("#", String.to_integer(n))} #{words(inner)}\n\n"
      end)
      |> String.replace(~r/<li\b[^>]*>/i, "\n- ")
      |> String.replace(
        ~r/<\/?(p|div|section|article|br|tr|ul|ol|table|blockquote|pre|header|footer|main|nav|aside|dl|dt|dd|figure|hr)\b[^>]*>/i,
        "\n"
      )
      |> String.replace(~r/<\/t[dh]\s*>/i, " ")
      |> String.replace(~r/<[^>]*>/, "")
      |> entities()
      |> String.split("\n")
      |> Enum.map(&(&1 |> String.replace(~r/[ \t\x{a0}]+/u, " ") |> String.trim()))
      |> Enum.join("\n")
      |> String.replace(~r/\n{3,}/, "\n\n")
      |> String.trim()

    if title == "", do: body, else: "# #{title}\n\n#{body}"
  end

  defp link("", _, _), do: ""

  defp link(words, href, base) do
    full =
      if base,
        do:
          (try do
             URI.merge(base, href) |> URI.to_string()
           rescue
             _ -> href
           end),
        else: href

    if full =~ ~r/\Ahttps?:\/\//, do: "[#{words}](#{full})", else: words
  end

  # Inside a tag: its words on one line.
  defp words(html), do: html |> String.replace(~r/<[^>]*>/, "") |> entities() |> String.replace(~r/\s+/u, " ") |> String.trim()

  @named %{"amp" => "&", "lt" => "<", "gt" => ">", "quot" => "\"", "apos" => "'", "nbsp" => " ", "mdash" => "—", "ndash" => "–"}
  @named Map.merge(@named, %{"hellip" => "…", "rsquo" => "’", "lsquo" => "‘", "rdquo" => "”", "ldquo" => "“", "copy" => "©"})

  defp entities(text) do
    Regex.replace(~r/&(#\d{1,7}|#x[0-9a-f]{1,6}|[a-z]{2,8});/i, text, fn whole, name ->
      code =
        case name do
          "#x" <> hex -> String.to_integer(hex, 16)
          "#X" <> hex -> String.to_integer(hex, 16)
          "#" <> dec -> String.to_integer(dec)
          _ -> nil
        end

      cond do
        code -> if code in 1..0x10FFFF and code not in 0xD800..0xDFFF, do: <<code::utf8>>, else: ""
        named = @named[String.downcase(name)] -> named
        true -> whole
      end
    end)
  end

  ## Only what's asked about

  @stop ~w(the and for are was were what which who whom whose when where why how does did this that these those with from into about have has had its there their they them then than you your can could would should will just only also any some more most other such not but our out all one does doing page site tell give find show list please)

  @doc """
  Only the parts of `text` about `question`, in the order they're in, up to
  `most` characters: each paragraph is scored by how many of the question's
  words it has, and a heading goes along with what's under it. Nothing is
  made up, as nothing's written: it's the page's own words. With nothing that
  matches, it says so and gives the start of the page.
  """
  def relevant(text, question, most \\ 6000) do
    words =
      question
      |> String.downcase()
      |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
      |> Enum.reject(&(String.length(&1) < 3 or &1 in @stop))
      |> Enum.map(&String.slice(&1, 0, 5))
      |> Enum.uniq()

    blocks = blocks(text)
    scored = for {b, i} <- Enum.with_index(blocks), s = score(b, words), s > 0, do: {s, i}

    if scored == [] do
      "Nothing on the page plainly matches the question, so this is its start.\n\n" <> cut(text, most)
    else
      chosen =
        scored
        |> Enum.sort_by(fn {s, i} -> {-s, i} end)
        |> Enum.reduce_while({MapSet.new(), 0}, fn {_, i}, {set, size} ->
          # A heading just above goes along with it.
          with_heading = if i > 0 and String.starts_with?(Enum.at(blocks, i - 1), "#"), do: [i - 1, i], else: [i]
          added = Enum.reject(with_heading, &MapSet.member?(set, &1))
          more = Enum.sum(Enum.map(added, &(String.length(Enum.at(blocks, &1)) + 2)))

          cond do
            size + more <= most -> {:cont, {Enum.into(added, set), size + more}}
            size == 0 -> {:halt, {MapSet.new([i]), more}}
            true -> {:halt, {set, size}}
          end
        end)
        |> elem(0)

      chosen |> Enum.sort() |> Enum.map_join("\n\n", &Enum.at(blocks, &1)) |> cut(most)
    end
  end

  # Paragraphs, with any too long to pick from cut into parts of a few lines.
  defp blocks(text) do
    text
    |> String.split(~r/\n{2,}/)
    |> Enum.flat_map(fn b ->
      if String.length(b) <= 1500,
        do: [b],
        else: b |> String.split("\n") |> Enum.flat_map(&chunks(&1, 1500)) |> join_up([], "")
    end)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp chunks(line, n), do: line |> String.graphemes() |> Enum.chunk_every(n) |> Enum.map(&Enum.join/1)

  defp join_up([], done, ""), do: Enum.reverse(done)
  defp join_up([], done, part), do: Enum.reverse([part | done])

  defp join_up([line | rest], done, part) do
    if String.length(part) + String.length(line) > 1500 and part != "",
      do: join_up(rest, [part | done], line),
      else: join_up(rest, done, if(part == "", do: line, else: part <> "\n" <> line))
  end

  # Each of the question's words found counts most; how often, a little.
  defp score(block, words) do
    lower = String.downcase(block)
    found = for w <- words, n = length(:binary.matches(lower, w)), n > 0, do: n
    length(found) * 10 + min(Enum.sum(found), 10)
  end

  defp cut(text, most),
    do: if(String.length(text) > most, do: String.slice(text, 0, most) <> "\n[… the rest was cut]", else: text)

  @doc "Cut to what the model's given."
  def cap(text), do: if(String.length(text) > @most, do: String.slice(text, 0, @most) <> "\n[… the rest was cut]", else: text)
end
