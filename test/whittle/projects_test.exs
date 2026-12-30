defmodule Whittle.ProjectsTest do
  # WHITTLE_HOME is the environment's, so it's not async.
  use ExUnit.Case
  alias Whittle.{ACP, CLI, Memory, Projects}
  alias Whittle.ACP.Sessions

  setup do
    home = Whittle.TestEnv.home("projects", models: [])
    folder = Path.join(home, "garden")
    File.mkdir_p!(folder)
    {:ok, home: home, folder: folder}
  end

  defp made(folder, more \\ %{}), do: Projects.add(Map.merge(%{"name" => "My Garden", "folders" => [folder]}, more))

  test "one is made, changed and removed, and its tag stays when it's renamed", %{folder: folder} do
    assert {:ok, %{"id" => "my-garden", "tag" => "my-garden", "brief" => ""}} = made(folder)
    assert {:ok, %{"id" => "my-garden-2"}} = Projects.add(%{"name" => "my garden"})
    assert Bitwise.band(File.stat!(Projects.file()).mode, 0o777) == 0o600

    assert {:ok, %{"name" => "Allotment", "tag" => "my-garden", "folders" => [^folder]}} =
             Projects.put("my-garden", %{"name" => " Allotment ", "brief" => " Beans. "})

    assert %{"brief" => "Beans."} = Projects.get("my-garden")
    assert {:ok, %{"id" => "my-garden"}} = Projects.find("ALLOTMENT")
    assert {:ok, _} = Projects.remove("my-garden")
    assert [%{"id" => "my-garden-2"}] = Projects.list()
    assert {:error, "That project is gone."} = Projects.put("my-garden", %{"name" => "x"})
  end

  test "what can't be kept is refused, whole", %{folder: folder} do
    assert {:error, "Give the project a name."} = Projects.add(%{"name" => "  "})
    assert {:error, "There's no folder at /nowhere/at/all."} = made("/nowhere/at/all")
    assert {:error, "The brief is 8001 characters." <> _} = made(folder, %{"brief" => String.duplicate("a", 8001)})
    assert Projects.list() == []

    {:ok, _} = made(folder, %{"brief" => "One."})
    # A folder that's gone since stays while something else changes.
    File.rmdir!(folder)
    assert {:ok, _} = Projects.put("my-garden", %{"brief" => "Two.", "folders" => [folder], "was" => "One."})
    assert {:error, "The brief has changed since" <> _} = Projects.put("my-garden", %{"brief" => "Three.", "was" => "One."})
    assert %{"brief" => "Two."} = Projects.get("my-garden")
  end

  test "a file that can't be read is never written over", %{folder: folder} do
    File.write!(Projects.file(), "{not json")
    assert {:error, "" <> _} = Projects.all()
    assert {:error, _} = made(folder)
    assert {:error, _} = Projects.bring([])
    assert File.read!(Projects.file()) == "{not json"
  end

  test "a folder is in the project nearest around it" do
    projects = [%{"id" => "a", "folders" => ["/w"]}, %{"id" => "b", "folders" => ["/w/x"]}]
    assert %{"id" => "b"} = Projects.around("/w/x/y", projects)
    assert %{"id" => "a"} = Projects.around("/w/xy", projects)
    assert Projects.around("/else", projects) == nil
  end

  test "a chat is told the brief and what's remembered, and how much isn't shown", %{folder: folder} do
    {:ok, p} = made(folder, %{"brief" => "Grow beans."})
    assert Projects.about(p) =~ "Nothing is remembered"
    for i <- 1..3, do: {:ok, _, _} = Memory.save(%{"text" => "#{i} " <> String.duplicate("b", 2900), "efforts" => ["my-garden"]})
    {:ok, _, _} = Memory.save(%{"text" => "Elsewhere", "efforts" => ["other"]})
    about = Projects.about(p)
    assert about =~ "Grow beans." and about =~ folder
    assert about =~ "(1 older not shown here"
    refute about =~ "Elsewhere"
  end

  test "Whittle Assistant's are copied once, and those here are left alone", %{home: home, folder: folder} do
    theirs = Path.join(home, "assistant")
    Whittle.TestEnv.put(%{"WHITTLE_ASSISTANT_HOME" => theirs})
    assert {:ok, []} = Projects.theirs()
    File.mkdir_p!(theirs)
    one = %{"id" => "my-garden", "name" => "Theirs", "brief" => "", "folders" => [], "tag" => "my-garden"}
    File.write!(Path.join(theirs, "projects.json"), JSON.encode!(%{"projects" => [one, %{one | "id" => "two", "name" => "Two"}]}))
    {:ok, _} = made(folder)
    assert {:ok, "Copied from Whittle Assistant: Two."} = CLI.command(["projects", "import"])
    assert ["My Garden", "Two"] = Enum.map(Projects.list(), & &1["name"])
    assert {:ok, "Whittle Assistant has no projects" <> _} = CLI.command(["projects", "import"])
    File.write!(Path.join(theirs, "projects.json"), "nope")
    assert {:error, "Whittle Assistant's projects couldn't be read" <> _} = Projects.theirs()
  end

  test "whittle projects", %{folder: folder} do
    assert {:ok, "You have no projects yet." <> _} = CLI.command(["projects"])
    assert {:ok, _} = CLI.command(["projects", "add", "My Garden", "--folder", folder, "--brief", "Beans"])
    assert {:ok, "My Garden  " <> ^folder} = CLI.command(["projects"])
    assert {:ok, json} = CLI.command(["projects", "--json"])
    assert %{"projects" => [%{"id" => "my-garden", "brief" => "Beans"}]} = JSON.decode!(json)
    assert {:ok, shown} = CLI.command(["projects", "show", "my garden"])
    assert shown =~ "Beans" and shown =~ "Nothing is remembered"
    assert {:error, "Say what to change" <> _} = CLI.command(["projects", "change", "my-garden"])
    assert {:ok, _} = CLI.command(["projects", "change", "my-garden", "--name", "Plot"])
    assert {:error, "There's no project called My Garden" <> _} = CLI.command(["projects", "show", "My Garden"])
    assert {:ok, "Plot is removed." <> _} = CLI.command(["projects", "remove", "plot"])
    assert {:error, "whittle projects doesn't take --bogus" <> _} = CLI.command(["projects", "--bogus"])
  end

  describe "over ACP" do
    setup do
      Process.flag(:trap_exit, true)
      Whittle.FakeLarge.start()
      :ok
    end

    defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0"))}, s)

    defp acp do
      me = self()
      s = ACP.new(&send(me, {:sent, JSON.decode!(&1)}), &Whittle.ACP.Answer.give/2, sort: fn _ -> nil end)
      say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1, clientCapabilities: %{}}})
    end

    # Takes in what comes until request `id` is answered.
    defp until(s, id) do
      receive do
        {:sent, %{"id" => ^id} = m} -> {s, m}
        {:sent, _} -> until(s, id)
        {:large, _} = asked -> until(tap(s, fn _ -> Process.put(:asked, asked) end), id)
        m -> until(ACP.handle(m, s), id)
      after
        10_000 -> flunk("#{id} wasn't answered")
      end
    end

    defp ask(s, session, id) do
      prompt = [%{type: "text", text: "/large hello"}]
      {s, _} = s |> say(%{id: id, method: "session/prompt", params: %{sessionId: session, prompt: prompt}}) |> until(id)
      {:large, asked} = Process.get(:asked)
      {s, hd(asked["messages"])["content"]}
    end

    test "a session is in a project, told its brief, and still is when it's opened again", %{folder: folder, home: home} do
      other = Path.join(home, "other")
      File.mkdir_p!(other)
      {:ok, _} = made(folder, %{"brief" => "Grow beans.", "folders" => [folder, other]})

      params = %{cwd: folder, mcpServers: [], _meta: %{whittle: %{project: "my-garden"}}}
      {s, %{"result" => %{"sessionId" => id}}} = acp() |> say(%{id: 1, method: "session/new", params: params}) |> until(1)
      assert %{folders: [^folder, ^other], topic: "my-garden"} = s.sessions[id]
      {_, system} = ask(s, id, 2)
      assert system =~ "Grow beans."
      assert [%{sessionId: ^id, _meta: %{whittle: %{project: "my-garden"}}}] = Sessions.list(folder)

      # Opened again, it has the brief as it is now, once.
      {:ok, _} = Projects.put("my-garden", %{"brief" => "Grow peas."})
      load = %{id: 3, method: "session/load", params: %{sessionId: id, cwd: folder, mcpServers: []}}
      {s, _} = acp() |> say(load) |> until(3)
      {_, system} = ask(s, id, 4)
      assert system =~ "Grow peas."
      refute system =~ "Grow beans."

      # With the project gone, it carries on without it.
      {:ok, _} = Projects.remove("my-garden")
      {s, %{"result" => _}} = acp() |> say(load) |> until(3)
      assert %{project: nil, folders: [^folder]} = s.sessions[id]
    end

    test "one that isn't there is refused", %{folder: folder} do
      params = %{cwd: folder, mcpServers: [], _meta: %{whittle: %{project: "nope"}}}
      {_, m} = acp() |> say(%{id: 1, method: "session/new", params: params}) |> until(1)
      assert m["error"]["message"] == "There's no project called that."
    end
  end
end
