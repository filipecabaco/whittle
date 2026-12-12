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

  test "run --why and run agree on the README's examples" do
    for {request, model} <- @examples do
      routed = capture_io(fn -> capture_io(:stderr, fn -> CLI.main(["run", request, "--why"]) end) end)
      assert String.trim(routed) == model
      assert CLI.run_model(request, sort: fn r -> flunk("#{r} is plain, so nothing need sort it") end) == model
    end
  end

  test "--why says why, and JSON is for jq, from a file or from stdin only when asked" do
    said = fn argv, input ->
      capture_io(:stderr, fn -> send(self(), {:out, capture_io(input, fn -> CLI.main(argv) end)}) end)
      |> then(fn why -> {receive(do: ({:out, out} -> String.trim(out))), why} end)
    end

    assert {"timezone", why} = said.(["run", "what time is it in tokyo", "--why"], "")
    assert why =~ "It needs no model."

    file = Path.join(System.tmp_dir!(), "whittle-cli-#{System.unique_integer([:positive])}.json")
    File.write!(file, ~s({"users": [{"name": "Ada"}]}))
    on_exit(fn -> File.rm(file) end)
    assert {"jq", why} = said.(["run", "how many users", "--file", file, "--why"], "")
    assert why =~ "JSON"
    assert {"jq", _} = said.(["run", "how many users", "--file", "-", "--why"], ~s([1, 2]))

    assert {"shell-helper", "It was named." <> _} =
             said.(["run", "how many", "--file", file, "--model", "shell-helper", "--why"], "")

    # Without --file -, what's waiting on stdin isn't read.
    assert {"timezone", _} = said.(["run", "what time is it in tokyo", "--why"], ~s([1, 2]))

    assert {:ok, json} = JSON.decode(elem(said.(["run", "how many", "--file", file, "--why", "--json"], ""), 0))
    assert json["model"] == "jq"
  end

  test "list shows models by what they're for, and show says what one is" do
    said = fn argv -> capture_io(fn -> CLI.main(argv) end) |> String.trim() end
    list = said.(["list"])
    assert list =~ "Pick apart or tidy data"
    assert list =~ ~r/to-json +medium model/

    shown = said.(["show", "to-json"])
    assert shown =~ "to-json: Turn text into JSON"
    assert shown =~ "Examples\n  name, age and city from"
    assert shown =~ "Checked: code, json, grounded"
    assert shown =~ "Score: "
    assert said.(["show", "jq"]) =~ "Use it with: whittle run"
  end

  test "with no models added, nothing is assumed: list, run and check say so" do
    Whittle.TestEnv.home("cli empty", models: [])
    said = fn argv -> capture_io(fn -> CLI.main(argv) end) |> String.trim() end
    assert said.(["list"]) == "No models have been added. To add the starter set: whittle setup"
    assert {:ok, check} = CLI.command(["check"])
    assert check =~ "Models\n  Not yet  Models: None added. Whittle has none of its own\n           Next: whittle setup"

    # What a model would have taken is left for a larger one, and JSON isn't picked from.
    for request <- ["what time is it in tokyo", "which docker containers are running", "turn this into json: Ana, 30"],
        do: assert(CLI.run_model(request, sort: fn _ -> nil end) == nil, request)

    assert {:error, "docker doesn't run commands."} = CLI.command(["run", "x", "--model", "docker", "--command", "list"])

    # Added, it's routed as before.
    Whittle.TestEnv.models("timezone")
    assert CLI.run_model("what time is it in tokyo") == "timezone"
  end

  test "the guide ends with the looks, and gives one's rules" do
    said = fn argv -> capture_io(fn -> CLI.main(argv) end) |> String.trim() end
    guide = said.(["guide"])
    assert guide =~ "whittle guide look NAME"
    assert guide =~ "linear: Like Linear's"
    assert said.(["guide", "look", "vercel"]) =~ "# vercel"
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

  test "help groups the settings, and run takes what do did" do
    help = capture_io(fn -> CLI.main(["help"]) end)
    [_, settings] = String.split(help, "\nSettings\n")
    [settings, _] = String.split(settings, "\nSet up\n")
    for word <- ["whittle engine", "whittle large", "whittle websearch", "whittle folders"], do: assert(settings =~ word)
    refute help =~ "whittle do " or help =~ "whittle missed" or help =~ "whittle teach" or help =~ "whittle forget"
    assert help =~ "--yes" and help =~ "--command NAME"

    assert {:error, "There's no command called do" <> _} = CLI.command(["do", "which containers are running"])
    # Settling a command is for a model that runs them, so it's planned as `do` planned it.
    assert {:error, "shell-helper doesn't run commands."} =
             CLI.command(["run", "x", "--model", "shell-helper", "--command", "list", "--json"])
  end

  test "retro lists the missed requests by number, and teaches, starts or forgets them" do
    for r <- ["Frobnicate the wombat", "Explain monads to a cat", "Sing me the blues"], do: Whittle.Missed.add(r)

    said = capture_io(fn -> assert {:ok, _} = CLI.command(["retro"]) end)
    assert said =~ "Requests no model was right for"
    assert said =~ ~r/1  Frobnicate the wombat/
    assert said =~ "whittle retro teach NAME 1 2"

    assert {:ok, json} = CLI.command(["retro", "--json"])
    assert %{"missed" => [[%{"id" => _, "request" => _, "count" => 1} | _] | _]} = JSON.decode!(json)

    assert {:ok, "shell-helper now takes" <> _} = CLI.command(["retro", "teach", "shell-helper", "1"])

    assert {:ok, "Started cat-tutor from 1 request." <> _} =
             CLI.command(["retro", "new", "cat-tutor", "2", "--about", "Explain things to cats"])

    CLI.command(["retro", "forget", "3"])
    assert Whittle.Missed.load() == []
  end

  # retro's own words always win. A model named like one is reached with --model.
  test "a model named like a retro word is tuned with --model" do
    for word <- ~w(teach new forget undo clear) do
      if word != "clear", do: assert({:error, "Try: whittle retro " <> _} = CLI.command(["retro", word]))
      assert {:error, why} = CLI.command(["retro", "--model", word])
      refute why =~ "Try: whittle retro"
    end

    assert {:error, "Try: whittle retro new" <> _} = CLI.command(["retro", "new", "x", "1"])
    assert {:error, "Try: whittle retro teach" <> _} = CLI.command(["retro", "teach", "shell-helper"])
  end
end
