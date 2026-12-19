defmodule Whittle.LargeTest do
  @moduledoc "whittle large add NAME: recipes, where they come from, and installing one. Nothing goes online."
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Collection, Engine, Index, Large, Teacher}
  alias Whittle.Large.{LlamaCpp, Recipe}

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
               "-c",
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
      assert {:error, "Only llama.cpp" <> _} = Engine.build("splash", base)
      assert {:error, "It has a context" <> _} = Engine.build("llama.cpp", Keyword.put(base, :context, 1))

      assert {:error, "It has a temperature" <> _} =
               Engine.build("llama.cpp", Keyword.put(base, :sampling, %{"temperature" => 9}))

      assert {:error, "It drafts with no draft" <> _} =
               Engine.build("llama.cpp", Keyword.put(base, :speculative, %{"type" => "draft-dflash", "max" => 3}))

      assert {:ok, _} = Engine.build("llama.cpp", base)
    end
  end

  describe "installing" do
    test "downloads each file, checks it, and adds it as a large model Whittle starts", %{home: home} do
      llama_installed()
      {r, files} = tiny()

      assert {:ok, said} = install(r, get: listing([r]), fetch: fetcher(files), machine: @roomy, yes: true)
      assert said =~ "Tiny Big is installed. tiny-big runs on llama.cpp with someone/tiny-GGUF (tiny.gguf, drafted by draft.gguf)"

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
