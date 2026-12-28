defmodule Whittle.MCPWebTest do
  # It changes WHITTLE_HOME, and the network Whittle sees.
  use ExUnit.Case, async: false
  alias Whittle.{ACP.Web, CLI, MCP}

  setup do
    Whittle.TestEnv.home("mcp web", models: ~w(timezone))
    :ok
  end

  defp send_to(method, params) do
    %{jsonrpc: "2.0", id: 1, method: method, params: params} |> JSON.encode!() |> MCP.handle()
  end

  defp tools, do: Enum.map(send_to("tools/list", %{}).result.tools, & &1.name)

  @online [
    {~c"lo0", [flags: [:up, :loopback, :running], addr: {127, 0, 0, 1}]},
    {~c"en0", [flags: [:up, :running], addr: {192, 168, 1, 20}]}
  ]

  defp on_network(ifs) do
    Application.put_env(:whittle, :ifaddrs, fn -> {:ok, ifs} end)
    on_exit(fn -> Application.delete_env(:whittle, :ifaddrs) end)
  end

  test "web_fetch and web_search are always offered, and checked before anything goes out" do
    on_network(@online)
    assert "web_fetch" in tools() and "web_search" in tools()
    assert MCP.instructions("whittle_") =~ "whittle_web_search" and MCP.instructions("whittle_") =~ "whittle_web_fetch"
    # Once switches, they now only say so.
    assert {:ok, "Agents using whittle mcp can always" <> _} = CLI.command(["mcp", "web", "on"])
    assert {:error, _} = CLI.command(["mcp", "maybe"])

    # Names aren't looked up in tests, so it can't be found, and nothing goes online.
    r = send_to("tools/call", %{name: "web_fetch", arguments: %{url: "https://example.com/"}}).result
    assert r.isError and hd(r.content).text =~ "can't be found"

    for url <- ["http://example.com/", "https://127.0.0.1/", "https://localhost/", "https://10.0.0.1/", "file:///etc/hosts"] do
      r = send_to("tools/call", %{name: "web_fetch", arguments: %{url: url}}).result
      assert r.isError, url
    end

    r = send_to("tools/call", %{name: "web_search", arguments: %{}}).result
    assert r.isError and hd(r.content).text =~ "query"
  end

  test "with no network, a fetch or a search fails at once" do
    # Only loopback, and a link-local address a cable with nothing at the other end gets.
    on_network([
      {~c"lo0", [flags: [:up, :loopback, :running], addr: {127, 0, 0, 1}, addr: {0, 0, 0, 0, 0, 0, 0, 1}]},
      {~c"en0", [flags: [:up, :running], addr: {169, 254, 3, 4}, addr: {0xFE80, 0, 0, 0, 1, 2, 3, 4}]},
      {~c"en1", [flags: [:up], addr: {192, 168, 1, 20}]}
    ])

    refute Web.online?()

    for {name, args} <- [{"web_fetch", %{url: "https://example.com/"}}, {"web_search", %{query: "voice models"}}] do
      r = send_to("tools/call", %{name: name, arguments: args}).result
      assert r.isError and hd(r.content).text =~ "isn't online", name
    end

    assert Web.online?(fn -> {:ok, @online} end)
    assert Web.online?(fn -> {:ok, [{~c"en0", [flags: [:up, :running], addr: {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}]}]} end)
    # When it can't tell, it tries.
    assert Web.online?(fn -> {:error, :enotsup} end)
  end

  test "a search is run here, Parallel pinned to the address checked, and its results listed" do
    Web.resume_searches()

    long = String.duplicate("a", 700)

    found =
      answered([
        %{url: "https://example.com/tts", title: "Small TTS\n models", excerpts: ["Kokoro runs\n\non a laptop.", "It's small."]},
        %{url: "http://example.com/long", title: nil, excerpts: [long]},
        %{url: "javascript:alert(1)", title: "No", excerpts: []}
      ])

    url = "https://search.parallel.ai/mcp"
    run = curl(%{url => {found <> "\n[whittle] 200 application/json ", 0}})
    ips = resolve(%{"search.parallel.ai" => [{52, 1, 2, 3}]})

    assert {:ok, said} = Web.search("  voice\n models ", run: run, resolve: ips)
    assert said =~ "1. Small TTS models\n   https://example.com/tts\n   Kokoro runs on a laptop. … It's small.\n\n2."
    # What's left out is said.
    assert said =~ "aaa… [400 more characters]"
    refute said =~ "javascript"
    # As web_fetch takes them.
    assert said =~ "https://example.com/long"
    assert_received {:fetched, ^url, args}
    pairs = Enum.chunk_every(args, 2, 1)
    assert ["--resolve", "search.parallel.ai:443:52.1.2.3"] in pairs
    assert ["--data-raw", body] = Enum.find(pairs, &(hd(&1) == "--data-raw"))
    # The query is all it's told.
    assert %{"name" => "web_search", "arguments" => %{"objective" => "voice models", "search_queries" => ["voice models"]} = told} =
             JSON.decode!(body)["params"]

    assert map_size(told) == 2

    assert {:error, _} = Web.search("   ", run: run, resolve: ips)
    assert {:error, why} = Web.search("voice models", run: curl(%{url => {"curl: (6)", 6}}), resolve: ips)
    assert why =~ "exit code 6"
  end

  test "what Parallel can answer: a stream, nothing found, its limit, an error, and nonsense" do
    on_exit(&Web.resume_searches/0)
    said = &Web.searched(0, &1 <> "\n[whittle] #{&2} application/json ", nil)

    stream = "event: message\ndata: " <> answered([%{url: "https://a.example/", title: "A", excerpts: ["x"]}]) <> "\n\n"
    assert {"completed", "1. A\n   https://a.example/\n   x"} = said.(stream, 200)
    assert {"completed", "Nothing found."} = said.(answered([]), 200)

    limit = ~s({"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"You've hit the free-tier rate limit for Parallel MCP."}})
    refused = JSON.encode!(%{result: %{isError: true, content: [%{type: "text", text: "Rate limit reached"}]}})

    for {body, status} <- [{limit, 200}, {refused, 200}, {"slow down", 429}] do
      assert {"failed", "Web search is unavailable right now" <> _} = said.(body, status)
      assert {:error, "Web search is unavailable right now" <> _} = Web.plan("web_search", %{"query" => "x"})
      Web.resume_searches()
    end

    for {body, status, why} <- [
          {~s({"error":{"message":"Unknown tool"}}), 200, "Unknown tool"},
          {"<html>", 200, "can't be read"},
          {"", 503, "said 503"}
        ] do
      assert {"failed", text} = said.(body, status)
      assert text =~ why
      # Only the limit turns searches off.
      assert {:ok, _} = Web.plan("web_search", %{"query" => "x"})
    end

    searx = %{"searxng" => "https://s.example"}
    assert {"failed", text} = Web.searched(0, "<html>\n[whittle] 200 text/html ", searx)
    assert text =~ "SearXNG"
  end

  defp answered(results),
    do:
      JSON.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        result: %{content: [%{type: "text", text: JSON.encode!(%{results: results})}], isError: false}
      })

  @html ~s{<html><head><title>Elixir &amp; you</title><script>x()</script></head><body><h1>Intro</h1><p>Elixir runs on the BEAM.</p><h2>Install</h2><p>Install Elixir with mise or Homebrew.</p><p>Unrelated footer.</p></body></html>}

  defp curl(pages) do
    me = self()

    fn "/usr/bin/curl", args ->
      url = List.last(args)
      send(me, {:fetched, url, args})
      Map.fetch!(pages, url)
    end
  end

  defp resolve(ips), do: fn host -> Map.get(ips, host, []) end

  test "a page is fetched here, pinned to the address checked, as readable text with its title" do
    run = curl(%{"https://example.com/a" => {@html <> "\n[whittle] 200 text/html; charset=utf-8 ", 0}})

    assert {:ok, page} = Web.get("https://example.com/a", run: run, resolve: resolve(%{"example.com" => [{93, 184, 216, 34}]}))
    assert page.url == "https://example.com/a"
    assert page.title == "Elixir & you"
    assert page.text =~ "## Install\n\nInstall Elixir with mise or Homebrew."
    refute page.text =~ "x()"
    assert_received {:fetched, _, args}
    assert ["--resolve", "example.com:443:93.184.216.34"] in Enum.chunk_every(args, 2, 1)
    refute "--location" in args
  end

  test "redirects are followed hop by hop within the same site, each checked again, and not to another" do
    ips =
      resolve(%{"example.com" => [{93, 184, 216, 34}], "www.example.com" => [{10, 0, 0, 1}], "other.example" => [{93, 1, 1, 1}]})

    run =
      curl(%{
        "https://example.com/a" => {"\n[whittle] 301 text/html https://example.com/b", 0},
        "https://example.com/b" => {"hi\n[whittle] 200 text/plain ", 0},
        "https://example.com/rebind" => {"\n[whittle] 302 text/html https://www.example.com/x", 0},
        "https://example.com/away" => {"\n[whittle] 302 text/html https://other.example/", 0},
        "https://example.com/gone" => {"nope\n[whittle] 404 text/plain ", 0},
        "https://example.com/slow" => {"curl: (28) timed out", 28}
      })

    assert {:ok, %{url: "https://example.com/b", text: "hi"}} = Web.get("https://example.com/a", run: run, resolve: ips)
    # The same site, but now at a private address.
    assert {:error, why} = Web.get("https://example.com/rebind", run: run, resolve: ips)
    assert why =~ "off limits"
    assert {:ok, %{text: text}} = Web.get("https://example.com/away", run: run, resolve: ips)
    assert text =~ "moves to https://other.example/. Fetch that"
    refute_received {:fetched, "https://other.example/", _}

    assert {:error, "https://example.com/gone said 404 (not found)." <> _} =
             Web.get("https://example.com/gone", run: run, resolve: ips)

    assert {:error, "curl stopped, with exit code 28" <> _} = Web.get("https://example.com/slow", run: run, resolve: ips)
  end

  test "with a question, only the parts of the page about it come back, with their headings" do
    text = Web.text(@html, "https://e.example/")
    part = Web.relevant(text, "how do I install it?")
    assert part == "## Install\n\nInstall Elixir with mise or Homebrew."

    assert Web.relevant(text, "zebra migration") =~ ~r/\ANothing on the page plainly matches/
    big = String.duplicate("install words here and there\n\n", 2000)
    assert String.length(Web.relevant(big, "install")) < 6100

    # The large model's web_fetch takes a question too.
    out = @html <> "\n[whittle] 200 text/html "

    assert {"completed", "## Install\n\nInstall Elixir with mise or Homebrew."} =
             Web.fetched(0, out, "https://e.example/", 0, "install")

    assert {"completed", "# Elixir & you" <> _} = Web.fetched(0, out, "https://e.example/", 0)
  end
end
