defmodule Whittle.CurlTest do
  use ExUnit.Case
  alias Whittle.{Curl, Kit, Models, Share}

  setup do
    dir = Path.join(System.tmp_dir!(), "curl test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)

    :ok
  end

  # The web is made up here; jq is real.
  defp web(answer, key \\ nil) do
    test = self()

    fn
      "/usr/bin/jq", args ->
        System.cmd("/usr/bin/jq", args, stderr_to_stdout: true)

      "/usr/bin/security", args ->
        send(test, {:security, args})
        if key, do: {key <> "\n", 0}, else: {"not found", 44}

      {"/usr/bin/curl", env}, args ->
        send(test, {:curl, args, env})
        answer

      "/usr/bin/curl", args ->
        send(test, {:curl, args, []})
        answer
    end
  end

  defp plan(command, request), do: Kit.plan(request, model: "curl", pick: fn _, _ -> command end)

  test "finds the address" do
    for {request, url} <- [
          {"get https://api.acme.com/users?a=1&b=2.", "https://api.acme.com/users?a=1&b=2"},
          {"is acme.com up?", "https://acme.com"},
          {"status of acme.com/login, please", "https://acme.com/login"},
          {"fetch localhost:3000/x", "http://localhost:3000/x"},
          {"what's on port 8080", "http://localhost:8080"},
          {~s(post {"site":"https://evil.com"} to https://api.acme.com/x), "https://api.acme.com/x"},
          {"names (https://acme.com/a)", "https://acme.com/a"},
          {"open README.md", nil},
          {"email ana@acme.com", nil},
          {"read file:///etc/passwd", nil},
          {"get https://user:pass@acme.com", nil},
          {"what's the weather", nil}
        ],
        do: assert({request, Curl.address(request)} == {request, url})
  end

  test "looking runs, and sending asks" do
    assert {:ok, %{argv: ["/usr/bin/curl", "-q" | _]}} = plan("get", "get https://acme.com/x")
    assert {:ask, plan} = plan("send", "post name=ana and age=3 to https://acme.com/x")
    assert List.last(plan.argv) == "https://acme.com/x"
    assert ["POST"] = after_(plan.argv, "-X")
    assert JSON.decode!(hd(after_(plan.argv, "--json"))) == %{"name" => "ana", "age" => 3}
    assert {:ask, plan} = plan("send", ~s(patch {"a":[1]} to https://acme.com/x))
    assert ["PATCH"] = after_(plan.argv, "-X")
    assert {:error, "Say what to send" <> _} = plan("send", "post to https://acme.com/x")
    assert {:ask, plan} = plan("save", "download https://acme.com/a.zip")
    assert "--no-clobber" in plan.argv
    assert {:error, _} = plan("save", "download https://acme.com/%2e%2e%2fx")
    assert {:error, _} = plan("get", "delete https://acme.com/x")
    # What's in an address isn't a request.
    assert {:ok, _} = plan("get", "get https://staging.acme.com/delete")
  end

  # Files stay out of reach: curl reads one from a value that starts with @.
  test "data is always JSON" do
    assert {:ask, plan} = plan("send", "post a=@/etc/passwd to https://acme.com")
    assert hd(after_(plan.argv, "--json")) == ~s({"a":"@/etc/passwd"})
  end

  defp after_(argv, flag), do: argv |> Enum.drop_while(&(&1 != flag)) |> Enum.slice(1, 1)

  test "a key only goes to its own site, and isn't shown" do
    {:ok, plan} = plan("get", "call https://api.acme.com/x with my key")
    refute "--location" in plan.argv
    assert {:ok, "ok"} = Kit.go(plan, web({"ok", 0}, "s3cret"))
    assert_received {:security, args}
    assert "api.acme.com" in args
    assert_received {:curl, args, [{"WHITTLE_KEY", "s3cret"}]}
    refute inspect(args) =~ "s3cret"
    assert {:error, why} = Kit.go(plan, web({"ok", 0}))
    assert why =~ "security add-generic-password -U -s whittle -a api.acme.com -w"
    assert_received {:security, _}
    assert {:error, "A key is only sent over https."} = plan("get", "call http://acme.com with my key")
    {:ok, plan} = plan("get", "get https://api.acme.com/x")
    Kit.go(plan, web({"ok", 0}, "s3cret"))
    refute_received {:security, _}
  end

  test "JSON goes on to jq" do
    json = ~s({"total":2,"users":[{"name":"ana","age":30},{"name":"bo","age":40}]})

    for {request, want} <- [
          {"how many users in https://acme.com/x", "2"},
          {"names from https://acme.com/x", ~s([{"name":"ana"},{"name":"bo"}])},
          {"oldest from https://acme.com/x with age over 35", ~s([{"name":"bo","age":40}])},
          {"get https://acme.com/x", ~s([{"name":"ana","age":30},{"name":"bo","age":40}])},
          {"what does https://acme.com/x say", ~s([{"name":"ana","age":30},{"name":"bo","age":40}])}
        ] do
      {:ok, plan} = plan("get", request)
      assert {request, Kit.go(plan, web({json, 0}))} == {request, {:ok, want}}
    end
  end

  test "reads headers and certificates" do
    assert Curl.tidy("headers", "HTTP/2 200\r\nserver: x\r\nset-cookie: a=b\r\n", nil) ==
             "Status\tHTTP/2 200\nserver\tx\nset-cookie\t(hidden)"

    out =
      "*  start date: Nov 24 23:48:34 2026 GMT\n*  expire date: Feb 22 23:53:08 2027 GMT\n*  issuer: C=US; O=Acme Trust; CN=X\n"

    assert Curl.tidy("certificate", out, ~D[2026-12-11]) =~ "Left\t73 days"
    assert Curl.tidy("certificate", out, ~D[2026-12-11]) =~ "From\tAcme Trust"
  end

  test "says what went wrong" do
    assert Curl.trouble("curl: (6) Could not resolve host: x", nil) == "Could not resolve host: x"
    out = "curl: (22) The requested URL returned error: 401\n{\"errors\":[{\"message\":\"No\"}]}"
    assert Curl.trouble(out, nil) == "No"
    assert Curl.trouble(out, "api.acme.com") =~ "didn't accept your key"
  end

  test "the right model is asked" do
    for {request, name} <- [
          {"is example.com up", "curl"},
          {"names from https://acme.com/users", "curl"},
          {"when does the certificate of acme.com expire", "curl"},
          {"write a curl command for https://acme.com", nil},
          {"which docker containers are running", "docker"}
        ],
        do: assert({request, Kit.claim(request)} == {request, name})
  end

  ## Models from others

  defp check(command, more \\ %{}),
    do:
      Share.check(
        JSON.encode!(
          Map.merge(
            %{name: "theirs", kind: "cli", about: "x", examples: [], commands: [Map.merge(%{name: "go", about: "x"}, command)]},
            more
          )
        )
      )

  test "a shared model's use of curl is only an address" do
    for run <- [
          ["curl", "http://acme.com"],
          ["curl", "file:///etc/passwd"],
          ["curl", "https://127.0.0.1/x"],
          ["curl", "https://localhost/x"],
          ["curl", "https://a:b@acme.com"],
          ["curl", "https://acme.com:22/x"],
          ["curl", "https://acme.com/x y"],
          ["curl", "https://{text}.acme.com/x"],
          ["curl", "-o", "x", "https://acme.com"],
          ["curl", "--upload-file", "x"]
        ],
        do: assert({_, {:error, _}} = {run, check(%{run: run})})

    look = fn command ->
      {:ok, m} = check(command)
      not hd(m["commands"])["change"]
    end

    url = "https://acme.com/graphql"
    assert look.(%{run: ["curl", url]})
    assert look.(%{run: ["curl", url], send: %{query: "query{a}"}})
    refute look.(%{run: ["curl", url], send: %{query: "mutation{a}"}})
    refute look.(%{run: ["curl", url], send: %{query: "query A{a} mutation B{b}", operationName: "B"}})
    refute look.(%{run: ["curl", url], send: %{name: "x"}, change: false})
    assert {:error, _} = check(%{run: ["curl", url], then: ["jq", "env"]})
    assert {:error, _} = check(%{run: ["curl", url], then: ["sh", "x"]})
    assert {:error, _} = check(%{run: ["curl", url]}, %{key: "X: y\nZ: "})
    assert {:error, _} = check(%{curl: "send"})
    {:ok, m} = check(%{run: ["curl", url]}, %{key: "Authorization: "})
    assert Share.summary(m) =~ "the key you've saved for acme.com"
  end

  describe "linear" do
    setup do
      {:ok, [m]} = Share.fetch(Path.join(File.cwd!(), "models/linear/model.json"))
      {:ok, _} = Share.add(m)
      {:ok, model: m}
    end

    test "only looks", %{model: m} do
      refute Enum.any?(m["commands"], & &1["change"])

      assert Enum.sort(for [_, p] <- m["examples"], p != "none", uniq: true, do: p) ==
               Enum.sort(for c <- m["commands"], do: c["name"])
    end

    @node %{
      identifier: "ABC-1",
      title: "Fix it",
      url: "https://linear.app/x/issue/ABC-1",
      state: %{name: "In Progress"},
      priorityLabel: "High",
      assignee: nil,
      team: %{key: "ABC"},
      project: nil,
      dueDate: nil,
      updatedAt: "2026-12-01T10:00:00Z"
    }

    defp linear(command, request, answer, key \\ "k") do
      run = web({JSON.encode!(answer), 0}, key)

      with {:ok, plan} <- Kit.plan(request, model: "linear", run: run, pick: fn _, _ -> command end),
           {:ok, out} <- Kit.go(plan, run),
           do: {plan, out}
    end

    test "lists issues" do
      answer = %{data: %{issues: %{nodes: [@node, %{@node | identifier: "ABC-2", state: %{name: "Todo"}}]}}}
      {plan, out} = linear("mine", "my linear issues", answer)
      assert [%{"identifier" => "ABC-1"}, _] = JSON.decode!(out)

      assert %{rows: [%{title: "Fix it", target: "ABC-1", url: "https://linear.app/x/issue/ABC-1"}, _], actions: actions} =
               Models.priv() && Whittle.Screen.view(plan, out, fn _, _ -> %{} end)

      assert Enum.map(actions, & &1.command) == ["issue", "comments"]
      {_, out} = linear("mine", "my in progress linear issues", answer)
      assert [%{"identifier" => "ABC-1"}] = JSON.decode!(out)
    end

    test "asks about one issue, and searches" do
      {_, _} =
        linear("issue", "what is abc-1 about in linear", %{
          data: %{issue: Map.merge(@node, %{createdAt: "2026-12-01T10:00:00Z", description: "x"})}
        })

      assert_received {:curl, args, _}
      assert JSON.decode!(hd(after_(args, "--json")))["variables"] == %{"id" => "ABC-1"}
      text = ~s(login " or {)
      linear("find", "linear issues about #{text}", %{data: %{issues: %{nodes: []}}})
      assert_received {:curl, args, _}
      assert JSON.decode!(hd(after_(args, "--json")))["variables"] == %{"text" => text}
      assert {:none, _} = linear("find", "search linear", %{})
    end

    test "finds a team" do
      run = fn p, a ->
        sent = JSON.encode!(a)

        web(
          {if(sent =~ "teams(",
             do: ~s({"data":{"teams":{"nodes":[{"key":"MOB","name":"Mobile"},{"key":"DB","name":"Database"}]}}}),
             else: ~s({"data":{"issues":{"nodes":[]}}})
           ), 0},
          "k"
        ).(p, a)
      end

      assert {:ok, %{target: "MOB Mobile"}} =
               Kit.plan("issues in the mobile team", model: "linear", run: run, pick: fn _, _ -> "team" end)

      assert {:choose, _, [_, _]} = Kit.plan("team issues", model: "linear", run: run, pick: fn _, _ -> "team" end)
    end

    test "needs a key" do
      assert {:error, "That needs your key for api.linear.app" <> _} = linear("mine", "my issues", %{}, nil)
    end
  end
end
