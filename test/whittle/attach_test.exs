defmodule Whittle.AttachTest do
  use ExUnit.Case
  alias Whittle.{Attach, TestEnv}

  # Their settings are in a folder of the test's own, never yours.
  setup do
    home = TestEnv.home("attach", models: [])
    TestEnv.put(%{"XDG_CONFIG_HOME" => Path.join(home, "config"), "PI_CODING_AGENT_DIR" => Path.join(home, "pi")})
    {:ok, _} = Whittle.Teacher.add("qwen", "openai", at: "http://127.0.0.1:1/v1", model: "qwen")
    %{home: home}
  end

  defp yes(_), do: true
  defp no(_), do: false
  defp opencode, do: Path.join([System.get_env("XDG_CONFIG_HOME"), "opencode", "opencode.json"])
  defp pi(file), do: Path.join(System.get_env("PI_CODING_AGENT_DIR"), file)

  test "raycast points to Whittle Assistant's installer, or its own command once it's installed" do
    said = Attach.raycast(fn _ -> nil end)
    assert said =~ "curl -fsSL https://filipecabaco.github.io/whittle-assistant/install.sh | sh"
    assert said =~ "https://github.com/filipecabaco/whittle-assistant"
    refute said =~ "whittle-apps"
    refute said =~ "Documents"

    assert Attach.raycast(fn "whittle-assistant" -> "/usr/local/bin/whittle-assistant" end) =~ "whittle-assistant raycast"
    assert {:ok, ^said} = with_no_assistant(fn -> Whittle.CLI.command(["attach", "raycast"]) end)
  end

  defp with_no_assistant(fun) do
    TestEnv.put(%{"PATH" => "/usr/bin:/bin"})
    fun.()
  end

  test "needs a large model" do
    Whittle.Teacher.remove("qwen")
    assert {:error, "Whittle has no large model" <> _} = Attach.run("opencode", ask: &yes/1)
    refute File.exists?(opencode())
  end

  test "asks first, and changes nothing unless it's agreed to, or nobody's there to agree" do
    assert {:ok, "Nothing was changed."} = Attach.run("opencode", ask: &no/1)
    assert {:error, said} = Attach.run("opencode", ask: nil)
    assert said =~ "+ adds provider.whittle"
    assert said =~ "Nothing was changed"
    refute File.exists?(opencode())
  end

  test "sets opencode up, keeping what's there, and reads the key from its file" do
    File.mkdir_p!(Path.dirname(opencode()))

    File.write!(
      opencode(),
      ~s({"theme": "dark", "provider": {"other": {"npm": "x"}}, "model": "other/big", "mcp": {"fs": {"type": "local", "command": ["fs"]}}})
    )

    assert {:ok, said} = Attach.run("opencode", ask: &yes/1, program: "/bin/whittle")
    assert said =~ "starts on its own"

    json = JSON.decode!(File.read!(opencode()))
    assert json["theme"] == "dark"
    assert json["provider"]["other"] == %{"npm" => "x"}
    assert json["mcp"]["fs"]["command"] == ["fs"]
    # The model someone picked stays picked.
    assert json["model"] == "other/big"

    whittle = json["provider"]["whittle"]
    assert whittle["npm"] == "@ai-sdk/openai-compatible"
    assert whittle["options"]["baseURL"] == "http://127.0.0.1:4748/v1"
    assert whittle["options"]["apiKey"] == "{file:#{Path.join(Whittle.Models.home(), "serve-key")}}"
    refute File.read!(opencode()) =~ Whittle.Service.key()
    assert Map.keys(whittle["models"]) |> Enum.sort() == ["qwen", "whittle"]
    assert json["mcp"]["whittle"] == %{"type" => "local", "command" => ["/bin/whittle", "mcp"], "enabled" => true}
    # opencode reads which small models to ask from a file of Whittle's.
    assert json["instructions"] == [Attach.notes()]
    assert File.read!(Attach.notes()) =~ "Whittle's small models"
    # By the names opencode gives Whittle's tools.
    assert File.read!(Attach.notes()) =~ "whittle_small_model"
    # And how they're called from its execute tool, in JavaScript.
    assert File.read!(Attach.notes()) =~ ~s{await tools.whittle.small_model({ request: }

    # In the order it was, with what's new at the end.
    assert File.read!(opencode()) =~ ~r/"theme".*"provider".*"other".*"whittle".*"model".*"mcp"/s

    # The old one is kept next to it.
    assert [backup] = Path.wildcard(opencode() <> ".whittle-backup-*")
    assert File.read!(backup) =~ ~s("theme": "dark")

    assert {:ok, "opencode is already set up" <> _} = Attach.run("opencode", ask: &no/1, program: "/bin/whittle")

    assert {:ok, "Took Whittle out" <> _} = Attach.run("opencode", ask: &yes/1, remove: true)
    json = JSON.decode!(File.read!(opencode()))

    assert json == %{
             "theme" => "dark",
             "provider" => %{"other" => %{"npm" => "x"}},
             "model" => "other/big",
             "mcp" => %{"fs" => %{"type" => "local", "command" => ["fs"]}}
           }

    refute File.exists?(Attach.notes())

    assert {:ok, "opencode has nothing of Whittle's to remove."} = Attach.run("opencode", ask: &yes/1, remove: true)
  end

  test "changes opencode.jsonc when that's the one there, keeping its mode, and leaves one with comments alone" do
    jsonc = Path.join(Path.dirname(opencode()), "opencode.jsonc")
    File.mkdir_p!(Path.dirname(jsonc))
    File.write!(jsonc, ~s({"mcp": {"fs": {"type": "local", "command": ["fs"]}}}))
    File.chmod!(jsonc, 0o600)

    assert {:ok, _} = Attach.run("opencode", yes: true)
    json = JSON.decode!(File.read!(jsonc))
    assert json["mcp"]["fs"]["command"] == ["fs"]
    assert json["provider"]["whittle"]["name"] == "Whittle"
    assert Bitwise.band(File.stat!(jsonc).mode, 0o777) == 0o600
    refute File.exists?(opencode())

    File.write!(jsonc, "// mine\n{\"theme\": \"dark\"}")
    assert {:ok, _} = Attach.run("opencode", yes: true)
    assert File.read!(jsonc) == "// mine\n{\"theme\": \"dark\"}"
    json = JSON.decode!(File.read!(opencode()))
    assert json["provider"]["whittle"]["name"] == "Whittle"
    refute Map.has_key?(json, "model")
  end

  test "picks Whittle as opencode's model when none is, and takes it back out" do
    assert {:ok, _} = Attach.run("opencode", yes: true)
    json = JSON.decode!(File.read!(opencode()))
    assert json["model"] == "whittle/whittle"
    assert json["$schema"] == "https://opencode.ai/config.json"
    assert Path.wildcard(opencode() <> ".whittle-backup-*") == []

    assert {:ok, _} = Attach.run("opencode", yes: true, remove: true)
    refute Map.has_key?(JSON.decode!(File.read!(opencode())), "model")
  end

  test "sets pi up in models.json, mcp.json and settings.json, and undoes it" do
    File.mkdir_p!(pi(""))
    File.write!(pi("settings.json"), ~s({"theme": "light"}))
    File.write!(pi("mcp.json"), ~s({"mcpServers": {"fs": {"command": "fs"}}}))
    File.chmod!(pi("mcp.json"), 0o600)

    assert {:ok, said} = Attach.run("pi", yes: true, program: "/bin/whittle")
    assert said =~ "+ adds providers.whittle"

    provider = JSON.decode!(File.read!(pi("models.json")))["providers"]["whittle"]
    assert provider["baseUrl"] == "http://127.0.0.1:4748/v1"
    assert provider["api"] == "openai-completions"
    assert provider["apiKey"] == "!'/bin/whittle' serve --key"
    assert for(m <- provider["models"], do: m["id"]) == ["whittle", "qwen"]

    mcp = JSON.decode!(File.read!(pi("mcp.json")))["mcpServers"]
    assert mcp["fs"] == %{"command" => "fs"}
    assert %{"command" => "/bin/whittle", "args" => ["mcp"]} = mcp["whittle"]
    # Who may read it is kept.
    assert Bitwise.band(File.stat!(pi("mcp.json")).mode, 0o777) == 0o600

    settings = JSON.decode!(File.read!(pi("settings.json")))
    assert settings == %{"theme" => "light", "defaultProvider" => "whittle", "defaultModel" => "whittle"}

    assert {:ok, _} = Attach.run("pi", yes: true, remove: true)
    assert JSON.decode!(File.read!(pi("settings.json"))) == %{"theme" => "light"}
    assert JSON.decode!(File.read!(pi("mcp.json"))) == %{"mcpServers" => %{"fs" => %{"command" => "fs"}}}
    assert JSON.decode!(File.read!(pi("models.json"))) == %{"providers" => %{}}
  end

  test "leaves pi's own model alone" do
    File.mkdir_p!(pi(""))
    File.write!(pi("settings.json"), ~s({"defaultProvider": "anthropic", "defaultModel": "big"}))
    assert {:ok, _} = Attach.run("pi", yes: true)
    assert {:ok, _} = Attach.run("pi", yes: true, remove: true)
    assert JSON.decode!(File.read!(pi("settings.json"))) == %{"defaultProvider" => "anthropic", "defaultModel" => "big"}
  end

  test "won't change a file it can't read" do
    File.mkdir_p!(Path.dirname(opencode()))
    File.write!(opencode(), "{\n  // mine\n  \"theme\": \"dark\"\n}")
    assert {:error, said} = Attach.run("opencode", yes: true)
    assert said =~ "isn't JSON Whittle can read"
    assert File.read!(opencode()) =~ "// mine"
  end

  test "keeps JSON as it was read" do
    text = ~s({"b": 1, "a": {"z": [1, {"y": null}], "c": "é"}, "e": [], "f": {}})
    assert {:ok, json} = Attach.decode(text)
    assert JSON.decode!(Attach.encode(json)) == JSON.decode!(text)
    assert Attach.encode(json) =~ ~r/"b".*"a".*"z".*"c"/s
  end
end
