for app <- [:req, :bandit], do: {:ok, _} = Application.ensure_all_started(app)
# No test starts a real model server.
Application.put_env(:whittle, :serve_sh, "/usr/bin/false")
# Nor notes what it asks in whittle.db, but those about it (see Whittle.StatsTest).
Application.put_env(:whittle, :stats, false)
# Nor has macOS read a picture, but those about it (see Whittle.ScanTest), as CI is Linux too.
Application.put_env(:whittle, :scan, false)
System.put_env("WHITTLE_HOME", Path.join(System.tmp_dir!(), "whittle_test_#{System.pid()}"))
# Nor looks a name up, finds a model you've downloaded, or your skills.
Application.put_env(:whittle, :resolve, fn _ -> [] end)
# Nor does a search wait, between one and the next or before it's tried again.
Application.put_env(:whittle, :search_waits, [0, 0])
Application.put_env(:whittle, :search_gap, 0)
Application.put_env(:whittle, :home, Path.join(System.get_env("WHITTLE_HOME"), "home"))
System.put_env("HF_HOME", Path.join(System.get_env("WHITTLE_HOME"), "hf"))
# Nor does a change go ahead without asking, but in auto mode's own tests.
{:ok, _} = Whittle.Auto.set(false)
ExUnit.after_suite(fn _ -> File.rm_rf!(System.get_env("WHITTLE_HOME")) end)

defmodule Whittle.TestEnv do
  @moduledoc "What a test changes in the environment, put back once it's over."
  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc """
  A WHITTLE_HOME of the test's own, in a fresh folder that's removed after. It
  has the starter set added, as `whittle setup` would, unless `models:` says
  which, such as `models: []` for none.
  """
  def home(name, opts \\ []) do
    dir = Path.join(System.tmp_dir!(), "#{name} test #{System.unique_integer([:positive])}")
    put(%{"WHITTLE_HOME" => dir})
    on_exit(fn -> File.rm_rf!(dir) end)
    models(Keyword.get(opts, :models, Whittle.Setup.starter()))
    # What asks is tested with everything asking; auto mode's own tests turn it on.
    {:ok, _} = Whittle.Auto.set(opts[:auto] == true)
    dir
  end

  # A copy of the shared models in filipecabaco/whittle-models that the tests use, kept as it
  # was, so a change there doesn't change what Whittle is tested with. That repository's CI
  # checks the models themselves, with `whittle models check`.
  @models Path.expand("fixtures/models", __DIR__)

  @doc """
  Adds models from test/fixtures/models to the WHITTLE_HOME in use, as
  `whittle add FOLDER/` would. Whittle has none of its own, so a test that
  needs one adds it. Nothing goes online, and nothing a lab uses is installed.
  """
  def models(names \\ Whittle.Setup.starter()) do
    for name <- List.wrap(names) do
      {:ok, [model]} = Whittle.Share.fetch(Path.join(@models, name) <> "/")
      {:ok, _} = Whittle.Share.add(model, lab: :agreed, run: fn _, _, _ -> {"", 0} end, npm: fn _ -> {:ok, "npm"} end)
      name
    end
  end

  @doc """
  The index of shared models, as if test/fixtures/models were listed, with
  the recipes in test/fixtures/large, the eval suites in test/fixtures/evals, and
  a `get` for `Whittle.Index` that reads them from here. Nothing goes online.
  """
  def index do
    commit = String.duplicate("0", 40)

    entries =
      for dir <- Path.wildcard(Path.join(@models, "*")), File.dir?(dir) do
        {:ok, files} = Whittle.Folder.read(dir)
        name = Path.basename(dir)
        {text, rest} = Map.pop(files, "model.json")
        Whittle.Index.entry(text, Whittle.Index.upstream(), commit, "models/#{name}/model.json", "filipecabaco", rest)
      end

    # And the recipes for large models in test/fixtures/large, as whittle-models' large/ is listed.
    large =
      for file <- Enum.sort(Path.wildcard(Path.expand("fixtures/large/*.json", __DIR__))), do: JSON.decode!(File.read!(file))

    # And the eval suites in test/fixtures/evals, as whittle-models' evals/ is listed.
    evals_dir = Path.expand("fixtures/evals", __DIR__)

    evals =
      for file <- Enum.sort(Path.wildcard(Path.join(evals_dir, "*.json"))) do
        name = Path.basename(file, ".json")
        Whittle.Index.eval_entry(File.read!(file), name, Whittle.Index.upstream(), commit, "filipecabaco")
      end

    list = Whittle.Index.format(%{"models" => Enum.sort_by(entries, & &1["name"]), "large" => large, "evals" => evals})
    prefix = "https://raw.githubusercontent.com/#{Whittle.Index.upstream()}/#{commit}/models/"
    evals_prefix = "https://raw.githubusercontent.com/#{Whittle.Index.upstream()}/#{commit}/evals/"

    fn url ->
      cond do
        url == Whittle.Index.url() -> {:ok, list}
        String.starts_with?(url, prefix) -> File.read(Path.join(@models, String.replace_prefix(url, prefix, "")))
        String.starts_with?(url, evals_prefix) -> File.read(Path.join(evals_dir, String.replace_prefix(url, evals_prefix, "")))
        true -> {:error, "Tests don't go online: #{url}"}
      end
    end
  end

  @doc "Sets environment variables until the test is over."
  def put(env) do
    old = Map.new(env, fn {k, _} -> {k, System.get_env(k)} end)
    System.put_env(env)
    on_exit(fn -> for {k, v} <- old, do: if(v, do: System.put_env(k, v), else: System.delete_env(k)) end)
  end

  @doc "A model for an iPhone, made from the Mac's fixture: it reads the phone instead."
  def phone_model(changes \\ %{}) do
    Path.join([Path.expand("fixtures/models", __DIR__), "mac", "model.json"])
    |> File.read!()
    |> JSON.decode!()
    |> Map.merge(%{
      "name" => "iphone",
      "about" => "this iPhone: its battery, storage and steps",
      "devices" => ["iphone"],
      "format" => 2,
      "words" => ["iphone", "phone"],
      "names" => ["iphone", "phone", "battery", "steps"],
      "commands" => [
        %{"name" => "battery", "about" => "battery left", "read" => ["battery"]},
        %{"name" => "steps", "about" => "steps today", "read" => ["steps"]}
      ],
      "examples" => [["how much battery is left", "battery"], ["how many steps have I taken", "steps"]]
    })
    |> Map.merge(changes)
  end
end

defmodule Whittle.FakeLarge do
  @moduledoc """
  The large model, as a server that answers "Hello", streamed when asked. It tells the
  test what it was asked, as `{:large, body}`, and `:gone` once whoever asked
  has gone. Asked to wait, it keeps writing until then.
  """
  import Plug.Conn

  @doc "Starts it, and has it be the large model, until the test is over."
  def start do
    server = ExUnit.Callbacks.start_supervised!({Bandit, plug: {__MODULE__, self()}, port: 0, ip: :loopback, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, _} = Whittle.Teacher.add("big", "openai", at: "http://127.0.0.1:#{port}/v1", model: "big")
  end

  def init(test), do: test

  def call(%{path_info: ["v1", "models"]} = conn, _), do: send_resp(conn, 200, ~s({"data":[]}))

  def call(conn, test) do
    {:ok, body, conn} = read_body(conn)
    asked = JSON.decode!(body)
    send(test, {:large, asked})

    # As a real server does, it streams only when asked to.
    if asked["stream"] == true do
      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
      wait? = inspect(List.last(asked["messages"])["content"]) =~ "wait"
      write(conn, test, wait?, ["Hel", "lo"])
    else
      reply = %{choices: [%{index: 0, message: %{role: "assistant", content: "Hello"}, finish_reason: "stop"}]}
      conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(reply))
    end
  end

  # As a real server does, it says when it's done.
  defp write(conn, _, _, []) do
    case chunk(conn, "data: [DONE]\n\n") do
      {:ok, conn} -> conn
      {:error, _} -> conn
    end
  end

  defp write(conn, test, wait?, [part | rest]) do
    case chunk(conn, "data: #{JSON.encode!(%{choices: [%{delta: %{content: part}}]})}\n\n") do
      {:ok, conn} ->
        if wait?, do: Process.sleep(50)
        write(conn, test, wait?, if(wait?, do: rest ++ [part], else: rest))

      {:error, _} ->
        send(test, :gone)
        conn
    end
  end
end

# The shared index is test/fixtures/models, and the starter set is added, as `whittle setup` would.
Application.put_env(:whittle, :index_get, Whittle.TestEnv.index())
Whittle.TestEnv.models()

ExUnit.start()
# Nor starts Whittle serving on its own.
System.put_env("WHITTLE_NO_SERVE", "1")
