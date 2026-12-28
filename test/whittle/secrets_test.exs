defmodule Whittle.SecretsTest do
  use ExUnit.Case, async: false

  alias Whittle.{Auto, Danger, Secrets}
  alias Whittle.ACP.Tools
  alias Whittle.Secrets.{Command, Use}

  # Made up, and long enough to be hidden.
  @value "made-up/Value+0123456789"

  setup do
    Whittle.TestEnv.home("secrets", models: [])
    {:ok, kept} = Agent.start_link(fn -> %{} end)

    Application.put_env(:whittle, :secrets_keychain, fn
      {:get, name} -> Agent.get(kept, &Map.fetch(&1, name))
      {:put, name, v} -> Agent.update(kept, &Map.put(&1, name, v))
      {:delete, name} -> Agent.update(kept, &Map.delete(&1, name))
    end)

    dir = Path.join(System.tmp_dir!(), "secrets-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      Application.delete_env(:whittle, :secrets_keychain)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  defp save(more \\ %{}) do
    s = Map.merge(%{name: "DEMO_TOKEN", value: @value, sites: ["api.example.com"], programs: ["demo"], header: nil}, more)
    :ok = Secrets.save(s)
    s
  end

  defp tools(dir, more \\ %{}) do
    given = %{
      caps: %{"terminal" => true},
      cwd: dir,
      folders: [dir],
      roots: [dir],
      allowed: MapSet.new(),
      auto: true,
      mcp: %{},
      pending: [],
      skills: []
    }

    Tools.new(Map.merge(given, more), self())
  end

  # Runs a call, answering anything it asks with `answer`: `{what the model's told, what the app was sent}`.
  defp call(t, name, args, answer \\ "reject_once") do
    task = Task.async(fn -> Tools.run(%{name: name, arguments: JSON.encode!(args)}, t) end)
    {{said, _}, sent} = serve(task, answer, [])
    {said, sent}
  end

  defp serve(%{ref: ref} = task, answer, sent) do
    receive do
      {:call, pid, call, method, params} ->
        send(pid, {:client, call, {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => answer}}}})
        serve(task, answer, [{method, params} | sent])

      {:update, _, update} ->
        serve(task, answer, [{:update, update} | sent])

      {^ref, result} ->
        Process.demonitor(ref, [:flush])
        {result, Enum.reverse(sent)}
    after
      20_000 -> flunk("it didn't finish")
    end
  end

  defp whys(sent), do: for({"session/request_permission", p} <- sent, do: p.toolCall[:_meta][:whittle][:why])

  # A program on the PATH that says its token in every way it might.
  defp demo(dir, script) do
    path = Path.join(dir, "demo")
    File.write!(path, "#!/bin/sh\n" <> script)
    File.chmod!(path, 0o755)
    old = System.get_env("PATH")
    System.put_env("PATH", dir <> ":" <> old)
    on_exit(fn -> System.put_env("PATH", old) end)
  end

  describe "keeping one" do
    test "only its name is in Whittle's folder, and what it's for is kept with the value" do
      save()
      assert Secrets.names() == ["DEMO_TOKEN"]
      assert %{value: @value, sites: ["api.example.com"], programs: ["demo"]} = Secrets.get("DEMO_TOKEN")

      for file <- Path.wildcard(Path.join(Whittle.Models.home(), "**/*")), File.regular?(file) do
        said = File.read!(file)
        refute said =~ @value
        refute file =~ "secrets.json" and said =~ "example.com"
      end

      assert :ok = Secrets.remove("DEMO_TOKEN")
      assert Secrets.get("DEMO_TOKEN") == nil and Secrets.names() == []
    end

    test "it can't be for a program that runs or sends anything, or have a name that steers others" do
      good = %{name: "DEMO_TOKEN", sites: [], programs: ["gh"], header: nil}
      assert Secrets.good(good) == :ok

      for p <- ~w(sh zsh python3 python3.12 node env curl wget ssh xargs awk make cat echo security sudo) do
        assert {:error, why} = Secrets.good(%{good | programs: [p]})
        assert why =~ p
      end

      for name <- ~w(PATH DYLD_INSERT_LIBRARIES GIT_SSH_COMMAND NODE_OPTIONS HOME token T),
          do: assert({:error, _} = Secrets.good(%{good | name: name}))

      for site <- ~w(localhost 127.0.0.1 *.example.com example.com/x example),
          do: assert({:error, _} = Secrets.good(%{good | sites: [site]}))

      assert {:error, _} = Secrets.good(%{good | programs: []})
      assert {:error, _} = Secrets.value("short")
      assert {:error, _} = Secrets.value("two words here")
    end
  end

  describe "hiding one" do
    test "as it is, in base64 wherever it starts, in hex, in JSON and in an address" do
      s = [save()]

      forms =
        [@value, JSON.encode!(%{t: @value}), String.replace(@value, "/", "\\/"), URI.encode_www_form(@value)] ++
          [Base.encode16(@value), Base.encode16(@value, case: :lower)] ++
          for before <- ["", "a", "ab", "user:", "x-token:"], do: Base.encode64(before <> @value)

      for form <- forms do
        hidden = Secrets.hide("before #{form} after", s)
        assert hidden =~ "[DEMO_TOKEN, hidden by Whittle]"
        assert hidden =~ ~r/\Abefore .* after\z/
        # At most a few characters shared with what was around it are left.
        assert String.length(String.replace(hidden, ~r/\[DEMO_TOKEN, hidden by Whittle\]/, "")) < 40
      end

      assert Secrets.hide("nothing here", s) == "nothing here"

      # Part of it, as a program that cuts lines short would print, and base64 on several lines.
      assert "[DEMO_TOKEN, hidden by Whittle]" <> left = Secrets.hide(String.slice(@value, 0, 20), s)
      assert String.length(left) < 12
      lines = Base.encode64(@value) |> String.graphemes() |> Enum.chunk_every(16) |> Enum.map_join("\n", &Enum.join/1)
      refute Secrets.hide(lines, s) =~ ~r/^[\w+\/]{12}/m
      assert Secrets.hide("é #{@value}#{@value} é", s) == "é [DEMO_TOKEN, hidden by Whittle] é"
      assert Secrets.hide("12345678 is short", [%{name: "S", value: "12345678"}]) == "[S, hidden by Whittle] is short"
    end
  end

  describe "in a command" do
    test "one program it's for goes ahead, and the token is in neither what's said nor what the app's sent", %{dir: dir} do
      save()
      demo(dir, ~S(echo "got $DEMO_TOKEN"; printf 'user:%s' "$DEMO_TOKEN" | base64; echo "args $1"))
      {said, sent} = call(tools(dir), "run_command", %{command: "demo hello", secrets: ["DEMO_TOKEN"]})

      assert said =~ "got [DEMO_TOKEN, hidden by Whittle]" and said =~ "args hello" and said =~ "[exit code 0]"
      assert whys(sent) == []
      # The app's told which token it uses, by name.
      assert [%{auto: true, secrets: ["DEMO_TOKEN"]}] = for({:update, %{_meta: %{whittle: m}}} <- sent, do: m)
      # The app isn't asked to run it.
      refute Enum.any?(sent, &match?({"terminal/" <> _, _}, &1))
      all = inspect({said, sent}, limit: :infinity, printable_limit: :infinity)
      refute all =~ @value
      refute all =~ String.slice(Base.encode64("user:" <> @value), 8, 16)
    end

    test "anything else asks, however it's written, and a no gives it to nothing", %{dir: dir} do
      s = save()
      demo(dir, ~s(touch "#{dir}/ran"))

      for line <- [
            "python3 x.py",
            "demo | cat",
            "demo; env",
            "demo && other",
            "demo > out",
            "demo $(other)",
            "demo \"$DEMO_TOKEN\"",
            "./demo",
            "#{dir}/demo",
            "X=1 demo",
            "sh -c demo",
            "demo *",
            "(demo)\nother",
            "demo < in"
          ] do
        assert Use.outside(line, [s]) != nil, line
        {said, sent} = call(tools(dir), "run_command", %{command: line, secrets: ["DEMO_TOKEN"]})
        assert "The person said no." <> _ = said
        assert [why] = whys(sent)
        assert is_binary(why) and said =~ why
      end

      refute File.exists?(Path.join(dir, "ran"))
    end

    test "what's dangerous still asks, and allowing every command isn't allowing it a token", %{dir: dir} do
      save()
      demo(dir, "echo ok")
      {_, sent} = call(tools(dir), "run_command", %{command: "demo apps destroy", secrets: ["DEMO_TOKEN"]})
      assert ["it says “destroy”"] = whys(sent)

      always = %{auto: false, allowed: MapSet.new(["run_command", "run_command with DEMO_TOKEN"])}
      {said, sent} = call(tools(dir, always), "run_command", %{command: "other", secrets: ["DEMO_TOKEN"]})
      assert "The person said no." <> _ = said
      assert ["DEMO_TOKEN isn't for other"] = whys(sent)
      # And it can't be allowed for good.
      assert [{_, %{options: options}}] = Enum.filter(sent, &match?({"session/request_permission", _}, &1))
      refute Enum.any?(options, &(&1.kind == "allow_always"))

      {said, sent} =
        call(tools(dir, %{always | allowed: MapSet.new(["run_command"])}), "run_command", %{
          command: "demo",
          secrets: ["DEMO_TOKEN"]
        })

      assert said =~ "The person said no." and length(whys(sent)) == 1
    end

    test "agreed to, it runs, still hidden", %{dir: dir} do
      save()
      {said, _} = call(tools(dir), "run_command", %{command: "echo \"$DEMO_TOKEN\" | cat", secrets: ["DEMO_TOKEN"]}, "allow_once")
      assert said =~ "[DEMO_TOKEN, hidden by Whittle]"
      refute said =~ @value
    end

    test "one cut in two by the limit isn't half shown", %{dir: dir} do
      s = save()
      demo(dir, ~S|i=0; while [ $i -lt 9000 ]; do echo "$DEMO_TOKEN"; i=$((i+1)); done|)
      {%{"exitCode" => 0}, out} = Use.run("demo", [s], dir)
      assert "[the start was cut]\n" <> rest = out
      rest |> String.split("\n", trim: true) |> Enum.drop(1) |> Enum.each(&assert(&1 == "[DEMO_TOKEN, hidden by Whittle]"))
      refute hd(String.split(rest, "\n")) =~ "0123456789"

      # Nor when hiding it makes the text shorter.
      long = save(%{value: String.duplicate("aZ9-", 240)})
      demo(dir, ~S|i=0; while [ $i -lt 120 ]; do echo "$DEMO_TOKEN"; i=$((i+1)); done|)
      {_, out} = Use.run("demo", [long], dir)
      refute out =~ "aZ9-aZ9-"
    end

    test "one that can't be started says nothing of the token", %{dir: dir} do
      s = save()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:unstarted, "It couldn't be started."} = Use.run("demo \0", [s], dir)
        end)

      refute log =~ @value
    end

    test "one that isn't saved says how to save it, and never asks for it", %{dir: dir} do
      save()
      {said, sent} = call(tools(dir), "run_command", %{command: "demo", secrets: ["OTHER_TOKEN"]})
      assert said =~ "whittle secret add OTHER_TOKEN" and whys(sent) == []
    end

    test "a scheduled job isn't given one", %{dir: dir} do
      save()
      t = tools(dir, %{unattended: fn _ -> {:refuse, "a scheduled job only looks"} end})
      assert {"a scheduled job only looks", _} = call(t, "run_command", %{command: "demo", secrets: ["DEMO_TOKEN"]})
    end
  end

  describe "in a request" do
    test "only a plain https address, and none of the headers that carry a token" do
      assert {:ok, %{method: "GET", host: "api.example.com"}} = Use.request(%{"url" => "https://api.example.com/v1/x?a=1&b=[2]"})

      for url <- [
            "http://api.example.com/",
            "https://api.example.com@evil.com/",
            "https://evil.com\\@api.example.com/",
            "https://api.example.com:8443/",
            "https://api.example.com#@evil.com/",
            "https://127.0.0.1/",
            "https://localhost/",
            "https://api.example.com/a b",
            "https://api.example.com/\nx",
            "-K/etc/passwd"
          ],
          do: assert({:error, _} = Use.request(%{"url" => url}), url)

      url = "https://api.example.com/"

      for h <- [
            %{"Authorization" => "x"},
            %{"host" => "x"},
            %{"X-HTTP-Method-Override" => "DELETE"},
            %{"@/etc/passwd" => "x"},
            %{"A" => "b\r\nC: d"}
          ],
          do: assert({:error, _} = Use.request(%{"url" => url, "headers" => h}))

      assert {:error, _} = Use.request(%{"url" => url, "body" => "x"})
      assert {:ok, %{body: ~s({"a":1})}} = Use.request(%{"url" => url, "method" => "post", "body" => %{"a" => 1}})
    end

    test "another site asks, and so does what changes or deletes something" do
      s = save()
      why = fn args -> with({:ok, r} <- Use.request(args), do: Use.outside_site(r, s)) end
      at = "https://api.example.com/x"
      assert why.(%{"url" => at}) == nil
      assert why.(%{"url" => at, "method" => "POST", "body" => %{"title" => "Hello"}}) == nil
      assert why.(%{"url" => "https://evil.com/x"}) == "DEMO_TOKEN isn't for evil.com"
      assert why.(%{"url" => "https://sub.api.example.com/x"}) =~ "isn't for"
      for m <- ~w(PUT PATCH DELETE), do: assert(why.(%{"url" => at, "method" => m}) =~ "changes something")
      assert why.(%{"url" => at, "method" => "POST", "body" => "mutation { issueDelete(id: 1) }"}) =~ "deletes"
      assert why.(%{"url" => at <> "/cancel", "method" => "POST"}) =~ "deletes"
    end

    test "a no sends nothing, and says which site asked", %{dir: dir} do
      save()
      {said, sent} = call(tools(dir), "web_request", %{url: "https://evil.example/x", secret: "DEMO_TOKEN"})
      assert said =~ "The person said no." and whys(sent) == ["DEMO_TOKEN isn't for evil.example"]
      refute inspect(sent, limit: :infinity, printable_limit: :infinity) =~ @value
    end
  end

  describe "what the model's told" do
    test "their names and what they're for, only when there are any", %{dir: dir} do
      t = tools(dir)
      refute "web_request" in t.builtin
      assert Tools.system(t) =~ "No tokens are saved."
      refute inspect(Tools.offered(t), limit: :infinity, printable_limit: :infinity) =~ "saved tokens"

      save()
      t = tools(dir)
      assert "web_request" in t.builtin
      assert Tools.system(t) =~ "DEMO_TOKEN, to be sent to api.example.com, and given to demo"
      assert inspect(Tools.offered(t), limit: :infinity, printable_limit: :infinity) =~ "saved tokens"
      refute inspect(t, limit: :infinity, printable_limit: :infinity) =~ @value
      refute "web_request" in tools(dir, %{only: ["run_command"]}).builtin
    end

    test "one found in a file is hidden too, and what's hidden isn't written back", %{dir: dir} do
      save()
      file = Path.join(dir, "notes.txt")
      t = tools(dir, %{caps: %{"terminal" => true, "fs" => %{"readTextFile" => true, "writeTextFile" => true}}})

      task = Task.async(fn -> Tools.run(%{name: "read_file", arguments: JSON.encode!(%{path: file})}, t) end)
      assert_receive {:call, pid, ref, "fs/read_text_file", _}, 5000
      send(pid, {:client, ref, {:ok, %{"content" => "key=#{@value}\n"}}})
      assert {"key=[DEMO_TOKEN, hidden by Whittle]\n", _} = Task.await(task)

      {said, _} = call(t, "write_file", %{path: file, content: "key=[DEMO_TOKEN, hidden by Whittle]\n"}, "allow_once")
      assert said =~ "take the place of the real one"
    end
  end

  describe "what's kept" do
    alias Whittle.{Cleaner, Memory}

    test "a saved token is never kept in the memory, whatever it looks like" do
      # Nothing about its shape says it's one.
      odd = "correct-horse-battery-staple"
      save(%{value: odd})

      for text <- ["Deploy with #{odd}.", "it's #{Base.encode64(odd)}", "starts #{String.slice(odd, 0, 18)}"] do
        assert {:ok, m, 1} = Memory.save(%{"text" => text})
        assert m.text =~ "[DEMO_TOKEN, hidden by Whittle]"
        refute m.text =~ String.slice(odd, 0, 12)
      end

      assert {:error, _} = Memory.save(%{"text" => "x", "efforts" => [odd]})
      assert {:ok, m, _} = Memory.save(%{"text" => "Deploys use DEMO_TOKEN, with demo.", "source" => "agent #{odd}"})
      assert m.text == "Deploys use DEMO_TOKEN, with demo." and not (m.source =~ odd)
    end

    test "saving one hides it in what was remembered before, and in the file" do
      odd = "correct-horse-battery-staple"
      {:ok, had, 0} = Memory.save(%{"text" => "To deploy, use #{odd} with demo.", "kind" => "fact", "efforts" => ["shop"]})
      {:ok, other, 0} = Memory.save(%{"text" => "The shop opens at nine."})
      me = self()

      open = fn url ->
        send(me, :asked)
        Task.start(fn -> Req.post!(url, form: [key: odd], headers: [origin: origin(url)], retry: false) end)
      end

      assert {:ok, said} = Command.run(~w(add DEMO_TOKEN --program demo), nil, open)
      assert said =~ "It was in 1 of the memories"
      now = Memory.get(had.id)
      assert now.text == "To deploy, use [DEMO_TOKEN, hidden by Whittle] with demo."
      assert {now.kind, now.efforts, now.updated} == {"fact", ["shop"], had.updated}
      assert Memory.get(other.id).text == other.text
      assert {:ok, [%{id: id} | _], _} = Memory.search("shop opens")
      assert id == other.id

      for file <- Path.wildcard(Memory.file() <> "*"), do: refute(File.read!(file) =~ "correct-horse")
    end

    test "one said in plain words is hidden too, and what only sounds like one isn't" do
      for {said, value} <- [
            {"my github token is abc123def456 ok", "abc123def456"},
            {"The password was hunter2hunter2.", "hunter2hunter2"},
            {"api key is: `k9k9k9k9k9`", "k9k9k9k9k9"},
            {"Shop api key: zz91madeupzz", "zz91madeupzz"},
            {"deploy password hunter2madeup", "hunter2madeup"}
          ] do
        assert {text, 1} = Cleaner.secrets(said)
        refute text =~ value
      end

      for fine <- [
            "The token is hidden in the output.",
            "The secret is GITHUB_TOKEN.",
            "Use token GITHUB_TOKEN_2 for it, as the token is GITHUB_TOKEN_2",
            "The password expires in 2026",
            "the token test/a_test2.exs covers",
            "the api key is required",
            "The password is kept in 1Password."
          ],
          do: assert({^fine, 0} = Cleaner.secrets(fine))
    end

    test "every agent is told the same rules, and the skill says them" do
      skill = File.read!(Path.join(Whittle.Models.priv(), "skills/whittle-secrets/SKILL.md"))
      said = %{jsonrpc: "2.0", id: 1, method: "initialize", params: %{protocolVersion: "2025-06-18"}}
      told = fn -> (said |> JSON.encode!() |> Whittle.MCP.handle(fn _ -> flunk("No model is asked.") end)).result.instructions end
      for rule <- Secrets.rules(), do: assert(skill =~ rule and told.() =~ rule and Tools.system(tools("/tmp")) =~ rule)
      refute told.() =~ "whittle secret run"
      save()
      assert told.() =~ "DEMO_TOKEN, to be sent to api.example.com" and told.() =~ "whittle secret run NAME"
      refute told.() =~ @value
    end
  end

  describe "whittle secret" do
    test "an app gives it on its input, sees names only, and can narrow what it's for" do
      add = fn input ->
        {:ok, io} = StringIO.open(input)
        old = Process.group_leader()
        Process.group_leader(self(), io)
        said = Command.run(~w(add DEMO_TOKEN --program demo --stdin), nil)
        Process.group_leader(self(), old)
        said
      end

      assert {:error, _} = add.("")
      assert {:error, _} = add.("short\n")
      assert {:ok, said} = add.(@value <> "\n")
      refute said =~ @value

      assert {:ok, json} = Command.run(["--json"], nil)
      refute json =~ @value
      assert [%{"name" => "DEMO_TOKEN", "programs" => ["demo"], "sites" => [], "locked" => false}] = JSON.decode!(json)

      assert {:ok, _} = Command.run(~w(allow DEMO_TOKEN --only --site api.example.com --yes), nil)
      assert %{programs: [], sites: ["api.example.com"], value: @value} = Secrets.get("DEMO_TOKEN")
      assert {:error, _} = Command.run(~w(allow DEMO_TOKEN --only --yes), nil)
    end

    defp origin(url), do: url |> URI.parse() |> Map.merge(%{path: nil}) |> URI.to_string()

    test "the token is pasted in a page, and never given in the command" do
      me = self()

      open = fn url ->
        send(me, {:page, Req.get!(url, retry: false).body})
        Task.start(fn -> Req.post!(url, form: [key: @value], headers: [origin: origin(url)], retry: false) end)
      end

      assert {:ok, said} = Command.run(~w(add DEMO_TOKEN --site https://API.example.com/v1 --program demo), nil, open)
      assert said =~ "saved in your Keychain"
      assert_receive {:page, page}
      assert page =~ "Save DEMO_TOKEN" and page =~ "sent to api.example.com, and given to demo"
      assert %{value: @value, sites: ["api.example.com"]} = Secrets.get("DEMO_TOKEN")

      assert {:error, said} = Command.run(["add", "DEMO_TOKEN", @value, "--site", "api.example.com"], nil)
      refute said =~ @value
      assert {:ok, listed} = Command.run([], nil)
      assert listed =~ "DEMO_TOKEN" and not (listed =~ @value)
    end

    test "only a person widens what it's for" do
      save()
      assert {:error, "Only you" <> _} = Command.run(~w(allow DEMO_TOKEN --program gh), nil)
      assert {:ok, "Nothing changed."} = Command.run(~w(allow DEMO_TOKEN --program gh), fn _ -> false end)
      assert %{programs: ["demo"]} = Secrets.get("DEMO_TOKEN")
      assert {:ok, _} = Command.run(~w(allow DEMO_TOKEN --program gh), fn _ -> true end)
      assert %{programs: ["demo", "gh"], value: @value} = Secrets.get("DEMO_TOKEN")
      assert Danger.why("whittle secret allow DEMO_TOKEN --program gh") == "it changes what Whittle may do"
      assert Auto.why(%{do: {:run, "whittle secret add X"}}, "/")
    end

    test "running a program with it is only for the ones it's for", %{dir: dir} do
      save()
      demo(dir, ~S(echo "got $DEMO_TOKEN $1"))
      assert {:ok, "got [DEMO_TOKEN, hidden by Whittle] a b"} = Command.run(["run", "DEMO_TOKEN", "--", "demo", "a b"], nil)
      assert {:error, "DEMO_TOKEN isn't for env." <> _} = Command.run(~w(run DEMO_TOKEN -- env), nil)
    end
  end

  test "a saved token is hidden in a chat that's kept, wherever it was written" do
    value = "madeup-0123456789abcdef"
    assert :ok = Secrets.save(%{name: "SHIP_TOKEN", value: value, sites: [], programs: ["ship"]})
    call = %{id: "1", type: "function", function: %{name: "memory_save", arguments: JSON.encode!(%{text: "It's #{value}"})}}

    turn = [
      %{role: "user", content: "use #{value}"},
      %{role: "assistant", content: "", tool_calls: [call]},
      %{role: "tool", tool_call_id: "1", content: "Kept #{Base.encode64("me:" <> value)}"},
      %{role: "assistant", content: "Done with #{value}"}
    ]

    # Part of the token by chance, which mustn't stop it being found again.
    id = "whittle-0123456789abcdef"
    alias Whittle.ACP.Sessions
    :ok = Sessions.save(id, %{history: [turn], cwd: "/tmp", folders: ["/tmp"], earlier: "They said #{value}"})
    file = File.read!(Path.join([Whittle.Models.home(), "acp/sessions", id <> ".json"]))
    refute file =~ value
    refute file =~ binary_part(Base.encode64(value), 4, 16)

    assert {:ok, %{"turns" => [[asked, used, _, _]], "title" => "use [SHIP_TOKEN" <> _}} = Sessions.load(id)
    assert asked.content == "use [SHIP_TOKEN, hidden by Whittle]"
    assert [%{"function" => %{"arguments" => arguments}}] = used.tool_calls
    assert JSON.decode!(arguments) == %{"text" => "It's [SHIP_TOKEN, hidden by Whittle]"}
  end
end
