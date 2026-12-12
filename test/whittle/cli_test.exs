defmodule Whittle.CLITest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Whittle.CLI

  # The requests in the README, and the model each is for.
  @examples [
    {"what time is 3pm in tokyo in lisbon", "timezone"},
    {"what time is it in tokyo", "timezone"},
    {"name and age as json from: Ana is 30", "to-json"},
    {"which docker containers are running", "docker"}
  ]

  setup do
    Whittle.TestEnv.home("cli")
    :ok
  end

  test "run and route agree on the README's examples" do
    for {request, model} <- @examples do
      routed = capture_io(fn -> capture_io(:stderr, fn -> CLI.main(["route", request]) end) end)
      assert String.trim(routed) == model
      assert CLI.run_model(request, sort: fn r -> flunk("#{r} is plain, so nothing need sort it") end) == model
    end
  end

  test "--model still says which" do
    assert CLI.run_model("name and age as json from: Ana is 30", model: "shell-helper") == "shell-helper"
  end

  test "large models are set with whittle large, and the sizes with whittle engine" do
    said = fn argv -> capture_io(fn -> CLI.main(argv) end) |> String.trim() end
    help = said.(["help"])
    assert help =~ "whittle large add NAME KIND MODEL [--at URL] [--port N] [--key-from FILE]"
    assert help =~ "whittle large default NAME" and help =~ "remove NAME"
    refute help =~ "engine large"
    refute help =~ "whittle teacher"

    assert said.(["large"]) =~ "None yet. Add one, and Whittle starts it when it's wanted: whittle large add"
    assert said.(["large", "add", "qwen", "mlx", "mlx-community/Qwen3.5-9B-MLX-4bit"]) =~ "It's the default."
    assert said.(["large", "add", "big", "llama.cpp", "org/big-GGUF:Q4_K_M", "--port", "9200"]) =~ ":9200/v1"
    assert said.(["large", "default", "big"]) == "big is the default large model."
    assert said.(["large"]) =~ "big: llama.cpp with org/big-GGUF:Q4_K_M, at http://127.0.0.1:9200/v1 (default)"
    assert said.(["large", "remove", "big"]) == "Removed big. qwen is the default now."

    # The old way is gone, and says where it went.
    assert {:error, "Say which size: " <> why} = Whittle.Engine.put("large", "off")
    assert why =~ "whittle large add"
    # The small sizes are as they were.
    assert said.(["engine", "tiny", "llama.cpp", "org/m-GGUF:Q8_0"]) =~
             "tiny runs on llama.cpp with org/m-GGUF:Q8_0, at http://127.0.0.1:8091/v1"

    assert said.(["engine", "tiny", "mlx"]) == "tiny runs on MLX."
    assert said.(["engine"]) =~ "tiny: MLX"
  end

  # `whittle search` finds shared models, so where the agent searches the web is `websearch`.
  test "websearch sets where the agent searches the web" do
    said = fn argv -> capture_io(fn -> CLI.main(argv) end) |> String.trim() end
    help = said.(["help"])
    assert help =~ "whittle search [WORDS]" and help =~ "whittle websearch URL"
    refute help =~ "whittle search URL"

    assert said.(["websearch"]) == "The agent searches with DuckDuckGo."
    assert said.(["websearch", "https://searx.example/"]) =~ "searches with https://searx.example/"
    assert said.(["websearch"]) == "The agent searches with https://searx.example."
    assert said.(["websearch", "duckduckgo"]) == "The agent searches with DuckDuckGo."
    assert Whittle.ACP.Web.searxng() == nil
  end
end
