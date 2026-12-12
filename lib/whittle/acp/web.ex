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

  When DuckDuckGo turns searches away (its 202 page), the model is told
  searching is off for a few minutes and to fetch sites it knows instead, and
  it isn't asked again until then.

  Searches go to DuckDuckGo's HTML page, or to your SearXNG, set with `whittle
  websearch URL` and kept in `~/.whittle/search.json`.
  """
  alias Whittle.{Curl, Models}

  @most 20_000
  @mark "\n[whittle] "
  @local ~r/(\A|\.)(localhost|local|internal|lan|home\.arpa)\z/i
  @hops 5
  # How long searches stay off once DuckDuckGo has turned one away.
  @pause 180

  ## Where searches go

  @doc "Has searches go to SearXNG at `url`, with the key in `key_from` if it needs one, or to DuckDuckGo with nil."
  def use(url, key_from \\ nil)

  def use(nil, _) do
    File.rm(file())
    {:ok, "The agent searches with DuckDuckGo."}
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

  @doc "Where searches go: `%{\"searxng\" => url, \"key_from\" => file}`, or nil for DuckDuckGo."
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
  def plan("web_fetch", %{"url" => url}) when is_binary(url) do
    with {:ok, at} <- allowed(url) do
      {:ok,
       %{
         do: hop(at.url, 0),
         title: "Fetch #{String.slice(short(at.url), 0, 200)}",
         kind: "fetch",
         locations: [],
         ask: "fetch:" <> at.host,
         always: "Always allow #{at.host} in this session",
         content: shown_as("Whittle fetches #{at.url}")
       }}
    end
  end

  def plan("web_search", %{"query" => query}) when is_binary(query) and query != "" do
    query = query |> String.replace(~r/\s+/u, " ") |> String.slice(0, 400)

    with :ok <- if(searxng(), do: :ok, else: searching()),
         {:ok, url, searx} <- search_url(query) do
      where = if searx, do: URI.parse(searx["searxng"]).host, else: "DuckDuckGo"

      {:ok,
       %{
         do: {:exec, fn -> searched(url, searx) end, &searched(&1, &2, searx)},
         title: "Search the web: #{String.slice(query, 0, 100)}",
         kind: "fetch",
         locations: [],
         ask: "web_search",
         always: "Always allow web searches in this session",
         content: shown_as("This is sent to #{where}:\n\n#{query}")
       }}
    end
  end

  def plan(name, _), do: {:error, "#{name} needs #{if name == "web_fetch", do: "url", else: "query"}."}

  # One fetch, checked and pinned on its own, so a redirect can't reach what the first address couldn't.
  defp hop(url, n),
    do: {:exec, fn -> with({:ok, at} <- check(url), do: {:ok, fetch(at)}) end, &fetched(&1, &2, url, n)}

  @doc """
  What a fetch of `url` came to, after `n` redirects: `{status, said}`, or
  `{:exec, argv, then}`, another fetch, of where it moved within the same site.
  """
  def fetched(0, out, url, n) do
    case got(out) do
      {status, _, moved, _} when status in 300..399 and moved != "" ->
        to = URI.merge(url, moved) |> URI.to_string()

        cond do
          not same_site?(url, to) -> {"completed", page(out, url)}
          n >= @hops -> {"failed", "#{url} moved more than #{@hops} times, so Whittle stopped following it."}
          true -> hop(to, n + 1)
        end

      {status, _, _, _} when status in 200..299 ->
        {"completed", if(n > 0, do: "(Fetched from #{url}.)\n\n", else: "") <> page(out, url)}

      _ ->
        {"failed", page(out, url)}
    end
  end

  def fetched(code, out, _, _),
    do: {"failed", "curl stopped, with exit code #{code}: #{out |> String.trim() |> String.slice(-300, 300)}"}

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

  defp searched(url, nil), do: with({:ok, at} <- check(url), do: {:ok, fetch(at)})
  defp searched(url, s), do: {:ok, searx(url, s)}

  @doc "What a search came to: `{status, said}`. DuckDuckGo's 202, or its anomaly page, turns searches off for a while."
  def searched(_, out, searx) do
    {status, _, _, body} = got(out)
    turned_away = searx == nil and (status == 202 or (status == 200 and body =~ ~r/anomaly-modal|class="anomaly/))

    case {turned_away, status, body} do
      {true, _, _} ->
        :persistent_term.put({__MODULE__, :paused}, System.monotonic_time(:second) + @pause)
        {"failed", paused()}

      {_, 200, body} ->
        {"completed", body |> results(searx) |> listed()}

      _ ->
        {"failed", "The search didn't work: it said #{status}."}
    end
  end

  # Whether DuckDuckGo may be asked now, or why not.
  defp searching do
    case :persistent_term.get({__MODULE__, :paused}, nil) do
      until when is_integer(until) -> if System.monotonic_time(:second) < until, do: {:error, paused()}, else: :ok
      _ -> :ok
    end
  end

  @doc false
  def resume_searches, do: :persistent_term.erase({__MODULE__, :paused})

  defp paused,
    do:
      "Web search is unavailable right now: DuckDuckGo is turning searches from this Mac away for a few minutes. " <>
        "Don't search again yet. Use web_fetch on sites you already know instead, such as https://en.wikipedia.org/wiki/TOPIC. " <>
        "For searches that keep working, the person can set up their own SearXNG with: whittle websearch URL"

  defp shown_as(text), do: [%{type: "content", content: %{type: "text", text: text}}]

  ## What's run

  @doc "The curl that gets a checked address, without following it elsewhere. It ends with what came back, after a mark."
  def fetch(%{url: url} = at) do
    pin = if literal?(at.host), do: [], else: ["--resolve", "#{at.host}:#{at.port}:#{shown(at.ip)}"]

    # A proxy from the app's environment would reach the address itself, past the pin.
    Curl.safe() ++
      pin ++
      ["--noproxy", "*"] ++
      ["-A", "Mozilla/5.0 (Macintosh) Whittle", "-H", "Accept: text/html,text/plain,application/json;q=0.9,*/*;q=0.5"] ++
      ["-w", @mark <> "%{http_code} %{content_type} %{redirect_url}", "--", url]
  end

  defp literal?(host), do: match?({:ok, _}, :inet.parse_address(String.to_charlist(host)))

  defp shown({_, _, _, _} = ip), do: ip |> :inet.ntoa() |> to_string()
  defp shown(ip), do: "[#{ip |> :inet.ntoa() |> to_string()}]"

  @doc "The address a search is fetched from: `{:ok, url, searxng}` (nil for DuckDuckGo) or `{:error, why}`."
  def search_url(query) do
    case searxng() do
      nil -> {:ok, "https://html.duckduckgo.com/html/?q=" <> URI.encode_www_form(query), nil}
      s -> {:ok, s["searxng"] <> "/search?" <> URI.encode_query(%{format: "json", q: query}), s}
    end
  end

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

      {status, type, _, body} ->
        text =
          cond do
            type =~ ~r/html/i or (type == "" and body =~ ~r/<html|<body|<p\b/i) -> text(body, url)
            type == "" or type =~ ~r/\A(text\/|application\/(json|xml|[\w.+-]*\+(json|xml)))/i -> body
            true -> "It's #{type}, not text."
          end

        if(status not in 200..299, do: "#{url} said #{status}#{reason(status)}.\n\n", else: "") <> cap(text)
    end
  end

  defp reason(404), do: " (not found)"
  defp reason(410), do: " (gone)"
  defp reason(403), do: " (not allowed)"
  defp reason(429), do: " (too many requests)"
  defp reason(s) when s >= 500, do: " (the site failed)"
  defp reason(_), do: ""

  @doc "A search's results, from DuckDuckGo's page or SearXNG's JSON, as `[%{title, url, snippet}]`."
  def results(body, nil), do: duckduckgo(body)

  def results(body, _) do
    case JSON.decode(body) do
      {:ok, %{"results" => results}} when is_list(results) ->
        for %{"url" => "http" <> _ = url} = r <- results,
            do: %{title: to_string(r["title"]), url: url, snippet: to_string(r["content"])}

      _ ->
        []
    end
  end

  @doc false
  def duckduckgo(html) do
    html
    |> String.split(~r/(?=<a\b[^>]*class="[^"]*result__a\b)/)
    |> tl()
    |> Enum.flat_map(fn part ->
      with [_, attrs, title] <- Regex.run(~r/\A<a\b([^>]*)>(.*?)<\/a>/s, part),
           [_, href] <- Regex.run(~r/href="([^"]*)"/, attrs),
           "http" <> _ = url <- ddg_url(entities(href)) do
        snippet =
          with [_, s] <- Regex.run(~r/class="[^"]*result__snippet[^"]*"[^>]*>(.*?)<\/(?:a|div|td)>/s, part),
               do: s,
               else: (_ -> "")

        [%{title: words(title), url: url, snippet: words(snippet)}]
      else
        _ -> []
      end
    end)
    |> Enum.uniq_by(& &1.url)
  end

  # DuckDuckGo's links go through it, with the real one in uddg. Its ads go elsewhere.
  defp ddg_url(href) do
    case URI.new(href) do
      {:ok, %{host: "duckduckgo.com", path: "/l/", query: q}} when is_binary(q) -> URI.decode_query(q)["uddg"]
      {:ok, %{scheme: s, host: h}} when s in ["http", "https"] and h != "duckduckgo.com" -> href
      _ -> nil
    end
  end

  @doc "Results as the model's told them."
  def listed([]), do: "Nothing found."

  def listed(results) do
    results
    |> Enum.take(10)
    |> Enum.with_index(1)
    |> Enum.map_join("\n\n", fn {r, n} ->
      String.trim(
        "#{n}. #{String.slice(r.title, 0, 200)}\n   #{String.slice(r.url, 0, 500)}\n   #{String.slice(r.snippet, 0, 300)}"
      )
    end)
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

  @doc "Cut to what the model's given."
  def cap(text), do: if(String.length(text) > @most, do: String.slice(text, 0, @most) <> "\n[… the rest was cut]", else: text)
end
