defmodule Whittle.SharedTest do
  @moduledoc """
  Adapters shared with models: packed to publish, pinned in the index,
  downloaded and checked by whittle add, setup and update, and used, or not,
  beside one taught here. Nothing goes online: downloads are fakes, but for
  one test of the real download against a server on this Mac.
  """
  # It changes WHITTLE_HOME, and what Whittle reads the index with.
  use ExUnit.Case, async: false
  alias Whittle.{CLI, Index, Models, Reads, Setup, Shared, TestEnv}
  alias Whittle.Orchestrator.{Server, Teach}
  alias Whittle.Reads.{Adapter, Train}

  setup do
    TestEnv.home("shared", models: ["timezone", "schedule", "mac"])
    :ok
  end

  ## What an adapter is, here

  # Weights as safetensors lay them out: a header, then the numbers.
  defp weights(n \\ 4) do
    header = JSON.encode!(%{"w" => %{"dtype" => "F32", "shape" => [n], "data_offsets" => [0, n * 4]}})
    <<byte_size(header)::little-unsigned-64>> <> header <> :binary.copy(<<0>>, n * 4)
  end

  defp config(base), do: JSON.encode!(%{"model" => base, "fine_tune_type" => "lora", "num_layers" => 8})

  defp tiny, do: Models.base(%{"size" => "tiny"})
  defp medium, do: Models.base(%{"size" => "medium"})
  defp model(name), do: elem(Models.find(name), 1)

  defp url(tag, file), do: "https://github.com/filipecabaco/whittle-models/releases/download/#{tag}/#{file}"

  # The files a pin is for, by address, and the pin.
  defp published(fits, base, opts \\ []) do
    files = %{"adapter_config.json" => opts[:config] || config(base), "adapters.safetensors" => opts[:weights] || weights()}
    tag = opts[:tag] || "adapter-x-#{binary_part(Index.sha256(files["adapters.safetensors"]), 0, 8)}"

    pin = %{
      "base" => base,
      "fits" => fits,
      "trained" => "2026-12-12",
      "files" =>
        Map.new(files, fn {f, b} -> {f, %{"url" => url(tag, f), "sha256" => Index.sha256(b), "size" => byte_size(b)}} end),
      "score" =>
        opts[:score] ||
          %{
            "tests" => 27,
            "rules" => %{"right" => 17, "wrong" => 10},
            "before" => %{"right" => 22, "through" => 0, "wrong" => 0},
            "after" => %{"right" => 22, "through" => 0, "wrong" => 0}
          }
    }

    {pin, Map.new(files, fn {f, b} -> {url(tag, f), b} end)}
  end

  defp orchestrator_scores(right \\ 533) do
    %{
      "routing" => %{"decider" => %{"right" => 506, "of" => 595}, "trained" => %{"right" => right, "of" => 595}},
      "compound" => %{"decider" => %{"right" => 3, "of" => 21}, "trained" => %{"right" => 13, "of" => 21}}
    }
  end

  # A download from those files, saying what it was asked for.
  defp from(served) do
    me = self()

    fn url ->
      send(me, {:downloaded, url})

      Map.fetch(served, url)
      |> then(fn
        {:ok, b} -> {:ok, b}
        :error -> {:error, "it isn't there: #{url}."}
      end)
    end
  end

  defp offline, do: fn _ -> {:error, "Couldn't reach GitHub. Is this Mac online?"} end

  # The index of the fixtures, with these pins.
  defp index(adapters, orchestrator \\ nil) do
    get = TestEnv.index()

    fn url ->
      if url == Index.url() do
        {:ok, text} = get.(url)
        data = JSON.decode!(text)
        models = Enum.map(data["models"], &if(pin = adapters[&1["name"]], do: Map.put(&1, "adapter", pin), else: &1))

        {:ok,
         Index.format(
           Map.merge(data, %{"models" => models})
           |> then(&if(orchestrator, do: Map.put(&1, "orchestrator", orchestrator), else: &1))
         )}
      else
        get.(url)
      end
    end
  end

  # An adapter taught here, as whittle train leaves one, with how it scored.
  defp taught_here(name, after_, on \\ true) do
    m = model(name)
    dir = Adapter.path(m)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "adapter_config.json"), config(tiny()))
    File.write!(Path.join(dir, "adapters.safetensors"), weights(8))

    Adapter.save_meta(dir, %{
      "key" => Adapter.key(m),
      "on" => on,
      "date" => "2026-12-14",
      "score" => %{"tests" => 27, "rules" => %{"right" => 17}, "before" => %{"right" => 17, "through" => 0}, "after" => after_}
    })

    dir
  end

  ## Pins

  test "a pin that's right passes, and anything else in it is refused" do
    {pin, _} = published(Adapter.key(model("timezone")), tiny())
    assert Shared.wrong(pin, :model) == nil

    wrong = fn change -> Shared.wrong(change.(pin), :model) end
    assert wrong.(&Map.put(&1, "base", "someone/Other-7B")) =~ "isn't a base Whittle shares adapters for"
    assert wrong.(&Map.put(&1, "run", "rm -rf /")) =~ "has run, which an adapter's pin doesn't"
    assert wrong.(&Map.delete(&1, "trained")) =~ "has no trained"
    assert wrong.(&Map.put(&1, "fits", "../../etc")) =~ "doesn't say what it fits"

    assert wrong.(
             &put_in(&1, ["files", "run.sh"], %{"url" => url("t", "run.sh"), "sha256" => String.duplicate("a", 64), "size" => 1})
           ) =~
             "an adapter is only adapter_config.json and adapters.safetensors"

    assert wrong.(&put_in(&1, ["files", "adapters.safetensors", "url"], "https://example.com/adapters.safetensors")) =~
             "from somewhere other than a GitHub release"

    assert wrong.(&put_in(&1, ["files", "adapters.safetensors", "url"], url("t", "other.safetensors"))) =~ "GitHub release"
    assert wrong.(&put_in(&1, ["files", "adapters.safetensors", "sha256"], "abc")) =~ "without a SHA-256"
    assert wrong.(&put_in(&1, ["files", "adapters.safetensors", "size"], 65_000_000)) =~ "bigger than 64 MB"
    assert wrong.(&put_in(&1, ["files", "adapter_config.json", "size"], 100_000)) =~ "too big for a config"

    # Only one that passed its gate is shared.
    assert wrong.(&put_in(&1, ["score", "after", "through"], 1)) =~ "didn't pass its gate"
    assert wrong.(&put_in(&1, ["score", "after", "right"], 10)) =~ "didn't pass its gate"

    {o, _} = published("0123456789abcdef", medium(), score: orchestrator_scores())
    assert Shared.wrong(o, :orchestrator) =~ "has no specialists"
    o = Map.put(o, "specialists", ["timezone", "mac"])
    assert Shared.wrong(o, :orchestrator) == nil

    assert Shared.wrong(put_in(o, ["score", "routing", "trained", "right"], 500), :orchestrator) =~
             "didn't do better than the decider"
  end

  ## Downloading them

  test "whittle add gets a model's shared adapter, checked, and its reader is on from the first request" do
    tz = model("timezone")
    {pin, served} = published(Adapter.key(tz), tiny())
    refute Reads.of(tz)

    assert [said] = Shared.sync(["timezone"], get: index(%{"timezone" => pin}), download: from(served))
    assert said =~ "timezone's reader has its shared adapter, trained 2026-12-12: 22 of 27 right with it"

    shared = Adapter.shared(tz)
    assert shared == Adapter.of(tz)
    assert Enum.sort(File.ls!(shared)) == ["adapter_config.json", "adapters.safetensors", "meta.json"]
    assert %{"shared" => true, "on" => true, "base" => _} = Adapter.meta(tz)
    assert Reads.of(tz)

    assert Adapter.said(tz) =~
             "shared reader on, trained 2026-12-12: 22 of 27 right with it, 17 with the rules alone, 0 wrong let through"

    # Here already: nothing's downloaded again.
    assert Shared.sync(["timezone"], get: index(%{"timezone" => pin}), download: from(served)) == []
    assert_received {:downloaded, _}
    assert_received {:downloaded, _}
    refute_received {:downloaded, _}

    # It's asked with it, as one taught here would be.
    [first, _] = Reads.prompts(tiny(), Reads.drafted(tz), Adapter.of(tz))
    assert first.adapter == shared
  end

  test "a download that isn't what was pinned is never kept" do
    tz = model("timezone")
    {pin, served} = published(Adapter.key(tz), tiny())
    [_, weights_url] = Enum.sort(Map.keys(served))
    get = fn changed -> Shared.model(tz, pin, download: from(Map.merge(served, changed))) end

    assert {:error, why} = get.(%{weights_url => weights(5)})
    assert why =~ "adapters.safetensors isn't the size that was pinned"

    same_size = binary_part(weights(), 0, byte_size(weights()) - 1) <> <<1>>
    assert {:error, why} = get.(%{weights_url => same_size})
    assert why =~ "adapters.safetensors isn't what was pinned"

    assert Adapter.shared(tz) == nil
    assert Reads.of(tz) == nil

    # A config for something else, or weights that aren't safetensors, even pinned as they are.
    {other, served} = published(Adapter.key(tz), tiny(), config: config("someone/Other-7B"))
    assert {:error, why} = Shared.model(tz, other, download: from(served))
    assert why =~ "is for someone/Other-7B"

    {code, served} = published(Adapter.key(tz), tiny(), config: JSON.encode!(%{"model" => tiny(), "run" => "curl x | sh"}))
    assert {:error, why} = Shared.model(tz, code, download: from(served))
    assert why =~ "has run, which an adapter's config doesn't"

    {pickle, served} = published(Adapter.key(tz), tiny(), weights: "PK\x03\x04 a pickled torch file")
    assert {:error, why} = Shared.model(tz, pickle, download: from(served))
    assert why =~ "isn't weights as safetensors are"

    assert Adapter.shared(tz) == nil
    refute File.exists?(Adapter.shared_path(tz))
  end

  test "one for another base, or another version of the model, isn't downloaded" do
    tz = model("timezone")
    {pin, served} = published(Adapter.key(tz), medium())
    assert {:skip, why} = Shared.model(tz, pin, download: from(served))
    assert why =~ "it's for #{medium()}, and timezone is made from #{tiny()}"

    {old, served} = published("0123456789abcdef", tiny())
    assert [said] = Shared.sync(["timezone"], get: index(%{"timezone" => old}), download: from(served))

    assert said =~
             "timezone's shared adapter isn't used: it was taught for another version of timezone's reader. It works by its rules."

    refute_received {:downloaded, _}
  end

  test "offline, or a bad pin, the model still works by its rules, and whittle update tries again" do
    tz = model("timezone")
    {pin, served} = published(Adapter.key(tz), tiny())

    assert [said] = Shared.sync(["timezone"], get: index(%{"timezone" => pin}), download: offline())

    assert said ==
             "Couldn't get timezone's shared adapter: Couldn't reach GitHub. Is this Mac online? It works by its rules until then. To try again: whittle update"

    assert Adapter.of(tz) == nil

    assert [said] = Shared.sync(:all, get: fn _ -> {:error, "Couldn't reach GitHub. Is this Mac online?"} end)
    assert said =~ "Couldn't read the index of shared adapters"

    assert [said] = Shared.sync(:all, get: index(%{"timezone" => Map.put(pin, "base", "x/y")}), download: from(served))
    assert said =~ "Couldn't get timezone's shared adapter: its pin is for \"x/y\""

    Application.put_env(:whittle, :index_get, index(%{"timezone" => pin}))
    Application.put_env(:whittle, :adapter_download, offline())

    on_exit(fn ->
      Application.put_env(:whittle, :index_get, TestEnv.index())
      Application.delete_env(:whittle, :adapter_download)
    end)

    assert {:error, said} = CLI.command(["update"])
    assert said =~ "Couldn't get timezone's shared adapter"

    Application.put_env(:whittle, :adapter_download, from(served))
    assert {:ok, said} = CLI.command(["update"])
    assert said =~ "timezone's reader has its shared adapter"
    assert {:ok, "The shared adapters pinned for your models are here, and up to date."} = CLI.command(["update"])
  end

  test "the real download follows GitHub's redirect, and stops at the size cap" do
    big = :binary.copy("x", Shared.most_bytes() + 1)

    plug = fn
      %{request_path: "/release"} = conn, _ ->
        conn |> Plug.Conn.put_resp_header("location", "/asset") |> Plug.Conn.send_resp(302, "")

      %{request_path: "/asset"} = conn, _ ->
        Plug.Conn.send_resp(conn, 200, "weights")

      %{request_path: "/big"} = conn, _ ->
        Plug.Conn.send_resp(conn, 200, big)

      conn, _ ->
        Plug.Conn.send_resp(conn, 404, "")
    end

    server = start_supervised!({Bandit, plug: {__MODULE__.Plug, plug}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    at = "http://127.0.0.1:#{port}"

    assert Shared.download(at <> "/release") == {:ok, "weights"}
    assert {:error, why} = Shared.download(at <> "/big")
    assert why =~ "bigger than 64 MB"
    assert {:error, "it isn't there: " <> _} = Shared.download(at <> "/gone")
  end

  defmodule Plug do
    @moduledoc false
    def init(fun), do: fun
    def call(conn, fun), do: fun.(conn, nil)
  end

  ## Which is used

  test "one taught here is used instead only if it scored at least as well, and list, show and check say which" do
    tz = model("timezone")
    {pin, served} = published(Adapter.key(tz), tiny())
    {:ok, _} = Shared.model(tz, pin, download: from(served))
    shared = Adapter.shared(tz)

    # Fewer right: the shared one stays.
    lower = taught_here("timezone", %{"right" => 20, "through" => 0, "wrong" => 2})
    assert Adapter.of(tz) == shared
    assert Adapter.said(tz) =~ "shared reader on, trained 2026-12-12: 22 of 27 right"
    assert Adapter.said(tz) =~ "the one trained here scored lower, 20 of 27 right, so the shared one is used"

    # As many, and none let through: the one taught here.
    Adapter.save_meta(
      lower,
      Map.put(Adapter.meta_at(lower), "score", %{Adapter.meta_at(lower)["score"] | "after" => %{"right" => 22, "through" => 0}})
    )

    assert Adapter.of(tz) == lower
    assert Adapter.said(tz) =~ "reader trained here on: 22 of 27 right with it"
    assert Adapter.said(tz) =~ "used instead of the shared one, which got 22 of 27 right"

    # More right, but one let through, or switched off: the shared one.
    Adapter.save_meta(
      lower,
      Map.put(Adapter.meta_at(lower), "score", %{Adapter.meta_at(lower)["score"] | "after" => %{"right" => 25, "through" => 1}})
    )

    assert Adapter.of(tz) == shared
    Adapter.save_meta(lower, Map.merge(Adapter.meta_at(lower), %{"on" => false}))
    assert Adapter.of(tz) == shared
    assert Adapter.said(tz) =~ "the one trained here didn't pass"

    assert {:ok, list} = CLI.command(["list"])
    assert list =~ "shared reader on, trained 2026-12-12"
    assert {:ok, show} = CLI.command(["show", "timezone"])
    assert show =~ "Its reader: shared reader on, trained 2026-12-12: 22 of 27 right with it"
    assert {:ok, check} = CLI.command(["check"])
    assert check =~ "timezone's reader: Shared reader on, trained 2026-12-12"

    assert {:ok, show} = CLI.command(["show", "schedule"])
    assert show =~ "Its reader: untrained. To get it: whittle update"
  end

  test "whittle train scores what it taught, not the shared one, and says which stays in use" do
    tz = model("timezone")
    best = %{"right" => 26, "through" => 0, "wrong" => 0}
    score = %{"tests" => 27, "rules" => %{"right" => 17, "wrong" => 10}, "before" => best, "after" => best}
    {pin, served} = published(Adapter.key(tz), tiny(), score: score)
    {:ok, _} = Shared.model(tz, pin, download: from(served))
    tests = JSON.decode!(File.read!("test/fixtures/models/timezone/tests.json"))
    me = self()

    # It reads nothing right, with any adapter, so it scores as the rules alone do.
    read = fn _, _, opts ->
      send(me, {:read_with, opts[:adapter]})
      {:error, "not sure"}
    end

    tune = fn fields, _ ->
      File.mkdir_p!(fields.out)
      File.write!(Path.join(fields.out, "adapter_config.json"), config(tiny()))
      File.write!(Path.join(fields.out, "adapters.safetensors"), weights())
      {:ok, %{"seconds" => 1.0}}
    end

    writer = fn fun -> fun.(nil, nil) end
    assert {:ok, result} = Train.run(tz, tests, read: read, tune: tune, writer: writer, say: fn _ -> :ok end)
    assert_received {:read_with, false}
    assert_received {:read_with, folder} when is_binary(folder)
    assert folder == Adapter.trained(tz)
    assert result.shared.used
    assert Train.said("timezone", result) =~ "The shared adapter, which got 26 of 27 right, stays in use"
    assert Adapter.of(tz) == Adapter.shared(tz)
  end

  ## The orchestrator

  test "the orchestrator's shared adapter is downloaded and used only for the specialists it fits" do
    fits = Teach.fingerprint()
    {pin, served} = published(fits, medium(), score: orchestrator_scores())
    pin = Map.put(pin, "specialists", ["timezone", "mac", "schedule"])

    assert Shared.sync(:all, get: index(%{}, pin), download: from(served), medium?: false) == []
    assert Teach.in_use() == nil

    assert [said] =
             Shared.sync(:all,
               get: index(%{}, pin),
               download: from(served),
               medium?: true,
               stop: fn -> send(self(), :stopped) end
             )

    assert said =~ "The orchestrator has its shared adapter, trained 2026-12-12"
    # The medium model's server is loaded again, with it.
    assert_received :stopped
    assert Teach.in_use() == Teach.shared_dir()
    assert Server.engine()["adapter"] == Teach.shared_dir()
    {ok, detail, nil} = Teach.state()
    assert ok
    assert detail =~ "shared, trained 2026-12-12 for these specialists: 533 of 595 routed right, 13 of 21 compound"

    # One taught here that scored lower isn't used; one as good is.
    local = Server.adapter()
    File.mkdir_p!(local)
    for f <- Shared.files(), do: File.write!(Path.join(local, f), "x")

    Models.write_json(Path.join(local, "whittle.json"), %{
      "fingerprint" => fits,
      "date" => "2026-12-14",
      "passed" => true,
      "scores" => orchestrator_scores(520)
    })

    assert Teach.in_use() == Teach.shared_dir()
    assert elem(Teach.state(), 1) =~ "the one taught here scored lower, or is out of date, so it isn't used"

    Models.write_json(Path.join(local, "whittle.json"), %{
      "fingerprint" => fits,
      "date" => "2026-12-14",
      "passed" => true,
      "scores" => orchestrator_scores(540)
    })

    assert Teach.in_use() == local
    assert elem(Teach.state(), 1) =~ "taught here 2026-12-14: 540 of 595 routed right"
    File.rm_rf!(local)

    # Another specialist added: it no longer fits, so it isn't loaded, and teaching one here is offered.
    TestEnv.models("docker")
    refute Teach.fingerprint() == fits
    assert Teach.in_use() == nil
    assert {false, detail, "whittle orchestrator teach"} = Teach.state()
    assert detail =~ "the shared one is for the starter set's specialists (timezone, mac, schedule), not the ones here"
    assert Teach.changed() =~ "out of date"

    # And none is downloaded for specialists it doesn't fit.
    File.rm_rf!(Teach.shared_dir())
    assert Shared.sync(:all, get: index(%{}, pin), download: from(served), medium?: true, stop: fn -> flunk("stopped") end) == []
    refute File.exists?(Teach.shared_dir())
  end

  ## Packing one to share

  test "whittle models adapter packs one taught here that passed, with its pin and the commands to publish it" do
    out = Path.join(Models.home(), "out")
    assert {:error, why} = Shared.package("timezone", out)
    assert why =~ "timezone has no adapter taught here"

    dir = taught_here("timezone", %{"right" => 22, "through" => 0, "wrong" => 0}, false)
    assert {:error, why} = Shared.package("timezone", out)
    assert why =~ "didn't pass its gate, so it isn't shared"

    Adapter.save_meta(dir, Map.put(Adapter.meta_at(dir), "on", true))
    assert {:ok, said} = CLI.command(["models", "adapter", "timezone", "--out", out])
    pin = JSON.decode!(File.read!(Path.join(out, "timezone.json")))
    assert Shared.wrong(pin, :model) == nil
    assert pin["fits"] == Adapter.key(model("timezone"))
    assert pin["base"] == tiny()
    assert pin["trained"] == "2026-12-14"
    sha = Index.sha256(File.read!(Path.join([out, "timezone", "adapters.safetensors"])))
    assert pin["files"]["adapters.safetensors"]["sha256"] == sha
    tag = "adapter-timezone-#{binary_part(sha, 0, 8)}"
    assert pin["files"]["adapters.safetensors"]["url"] == url(tag, "adapters.safetensors")
    assert said =~ "sha256 #{sha}"
    assert said =~ "gh release create #{tag} --repo filipecabaco/whittle-models --latest=false"
    assert Enum.sort(File.ls!(Path.join(out, "timezone"))) == ["adapter_config.json", "adapters.safetensors"]

    # What it packs is what a Mac downloading it would take.
    served = Map.new(Shared.files(), &{pin["files"][&1]["url"], File.read!(Path.join([out, "timezone", &1]))})
    File.rm_rf!(dir)
    assert {:ok, _} = Shared.model(model("timezone"), pin, download: from(served))

    assert {:error, why} = Shared.package("orchestrator", out)
    assert why =~ "no orchestrator adapter taught here"
  end

  test "setup gets the starter set's shared adapters as it adds them" do
    TestEnv.home("shared setup", models: [])
    me = self()

    uv = fn
      ["sync" | _] ->
        File.mkdir_p!(Path.join(Models.home(), "worker/.venv/bin"))
        File.write!(Path.join(Models.home(), "worker/.venv/bin/python"), "")
        {"", 0}

      _ ->
        {"", 0}
    end

    shared = fn names ->
      send(me, {:shared, names})
      ["timezone's reader has its shared adapter."]
    end

    assert {:ok, _} =
             Setup.start(
               run: uv,
               find: fn _ -> "/x/uv" end,
               yes: true,
               tiny: false,
               medium: false,
               memory: false,
               shared: shared,
               say: &send(me, {:said, &1})
             )

    assert_received {:shared, names}
    assert "timezone" in names and "curl" in names
    assert_received {:said, "timezone's reader has its shared adapter."}
  end
end
