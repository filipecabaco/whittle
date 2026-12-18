defmodule Whittle.EngineTest do
  use ExUnit.Case, async: false
  alias Whittle.{Engine, Models, Worker}

  # Answers as an OpenAI-style server would, and tells the test what it was asked.
  defmodule Fake do
    @behaviour Plug
    def init(test), do: test
    def call(%{path_info: ["v1", "models"]} = conn, _), do: Plug.Conn.send_resp(conn, 200, ~s({"data":[]}))
    def call(%{path_info: ["tokenize"]} = conn, _), do: Plug.Conn.send_resp(conn, 200, ~s({"tokens":[1]}))

    def call(conn, test) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      asked = JSON.decode!(body)
      send(test, {:asked, asked})
      # Like splash, it won't say how likely when told to be plain.
      plain? = String.starts_with?(hd(asked["messages"])["content"], "Plain.")

      reply =
        if asked["logprobs"] && not plain? do
          top = [%{token: "B", logprob: :math.log(0.6)}, %{token: " A", logprob: :math.log(0.2)}, %{token: "x", logprob: -1}]
          %{choices: [%{message: %{content: "B"}, logprobs: %{content: [%{top_logprobs: top}]}}]}
        else
          %{choices: [%{message: %{content: "<think>hmm</think> said: " <> List.last(asked["messages"])["content"]}}]}
        end

      if asked["logprobs"] && plain?,
        do: Plug.Conn.send_resp(conn, 400, ~s({"error":"no logprobs"})),
        else: conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(200, JSON.encode!(reply))
    end
  end

  # Wants Whittle's key, as a server Whittle starts does.
  defmodule Keyed do
    @behaviour Plug
    def init(test), do: test

    def call(conn, test) do
      send(test, {:key, Plug.Conn.get_req_header(conn, "authorization")})

      cond do
        Plug.Conn.get_req_header(conn, "authorization") != ["Bearer " <> Engine.key()] -> Plug.Conn.send_resp(conn, 401, "")
        conn.path_info == ["tokenize"] -> Plug.Conn.send_resp(conn, 200, ~s({"tokens":[1]}))
        true -> Fake.call(conn, test)
      end
    end
  end

  setup do
    Whittle.TestEnv.home("engine")
    {:ok, server} = Bandit.start_link(plug: {Fake, self()}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    {:ok, at: "http://127.0.0.1:#{port}/v1", port: port}
  end

  defp tiny, do: Models.base(%{"size" => "tiny"})

  test "each size runs on MLX until it's moved, and back" do
    assert Engine.said() =~ "tiny: MLX"
    assert {:ok, _} = Engine.put("tiny", "llama.cpp", model: "org/m-GGUF:Q8_0")
    assert Engine.said() =~ "tiny: llama.cpp with org/m-GGUF:Q8_0, at http://127.0.0.1:8091/v1"
    assert ["llama-server", "-hf", "org/m-GGUF:Q8_0" | rest] = Engine.start(Engine.all()["tiny"])
    assert "--offline" in rest and "127.0.0.1" in rest
    assert {:ok, _} = Engine.put("tiny", "mlx")
    assert Engine.all() == %{}
  end

  test "what it's given is checked" do
    assert {:error, "Say which size" <> _} = Engine.put("huge", "mlx")
    assert {:error, "Say which engine" <> _} = Engine.put("tiny", "nope")
    assert {:error, "Say which model" <> _} = Engine.put("tiny", "splash")
    assert {:error, "Give an address on this Mac" <> _} = Engine.put("tiny", "openai", at: "https://example.com/v1")
  end

  test "training, trained models and other bases stay on MLX", %{at: at} do
    Engine.put("tiny", "openai", at: at)
    assert {:server, _} = Engine.which("generate", %{model: tiny()})
    assert :mlx = Engine.which("train", %{model: tiny()})
    assert :mlx = Engine.which("generate", %{model: tiny(), adapter: "/some/adapter"})
    assert :mlx = Engine.which("generate", %{model: "someone/else"})
    assert :mlx = Engine.which("generate", %{model: Models.base(%{"size" => "medium"})})
    assert {:error, "This needs MLX" <> _} = Worker.call(nil, "train", %{model: tiny()})
  end

  test "writing goes to the server, the likeliest word each time, without thoughts", %{at: at} do
    Engine.put("tiny", "openai", at: at, model: "small-one")
    fields = %{model: tiny(), instructions: "Be brief.", examples: [["hi", "hello"]], inputs: ["one", "two"], most: 9}

    assert {:ok, %{"texts" => ["said: one", "said: two"]}} = Worker.call(nil, "generate", fields)
    assert_received {:asked, %{"model" => "small-one", "temperature" => 0, "max_tokens" => 9, "messages" => messages}}

    assert [%{"role" => "system", "content" => "Be brief."}, %{"content" => "hi"}, %{"content" => "hello"}, %{"content" => "one"}] =
             messages
  end

  test "a label is picked by the likeliest letter", %{at: at} do
    Engine.put("tiny", "openai", at: at)
    labels = [%{"name" => "bug", "description" => "broken"}, %{"name" => "idea", "description" => "new"}]

    fields = %{
      model: tiny(),
      instructions: "Sort it.",
      labels: labels,
      examples: [["it crashed", "bug"]],
      inputs: ["add dark mode"]
    }

    assert {:ok, %{"results" => [%{"label" => "idea", "confidence" => 0.75}]}} = Worker.call(nil, "predict", fields)
    assert_received {:asked, %{"max_tokens" => 1, "messages" => [%{"content" => system}, _, %{"content" => "A"}, _]}}
    assert system =~ "A. bug: broken\nB. idea: new"
  end

  test "a server that won't say how likely is asked only once for many", %{at: at} do
    Engine.put("tiny", "openai", at: at)
    labels = [%{"name" => "bug", "description" => "broken"}, %{"name" => "idea", "description" => "new"}]
    fields = %{model: tiny(), instructions: "Plain.", labels: labels, inputs: ["one", "two", "three"]}

    assert {:ok, %{"results" => [_, _, _]}} = Worker.call(nil, "predict", fields)
    assert_received {:asked, %{"logprobs" => true}}
    refute_received {:asked, %{"logprobs" => true}}
  end

  test "a server that says nothing of how likely: what it said" do
    assert {1, +0.0} = Engine.OpenAI.pick(%{"message" => %{"content" => "B"}}, ["A", "B"])
  end

  test "the servers Whittle starts get a key that only you can read, and never on the command line" do
    Engine.put("tiny", "llama.cpp", model: "org/m-GGUF:Q8_0")
    Engine.put("medium", "splash", model: "org/m-GGUF:Q4_K_M")
    key = Engine.key()
    assert byte_size(key) >= 32 and Engine.key() == key
    file = Path.join(Models.home(), "engine-key")
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600

    for {size, name} <- [{"tiny", ~c"LLAMA_API_KEY"}, {"medium", ~c"SPLASH_API_KEY"}] do
      engine = Engine.all()[size]
      assert Engine.env(engine) == [{name, String.to_charlist(key)}]
      refute Enum.any?(Engine.start(engine), &(&1 =~ key))
      assert Engine.auth(engine) == [auth: {:bearer, key}]
    end
  end

  test "a server at Whittle's port that answers without the key is sent nothing", %{port: port} do
    for kind <- ["llama.cpp", "splash"] do
      Engine.put("tiny", kind, model: "org/m-GGUF:Q8_0", port: port)
      assert {:error, "Something else is already at" <> _} = Worker.call(nil, "generate", %{model: tiny(), inputs: ["secret"]})
      refute_received {:asked, _}
    end
  end

  test "one that wants the key, and only the right one, is used, and every request carries it" do
    {:ok, server} = Bandit.start_link(plug: {Keyed, self()}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    for kind <- ["llama.cpp", "splash"] do
      Engine.put("tiny", kind, model: "org/m-GGUF:Q8_0", port: port)
      assert {:ok, %{"texts" => ["said: one"]}} = Worker.call(nil, "generate", %{model: tiny(), inputs: ["one"]})
      assert_received {:asked, _}
      right = "Bearer " <> Engine.key()
      assert [[], ["Bearer " <> _ = wrong], [^right] | rest] = keys()
      refute wrong == right
      assert rest != [] and Enum.all?(rest, &(&1 == [right]))
    end
  end

  defp keys do
    receive do
      {:key, key} -> [key | keys()]
    after
      0 -> []
    end
  end

  test "a server you run can be given a key from a file", %{at: at} do
    file = Path.join(Models.home(), "my-key")
    Models.write(file, "abc\n", private: true)
    assert {:error, "There's no file" <> _} = Engine.put("tiny", "openai", at: at, key_from: file <> "x")
    assert {:ok, said} = Engine.put("tiny", "openai", at: at, key_from: file)
    assert said =~ "with the key in"
    assert Engine.auth(Engine.all()["tiny"]) == [auth: {:bearer, "abc"}]
    assert Engine.auth(%{"kind" => "openai", "at" => at}) == []
  end

  test "nothing there, and nothing to start, says so" do
    Engine.put("tiny", "openai", at: "http://127.0.0.1:9/v1")
    assert {:error, "Nothing answers at" <> _} = Worker.call(nil, "generate", %{model: tiny(), inputs: ["x"]})
  end

  test "what's left of an earlier job isn't taken for the next one's answer" do
    # Stands in for the model process: it answers each request with its own id.
    script = ~S"""
    while read -r l; do
      id=$(echo "$l" | sed -E 's/.*"id":([0-9]+).*/\1/')
      echo "{\"id\":$id,\"ok\":true,\"said\":\"mine\"}"
    done
    """

    port = Port.open({:spawn_executable, "/bin/sh"}, [:binary, :exit_status, {:line, 10_000}, args: ["-c", script]])

    # An answer to one that stopped, or took too long, comes in late.
    send(self(), {port, {:data, {:eol, ~s({"id":1,"ok":true,"said":"someone else's"})}}})
    send(self(), {port, {:data, {:eol, ~s({"id":1,"event":"progress"})}}})

    assert {:ok, %{"said" => "mine"}} = Worker.call(port, "ping", %{}, fn e -> flunk("not this job's: #{inspect(e)}") end)
    Port.close(port)
  end

  test "a model server another Whittle of yours started is known by what started it, wherever its priv is" do
    me = "#{File.stat!(System.user_home!()).uid}"
    serve = Whittle.Host.in_priv(Engine.serve_sh())
    launcher = &"/bin/bash /var/folders/x/T/ampoule-#{&1}/whittle/priv/keep.sh 3600 #{serve} 8093 /py -m mlx_lm.server"

    table = %{
      # Two Whittles, each with priv in a folder of its own, one as Ampoule packs it.
      10 => %{ppid: 1, uid: me, command: launcher.(111)},
      11 => %{ppid: 1, uid: me, command: String.replace(launcher.(222), "/whittle/priv/", "/.ampoule/priv/whittle-0.1.0/")},
      # Someone else's, another port, and one that only mentions it.
      12 => %{ppid: 1, uid: "0", command: launcher.(333)},
      13 => %{ppid: 1, uid: me, command: String.replace(launcher.(444), " 8093 ", " 8094 ")},
      14 => %{ppid: 1, uid: me, command: "grep " <> launcher.(555)},
      15 => %{ppid: 1, uid: me, command: "/bin/bash /tmp/keep.sh 3600 #{serve} 8093 x"},
      16 => %{ppid: 1, uid: me, command: "/bin/bash /x/priv/until_closed.sh none #{serve} 8093 x"},
      # This Whittle, which says who "you" are.
      String.to_integer(System.pid()) => %{ppid: 1, uid: me, command: "beam.smp"}
    }

    assert Enum.sort(Engine.launched(8093, table)) == [10, 11]
    assert [%{port: 8093, idle: 3600}, %{port: 8094, idle: 3600}] = Engine.kept(table)
  end

  test "mlx is told the cache its model was downloaded to, even when Whittle's is another" do
    dir = Path.join(System.tmp_dir!(), "hub #{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    model = "org/m-MLX"
    snapshots = Path.join([dir, "first/hub/models--org--m-MLX/snapshots"])
    File.mkdir_p!(snapshots)

    Whittle.TestEnv.put(%{"HF_HOME" => Path.join(dir, "first"), "HF_HUB_CACHE" => ""})
    assert {:ok, engine} = Engine.build("mlx", model: model, port: 8093)
    assert engine["hub"] == Path.join(dir, "first/hub")
    assert Engine.env(engine) == [{~c"HF_HUB_CACHE", String.to_charlist(engine["hub"])}]

    # Started from somewhere with another cache, it still finds it.
    Whittle.TestEnv.put(%{"HF_HOME" => Path.join(dir, "second")})
    assert Engine.env(engine) == [{~c"HF_HUB_CACHE", String.to_charlist(Path.join(dir, "first/hub"))}]
    assert Engine.env(Map.delete(engine, "hub")) == []

    # XDG_CACHE_HOME counts, as it does for huggingface_hub.
    System.delete_env("HF_HOME")
    Whittle.TestEnv.put(%{"XDG_CACHE_HOME" => dir})
    File.mkdir_p!(Path.join(dir, "huggingface/hub/models--org--m-MLX/snapshots"))
    assert Engine.hub() == Path.join(dir, "huggingface/hub")
    assert Engine.hub(model) == Engine.hub()
  end

  test "how long a model server stays loaded unused is one setting, in minutes" do
    assert Engine.idle() == 60
    assert {:ok, _} = Engine.idle("15")
    assert Engine.idle() == 15
    assert Engine.said() =~ "stops after 15 unused minutes"
    assert {:error, "Give the minutes" <> _} = Engine.idle("0")
    assert {:error, _} = Engine.idle("soon")
  end

  test "who listens at a port is read from netstat, at any address, whatever the program's called" do
    out = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options
    tcp4       0      0  127.0.0.1.8089         *.*                    LISTEN                 0            0  131072  131072       python3.13:12127  00000 00000006
    tcp46      0      0  *.8089                 *.*                    LISTEN                 0            0  131072  131072  Some App Helper:4242  00000 00000006
    tcp6       0      0  ::1.8090               *.*                    LISTEN                 0            0  131072  131072            nc:77  00000 00000006
    tcp4       0      0  127.0.0.1.8089         127.0.0.1.61201        ESTABLISHED          666          263  408128  146988       beam.smp:27909  00102 0000008c
    tcp4       0      0  127.0.0.1.18089        *.*                    LISTEN                 0            0  131072  131072       python3.13:555  00000 00000006
    """

    assert Engine.netstat_listening(out, 8089) == [12127, 4242]
    assert Engine.netstat_listening(out, 8090) == [77]
    assert Engine.netstat_listening(out, 9000) == []
  end

  test "a netstat that doesn't name the process leaves it to lsof" do
    out = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)      rhiwat  shiwat    pid   epid  state  options
    tcp4       0      0  127.0.0.1.8089         *.*                    LISTEN       131072  131072  12127      0 00000 00000006
    """

    assert Engine.netstat_listening(out, 8089) == :unknown
  end
end
