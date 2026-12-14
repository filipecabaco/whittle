defmodule Whittle.MemoryTest do
  # One WHITTLE_HOME at a time, as the memory is kept there.
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, MCP, Memory}

  # Meaning, as a model might have it: each text points along the topics it's about.
  @topics [~w(database sqlite storage stored), ~w(raycast extension widget), ~w(site page docs)]
  @fake {"fake", &__MODULE__.vectors/1}
  @none {"none", &__MODULE__.no_model/1}

  def vectors(items) do
    {:ok,
     for {_kind, text} <- items do
       words = text |> String.downcase() |> String.split(~r/\W+/)
       about = for topic <- @topics, do: if(Enum.any?(topic, &(&1 in words)), do: 1.0, else: 0.0)
       # One about none of them is about something else, as far from each as they are from each other.
       about ++ [if(Enum.sum(about) == 0, do: 1.0, else: 0.0)]
     end}
  end

  def no_model(_), do: {:error, "Memory's meaning search isn't set up."}

  setup do
    home = Whittle.TestEnv.home("memory", models: [])
    Application.put_env(:whittle, :memory_embed, @fake)
    on_exit(fn -> Application.delete_env(:whittle, :memory_embed) end)
    {:ok, home: home}
  end

  defp save!(text, attrs \\ %{}) do
    {:ok, m, _} = Memory.save(Map.put(attrs, "text", text))
    m
  end

  defp ids({:ok, found, _}), do: Enum.map(found, & &1.id)
  defp ids({:ok, found}), do: Enum.map(found, & &1.id)

  test "it's kept where only you can read it, and its schema has a version", %{home: home} do
    File.mkdir_p!(home)
    File.chmod!(home, 0o755)
    save!("first")

    assert Bitwise.band(File.stat!(home).mode, 0o777) == 0o700
    assert Bitwise.band(File.stat!(Memory.file()).mode, 0o777) == 0o600

    {:ok, db} = Exqlite.Sqlite3.open(Memory.file())
    {:ok, st} = Exqlite.Sqlite3.prepare(db, "pragma user_version")
    assert {:row, [1]} = Exqlite.Sqlite3.step(db, st)
    Exqlite.Sqlite3.release(db, st)
    Exqlite.Sqlite3.close(db)
  end

  test "one effort, as search and recent take it, tags a save too" do
    assert %{efforts: ["ops"]} = save!("The deploy runs from CI", %{"effort" => "ops"})
  end

  test "words find it, misspelt or in part, without a model" do
    a = save!("Decision: keep the memory in SQLite, searched with trigrams", %{"kind" => "decision", "efforts" => ["whittle"]}).id
    b = save!("The Raycast extension moved to its own repository", %{"kind" => "progress"}).id

    for query <- ["decison", "trigr", "SQLITE", "memry", "whitle"] do
      assert {:ok, [%{id: ^a, found_by: ["words"]} | _], false} = Memory.search(query, embed: @none), query
    end

    assert {:ok, [%{id: ^b} | _], false} = Memory.search("raycst extenson", embed: @none)
    assert Memory.search("zzqqxx", embed: @none) == {:ok, [], false}
    assert {:error, _} = Memory.search("  ", embed: @none)
  end

  test "words and meaning are merged, and what both find comes first" do
    words = save!("Moved the widgets to a new folder").id
    meaning = save!("Where the data is stored", %{"efforts" => ["whittle"]}).id
    both = save!("The sqlite database is stored in the widgets folder").id

    {:ok, found, true} = Memory.search("sqlite widgets", embed: @fake)
    assert [%{id: ^both, found_by: ["words", "meaning"]} | rest] = found
    assert words in Enum.map(rest, & &1.id) and meaning in Enum.map(rest, & &1.id)
    assert hd(found).score > Enum.at(found, 1).score

    # The filters hold for both.
    assert ids(Memory.search("sqlite widgets", embed: @fake, effort: "whittle")) == [meaning]
  end

  test "what only meaning finds must be alike enough; what words find is kept whatever its meaning" do
    cut = Memory.similar()
    assert cut > 0.3 and cut < 0.8

    # Each text's vector at a chosen cosine from the query's, (1, 0).
    at = fn cos -> [cos, :math.sqrt(1 - cos * cos)] end

    cosines = %{
      "query" => 1.0,
      "near" => cut + 0.02,
      "far" => cut - 0.02,
      "unrelated" => 0.1,
      "query and its words, though far in meaning" => 0.1
    }

    embed = {"angles", fn items -> {:ok, for({_, t} <- items, do: at.(cosines[t]))} end}
    ids = for text <- Map.keys(cosines) -- ["query"], into: %{}, do: {text, save!(text).id}

    {:ok, found, true} = Memory.search("query", embed: embed)
    by = Map.new(found, &{&1.id, &1.found_by})

    assert by[ids["near"]] == ["meaning"]
    refute Map.has_key?(by, ids["far"])
    refute Map.has_key?(by, ids["unrelated"])
    # Found by words, it's kept, and its meaning still counts for it, as it did before the cut-off.
    assert by[ids["query and its words, though far in meaning"]] == ["words", "meaning"]

    # The fake model's topics: one about something else entirely is cut off.
    save!("The raycast extension")
    assert {:ok, [], true} = Memory.search("storage", embed: @fake)
  end

  test "the query is embedded as one, and memories as documents, in the same call" do
    me = self()

    embed =
      {"kinds",
       fn items ->
         send(me, {:embedded, items})
         vectors(items)
       end}

    save!("Docs live on the site")
    save!("The raycast extension")
    assert {:ok, [_ | _], true} = Memory.search("where are the docs", embed: embed)
    assert_received {:embedded, [{"query", "where are the docs"} | memories]}
    assert Enum.sort(memories) == [{"document", "Docs live on the site"}, {"document", "The raycast extension"}]

    # Embedded once, they're only the query after.
    assert {:ok, _, true} = Memory.search("docs", embed: embed)
    assert_received {:embedded, [{"query", "docs"}]}
  end

  test "without its embedding model, it says how to set it up, and memory is searched by words" do
    Application.delete_env(:whittle, :memory_embed)
    assert {name, _} = Memory.embedder()
    assert name == Memory.model() and name =~ "Qwen3-Embedding"
    save!("Kept without a model")
    assert {:ok, [_], false} = Memory.search("kept")
    assert {:error, "Memory's meaning search isn't set up. Run: whittle setup memory"} = Memory.fill()
  end

  test "vectors are made later, once there's a model, and again when the text changes" do
    m = save!("Docs live on the site")
    refute m.embedded
    assert {:ok, [%{embedded: false}], false} = Memory.search("site", embed: @none)

    assert {:ok, [%{embedded: true}], true} = Memory.search("page", embed: @fake)
    assert Memory.fill(64, @fake) == {:ok, 0}

    {:ok, changed, 0} = Memory.save(%{"id" => m.id, "text" => "Docs live on the site, built from site/"})
    refute changed.embedded
    assert Memory.fill(64, @fake) == {:ok, 1}

    # Another model's vectors aren't compared with this one's.
    assert Memory.fill(64, {"other", &vectors/1}) == {:ok, 1}
    assert {:error, _} = Memory.fill(64, @none)
  end

  test "keys and tokens are never kept" do
    {:ok, m, hidden} =
      Memory.save(%{
        "text" =>
          "Deploy with ghp_abcdefghijklmnopqrstuvwxyz0123 and api_key=hunter2hunter2, Bearer abc.def.ghijklmnop\n-----BEGIN RSA PRIVATE KEY-----\nMIIabc\n-----END RSA PRIVATE KEY-----",
        "source" => "agent sk-abcdefghijklmnopqrstuvwx"
      })

    assert hidden == 4
    refute m.text =~ "ghp_" or m.text =~ "hunter2" or m.text =~ "MIIabc" or m.text =~ "ghijklmnop"
    assert m.text =~ "[SECRET 1]" and m.text =~ "[KEY 1]"
    refute m.source =~ "sk-"

    assert {:ok, [], _} = Memory.search("hunter2", embed: @none)
    assert {:error, _} = Memory.save(%{"text" => "x", "efforts" => ["ghp_abcdefghijklmnopqrstuvwxyz0123"]})
  end

  test "what isn't right is refused" do
    assert {:error, "That's too long" <> _} = Memory.save(%{"text" => String.duplicate("a", Memory.most() + 1)})
    assert {:error, _} = Memory.save(%{"text" => ""})
    assert {:error, _} = Memory.save(%{"text" => "x", "kind" => "rumour"})
    assert {:error, _} = Memory.save(%{"text" => "x", "efforts" => ["has space"]})
    assert {:error, _} = Memory.save(%{"text" => "x", "efforts" => Enum.map(1..9, &"e#{&1}")})
    assert {:error, "There's no memory 99" <> _} = Memory.save(%{"text" => "x", "link" => 99})
    assert {:error, _} = Memory.save(%{"text" => "x", "id" => 99})
    assert {:error, _} = Memory.recent(kind: "rumour")
  end

  test "recent is per effort, newest first, and forget drops one and the links to it" do
    a = save!("Started the memory layer", %{"kind" => "progress", "efforts" => "whittle, yaah"})
    b = save!("Tests pass", %{"kind" => "progress", "efforts" => ["whittle"], "link" => a.id})
    c = save!("Unrelated", %{"efforts" => ["other"]})

    assert b.link == a.id and a.efforts == ["whittle", "yaah"]
    assert ids(Memory.recent(effort: "whittle")) == [b.id, a.id]
    assert ids(Memory.recent(effort: "yaah")) == [a.id]
    assert ids(Memory.recent()) == [c.id, b.id, a.id]
    assert ids(Memory.recent(limit: 1)) == [c.id]

    assert Memory.forget(a.id) == :ok
    assert {:error, _} = Memory.forget(a.id)
    assert {:error, _} = Memory.forget("nope")
    assert {:ok, [%{link: nil}]} = Memory.recent(effort: "whittle")
    assert {:ok, [], _} = Memory.search("Started", embed: @none)
  end

  describe "over MCP" do
    defp mcp(method, params) do
      %{jsonrpc: "2.0", id: 1, method: method, params: params}
      |> JSON.encode!()
      |> MCP.handle(fn _ -> flunk("No model is asked.") end)
    end

    defp call(name, arguments), do: mcp("tools/call", %{name: name, arguments: arguments}).result

    test "the instructions say when to use it, as the skill does" do
      said = mcp("initialize", %{protocolVersion: "2025-06-18"}).result.instructions
      assert said =~ Memory.guidance()

      skill = File.read!(Path.join(Whittle.Models.priv(), "skills/whittle-memory/SKILL.md"))
      for rule <- Memory.rules(), do: assert(skill =~ rule)

      for words <- [
            "search it first",
            "decisions with their reasons",
            "progress when you stop",
            "Never save secrets",
            "Tag each",
            "forget it"
          ],
          do: assert(said =~ words)
    end

    test "the tools are listed, and those that only look say so" do
      tools = Map.new(mcp("tools/list", %{}).result.tools, &{&1.name, &1})

      for name <- ~w(memory_search memory_recent), do: assert(tools[name].annotations.readOnlyHint)
      for name <- ~w(memory_save memory_forget), do: refute(tools[name].annotations.readOnlyHint)
      assert tools["memory_save"].inputSchema.required == ["text"]
    end

    test "an agent saves, finds and forgets, and what it saved says who it was" do
      mcp("initialize", %{protocolVersion: "2025-06-18", clientInfo: %{name: "opencode"}})

      saved = call("memory_save", %{text: "Chose exqlite with token=abcdefgh1234", kind: "decision", efforts: ["whittle"]})
      assert %{isError: false, structuredContent: %{memory: %{id: id, source: "opencode"}, hidden: 1}} = saved
      assert hd(saved.content).text =~ "1 key was hidden"

      found = call("memory_search", %{query: "exqlit", effort: "whittle"})
      assert %{isError: false, structuredContent: %{meaning: true, memories: [%{id: ^id}]}} = found
      assert hd(found.content).text =~ "#{id}. decision [whittle]" and hd(found.content).text =~ "by opencode"

      assert %{structuredContent: %{memories: [%{id: ^id}]}} = call("memory_recent", %{effort: "whittle"})
      assert %{isError: false} = call("memory_forget", %{id: id})
      assert %{isError: true} = call("memory_forget", %{id: id})
      assert %{isError: true} = call("memory_save", %{})
      assert %{isError: true} = call("memory_search", %{})
      assert hd(call("memory_recent", %{}).content).text == "Nothing found."
    end

    test "without the embedding model, it says only words were searched" do
      Application.put_env(:whittle, :memory_embed, @none)
      call("memory_save", %{text: "Kept without a model"})

      assert %{structuredContent: %{meaning: false, memories: [_]}, content: [%{text: "Searched by words only" <> _}]} =
               call("memory_search", %{query: "kept"})
    end
  end

  test "the command lists, searches and forgets" do
    m = save!("The site is figure-free", %{"kind" => "fact", "efforts" => ["whittle"]})

    assert {:ok, listed} = CLI.command(["memory"])
    assert listed =~ "#{m.id}. fact [whittle]"
    assert {:ok, ^listed} = CLI.command(["memory", "recent", "whittle"])
    assert CLI.command(["memory", "recent", "other"]) == {:ok, "Nothing found."}
    assert {:ok, found} = CLI.command(["memory", "search", "figur", "free"])
    assert found =~ "figure-free"
    assert {:error, _} = CLI.command(["memory", "search"])
    assert CLI.command(["memory", "forget", "#{m.id}"]) == {:ok, "Forgotten."}
    assert {:error, _} = CLI.command(["memory", "nope"])
    assert capture_io(fn -> CLI.main(["help", "all"]) end) =~ "whittle memory search WORDS"
  end
end
