defmodule Whittle.LargeTest do
  @moduledoc "whittle large add NAME: recipes, where they come from, and installing one. Nothing goes online."
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Collection, Engine, Index, Large, Teacher}
  alias Whittle.Large.{LlamaCpp, Recipe, Splash}

  @glimmer Path.expand("../fixtures/large/glimmer.json", __DIR__)
  @gb 1024 * 1024 * 1024
  @roomy %{memory: 64 * @gb, free: 500 * @gb, arm: true}

  setup do
    home = Whittle.TestEnv.home("large")
    {:ok, home: home, glimmer: JSON.decode!(File.read!(@glimmer))}
  end

  # A recipe with small files, and what each file is.
  defp tiny(changes \\ %{}) do
    model = "the weights"
    draft = "the drafter"

    r =
      %{
        "name" => "tiny-big",
        "title" => "Tiny Big",
        "for" => "Tests.",
        "runtime" => "llama.cpp",
        "memory_gb" => 8,
        "repo" => "someone/tiny-GGUF",
        "revision" => String.duplicate("a", 40),
        "model" => %{"file" => "tiny.gguf", "size" => byte_size(model), "sha256" => Index.sha256(model)},
        "draft" => %{"file" => "draft.gguf", "size" => byte_size(draft), "sha256" => Index.sha256(draft)},
        "context" => 4096,
        "speculative" => %{"type" => "draft-dflash", "max" => 7},
        "sampling" => %{"temperature" => 1.0, "top_p" => 0.95, "top_k" => 64}
      }
      |> Map.merge(changes)

    {r, %{"tiny.gguf" => model, "draft.gguf" => draft}}
  end

  # The same for splash, whose draft is a folder of files from another repository.
  defp tiny_splash(changes \\ %{}) do
    {r, files} = tiny()
    config = ~s({"model_type": "draft"})
    weights = "the draft's weights"
    file = fn name, text -> %{"file" => name, "size" => byte_size(text), "sha256" => Index.sha256(text)} end

    r =
      r
      |> Map.drop(~w(speculative))
      |> Map.merge(%{
        "runtime" => "splash",
        "draft" => %{
          "repo" => "someone/tiny-assistant",
          "revision" => String.duplicate("b", 40),
          "files" => [file.("config.json", config), file.("model.safetensors", weights)]
        }
      })
      |> Map.merge(changes)

    {r, %{"tiny.gguf" => files["tiny.gguf"], "config.json" => config, "model.safetensors" => weights}}
  end

  # A model in two files, in a folder of its repository.
  defp split do
    file = fn name, text -> %{"file" => name, "size" => byte_size(text), "sha256" => Index.sha256(text)} end

    tiny_splash(%{
      "folder" => "Q4",
      "model" => file.("m-00001-of-00002.gguf", "one"),
      "parts" => [file.("m-00002-of-00002.gguf", "two")]
    })
    |> elem(0)
  end

  test "a model in several files has its parts beside it, from the folder they're in" do
    r = split()
    assert {:ok, ^r} = Recipe.check(r)
    at = "https://huggingface.co/someone/tiny-GGUF/resolve/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/Q4/"

    assert [%{"file" => "m-00001-of-00002.gguf", "url" => one}, %{"file" => "m-00002-of-00002.gguf", "url" => two} | draft] =
             Recipe.files(r)

    assert one == at <> "m-00001-of-00002.gguf" and two == at <> "m-00002-of-00002.gguf"
    assert ["draft/config.json", "draft/model.safetensors"] = Enum.map(draft, & &1["file"])

    [part] = r["parts"]

    for {wrong, why} <- [
          {%{r | "parts" => []}, "aren't a list of files"},
          {%{r | "parts" => [%{part | "file" => "n-00002-of-00002.gguf"}]}, "aren't the rest of its model"},
          {%{r | "parts" => [part, part]}, "aren't the rest of its model"},
          {%{r | "parts" => [%{part | "sha256" => "x"}]}, "has a part that"},
          {%{r | "folder" => "../up"}, "folder"}
        ] do
      assert {:error, said} = Recipe.check(wrong)
      assert said =~ why
    end
  end

  # As if splash were downloaded already.
  defp splash_installed do
    for f <- [Splash.python(Splash.dir()), Splash.launcher(Splash.dir())] do
      File.mkdir_p!(Path.dirname(f))
      File.write!(f, "")
    end
  end

  # An index with these recipes, and no models.
  defp listing(recipes) do
    text = Index.format(%{"format" => 1, "models" => [], "large" => recipes})
    fn url -> if url == Index.url(), do: {:ok, text}, else: {:error, "Tests don't go online: #{url}"} end
  end

  # Writes what each file is, and tells the test what it was asked for.
  defp fetcher(files, wrong \\ []) do
    test = self()

    fn url, path ->
      send(test, {:fetched, url})
      name = Path.basename(url)
      File.write!(path, if(name in wrong, do: String.duplicate("x", byte_size(files[name])), else: files[name]))
      :ok
    end
  end

  # As if llama.cpp were downloaded already, so the tests don't need its tarball.
  defp llama_installed do
    File.mkdir_p!(LlamaCpp.dir())
    File.write!(LlamaCpp.server(), "#!/bin/sh\n")
  end

  defp install(r, opts), do: capture_io(:stderr, fn -> send(self(), {:result, Large.install(r["name"], opts)}) end) && result()

  defp result do
    receive do
      {:result, r} -> r
    end
  end

  describe "a recipe" do
    test "glimmer's is right", %{glimmer: g} do
      assert {:ok, ^g} = Recipe.check(g)
      assert {:ok, _} = Recipe.parse(File.read!(@glimmer))
      assert Recipe.bytes(g) == 15_686_273_440 + 1_883_980_192
      assert Recipe.size(Recipe.bytes(g)) == "16.4 GiB"

      assert Recipe.url(g, g["model"]) ==
               "https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF/resolve/916bf4e6737f6e99751310a7d4c569f21da516aa/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
    end

    test "with anything wrong, or anything more, is refused", %{glimmer: g} do
      file = fn changes -> Map.put(g, "model", Map.merge(g["model"], changes)) end

      bad = [
        {Map.put(g, "args", ["--rpc", "x"]), "has args, which a recipe doesn't"},
        {Map.delete(g, "revision"), "needs revision"},
        {Map.put(g, "name", "Glimmer!"), "short name"},
        {Map.put(g, "name", String.duplicate("a", 33)), "short name"},
        {Map.put(g, "title", ""), "title"},
        {Map.put(g, "for", "line\nbreak"), "what it's for"},
        {Map.put(g, "runtime", "vllm"), "runs on \"vllm\""},
        {Map.put(g, "min_build", "b13468"), "min_build"},
        {Map.put(g, "memory_gb", 0), "memory_gb"},
        {Map.put(g, "memory_gb", 32.5), "memory_gb"},
        {Map.put(g, "repo", "meta-models"), "owner/name"},
        {Map.put(g, "repo", "meta-models/../x"), "owner/name"},
        {Map.put(g, "repo", "https://evil.example/x"), "owner/name"},
        {Map.put(g, "revision", "main"), "40 hex"},
        {Map.put(g, "revision", String.duplicate("A", 40)), "40 hex"},
        {file.(%{"file" => "../x.gguf"}), "plain file name"},
        {file.(%{"file" => "sub/x.gguf"}), "plain file name"},
        {file.(%{"file" => "x..gguf"}), "plain file name"},
        {file.(%{"file" => "llama-server"}), "plain file name"},
        {file.(%{"size" => -1}), "size"},
        {file.(%{"size" => "15 GB"}), "size"},
        {file.(%{"sha256" => "abc"}), "sha256"},
        {file.(%{"url" => "https://evil.example"}), "only file, size and sha256"},
        {Map.put(g, "draft", "x.gguf"), "draft that"},
        {Map.put(g, "draft", g["model"]), "same file"},
        {Map.put(g, "context", 100), "context"},
        {Map.put(g, "speculative", %{"type" => "eagle", "max" => 7}), "speculative type"},
        {Map.put(g, "speculative", %{"type" => "draft-dflash", "max" => 99}), "speculative max"},
        {Map.put(g, "speculative", %{"type" => "draft-dflash", "max" => 7, "extra" => "--x"}), "only type and max"},
        {Map.delete(g, "draft"), "drafts with no draft"},
        {put_in(g, ["sampling", "temperature"], 5), "temperature"},
        {put_in(g, ["sampling", "top_p"], 0), "top_p"},
        {put_in(g, ["sampling", "top_k"], 1.5), "top_k"},
        {put_in(g, ["sampling", "min_p"], 0.1), "min_p in sampling"},
        {Map.put(g, "license", "Apache 2.0 or whatever"), "license"}
      ]

      for {r, said} <- bad do
        assert {:error, why} = Recipe.check(r), "#{said} was let through"
        assert why =~ said
      end

      assert {:error, _} = Recipe.parse("[]")
      assert {:error, _} = Recipe.check("glimmer")
      # The optional parts can go.
      assert {:ok, _} = g |> Map.drop(~w(draft speculative sampling context min_build license)) |> Recipe.check()
    end

    test "for splash has its draft as a folder from its own repository, and no llama.cpp flags" do
      {r, _} = tiny_splash()
      assert {:ok, ^r} = Recipe.check(r)

      assert Enum.map(Recipe.files(r), &{&1["file"], &1["url"]}) == [
               {"tiny.gguf", "https://huggingface.co/someone/tiny-GGUF/resolve/#{String.duplicate("a", 40)}/tiny.gguf"},
               {"draft/config.json",
                "https://huggingface.co/someone/tiny-assistant/resolve/#{String.duplicate("b", 40)}/config.json"},
               {"draft/model.safetensors",
                "https://huggingface.co/someone/tiny-assistant/resolve/#{String.duplicate("b", 40)}/model.safetensors"}
             ]

      draft = fn changes -> Map.put(r, "draft", Map.merge(r["draft"], changes)) end
      [config, weights] = r["draft"]["files"]

      bad = [
        {Map.put(r, "speculative", %{"type" => "draft-dflash", "max" => 7}), "speculative, which is for llama.cpp"},
        {Map.put(r, "min_build", 13468), "min_build, which is for llama.cpp"},
        {Map.put(r, "draft", r["model"]), "only repo, revision and files"},
        {draft.(%{"repo" => "../x"}), "owner/name"},
        {draft.(%{"revision" => "main"}), "40 hex"},
        {draft.(%{"files" => []}), "from 1 to 32"},
        {draft.(%{"files" => [%{config | "file" => "../config.json"}]}), "plain file name"},
        {draft.(%{"files" => [%{config | "file" => "sub/config.json"}]}), "plain file name"},
        {draft.(%{"files" => [%{config | "file" => "run.sh"}]}), "plain file name"},
        {draft.(%{"files" => [%{weights | "sha256" => "abc"}]}), "sha256"},
        {draft.(%{"files" => [Map.put(weights, "url", "https://evil.example")]}), "only file, size and sha256"},
        {draft.(%{"files" => [config, config]}), "same file twice"},
        {draft.(%{"extra" => "x"}), "only repo, revision and files"}
      ]

      for {r, said} <- bad do
        assert {:error, why} = Recipe.check(r), "#{said} was let through"
        assert why =~ said
      end

      assert {:ok, _} = r |> Map.delete("draft") |> Recipe.check()
    end
  end

  describe "the index" do
    test "has the recipes under large, and a list without them has none", %{glimmer: g} do
      assert {:ok, [^g]} = Large.recipes()
      assert {:ok, []} = Index.large(listing([]))

      plain = Index.format(%{"format" => 1, "models" => []})
      assert {:ok, []} = Index.large(fn _ -> {:ok, plain} end)
      assert Index.recipes("not json") == []
    end

    test "a recipe that isn't right is left out, and the rest are read as ever", %{glimmer: g} do
      text = Index.format(%{"format" => 1, "models" => [], "large" => [Map.put(g, "revision", "main"), g, %{"name" => "x"}]})
      assert Index.recipes(text) == [g]
      # A Whittle from before recipes reads the same list.
      assert {:ok, []} = Index.parse(text)
    end
  end

  describe "the engine" do
    test "starts llama-server from a recipe's files, with its flags", %{home: home} do
      files = for f <- ~w(m.gguf d.gguf llama-server), into: %{}, do: {f, Path.join(home, f)}
      for {_, p} <- files, do: File.write!(p, "")

      {:ok, e} =
        Engine.build("llama.cpp",
          model: "meta-models/Muse-Glimmer-1.5-30B-GGUF",
          file: files["m.gguf"],
          draft: files["d.gguf"],
          context: 65536,
          speculative: %{"type" => "draft-dflash", "max" => 7},
          sampling: %{"temperature" => 1.0, "top_p" => 0.95, "top_k" => 64},
          runtime: files["llama-server"],
          port: 8095
        )

      assert Engine.start(e) == [
               files["llama-server"],
               "-m",
               files["m.gguf"],
               "--model-draft",
               files["d.gguf"],
               "-ngld",
               "999",
               "--spec-type",
               "draft-dflash",
               "--spec-draft-n-max",
               "7",
               "-ngl",
               "999",
               "-fa",
               "on",
               "--fit-target",
               "#{div(Engine.memory(), 6 * 1024 * 1024)}",
               "--fit-ctx",
               "65536",
               "--temp",
               "1.0",
               "--top-p",
               "0.95",
               "--top-k",
               "64",
               "--host",
               "127.0.0.1",
               "--port",
               "8095",
               "--offline",
               "--jinja"
             ]

      # Its key is in its environment, as ever, never on its command line.
      assert [{~c"LLAMA_API_KEY", _}] = Engine.env(e)
      refute Enum.any?(Engine.start(e), &(&1 =~ Engine.key()))

      assert Engine.describe(e) ==
               "llama.cpp with meta-models/Muse-Glimmer-1.5-30B-GGUF (m.gguf, drafted by d.gguf), at http://127.0.0.1:8095/v1"

      # Without them, it's as it was.
      {:ok, old} = Engine.build("llama.cpp", model: "org/m-GGUF:Q8_0", port: 8095)
      assert hd(Engine.start(old)) == "llama-server"
      assert "-hf" in Engine.start(old)
    end

    test "checks what it's given", %{home: home} do
      server = Path.join(home, "llama-server")
      model = Path.join(home, "m.gguf")
      File.write!(server, "")
      File.write!(model, "")
      base = [model: "a/b", file: model, runtime: server, port: 8095]

      assert {:error, "There's no file at " <> _} = Engine.build("llama.cpp", Keyword.put(base, :file, "/nowhere.gguf"))
      assert {:error, "There's no file at relative" <> _} = Engine.build("llama.cpp", Keyword.put(base, :draft, "relative.gguf"))
      assert {:error, "A model from its files needs" <> _} = Engine.build("llama.cpp", Keyword.delete(base, :runtime))
      assert {:error, "Only llama.cpp and splash" <> _} = Engine.build("mlx", base)
      assert {:error, "There's no folder at " <> _} = Engine.build("splash", base)
      assert {:error, "It has a context" <> _} = Engine.build("llama.cpp", Keyword.put(base, :context, 1))

      assert {:error, "It has a temperature" <> _} =
               Engine.build("llama.cpp", Keyword.put(base, :sampling, %{"temperature" => 9}))

      assert {:error, "It drafts with no draft" <> _} =
               Engine.build("llama.cpp", Keyword.put(base, :speculative, %{"type" => "draft-dflash", "max" => 3}))

      assert {:ok, _} = Engine.build("llama.cpp", base)
    end

    test "starts Whittle's splash from a recipe's files, with its flags", %{home: home} do
      model = Path.join(home, "m.gguf")
      draft = Path.join(home, "draft")
      dir = Path.join(home, "splash/1.9.3")
      File.write!(model, "")
      File.mkdir_p!(draft)
      base = [model: "meta-models/Muse-Glimmer-1.5-30B-GGUF", file: model, runtime: dir, port: 8095]

      # Its splash must be there, with its launcher, and its draft a folder.
      assert {:error, "There's no folder at " <> _} = Engine.build("splash", base)
      File.mkdir_p!(Path.join(dir, "install"))
      assert {:error, "There's no splash in " <> _} = Engine.build("splash", base)
      File.write!(Splash.launcher(dir), "")
      assert {:error, "There's no folder at " <> _} = Engine.build("splash", Keyword.put(base, :draft, model))

      assert {:error, "Splash drafts on its own" <> _} =
               Engine.build("splash", base ++ [draft: draft, speculative: %{"type" => "draft-dflash", "max" => 7}])

      {:ok, e} =
        Engine.build(
          "splash",
          base ++ [draft: draft, context: 65536, sampling: %{"temperature" => 1.0, "top_p" => 0.95, "top_k" => 64}]
        )

      assert Engine.start(e) == [
               Path.join(dir, "python/bin/python3"),
               "-s",
               "-u",
               Path.join(dir, "install/launcher.py"),
               "serve",
               "--model",
               "meta-models/Muse-Glimmer-1.5-30B-GGUF",
               "--model-dir",
               model,
               "--draft-model",
               draft,
               "--language-only",
               "--persistent-cache",
               "--sampling-default",
               "temperature=1.0",
               "--sampling-default",
               "top_p=0.95",
               "--sampling-default",
               "top_k=64",
               "--host",
               "127.0.0.1",
               "--port",
               "8095",
               "--offline",
               "--no-webui"
             ]

      assert [{~c"SPLASH_API_KEY", _}, {~c"PYTHONDONTWRITEBYTECODE", ~c"1"}] = Engine.env(e)
      refute Enum.any?(Engine.start(e), &(&1 =~ Engine.key()))

      assert Engine.describe(e) ==
               "splash with meta-models/Muse-Glimmer-1.5-30B-GGUF (m.gguf, drafted by its draft), at http://127.0.0.1:8095/v1"

      # What it has read is kept on disk only while that's on, and only by a splash that encrypts it.
      assert {:ok, "A large model on splash started from now on forgets" <> _} = CLI.command(["engine", "cache", "off"])
      refute "--persistent-cache" in Engine.start(e)
      assert {:ok, _} = CLI.command(["engine", "cache", "on"])
      assert "--persistent-cache" in Engine.start(e)
      refute "--persistent-cache" in Engine.start(%{e | "runtime" => "/x/splash/1.9.0"})
      assert Splash.encrypts?("/x/splash/1.10.0") and not Splash.encrypts?("/opt/splash")

      # Without them, it's the splash on the PATH, as it was.
      {:ok, old} = Engine.build("splash", model: "org/m-GGUF:Q4_K_M", port: 8095)
      assert ["splash", "serve", "--model", "org/m-GGUF:Q4_K_M" | _] = Engine.start(old)
      assert [{~c"SPLASH_API_KEY", _}] = Engine.env(old)
    end
  end

  describe "clearing what splash has read" do
    setup %{home: home} do
      was = Application.get_env(:whittle, :home)
      Application.put_env(:whittle, :home, home)
      on_exit(fn -> Application.put_env(:whittle, :home, was) end)
      file = Path.join(Splash.cache(), "abc/kv.slots")
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, String.duplicate("x", 3_000_000))
      {:ok, slots: file}
    end

    test "asks first, saying how much and what's lost, and deletes only that", %{home: home, slots: file} do
      assert String.starts_with?(file, home)
      beside = Path.join(Path.dirname(Splash.cache()), "other")
      File.write!(beside, "")
      idle = fn -> false end

      assert Engine.said() =~ ~r/It takes 3 MB now \(whittle engine cache clear/

      no = fn question ->
        assert question =~ "3 MB" and question =~ Splash.cache() and question =~ "No chat or model is deleted"
        false
      end

      assert {:error, "Nothing was deleted."} = Splash.clear(running: idle, ask: no)
      assert {:error, why} = Splash.clear(running: idle)
      assert why =~ "whittle engine cache clear --yes"
      assert File.exists?(file)

      assert {:ok, "Deleted 3 MB" <> _} = Splash.clear(running: idle, ask: fn _ -> true end)
      refute File.exists?(file)
      assert File.exists?(beside)
      assert {:ok, "Splash has nothing kept" <> _} = Splash.clear(running: idle, yes: true)
      refute Engine.said() =~ "It takes"
    end

    test "never while splash runs, even if it starts while asking", %{slots: file} do
      assert {:error, "A large model is running" <> _} = Splash.clear(running: fn -> true end, yes: true)
      {:ok, on} = Agent.start_link(fn -> false end)
      ask = fn _ -> Agent.update(on, fn _ -> true end) == :ok end
      assert {:error, "A large model is running" <> _} = Splash.clear(running: fn -> Agent.get(on, & &1) end, ask: ask)
      assert File.exists?(file)

      for line <- [
            "/Users/me/.whittle/splash/1.9.3/engine/splash serve-native /m auto",
            "/opt/python3 -s -u /Users/me/.whittle/splash/1.9.3/install/launcher.py serve --model m",
            "/opt/python3 -u -P -m server.server /m --model m",
            "splash serve --model m"
          ],
          do: assert(Splash.running?("/bin/zsh\n#{line}\nvim"))

      refute Splash.running?("vim splash.ex\n/Applications/Preview.app\nllama-server -m x")
      assert {:error, "Try: whittle engine cache" <> _} = CLI.command(["engine", "cache", "purge"])
    end
  end

  describe "updating what runs them" do
    # A splash 2, as if this Whittle pinned it, and models on splash 1: one of Whittle's, and one elsewhere.
    setup %{home: home} do
      src = Path.join(home, "src/splash-2-arm64-macos26")
      for f <- ["python/bin/python3", "install/launcher.py"], do: written(Path.join(src, f))
      tarball = Path.join(home, "s.tar.gz")
      {_, 0} = System.cmd("/usr/bin/tar", ["-czf", tarball, "-C", Path.dirname(src), Path.basename(src)])
      pin = %{version: "2", url: "https://example.com/s.tar.gz", size: File.stat!(tarball).size, sha256: Large.sha256(tarball)}

      model = written(Path.join(home, "m.gguf"))
      old = Path.join(home, "splash/1")
      mine = Path.join(home, "mine/1")
      for dir <- [old, mine], do: written(Splash.launcher(dir))
      add = &Teacher.add(&1, "splash", model: "org/m", file: model, runtime: &2, port: &3, context: 4096)
      {:ok, _} = add.("a", old, 9101)
      {:ok, _} = add.("b", mine, 9102)
      {:ok, _} = Engine.cache(false)

      {:ok, old: old, mine: mine, opts: [splash: pin, fetch: fn _, path -> File.cp(tarball, path) end, commands: fn -> "" end]}
    end

    defp written(path) do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "")
      path
    end

    test "moves only those on Whittle's own, after asking, and then offers to delete the old one", c do
      before = Engine.stored()
      assert Large.Update.due(c.opts) == "a can move to splash 2: whittle engine update"

      no = fn question ->
        assert question =~ "a will run on splash 2. This downloads splash 2 (1 MB) from GitHub."
        false
      end

      assert {:error, "Nothing was changed."} = Large.Update.run([ask: no] ++ c.opts)
      assert {:error, why} = Large.Update.run(c.opts)
      assert why =~ "whittle engine update --yes"
      assert Engine.stored() == before and not Splash.installed?(c.opts[:splash])

      capture_io(:stderr, fn -> assert {:ok, "a now on splash 2." <> _} = Large.Update.run([yes: true] ++ c.opts) end)
      # Nothing else in engines.json has changed.
      assert Engine.stored() == put_in(before, ["large", "a", "runtime"], Splash.dir(c.opts[:splash]))
      assert Large.Update.due(c.opts) == nil
      assert File.dir?(c.old)

      # Not while one still runs from it.
      running = fn -> "/bin/sh\n#{c.old}/python/bin/python3 -u x\n" end
      assert {:error, "A model is still running" <> _} = Large.Update.run([yes: true] ++ Keyword.put(c.opts, :commands, running))
      assert {:error, "Nothing was deleted."} = Large.Update.run([ask: fn _ -> false end] ++ c.opts)
      assert File.dir?(c.old)

      written(Path.join(Path.dirname(c.old), "notes/keep.txt"))
      assert {:ok, "Deleted splash 1."} = Large.Update.run([yes: true] ++ c.opts)
      refute File.exists?(c.old)
      assert File.dir?(c.mine) and File.exists?(Path.join(Path.dirname(c.old), "notes/keep.txt"))

      assert {:ok, "Nothing to update. This Whittle runs large models on splash 2 and llama.cpp b13468." <> _} =
               Large.Update.run(c.opts)
    end

    test "changes nothing when the download isn't what was pinned", c do
      before = Engine.stored()
      wrong = Keyword.put(c.opts, :fetch, fn _, path -> File.write(path, "other") end)

      capture_io(:stderr, fn ->
        assert {:error, "splash 2 isn't what Whittle pinned" <> _} = Large.Update.run([yes: true] ++ wrong)
      end)

      assert Engine.stored() == before and File.dir?(c.old)
    end

    test "moves one on llama.cpp too", %{home: home} = c do
      server = written(Path.join(home, "llama.cpp/b1/llama-server"))
      {:ok, _} = Teacher.add("l", "llama.cpp", model: "org/m", file: Path.join(home, "m.gguf"), runtime: server, port: 9103)
      pin = %{build: 2, url: "https://example.com/l", size: 1, sha256: "x"}
      written(LlamaCpp.server(pin))
      written(Splash.python(Splash.dir(c.opts[:splash])))
      written(Splash.launcher(Splash.dir(c.opts[:splash])))

      ask = fn question ->
        assert question =~ "a, l will run on splash 2 and llama.cpp b2. It's here already, so nothing is downloaded."
        true
      end

      assert {:ok, _} = Large.Update.run([ask: ask, llama_cpp: pin] ++ c.opts)
      assert Teacher.all()["l"]["runtime"] == LlamaCpp.server(pin)
      assert Engine.said() =~ "a, l can move to splash 1.9.3 and llama.cpp b13468: whittle engine update"
    end
  end

  describe "installing" do
    test "downloads each file, checks it, and adds it as a large model Whittle starts", %{home: home} do
      llama_installed()
      {r, files} = tiny()

      assert {:ok, said} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert said =~ "Tiny Big is installed. tiny-big runs on llama.cpp with someone/tiny-GGUF (tiny.gguf, drafted by draft.gguf)"
      assert said =~ ~s|Try: whittle run "/large:tiny-big hello"|

      assert_received {:fetched,
                       "https://huggingface.co/someone/tiny-GGUF/resolve/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/tiny.gguf"}

      assert_received {:fetched,
                       "https://huggingface.co/someone/tiny-GGUF/resolve/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/draft.gguf"}

      dir = Path.join([home, "large", "tiny-big"])
      assert File.read!(Path.join(dir, "tiny.gguf")) == "the weights"
      refute File.exists?(Path.join(dir, "tiny.gguf.part"))

      e = Teacher.all()["tiny-big"]
      assert e["file"] == Path.join(dir, "tiny.gguf") and e["runtime"] == LlamaCpp.server()
      assert [server, "-m", _, "--model-draft" | _] = Engine.start(e)
      assert server == LlamaCpp.server()

      # Again, nothing's downloaded, and nothing's asked.
      assert {:ok, _} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy)
      refute_received {:fetched, _}
    end

    test "a recipe's vision is downloaded too, only it when the rest is there, and lets the model see", %{home: home} do
      llama_installed()
      {r, files} = tiny()
      assert {:ok, _} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      refute Teacher.sees?("tiny-big")
      assert_received {:fetched, _}
      assert_received {:fetched, _}

      eyes = "the eyes"
      r = Map.put(r, "vision", %{"file" => "mmproj.gguf", "size" => byte_size(eyes), "sha256" => Index.sha256(eyes)})
      files = Map.put(files, "mmproj.gguf", eyes)
      assert Recipe.files(r) |> List.last() |> Map.get("file") == "mmproj.gguf"
      # Going online is asked about again, for what's missing.
      assert {:error, _} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy)
      assert {:ok, said} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert said =~ "it sees images"
      assert_received {:fetched, url}
      assert url =~ "/mmproj.gguf"
      refute_received {:fetched, _}

      assert Teacher.sees?("tiny-big") and Teacher.sees?()
      args = Engine.start(Teacher.all()["tiny-big"])
      path = Path.join([home, "large", "tiny-big", "mmproj.gguf"])
      assert Enum.at(args, Enum.find_index(args, &(&1 == "--mmproj")) + 1) == path
      assert Path.basename(Teacher.all()["tiny-big"]["draft"]) == "draft.gguf"

      assert {:error, why} = Recipe.check(Map.put(r, "vision", %{r["vision"] | "file" => "tiny.gguf"}))
      assert why =~ "same file"
      assert {:error, why} = Recipe.check(put_in(r["vision"]["file"], "../x.gguf"))
      assert why =~ "vision"
    end

    test "a splash recipe's vision is loaded too, and one without it reads only words" do
      splash_installed()
      {r, files} = tiny_splash()
      assert {:ok, _} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert "--language-only" in Engine.start(Teacher.all()["tiny-big"])
      refute Teacher.sees?("tiny-big")

      eyes = "the eyes"
      r = Map.put(r, "vision", %{"file" => "mmproj.gguf", "size" => byte_size(eyes), "sha256" => Index.sha256(eyes)})
      files = Map.put(files, "mmproj.gguf", eyes)
      assert {:ok, said} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert said =~ "it sees images"

      e = Teacher.all()["tiny-big"]
      args = Engine.start(e)
      assert Enum.at(args, Enum.find_index(args, &(&1 == "--mmproj")) + 1) == e["vision"]
      refute "--language-only" in args
      assert Path.basename(e["draft"]) == "draft"
      assert Teacher.sees?("tiny-big")

      assert {:error, why} = Engine.build("splash", model: "x/x", file: e["file"], runtime: e["runtime"], vision: "/none.gguf")
      assert why =~ "There's no file at /none.gguf"
    end

    test "a splash recipe downloads its draft's files into draft/, and runs on Whittle's splash", %{home: home} do
      splash_installed()
      {r, files} = tiny_splash()
      dir = Path.join([home, "large", "tiny-big"])

      assert {:ok, said} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert said =~ "Tiny Big is installed. tiny-big runs on splash with someone/tiny-GGUF (tiny.gguf, drafted by its draft)"

      assert_received {:fetched, "https://huggingface.co/someone/tiny-GGUF/resolve/" <> _}
      assert_received {:fetched, "https://huggingface.co/someone/tiny-assistant/resolve/" <> config}
      assert config =~ "/config.json"
      assert_received {:fetched, "https://huggingface.co/someone/tiny-assistant/resolve/" <> _}
      assert File.read!(Path.join(dir, "draft/model.safetensors")) == files["model.safetensors"]

      e = Teacher.all()["tiny-big"]
      assert e["kind"] == "splash" and e["runtime"] == Splash.dir() and e["draft"] == Path.join(dir, "draft")
      refute is_map_key(e, "speculative")
      assert hd(Engine.start(e)) == Splash.python(Splash.dir())

      # Again, nothing's downloaded.
      assert {:ok, _} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy)
      refute_received {:fetched, _}
    end

    test "a splash recipe asks with splash and both repositories" do
      {r, files} = tiny_splash()
      test = self()

      ask = fn q ->
        send(test, {:asked, q})
        false
      end

      assert {:error, "Nothing was downloaded."} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, ask: ask)
      assert_received {:asked, question}

      assert question =~
               "This downloads 1 MB from Hugging Face (someone/tiny-GGUF, someone/tiny-assistant) and splash #{Splash.version()} (131 MB) from GitHub"
    end

    test "a file that isn't what was pinned is deleted", %{home: home} do
      llama_installed()
      {r, files} = tiny()
      dir = Path.join([home, "large", "tiny-big"])

      assert {:error, why} = install(r, get: listing([r]), fetch: fetcher(files, ["tiny.gguf"]), machine: @roomy, yes: true)
      assert why =~ "tiny.gguf isn't what the recipe pinned (its SHA-256 differs), so it was deleted."
      refute File.exists?(Path.join(dir, "tiny.gguf")) or File.exists?(Path.join(dir, "tiny.gguf.part"))
      assert Teacher.all() == %{}

      # One that's there, the right size, but not what was pinned, too.
      File.write!(Path.join(dir, "tiny.gguf"), String.duplicate("y", byte_size(files["tiny.gguf"])))
      assert {:error, why} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert why =~ "so it was deleted. Run it again"
      refute File.exists?(Path.join(dir, "tiny.gguf"))
    end

    test "a good file already there isn't downloaded again, and one cut short is carried on", %{home: home} do
      llama_installed()
      {r, files} = tiny()
      dir = Path.join([home, "large", "tiny-big"])
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "tiny.gguf"), files["tiny.gguf"])
      File.write!(Path.join(dir, "draft.gguf.part"), "the dr")

      plan = Large.plan(r)
      assert Enum.map(plan.files, & &1["file"]) == ["draft.gguf"]
      assert plan.bytes == byte_size("the drafter") - byte_size("the dr") and plan.runtime == 0

      assert {:ok, _} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert_received {:fetched, url}
      assert url =~ "/draft.gguf"
      refute_received {:fetched, _}
    end

    test "a Mac without the memory, the room or Apple silicon is told so, and nothing's downloaded" do
      llama_installed()
      {r, files} = tiny()
      go = &install(r, get: listing([r]), fetch: fetcher(files), machine: &1, yes: true)

      assert {:error, "Tiny Big needs 8 GB of memory, and this Mac has 4 GB. It wasn't downloaded."} =
               go.(%{@roomy | memory: 4 * @gb})

      assert {:error, "Tiny Big needs 2.0 GiB free on the disk" <> _} = go.(%{@roomy | free: 1000})
      assert {:error, "Tiny Big runs on a Mac with Apple silicon, and this one isn't."} = go.(%{@roomy | arm: false})
      refute_received {:fetched, _}
    end

    test "what a Mac has is found out without making the model's folder", %{home: home} do
      dir = Path.join([home, "large", "not-here"])
      assert %{free: free} = Large.machine(dir)
      assert free > 0 or not File.exists?("/bin/df")
      refute File.exists?(dir)
    end

    test "asks once, with what it downloads; without a terminal or --yes it refuses", %{glimmer: g} do
      {r, files} = tiny()
      test = self()

      ask = fn question ->
        send(test, {:asked, question})
        false
      end

      assert {:error, "Nothing was downloaded."} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, ask: ask)
      assert_received {:asked, question}
      assert question =~ "This downloads 1 MB from Hugging Face (someone/tiny-GGUF) and llama.cpp b13468 (18 MB) from GitHub"
      refute_received {:fetched, _}

      assert {:error, why} = install(g, get: listing([g]), fetch: fetcher(files), machine: @roomy)

      assert why =~
               "This downloads 16.4 GiB from Hugging Face (meta-models/Muse-Glimmer-1.5-30B-GGUF) and llama.cpp b13468 (18 MB) from GitHub"

      assert why =~ "Run it in a terminal to be asked, or agree now with: whittle large add glimmer --yes"
      assert why =~ "License: apache-2.0."
      refute_received {:fetched, _}
    end

    test "a recipe for a newer llama.cpp says to update Whittle, and a small model's name can't be taken" do
      {r, files} = tiny(%{"min_build" => LlamaCpp.build() + 1})
      assert {:error, why} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert why =~ "needs llama.cpp b#{LlamaCpp.build() + 1}, and this Whittle runs b#{LlamaCpp.build()}. Update Whittle"

      {r, files} = tiny(%{"name" => "timezone"})

      assert {:error, "There's a small model called timezone" <> _} =
               install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)

      assert {:error, "There's no recipe called nope. There's: timezone"} = Large.install("nope", get: listing([r]))
      refute_received {:fetched, _}
    end
  end

  describe "llama.cpp" do
    test "is only kept if it's what Whittle pinned" do
      fetch = fn _, path -> File.write!(path, "not llama.cpp") end
      assert {:error, "llama.cpp b13468 isn't what Whittle pinned, so it wasn't kept."} = LlamaCpp.install(fetch)
      refute LlamaCpp.installed?()
      assert LlamaCpp.pin().url =~ "/b13468/llama-b13468-bin-macos-arm64.tar.gz"
    end

    test "is unpacked with its libraries beside llama-server", %{home: home} do
      src = Path.join(home, "src")
      File.mkdir_p!(Path.join(src, "llama-b1"))
      File.write!(Path.join(src, "llama-b1/llama-server"), "server")
      File.write!(Path.join(src, "llama-b1/libllama.dylib"), "lib")
      tarball = Path.join(home, "l.tar.gz")
      {_, 0} = System.cmd("/usr/bin/tar", ["-czf", tarball, "-C", src, "llama-b1"])
      pin = %{build: 1, url: "https://example.com/l.tar.gz", size: File.stat!(tarball).size, sha256: Large.sha256(tarball)}

      assert :ok = LlamaCpp.install(fn _, path -> File.cp(tarball, path) end, pin)
      assert File.read!(LlamaCpp.server(pin)) == "server"
      assert File.exists?(Path.join(LlamaCpp.dir(pin), "libllama.dylib"))
      assert LlamaCpp.server(pin) == Path.join([home, "llama.cpp", "b1", "llama-server"])
    end
  end

  describe "splash" do
    test "is only kept if it's what Whittle pinned" do
      fetch = fn _, path -> File.write!(path, "not splash") end
      assert {:error, "splash 1.9.3 isn't what Whittle pinned, so it wasn't kept."} = Splash.install(fetch)
      refute Splash.installed?()
      assert Splash.pin().url == "https://github.com/incoai/splash/releases/download/1.9.3/splash-1.9.3-arm64-macos26.tar.gz"
    end

    test "is unpacked with its Python and launcher", %{home: home} do
      src = Path.join(home, "src")
      release = Path.join(src, "splash-1-arm64-macos26")
      for f <- ~w(install/launcher.py python/bin/python3 engine/splash), do: File.mkdir_p!(Path.dirname(Path.join(release, f)))
      for f <- ~w(install/launcher.py python/bin/python3 engine/splash), do: File.write!(Path.join(release, f), f)
      tarball = Path.join(home, "s.tar.gz")
      {_, 0} = System.cmd("/usr/bin/tar", ["-czf", tarball, "-C", src, "splash-1-arm64-macos26"])
      pin = %{version: "1", url: "https://example.com/s.tar.gz", size: File.stat!(tarball).size, sha256: Large.sha256(tarball)}

      assert :ok = Splash.install(fn _, path -> File.cp(tarball, path) end, pin)
      assert Splash.installed?(pin)
      assert Splash.dir(pin) == Path.join([home, "splash", "1"])
      assert File.read!(Path.join(Splash.dir(pin), "engine/splash")) == "engine/splash"
    end
  end

  describe "whittle-models" do
    setup %{glimmer: g} do
      dir = Path.join(System.tmp_dir!(), "large collection #{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)
      fixtures = Path.expand("../fixtures/models", __DIR__)
      File.mkdir_p!(Path.join(dir, "models"))
      for name <- File.ls!(fixtures), do: File.cp_r!(Path.join(fixtures, name), Path.join([dir, "models", name]))
      File.mkdir_p!(Path.join(dir, "large"))
      File.write!(Path.join(dir, "large/glimmer.json"), JSON.encode!(g))
      git(dir, ["init", "-q", "-b", "main"])
      git(dir, ["add", "-A"])
      git(dir, ["commit", "-q", "-m", "The models"])
      {:ok, dir: dir}
    end

    defp git(dir, args) do
      {out, 0} =
        System.cmd("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com" | args], stderr_to_stdout: true)

      out
    end

    test "checks each recipe in large/, and pins them in a Mac's list", %{dir: dir, glimmer: g} do
      assert {:ok, report} = Collection.check(dir)
      assert report =~ ~r/Large models\nok +glimmer +Muse Glimmer 1.5 30B, 16.4 GiB/

      assert {:ok, lists, said} = Collection.pin_all(dir, repo: "someone/whittle-models")
      assert said =~ "1 large model to install from a recipe."
      assert Index.recipes(lists["mac"]) == [g]
      assert Index.recipes(lists["iphone"]) == []
      assert {:ok, _} = Index.parse(lists["mac"])
    end

    test "refuses a recipe that isn't right, or isn't named as its file", %{dir: dir, glimmer: g} do
      File.write!(Path.join(dir, "large/other.json"), JSON.encode!(g))
      File.write!(Path.join(dir, "large/bad.json"), JSON.encode!(Map.put(g, "name", "bad") |> Map.put("run", "sh")))
      assert {:error, report} = Collection.check(dir)
      assert report =~ "large/other: is called glimmer, not other."
      assert report =~ "large/bad: has run, which a recipe doesn't"

      File.rm!(Path.join(dir, "large/other.json"))
      File.rm!(Path.join(dir, "large/bad.json"))
      File.write!(Path.join(dir, "large/glimmer.json"), JSON.encode!(Map.put(g, "context", 70000)))
      assert {:error, "large/ has changes that aren't committed" <> _} = Collection.pin(dir, repo: "someone/whittle-models")
    end
  end

  describe "the command" do
    defp said(argv), do: capture_io(fn -> capture_io(:stderr, fn -> CLI.main(argv) end) end)

    test "whittle large lists the recipes" do
      out = said(["large"])
      assert out =~ "To install with one command, whittle large add NAME:"
      assert out =~ ~r/glimmer +Muse Glimmer 1.5 30B: 16.4 GiB to download, needs 32 GB of memory\./
    end

    test "whittle large add NAME installs from a recipe, and NAME KIND MODEL as ever" do
      assert {:error, "There's no recipe called nope. There's: glimmer"} = CLI.command(["large", "add", "nope"])
      # No terminal here, and no --yes: nothing's downloaded.
      assert {:error, why} = CLI.command(["large", "add", "glimmer"])
      # Here it's refused before asking; on CI's Linux, for not being Apple silicon.
      assert why =~ "--yes" or why =~ "free on the disk" or why =~ "memory" or why =~ "Apple silicon"
      refute File.exists?(Path.join([Whittle.Models.home(), "large", "glimmer", "Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf.part"]))

      assert {:ok, said} = CLI.command(["large", "add", "qwen", "mlx", "mlx-community/Qwen3.5-9B-MLX-4bit"])
      assert said =~ "qwen runs on mlx"
      assert {:error, "Try: whittle large, whittle large add NAME, " <> _} = CLI.command(["large", "add"])
    end
  end
end
