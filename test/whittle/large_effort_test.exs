defmodule Whittle.LargeEffortTest do
  # It changes large models and settings in WHITTLE_HOME.
  use ExUnit.Case, async: false
  alias Whittle.{ACP, CLI, Engine, Large, Orchestrator, Service, Teacher, TestEnv}
  alias Whittle.ACP.Answer
  alias Whittle.Coordinator.Decision
  alias Whittle.Eval.{Report, Store}
  alias Whittle.Large.{Effort, Recipe}
  alias Whittle.Orchestrator.{Data, Tools}

  # As Muse Glimmer's recipe says.
  @glimmer %{"levels" => ~w(low medium high xhigh), "default" => "xhigh", "send" => "reasoning_effort"}
  @levels %{"kind" => "llama.cpp", "thinking" => @glimmer}
  @switch %{"kind" => "mlx"}
  @unknown %{"kind" => "openai"}

  @specialists for name <- ["timezone"],
                   do: %{
                     tool: name,
                     model: name,
                     spec: %{
                       name: name,
                       description: "#{name}, on this Mac",
                       inputSchema: %{type: "object", properties: %{request: %{type: "string"}}, required: ["request"]}
                     }
                   }

  setup do
    TestEnv.home("large effort", models: [])
    Process.flag(:trap_exit, true)
    :ok
  end

  defp chat(replies) do
    test = self()
    {:ok, said} = Agent.start_link(fn -> replies end)

    fn messages, tools, _ ->
      send(test, {:chat, messages, tools})
      Agent.get_and_update(said, fn [r | rest] -> {r, rest} end)
    end
  end

  defp flush do
    receive do
      _ -> flush()
    after
      0 -> :ok
    end
  end

  defp hand(args), do: {:ok, %{text: "", calls: [%{name: "hand_to_large", arguments: args}]}}
  defp hand_tool(tools), do: Enum.find(tools, &(&1["function"]["name"] == "hand_to_large"))["function"]
  defp effort_of(tools), do: hand_tool(tools)["parameters"]["properties"]["effort"]

  # The fake large model, and one called glim at the same address that has Glimmer's levels.
  defp fake_large do
    Whittle.FakeLarge.start()
    {:ok, _} = Teacher.add("glim", "openai", at: Teacher.engine("big")["at"], model: "glim", thinking: @glimmer)
    Teacher.make_default("glim")
  end

  ## The scale, and how each model is told

  test "a model with levels is sent the nearest it has, both ways; one on MLX thinks or doesn't; any other is passed it" do
    for {level, sent} <- [{"none", "low"}, {"low", "low"}, {"medium", "medium"}, {"high", "high"}, {"xhigh", "xhigh"}] do
      assert Effort.fields(@levels, level) == %{
               "reasoning_effort" => sent,
               "chat_template_kwargs" => %{"reasoning_effort" => sent}
             }
    end

    # Gaps: the nearest, the lower on a tie.
    gappy = %{"thinking" => %{@glimmer | "levels" => ["low", "high"], "default" => "high"}}
    assert for(l <- Effort.scale(), do: Effort.fields(gappy, l)["reasoning_effort"]) == ~w(low low low high high)

    assert Effort.fields(@switch, "none") == %{"chat_template_kwargs" => %{"enable_thinking" => false}}

    for level <- ~w(low medium high xhigh),
        do: assert(Effort.fields(@switch, level) == %{"chat_template_kwargs" => %{"enable_thinking" => true}})

    assert Effort.fields(@unknown, "none") == %{"chat_template_kwargs" => %{"enable_thinking" => false}}

    assert Effort.fields(@unknown, "high") == %{
             "reasoning_effort" => "high",
             "chat_template_kwargs" => %{"enable_thinking" => true}
           }

    assert Effort.said(@levels, "none") == "none (sent as low)"
    assert Effort.said(@levels, "high") == "high"

    # Two levels are the same to a model when it's asked the same way at both.
    assert Effort.same?(@levels, "none", "low")
    refute Effort.same?(@levels, "low", "high")
    assert Effort.same?(%{"kind" => "mlx"}, "low", "xhigh")
    refute Effort.same?(%{"kind" => "mlx"}, "none", "low")
    refute Effort.same?(%{}, "low", "high")
    refute Effort.same?(@levels, nil, "low")
  end

  test "the lowest for Whittle's own work; for a person, the one set, else medium with levels, else none" do
    assert {Effort.lowest(@levels), Effort.lowest(@switch), Effort.lowest(@unknown)} == {"low", "none", "none"}
    assert {Effort.default(@levels), Effort.default(@switch), Effort.default(@unknown)} == {"medium", "none", "none"}
    assert Effort.default(Map.put(@levels, "effort", "xhigh")) == "xhigh"
    assert Effort.default(Map.put(@switch, "effort", "high")) == "high"
    # Its own levels decide: medium isn't one, so the nearest.
    assert Effort.default(%{"thinking" => %{@glimmer | "levels" => ["low", "xhigh"], "default" => "xhigh"}}) == "low"
    assert Effort.settable?(@levels) and Effort.settable?(@switch)
    refute Effort.settable?(@unknown)
  end

  test "a client's own effort wins, and is sent as the model takes it" do
    request = fn body, engine, level -> Effort.request(body, engine, level) end

    # Not said: what Whittle gives.
    assert {%{"reasoning_effort" => "medium"}, "medium", "given"} =
             request.(%{}, @levels, "medium") |> then(fn {b, l, by} -> {Map.take(b, ["reasoning_effort"]), l, by} end)

    {body, "high", "client"} = request.(%{"reasoning_effort" => "high"}, @levels, "low")
    assert body["reasoning_effort"] == "high" and body["chat_template_kwargs"] == %{"reasoning_effort" => "high"}

    # In chat_template_kwargs too, and OpenAI's minimal is low.
    {body, "xhigh", "client"} = request.(%{"chat_template_kwargs" => %{"reasoning_effort" => "xhigh", "x" => 1}}, @levels, "low")
    assert body["chat_template_kwargs"] == %{"reasoning_effort" => "xhigh", "x" => 1}
    {body, "low", "client"} = request.(%{"reasoning_effort" => "minimal"}, @levels, "high")
    assert body["reasoning_effort"] == "low"

    # enable_thinking, to a model with levels: off is its lowest, on its default.
    {body, "none", "client"} = request.(%{"enable_thinking" => false}, @levels, "high")
    assert body["reasoning_effort"] == "low"
    {body, "medium", "client"} = request.(%{"chat_template_kwargs" => %{"enable_thinking" => true}}, @levels, "none")
    assert body["reasoning_effort"] == "medium"

    # To one on MLX, a level is on or off.
    {body, "low", "client"} = request.(%{"reasoning_effort" => "low"}, @switch, "none")
    assert body["chat_template_kwargs"] == %{"enable_thinking" => true}
    {body, "none", "given"} = request.(%{}, @switch, "none")
    assert body["chat_template_kwargs"] == %{"enable_thinking" => false}

    # One it doesn't know is passed on, thinking.
    {body, nil, "client"} = request.(%{"reasoning_effort" => "max"}, @levels, "low")
    assert body["reasoning_effort"] == "max" and body["chat_template_kwargs"] == %{"enable_thinking" => true}

    assert Effort.asked?(%{"enable_thinking" => false})
    refute Effort.asked?(%{"reasoning_effort" => nil})
  end

  ## Recipes

  test "a recipe's effort is checked as strictly as the rest" do
    r = "../fixtures/large/glimmer.json" |> Path.expand(__DIR__) |> File.read!() |> JSON.decode!()
    assert r["effort"] == @glimmer
    assert {:ok, _} = Recipe.check(r)
    assert {:ok, _} = Recipe.check(Map.delete(r, "effort"))

    for {effort, why} <- [
          {Map.put(@glimmer, "max", 1), "isn't only levels, default and send"},
          {Map.delete(@glimmer, "default"), "isn't only levels, default and send"},
          {%{@glimmer | "levels" => []}, "aren't from Whittle's scale"},
          {%{@glimmer | "levels" => ["low", "max"]}, "aren't from Whittle's scale"},
          {%{@glimmer | "levels" => ["high", "low", "xhigh"]}, "lowest first"},
          {%{@glimmer | "levels" => ["low", "low", "xhigh"]}, "each once"},
          {%{@glimmer | "default" => "none"}, "default that isn't one of its levels"},
          {%{@glimmer | "send" => "enable_thinking"}, "Whittle sends: reasoning_effort"},
          {"high", "isn't levels, default and send"}
        ] do
      assert {:error, said} = Recipe.check(Map.put(r, "effort", effort))
      assert said =~ why
    end
  end

  test "installed, a model keeps its recipe's levels, and gets them later if its recipe gains them" do
    dir = Large.dir("glimmer")
    File.mkdir_p!(dir)
    file = Path.join(dir, "model.gguf")
    File.write!(file, "")
    Engine.store(%{"large" => %{"glimmer" => %{"kind" => "llama.cpp", "file" => file, "port" => 8094}}, "default" => "glimmer"})
    assert Effort.way(Teacher.engine("glimmer")) == :unknown

    Large.keep([%{"name" => "glimmer", "for" => "Agent work", "effort" => @glimmer}])
    assert Effort.way(Teacher.engine("glimmer")) == {:levels, @glimmer["levels"]}

    # A wrong one isn't kept on the model.
    Large.keep([%{"name" => "glimmer", "for" => "Agent work", "effort" => %{"levels" => ["max"]}}])
    assert Teacher.engine("glimmer")["thinking"] == @glimmer

    assert {:error, "It has effort levels" <> _} =
             Engine.build("openai", at: "http://127.0.0.1:1/v1", thinking: %{@glimmer | "levels" => ["max"]})
  end

  ## Setting it

  test "whittle large effort sets a model's own, shown in whittle large and settings, and default undoes it" do
    {:ok, _} = Teacher.add("glim", "openai", at: "http://127.0.0.1:1/v1", model: "glim", thinking: @glimmer)
    {:ok, _} = Teacher.add("ollama", "openai", at: "http://127.0.0.1:2/v1", model: "o")

    assert Teacher.said() =~ "glim: the server at http://127.0.0.1:1/v1 (default). Effort medium, of low, medium, high, xhigh"
    refute Teacher.said() =~ "ollama: the server at http://127.0.0.1:2/v1. Effort"

    assert {:ok, "glim thinks first at xhigh."} = CLI.call(["large", "effort", "glim", "xhigh"])
    assert Teacher.engine("glim")["effort"] == "xhigh"
    assert {:ok, "glim thinks first at none (sent as low)."} = CLI.call(["large", "effort", "glim", "none"])
    assert {:ok, "ollama thinks first at high."} = CLI.call(["large", "effort", "ollama", "high"])
    assert Teacher.said() =~ "ollama: the server at http://127.0.0.1:2/v1. Effort high"

    assert {:error, "Say how much it thinks first" <> _} = CLI.call(["large", "effort", "glim", "max"])
    assert {:error, "There's no large model called nope" <> _} = CLI.call(["large", "effort", "nope", "low"])
    assert {:error, "Try: whittle large effort NAME LEVEL" <> _} = CLI.call(["large", "effort", "glim"])
    assert {:ok, listed} = CLI.call(["large"])
    assert listed =~ "whittle large effort NAME none|low|medium|high|xhigh|default"

    settings = Whittle.Settings.all()
    assert settings.large.effort["glim"] == %{level: "none", set: true, levels: @glimmer["levels"]}
    assert settings.large.effort["ollama"] == %{level: "high", set: true, levels: nil}
    assert Whittle.Settings.said(settings) =~ "glim (default, effort none), ollama (effort high)"

    assert {:ok, "glim thinks first at medium, Whittle's default."} = CLI.call(["large", "effort", "glim", "default"])
    refute is_map_key(Teacher.engine("glim"), "effort")
  end

  test "the TUI's settings choose the default large model's effort, as its command does" do
    {:ok, _} = Teacher.add("glim", "openai", at: "http://127.0.0.1:1/v1", model: "glim", thinking: @glimmer)
    rows = Whittle.TUI.Data.settings()
    row = Enum.find(rows, &(&1.key == :large_effort))
    assert %{kind: :choose, current: "default", value: "medium, its default", command: "whittle large effort glim LEVEL"} = row
    assert Enum.map(row.options, &elem(&1, 1)) == ~w(default none low medium high xhigh)
    assert hd(row.options) == {"its default (medium)", "default"}

    assert {:ok, _} = Whittle.TUI.Effects.set(:large_effort, "high")
    assert Enum.find(Whittle.TUI.Data.settings(), &(&1.key == :large_effort)).current == "high"

    # With no large model, there's no row.
    Teacher.remove("glim")
    refute Enum.any?(Whittle.TUI.Data.settings(), &(&1.key == :large_effort))
  end

  ## What's sent

  test "Whittle's own work asks a model with levels for its lowest, not its default of xhigh" do
    fake_large()
    Teacher.effort("glim", "xhigh")

    assert Teacher.ask([%{role: "user", content: "write examples"}]) == "Hello"
    assert_received {:large, asked}
    assert asked["reasoning_effort"] == "low"
    assert asked["chat_template_kwargs"] == %{"reasoning_effort" => "low"}

    # What answers a small model's request does too.
    assert {:ok, "Hello"} = Teacher.answer(%{instructions: "x"}, "hi")
    assert_received {:large, %{"reasoning_effort" => "low"}}

    # A server you run is told not to think, as it always was.
    assert Teacher.ask([%{role: "user", content: "hi"}], model: "big") == "Hello"
    assert_received {:large, asked}
    assert asked["chat_template_kwargs"] == %{"enable_thinking" => false}
    refute is_map_key(asked, "reasoning_effort")

    # Answering a person: the model's own, or what's said.
    assert {:ok, _} = Teacher.stream([%{role: "user", content: "hi"}], fn _ -> :ok end)
    assert_received {:large, %{"stream" => true, "reasoning_effort" => "xhigh"}}
    assert {:ok, _} = Teacher.stream([%{role: "user", content: "hi"}], fn _ -> :ok end, [], nil, "none")
    assert_received {:large, %{"stream" => true, "reasoning_effort" => "low"} = asked}
    refute is_map_key(asked["chat_template_kwargs"], "current_date")

    # A chat keeps the date it began with, which Glimmer's template puts above everything.
    kwargs = %{"chat_template_kwargs" => %{"reasoning_effort" => "low"}}
    dated = %{"chat_template_kwargs" => %{"reasoning_effort" => "low", "current_date" => "2026-12-29"}}
    assert Whittle.Large.Effort.dated(kwargs, %{"kind" => "splash"}, "2026-12-29") == dated
    assert Whittle.Large.Effort.dated(kwargs, %{"kind" => "splash"}, nil) == kwargs
    # A server the person runs may turn away what it doesn't know.
    assert {:ok, _} = Teacher.stream([%{role: "user", content: "hi"}], fn _ -> :ok end, [], nil, "low", "2026-12-29")
    assert_received {:large, asked}
    refute is_map_key(asked["chat_template_kwargs"], "current_date")
  end

  describe "over /v1" do
    setup do
      fake_large()
      :ok
    end

    defp v1(body, opts \\ []) do
      conn = %{Plug.Test.conn(:post, "/v1/chat/completions", JSON.encode!(body)) | host: "127.0.0.1"}
      conn |> Plug.Conn.put_req_header("authorization", "Bearer " <> Service.key()) |> Service.call(opts)
    end

    test "without the client saying, the model's default for a person, sent both ways" do
      conn = v1(%{model: "glim", messages: [%{role: "user", content: "hi"}]})
      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "x-whittle-effort") == ["medium"]
      assert_received {:large, asked}
      assert asked["reasoning_effort"] == "medium"
      assert asked["chat_template_kwargs"] == %{"reasoning_effort" => "medium"}

      Teacher.effort("glim", "high")
      v1(%{model: "glim", stream: true, messages: [%{role: "user", content: "hi"}]})
      assert_received {:large, %{"stream" => true, "reasoning_effort" => "high"}}
    end

    test "the client's reasoning_effort or enable_thinking wins, mapped for the model" do
      v1(%{model: "glim", reasoning_effort: "none", messages: [%{role: "user", content: "hi"}]})
      assert_received {:large, %{"reasoning_effort" => "low", "chat_template_kwargs" => %{"reasoning_effort" => "low"}}}

      v1(%{model: "glim", chat_template_kwargs: %{enable_thinking: false}, messages: [%{role: "user", content: "hi"}]})
      assert_received {:large, %{"reasoning_effort" => "low"}}

      # A server you run: as it always was.
      v1(%{model: "big", reasoning_effort: "high", messages: [%{role: "user", content: "hi"}]})
      assert_received {:large, asked}
      assert asked["reasoning_effort"] == "high" and asked["chat_template_kwargs"] == %{"enable_thinking" => true}
    end

    test "the orchestrator may choose it, unless the client said" do
      Orchestrator.set(true)
      unsure = fn _, _ -> %Decision{model: nil, source: :none} end

      orchestrated = fn chosen ->
        [
          decide: unsure,
          orchestrator: [
            specialists: @specialists,
            chat: chat([hand(%{"task" => "x", "effort" => chosen})]),
            answer: fn _, _ -> {:error, "no"} end
          ]
        ]
      end

      v1(%{model: "whittle", messages: [%{role: "user", content: "zz fix the build"}]}, orchestrated.("xhigh"))
      assert_received {:chat, _, tools}
      assert effort_of(tools)["enum"] == Effort.scale()
      assert_received {:large, %{"model" => "glim", "reasoning_effort" => "xhigh"}}

      # A model named: it still may, as that doesn't say how much.
      v1(%{model: "glim", messages: [%{role: "user", content: "zz fix the build"}]}, orchestrated.("high"))
      assert_received {:large, %{"reasoning_effort" => "high"}}
      assert_received {:chat, _, _}

      # Said by the client: not offered, and never overridden.
      v1(
        %{model: "whittle", reasoning_effort: "low", messages: [%{role: "user", content: "zz fix the build"}]},
        orchestrated.("xhigh")
      )

      assert_received {:chat, _, tools}
      assert effort_of(tools) == nil
      assert_received {:large, %{"reasoning_effort" => "low"}}
    end
  end

  ## The orchestrator

  test "hand_to_large takes an effort only when the large model can be told, and the fingerprint's tools never have it" do
    {:ok, _} = Teacher.add("ollama", "openai", at: "http://127.0.0.1:2/v1", model: "o")
    refute Effort.offered?()
    assert Tools.render("x", specialists: @specialists)["tools"] == Tools.tools(@specialists)

    {:ok, _} = Teacher.add("glim", "openai", at: "http://127.0.0.1:1/v1", model: "glim", thinking: @glimmer)
    # Not the default, and not offered to choose: still none.
    refute Effort.offered?()
    Teacher.make_default("glim")
    assert Effort.offered?()

    tools = Tools.render("x", specialists: @specialists, effort: true)["tools"]
    assert %{"type" => "string", "enum" => ~w(none low medium high xhigh), "description" => described} = effort_of(tools)
    assert described =~ "high or xhigh for long multi-step code"
    refute hand_tool(tools)["parameters"]["required"] |> Enum.member?("effort")
    refute effort_of(Tools.tools(@specialists))
  end

  test "its choice is the outcome's, and one off the scale, or not offered, is left out for the default" do
    run = fn args, more ->
      Orchestrator.run(
        "zz fix it",
        [specialists: @specialists, chat: chat([hand(args)]), answer: fn _, _ -> {:error, "no"} end] ++ more
      )
    end

    o = run.(%{"task" => "x", "effort" => "high"}, effort: true, large: [])
    assert o.kind == :hand and o.effort == "high"
    assert Orchestrator.title(List.last(o.steps)) == "handed it to the large model, at effort high, which it chose"

    o = run.(%{"task" => "x", "effort" => "max"}, effort: true, large: [])
    assert o.kind == :hand and o.effort == nil and o.task == "x"

    o = run.(%{"task" => "x", "effort" => "high"}, effort: false, large: [])
    assert o.kind == :hand and o.effort == nil and o.task == "x"
  end

  test "whittle run: --effort is yours, else the orchestrator's choice, and --why and --json say which and who" do
    fake_large()
    Orchestrator.set(true)
    Application.put_env(:whittle, :orchestrator_chat, chat([hand(%{"task" => "x", "effort" => "high"})]))
    on_exit(fn -> Application.delete_env(:whittle, :orchestrator_chat) end)

    assert {:ok, json} = CLI.command(["run", "--why", "--json", "--", "zz wobble the thing"])
    assert %{"effort" => "high", "effort_by" => "orchestrator", "steps" => steps} = JSON.decode!(json)
    assert %{"effort" => "high", "effort_chosen_by" => "orchestrator"} = List.last(steps)

    Application.put_env(:whittle, :orchestrator_chat, chat([hand(%{"task" => "x", "effort" => "high"})]))
    assert {:ok, json} = CLI.command(["run", "--json", "--", "zz wobble the thing"])
    assert %{"answer" => "Hello", "effort" => "high", "effort_by" => "orchestrator"} = JSON.decode!(json)
    assert_received {:large, %{"reasoning_effort" => "high"}}

    # Said: not offered, and sent as said.
    flush()
    Application.put_env(:whittle, :orchestrator_chat, chat([hand(%{"task" => "x"})]))
    assert {:ok, json} = CLI.command(["run", "--json", "--effort", "xhigh", "--", "zz wobble the thing"])
    assert %{"effort" => "xhigh", "effort_by" => "you"} = JSON.decode!(json)
    assert_received {:chat, _, tools}
    assert effort_of(tools) == nil
    assert_received {:large, %{"reasoning_effort" => "xhigh"}}

    # Neither: Whittle's default for a person.
    Application.put_env(:whittle, :orchestrator_chat, chat([hand(%{"task" => "x"})]))
    assert {:ok, json} = CLI.command(["run", "--json", "--", "zz wobble the thing"])
    assert %{"effort" => "medium", "effort_by" => "whittle default"} = JSON.decode!(json)
    assert_received {:large, %{"reasoning_effort" => "medium"}}

    assert {:error, "Say how much the large model thinks first with --effort" <> _} =
             CLI.command(["run", "--effort", "max", "hi"])
  end

  describe "over ACP" do
    defp acp(chat) do
      test = self()

      large = fn work, main ->
        send(test, {:large_work, work})
        send(main, {:update, self(), ACP.text("big says")})
      end

      orchestrator = [specialists: @specialists, chat: chat, answer: fn _, _ -> {:error, "no"} end]

      ACP.new(fn line -> send(test, {:sent, JSON.decode!(line)}) end, &Answer.give/2,
        sort: fn _ -> nil end,
        large: large,
        coordinator: [claim: fn _ -> nil end, learned: [], orchestrator: orchestrator]
      )
    end

    defp say(s, m), do: ACP.handle({:line, JSON.encode!(Map.put(m, :jsonrpc, "2.0")) <> "\n"}, s)

    defp session(s, more) do
      s = say(s, %{id: 0, method: "initialize", params: %{protocolVersion: 1}})
      s = say(s, %{id: 1, method: "session/new", params: %{cwd: "/tmp", mcpServers: []}})
      assert_receive {:sent, %{"id" => 1, "result" => %{"sessionId" => id}}}
      {Enum.reduce(more, s, fn m, s -> say(s, Map.put(m, :params, Map.put(m.params, :sessionId, id))) end), id}
    end

    defp prompt(s, id, text),
      do:
        s |> say(%{id: 9, method: "session/prompt", params: %{sessionId: id, prompt: [%{type: "text", text: text}]}}) |> settle()

    defp settle(s) do
      receive do
        {kind, _, _} = m when kind in [:update, :ask, :pending] -> settle(ACP.handle(m, s))
        {:EXIT, _, _} = m -> ACP.handle(m, s)
      after
        2000 -> flunk("never finished")
      end
    end

    setup do
      {:ok, _} = Teacher.add("glim", "openai", at: "http://127.0.0.1:1/v1", model: "glim", thinking: @glimmer)
      Orchestrator.set(true)
      :ok
    end

    test "the orchestrator's effort goes to the large model, unless the session picked one" do
      {s, id} = session(acp(chat([hand(%{"task" => "x", "effort" => "high"})])), [])
      prompt(s, id, "zz wobble fix")
      assert_received {:large_work, %{effort: "high"}}
      assert_received {:chat, _, _}

      pick = %{id: 5, method: "session/set_config_option", params: %{configId: "effort", value: "low"}}
      {s, id} = session(acp(chat([hand(%{"task" => "x", "effort" => "high"})])), [pick])
      assert_receive {:sent, %{"id" => 5, "result" => %{"configOptions" => [_, %{"id" => "effort", "currentValue" => "low"}]}}}
      prompt(s, id, "zz wobble fix")
      assert_received {:chat, _, tools}
      assert effort_of(tools) == nil
      assert_received {:large_work, %{effort: "low"}}

      bad = %{id: 6, method: "session/set_config_option", params: %{configId: "effort", value: "max"}}
      session(acp(chat([])), [bad])
      assert_receive {:sent, %{"id" => 6, "error" => %{"code" => -32602}}}
    end
  end

  ## Teaching

  test "teaching says how much to think for the large requests whose kind says, even with one large model" do
    TestEnv.models(["timezone", "mac"])
    specialists = for name <- ["timezone", "mac"], do: Map.merge(hd(@specialists), %{tool: name, model: name, kind: "cli"})
    answer = fn _, ctx -> {:ok, %Whittle.Coordinator.Result{text: "It's 13:30.", by: ctx[:model], verified: true}} end
    base = [specialists: specialists, answer: answer, none: ["write a poem about rain"], large: []]

    {:ok, %{rows: rows}} = Data.build([effort: true] ++ base)
    large = Enum.filter(rows, &(&1.kind == :large))

    assert Enum.sort(Enum.uniq(for %{row: r} <- large, {needs, t} <- Data.large_tasks(), t == Data.request(r), do: needs)) ==
             ["quick", "tools"]

    for %{row: row} <- large do
      [%{"function" => %{"arguments" => args}}] = List.last(row["messages"])["tool_calls"]
      {needs, _} = Enum.find(Data.large_tasks(), fn {_, text} -> text == Data.request(row) end)
      assert args["effort"] == %{"tools" => "high", "quick" => "none"}[needs]
      refute is_map_key(args, "model")
      assert effort_of(row["tools"])
    end

    # The rest leave it out, for the default.
    [none] = Enum.filter(rows, &(&1.kind == :none))
    [%{"function" => %{"arguments" => args}}] = List.last(none.row["messages"])["tool_calls"]
    refute is_map_key(args, "effort")

    # Not offered: none, and the tools are as they were.
    {:ok, %{rows: rows}} = Data.build([effort: false] ++ base)
    refute Enum.any?(rows, &(&1.kind == :large))
    assert Enum.all?(rows, &(&1.row["tools"] == Tools.tools(specialists)))
  end

  ## Evals

  test "an eval run asks at the effort given, or the model's default, keeps it, and says it" do
    fake_large()

    {:ok, run} = Whittle.Eval.run("glim", suites: ["json"], repeat: 1, effort: "high")
    assert run.opts["effort"] == "high"
    assert_received {:large, %{"messages" => [%{"content" => "Say OK."}], "reasoning_effort" => "high"}}
    assert Report.said(run) =~ "thinking first at effort high"

    {:ok, other} = Whittle.Eval.run("glim", suites: ["json"], repeat: 1)
    assert other.opts["effort"] == "medium"

    assert Report.list(Store.runs()) =~ "(effort medium)"
    compared = Report.compare(Store.get(run.id), Store.get(other.id))
    assert compared =~ ~r/effort high\s+effort medium/
    assert compared =~ "different efforts"

    assert {:error, "Give --effort as one of: none, low" <> _} = Whittle.Eval.run("glim", suites: ["json"], effort: "max")
    assert {:error, "Give --effort" <> _} = CLI.call(["eval", "glim", "--effort", "max", "--json"])
  end
end
