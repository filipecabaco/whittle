defmodule Whittle.LargeHubTest do
  @moduledoc "whittle large add with a Hugging Face address. Nothing goes online: what Hugging Face says is written here."
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.{CLI, Engine, Index, Teacher}
  alias Whittle.Large.{Hub, LlamaCpp, Splash}

  @gb 1024 * 1024 * 1024
  @roomy %{memory: 64 * @gb, free: 500 * @gb, arm: true}
  @sha String.duplicate("b", 40)

  setup do: {:ok, home: Whittle.TestEnv.home("large-hub")}

  defp file(path, text, lfs \\ true) do
    f = %{"rfilename" => path, "size" => byte_size(text)}
    if lfs, do: Map.put(f, "lfs", %{"sha256" => Index.sha256(text)}), else: f
  end

  defp page(id, files, more \\ %{}),
    do: Map.merge(%{"id" => id, "sha" => @sha, "gated" => false, "siblings" => files, "cardData" => %{}}, more)

  # Hugging Face, with these pages and nothing else.
  defp hub(pages, found \\ []) do
    fn
      "models?" <> _ ->
        {:ok, found}

      "models/" <> path ->
        if(p = pages[path |> String.split("?") |> hd()], do: {:ok, p}, else: {:error, "There's no such model."})
    end
  end

  defp fetcher(files) do
    test = self()

    fn url, path ->
      send(test, {:fetched, url})
      File.write!(path, Enum.find_value(files, fn {end_of, text} -> if String.ends_with?(url, end_of), do: text end))
      :ok
    end
  end

  defp add(link, opts) do
    me = self()
    opts = Keyword.put_new(opts, :machine, @roomy)
    capture_io(:stderr, fn -> send(me, {:result, Hub.add(link, opts)}) end)
    assert_received {:result, result}
    result
  end

  # Glimmer, as it is once it's installed for splash.
  defp glimmer(home) do
    dir = Path.join([home, "large", "glimmer"])
    File.mkdir_p!(Path.join(dir, "draft"))
    File.write!(Path.join(dir, "g.gguf"), "weights")

    for f <- [Splash.python(Splash.dir()), Splash.launcher(Splash.dir())] do
      File.mkdir_p!(Path.dirname(f))
      File.write!(f, "")
    end

    {:ok, _} =
      Teacher.add("glimmer", "splash",
        model: "meta-models/Muse-Glimmer-1.5-30B-GGUF",
        file: Path.join(dir, "g.gguf"),
        draft: Path.join(dir, "draft"),
        runtime: Splash.dir(),
        sampling: %{"temperature" => 1.0},
        thinking: %{"levels" => ["low", "medium"], "default" => "medium", "send" => "reasoning_effort"}
      )

    {:ok, _} = Teacher.effort("glimmer", "low")
    dir
  end

  @config ~s({"peft_type": "LORA"})
  # A safetensors file: its header's length, its header, and its numbers.
  defp safetensors(name) do
    header = JSON.encode!(%{name => %{"dtype" => "BF16", "shape" => [2], "data_offsets" => [0, 4]}})
    <<byte_size(header)::little-64, header::binary, "nums">>
  end

  defp edit, do: safetensors("base_model.model.language_model.layers.3.self_attn.o_proj.lora_A.weight")
  @thinkingless "Ash-Eriga/Muse-Glimmer-1.5-30B-Thinkingless"

  # As the real one is laid out: merged weights, an adapter twice, and a control that isn't a whole one.
  defp thinkingless do
    files = [
      file("model-00001-of-00012.safetensors", "huge"),
      file("adapters/thinkingless_lora.safetensors", edit()),
      file("adapters/thinkingless_control.safetensors", "other"),
      file("adapters/peft/adapter_config.json", @config, false),
      file("adapters/peft/adapter_model.safetensors", edit())
    ]

    card = %{"base_model" => "meta-models/Muse-Glimmer-1.5-30B", "license" => "apache-2.0"}

    %{
      @thinkingless => page(@thinkingless, files, %{"cardData" => card}),
      "meta-models/Muse-Glimmer-1.5-30B" => page("meta-models/Muse-Glimmer-1.5-30B", [])
    }
  end

  defp fetched, do: [{"adapter_config.json", @config}, {"adapter_model.safetensors", edit()}]

  test "an address is a repository, however it's copied, and nothing else is" do
    for link <- [
          "https://huggingface.co/o/n",
          "https://huggingface.co/o/n/",
          "https://huggingface.co/o/n/tree/main/x",
          "https://hf.co/o/n?library=mlx",
          "o/n"
        ],
        do: assert({:ok, "o/n", nil} = Hub.repo(link))

    assert {:ok, "o/n-GGUF", "Q5_K_M"} = Hub.repo("https://huggingface.co/o/n-GGUF:Q5_K_M")

    for wrong <- ["https://evil.example/o/n", "https://huggingface.co/o", "o/../n", "o/n/x", "o/n:a b", ""],
        do: assert(Hub.repo(wrong) == :error)
  end

  test "an adapter for a model that's here is all that's downloaded, and runs on that model's own files", %{home: home} do
    dir = glimmer(home)
    opts = [hub: hub(thinkingless()), fetch: fetcher(fetched())]

    # Asked first, with what it is and how little it downloads.
    assert {:error, why} = add("https://huggingface.co/" <> @thinkingless, opts)
    assert why =~ "is a change to glimmer, which is here already (license: apache-2.0)"
    assert why =~ "This downloads 1 KB from Hugging Face" and why =~ "Nobody has checked it"
    assert why =~ "whittle large add #{@thinkingless} --yes"
    assert {:error, why} = add(@thinkingless, opts ++ [name: "calm"])
    assert why =~ "whittle large add #{@thinkingless} --name calm --yes"
    refute_received {:fetched, _}

    assert {:ok, said} = add(@thinkingless, opts ++ [yes: true])
    assert said =~ "glimmer-thinkingless runs on splash" and said =~ "changed by its adapter"

    for f <- ~w(adapter_config.json adapter_model.safetensors) do
      url = "https://huggingface.co/#{@thinkingless}/resolve/#{@sha}/adapters/peft/#{f}"
      assert_received {:fetched, ^url}
    end

    refute_received {:fetched, _}

    e = Teacher.all()["glimmer-thinkingless"]
    assert e["file"] == Path.join(dir, "g.gguf") and e["draft"] == Path.join(dir, "draft")
    assert e["sampling"] == %{"temperature" => 1.0} and e["effort"] == "low"
    assert e["port"] != Teacher.all()["glimmer"]["port"]
    adapter = Path.join([home, "large", "glimmer-thinkingless", "adapter"])
    assert Enum.chunk_every(Engine.start(e), 2, 1) |> Enum.member?(["--lora", adapter])
    refute "--lora" in Engine.start(Teacher.all()["glimmer"])

    # Its names are as PEFT has them, which is what splash reads, and its numbers are as they were.
    assert said =~ "Whittle corrected the names"
    <<size::little-64, header::binary-size(size), numbers::binary>> = File.read!(Path.join(adapter, "adapter_model.safetensors"))
    assert rem(size, 8) == 0 and numbers == "nums"
    name = "base_model.model.model.language_model.layers.3.self_attn.o_proj.lora_A.weight"
    assert %{^name => %{"data_offsets" => [0, 4]}} = JSON.decode!(header)
    assert Teacher.default() == "glimmer"
    # Again is fine, and it isn't taken for the model it changes.
    assert {:ok, _} = add(@thinkingless, opts ++ [yes: true])
    assert map_size(Teacher.all()) == 2
  end

  test "an adapter that isn't what Hugging Face says is deleted, and one for a model that isn't here says so", %{home: home} do
    hub = hub(thinkingless())
    assert {:error, why} = add(@thinkingless, hub: hub, yes: true)
    assert why =~ "changes another model, meta-models/Muse-Glimmer-1.5-30B" and why =~ "once that model is here"

    glimmer(home)
    wrong = fetcher([{"adapter_config.json", @config}, {"adapter_model.safetensors", String.duplicate("x", byte_size(edit()))}])
    assert {:error, why} = add(@thinkingless, hub: hub, fetch: wrong, yes: true)
    assert why =~ "adapter_model.safetensors isn't what Hugging Face says"
    assert Path.wildcard(Path.join(home, "large/glimmer-thinkingless/adapter/adapter_model*")) == []
    refute Teacher.all()["glimmer-thinkingless"]
    assert {:error, "There's a large model called glimmer." <> _} = add(@thinkingless, hub: hub, yes: true, name: "glimmer")
    assert {:error, "Give it a short name" <> _} = add(@thinkingless, hub: hub, yes: true, name: "No Good")
  end

  defp nemotron(arch \\ "nemotron_h_moe") do
    id = "someone/Nemotron-Cascade-3-30B-A3B-GGUF"

    files =
      [file("README.md", "x", false), file("N-imatrix.gguf", "i"), file("N-Q4_K_M.gguf", "best"), file("N-Q8_0.gguf", "bigger")] ++
        [file("bf16/N-bf16-00002-of-00002.gguf", "2"), file("bf16/N-bf16-00001-of-00002.gguf", "1")] ++
        [file("mmproj-N-BF16.gguf", "eyes16"), file("mmproj-N-Q8_0.gguf", "eyes")]

    card = %{"license" => "other", "license_name" => "openmdw-1.1"}
    %{id => page(id, files, %{"gguf" => %{"architecture" => arch}, "cardData" => card})}
  end

  # As if llama.cpp were downloaded already, and knew one kind of model.
  defp llama_installed do
    File.mkdir_p!(LlamaCpp.dir())
    File.write!(LlamaCpp.server(), "#!/bin/sh\n")
    File.write!(Path.join(Path.dirname(LlamaCpp.server()), "libllama.dylib"), <<0, "nemotron_h_moe", 0>>)
  end

  test "GGUF files are made into a recipe: the best of its size, or the one asked for, with what lets it see" do
    llama_installed()
    repo = "someone/Nemotron-Cascade-3-30B-A3B-GGUF"
    texts = [{"/N-Q4_K_M.gguf", "best"}, {"/N-Q8_0.gguf", "bigger"}, {"mmproj-N-Q8_0.gguf", "eyes"}]
    texts = texts ++ [{"00001-of-00002.gguf", "1"}, {"00002-of-00002.gguf", "2"}]
    opts = [hub: hub(nemotron()), fetch: fetcher(texts), yes: true]

    assert {:ok, said} = add(repo, opts)
    assert said =~ "nemotron-cascade-3-30b-a3b runs on llama.cpp with #{repo} (N-Q4_K_M.gguf, and it sees images)"
    assert %{"kind" => "llama.cpp"} = Teacher.all()["nemotron-cascade-3-30b-a3b"]

    assert {:ok, said} = add(repo <> ":Q8_0", opts ++ [name: "eight"])
    assert said =~ "N-Q8_0.gguf"

    # In two files, in a folder of its own.
    assert {:ok, _} = add(repo <> ":bf16", opts ++ [name: "whole"])
    assert Teacher.all()["whole"]["file"] =~ "N-bf16-00001-of-00002.gguf"
    assert Engine.weighs(Teacher.all()["whole"]) == 2

    assert {:error, why} = add(repo <> ":Q5_K_M", opts)
    assert why =~ "There's no Q5_K_M" and why =~ "N-Q8_0.gguf"
    refute why =~ "imatrix"

    # Another's name isn't taken from it.
    assert {:error, "There's a large model called eight." <> _} =
             add(
               "o/other-GGUF",
               [name: "eight"] ++
                 Keyword.put(opts, :hub, hub(%{"o/other-GGUF" => page("o/other-GGUF", [file("a-Q4_K_M.gguf", "best")])}))
             )
  end

  test "GGUF files made from a model that's here on splash run as it does, and are called after it", %{home: home} do
    dir = glimmer(home)
    repo = @thinkingless <> "-GGUF"
    files = [file("T-Q4_K_M.gguf", "merged"), file("adapters/thinkingless_lora.gguf", "lora")]
    pages = Map.put(thinkingless(), repo, page(repo, files, %{"cardData" => %{"base_model" => @thinkingless}}))

    assert {:ok, said} = add(repo, hub: hub(pages), fetch: fetcher([{"T-Q4_K_M.gguf", "merged"}]), yes: true)
    assert said =~ "glimmer-thinkingless runs on splash with #{repo} (T-Q4_K_M.gguf, drafted by its draft)"
    e = Teacher.all()["glimmer-thinkingless"]
    assert e["draft"] == Path.join(dir, "draft") and e["effort"] == "low" and e["adapter"] == nil
  end

  test "a Mac without the memory, a kind llama.cpp doesn't know, and one behind terms are said before anything's downloaded" do
    llama_installed()
    repo = "someone/Nemotron-Cascade-3-30B-A3B-GGUF"
    opts = [hub: hub(nemotron()), fetch: fetcher([]), yes: true]
    assert {:error, why} = add(repo, opts ++ [machine: %{@roomy | memory: 8 * @gb}])
    assert why =~ "needs 9 GB of memory, and this Mac has 8 GB"
    assert {:error, why} = add(repo, Keyword.put(opts, :hub, hub(nemotron("dory2"))))
    assert why =~ "a kind of model (dory2)" and why =~ "can't run yet"
    gated = %{"o/n" => page("o/n", [file("n-Q4_K_M.gguf", "x")], %{"gated" => "manual"})}
    assert {:error, "o/n asks you to agree to its terms" <> _} = add("o/n", Keyword.put(opts, :hub, hub(gated)))
    refute_received {:fetched, _}
  end

  test "one with nothing Whittle can run says who has it as GGUF" do
    pages = %{"o/n" => page("o/n", [file("model.safetensors", "x"), file("modeling_n.py", "import os")])}

    found = [
      %{"id" => "q/n-GGUF", "tags" => ["gguf"]},
      %{"id" => "q/n-AWQ", "tags" => ["awq"]},
      %{"id" => "bad id", "tags" => ["gguf"]}
    ]

    assert {:error, why} = add("o/n", hub: hub(pages, found), yes: true)
    assert why =~ "has no GGUF files" and why =~ "whittle large add q/n-GGUF"
    refute why =~ "AWQ" or why =~ "bad id"
    assert {:error, why} = add("o/n", hub: hub(pages), yes: true)
    refute why =~ "These have it"
  end

  test "whittle add and whittle large add both take an address, and anything else isn't one" do
    assert {:error, "Give a Hugging Face model" <> _} = CLI.command(["large", "add", "https://evil.example/o/n"])
    assert {:error, "Give a Hugging Face model" <> _} = CLI.command(["add", "https://huggingface.co/only-owner"])
  end
end
