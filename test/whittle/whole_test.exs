defmodule Whittle.WholeTest do
  @moduledoc "What's too long, or cut off, is said, and never taken for all of it."
  use ExUnit.Case
  import ExUnit.CaptureIO
  alias Whittle.{ACP, Cleaner, CLI, Desk, Engine, Harness, Long, Orchestrator, Refs, Teacher}
  alias Whittle.Engine.OpenAI
  alias Whittle.Large.Fit

  setup do: {:ok, dir: Whittle.TestEnv.home("whole")}

  # A server that answers with what `reply` gives: `{status, text for a stream, or a map}`.
  defmodule Server do
    import Plug.Conn
    def init(reply), do: reply

    def call(%{path_info: ["v1", "models"]} = conn, _),
      do: conn |> put_resp_content_type("application/json") |> send_resp(200, ~s({"data":[{"id":"big"}]}))

    def call(conn, reply) do
      {:ok, body, conn} = read_body(conn, length: 50_000_000)
      {status, said} = reply.(JSON.decode!(body))
      stream? = is_binary(said)

      conn
      |> put_resp_content_type(if(stream?, do: "text/event-stream", else: "application/json"))
      |> send_resp(status, if(stream?, do: said, else: JSON.encode!(said)))
    end
  end

  # A server that says how much it reads, in the way of one kind or another.
  defmodule Says do
    import Plug.Conn
    def init(said), do: said

    def call(conn, said) do
      case said["/" <> Enum.join(conn.path_info, "/")] do
        nil -> send_resp(conn, 404, "")
        body -> conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(body))
      end
    end
  end

  defp serve(reply) do
    server = start_supervised!({Bandit, plug: {Server, reply}, port: 0, ip: :loopback, startup_log: false}, id: make_ref())
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}/v1"
  end

  defp large(reply), do: {:ok, _} = Teacher.add("big", "openai", at: serve(reply), model: "big")
  defp part(delta, why \\ nil), do: "data: #{JSON.encode!(%{choices: [%{delta: delta, finish_reason: why}]})}\n\n"
  defp hi, do: [%{role: "user", content: "hi"}]
  defp tool, do: %{type: "function", function: %{name: "read", description: "Reads.", parameters: %{}}}

  defp too_long,
    do: {400, %{error: %{message: "request (9000 tokens) exceeds the available context size (4096 tokens), try increasing it"}}}

  describe "an answer" do
    test "that stopped at the most it may write says so" do
      large(fn
        %{"stream" => true} -> {200, part(%{content: "half"}) <> part(%{}, "length") <> "data: [DONE]\n\n"}
        _ -> {200, %{choices: [%{message: %{content: "half"}, finish_reason: "length"}]}}
      end)

      assert {"half", true} = Teacher.whole(hi())
      assert {:ok, %{text: "half", cut: true}} = Teacher.stream(hi(), & &1)
      assert {:cut, "half"} = Teacher.answer(%{instructions: "x"}, "hi")
    end

    test "that's done isn't" do
      large(fn _ -> {200, part(%{content: "all"}) <> part(%{}, "stop") <> "data: [DONE]\n\n"} end)
      assert {:ok, %{text: "all", cut: false}} = Teacher.stream(hi(), & &1)
    end

    test "whose server broke partway is an error, however it says so" do
      for {ending, why} <- [
            {"data: #{JSON.encode!(%{error: %{message: "out of memory"}})}\n\n", "stopped partway: out of memory"},
            {"error: #{JSON.encode!(%{message: "out of memory"})}\n\n", "stopped partway"},
            # mlx_lm.server only goes quiet.
            {"", "stopped before its answer was done"}
          ] do
        large(fn _ -> {200, part(%{content: "half"}) <> ending} end)
        assert {:error, said} = Teacher.stream(hi(), & &1)
        assert said =~ why
      end
    end

    test "of a small model that's cut is wrong, unless the end isn't needed" do
      long = String.duplicate("word ", 100)
      h = %{check: [], tries: 2, finish: []}
      ask = fn _, _ -> {:cut, long} end
      assert {:wrong, ^long, why, %{tries: 0}} = Harness.run(h, "x", ask)
      assert why == Harness.cut()
      # A model held to one line needs only the first of a ramble.
      ramble = fn _, _ -> {:cut, "Good name\n" <> long} end
      assert {:ok, "Good name", _} = Harness.run(%{h | check: ["line"]}, "x", ramble)
    end

    test "that isn't one of the choices picks none of them" do
      labels = [%{name: "first"}, %{name: "second"}]
      ask = fn at, inputs -> OpenAI.call(at, %{"kind" => "openai"}, "predict", %{labels: labels, inputs: inputs}, & &1) end
      odd = serve(fn _ -> {200, %{choices: [%{message: %{content: "Sorry"}}]}} end)
      assert {:ok, %{"results" => [%{"label" => nil, "confidence" => +0.0}]}} = ask.(odd, ["x"])

      assert %{warning: "The model didn't say whether 1 of 1 names" <> _} =
               Cleaner.clean("Ask Zxqvina", fn [_] -> {:ok, [{nil, 0.0}]} end)

      one =
        serve(fn %{"messages" => m} ->
          {200, %{choices: [%{message: %{content: if(List.last(m)["content"] == "x", do: "Sorry", else: "B")}}]}}
        end)

      assert {:ok, %{"results" => [%{"label" => nil}, %{"label" => "second"}]}} = ask.(one, ["x", "y"])
    end
  end

  describe "a request that's too long" do
    test "isn't taken for one that can't have tools" do
      large(fn a ->
        if String.length(hd(a["messages"])["content"]) > 2000, do: too_long(), else: {200, part(%{content: "ok"}, "stop")}
      end)

      assert {:error, why} = Teacher.stream([%{role: "user", content: String.duplicate("a", 3000)}], & &1, [tool()])
      assert OpenAI.too_long?(why) and OpenAI.tokens_said(why) == {9000, 4096}
      assert Teacher.tools?()

      large(fn a ->
        if a["tools"],
          do: {400, %{error: %{message: "tools param requires --jinja flag"}}},
          else: {200, part(%{content: "ok"}, "stop")}
      end)

      assert {:ok, %{text: "ok"}} = Teacher.stream(hi(), & &1, [tool()])
      refute Teacher.tools?()
    end

    test "is told from other refusals" do
      no = "the model server said 429: too many requests for this context window"
      refute OpenAI.too_long?(no)
      refute OpenAI.too_long?("the model server said 400: rate limit: too many tokens per minute")
      refute OpenAI.too_long?("the model server said 400: tools are not supported")
      assert OpenAI.too_long?("the model server said 400: This model's maximum context length is 4096 tokens")
      assert OpenAI.too_long?("the model server said 400: prompt is too long: 9 > 8")
    end

    test "is asked again with less, and the person's told" do
      me = self()

      large(fn a ->
        size = String.length(JSON.encode!(a["messages"]))
        send(me, {:asked, size, List.last(a["messages"])["content"]})
        if size > 12_000, do: too_long(), else: {200, part(%{content: "fine"}, "stop") <> "data: [DONE]\n\n"}
      end)

      history =
        for n <- 1..10,
            m <- [%{role: "user", content: "ask #{n}"}, %{role: "assistant", content: String.duplicate("said #{n} ", 400)}],
            do: m

      ACP.Answer.large(%{message: "and now?", history: history}, me)
      assert_received {:asked, big, _}
      assert_received {:asked, small, "and now?"}
      assert big > 12_000 and small <= 12_000
      thought = for {:update, _, %{sessionUpdate: "agent_thought_chunk", content: %{text: t}}} <- mail(), do: t
      assert Enum.join(thought) =~ ~r/left out the first \d+ turns of the chat/
    end

    test "that can't be made shorter says what to do" do
      large(fn _ -> too_long() end)
      ACP.Answer.large(%{message: "hi"}, self())

      assert Enum.any?(
               mail(),
               &match?({:update, _, %{content: %{text: "That's more than the large model can read at once" <> _}}}, &1)
             )
    end
  end

  test "an answer that's cut ends the turn as ACP says, and can go on" do
    large(fn _ -> {200, part(%{content: "half"}, "length") <> "data: [DONE]\n\n"} end)
    ACP.Answer.large(%{message: "hi"}, self())
    mail = mail()
    assert Enum.any?(mail, &match?({:stop_reason, _, "max_tokens"}, &1))
    assert Enum.any?(mail, &match?({:update, _, %{content: %{text: "\n\nWhittle stopped it there: that's the most" <> _}}}, &1))
  end

  defp mail do
    receive do
      m -> [m | mail()]
    after
      0 -> []
    end
  end

  describe "fitting a chat" do
    defp turn(n, size),
      do: [%{role: "user", content: "ask #{n}"}, %{role: "assistant", content: String.duplicate("said#{n} ", size)}]

    defp chat(n, size),
      do: [%{role: "system", content: "Rules."} | Enum.flat_map(1..n, &turn(&1, size))] ++ [%{role: "user", content: "and now?"}]

    test "an MLX model is given what it says it's made for, up to 65,536 tokens, and one nobody knows 32,768" do
      hub = Path.join(System.tmp_dir!(), "whittle-hub-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(hub) end)

      engine = fn model, config ->
        dir = Path.join([hub, "models--" <> String.replace(model, "/", "--"), "snapshots", "abc"])
        File.mkdir_p!(dir)
        File.write!(Path.join(dir, "config.json"), JSON.encode!(config))
        %{"kind" => "mlx", "model" => model, "hub" => hub}
      end

      # What the 9B says of itself: 8 of its 32 layers look at all it has read, about 32 KB a token.
      nine = %{
        max_position_embeddings: 262_144,
        num_hidden_layers: 32,
        num_attention_heads: 16,
        num_key_value_heads: 4,
        head_dim: 256,
        layer_types: List.flatten(List.duplicate(~w(linear_attention linear_attention linear_attention full_attention), 8))
      }

      gb = 1024 ** 3
      assert Fit.limit(engine.("whittle-test/nine", %{text_config: nine}), nil, 48 * gb) == 262_144
      # Half of this memory holds 131,072 of them, and it's never given less than it was.
      assert Fit.limit(engine.("whittle-test/nine", %{text_config: nine}), nil, 8 * gb) == 131_072
      assert Fit.limit(engine.("whittle-test/nine", %{text_config: nine}), nil, 2 * gb) == 65_536
      assert Fit.limit(engine.("whittle-test/long", %{text_config: %{max_position_embeddings: 262_144}})) == 65_536
      assert Fit.limit(engine.("whittle-test/short", %{max_position_embeddings: 8_192})) == 8_192
      assert Fit.limit(engine.("whittle-test/unsaid", %{})) == 32_768
      assert Fit.limit(%{"kind" => "mlx", "model" => "whittle-test/gone"}) == 32_768
      assert Fit.limit(%{"kind" => "openai", "at" => "http://127.0.0.1:1"}) == 32_768
      assert Fit.limit(%{"kind" => "splash", "context" => 131_072}) == 131_072
      # What its server says is what counts, over its recipe.
      assert Fit.limit(%{"kind" => "splash", "context" => 65_536}, 1_048_576) == 1_048_576
      assert Fit.limit(%{"kind" => "llama.cpp", "context" => 65_536}, 40_000) == 40_000
    end

    test "is what the server says, and what's usual when it doesn't" do
      models = fn m -> %{"/v1/models" => %{data: [%{id: "other", context_length: 5}, Map.put(m, :id, "big")]}} end
      props = fn n -> %{"/props" => %{default_generation_settings: %{n_ctx: n}}} end

      for {kind, said, reads} <- [
            {"splash", models.(%{context_length: 1_048_576, max_model_len: 1_048_576}), 1_048_576},
            {"openai", models.(%{max_model_len: 200_000}), 200_000},
            {"openai", models.(%{}), nil},
            {"openai", %{}, nil},
            # Its models say what the model was made for. Its slots say what it really has.
            {"llama.cpp", Map.merge(models.(%{meta: %{n_ctx_train: 1_048_576}}), props.(763_904)), 763_904},
            {"llama.cpp", models.(%{}), nil}
          ] do
        server = start_supervised!({Bandit, plug: {Says, said}, port: 0, ip: :loopback, startup_log: false}, id: make_ref())
        {:ok, {_, port}} = ThousandIsland.listener_info(server)
        url = "http://127.0.0.1:#{port}/v1"
        assert OpenAI.reads(url, %{"kind" => kind, "model" => "big"}) == reads

        if kind == "openai" do
          {:ok, _} = Teacher.add("big", "openai", at: url, model: "big")
          assert Teacher.reads("big") == (reads || 32_768)
        end
      end
    end

    test "leaves what fits alone" do
      assert {m, nil} = Fit.fit(chat(3, 10), [], 32_768, 8_192)
      assert m == chat(3, 10)
    end

    test "leaves out the oldest turns, which can be searched, and keeps the rules and what's asked" do
      {m, said} = Fit.fit(chat(20, 500), [], 16_000, 4_000)
      assert Fit.tokens(m) <= 12_000
      assert [%{role: "system", content: "Rules.\n\nThe first " <> note} | _] = m
      assert List.last(m).content == "and now?"
      assert said =~ "turns of the chat"
      [_, id] = Regex.run(~r/ref (r\w{10})/, note)
      assert {:ok, found} = Refs.expand(id, %{"question" => "said1"})
      assert found =~ "said1"
    end

    test "clears the oldest tool results first, and never the last few" do
      result = fn n -> %{role: "tool", tool_call_id: "#{n}", content: "result#{n} " <> String.duplicate("x", 9_000)} end
      m = [%{role: "system", content: "Rules."}, %{role: "user", content: "look"} | Enum.map(1..6, result)]
      {fitted, said} = Fit.fit(m, [], 16_000, 4_000)
      tools = for %{role: "tool"} = t <- fitted, do: t.content
      assert hd(tools) =~ ~r/\A\[ref r\w{10} .*It started: result1/s
      assert Enum.take(tools, -3) == for(n <- 4..6, do: result.(n).content)
      assert said =~ "older tool result"
      refute said =~ "of the chat"
    end

    test "clears the same things at the next step, so the prompt goes on starting the same" do
      starts =
        for n <- 20..22 do
          {m, _} = Fit.fit(chat(n, 500), [], 16_000, 4_000)
          m |> Enum.take(4) |> Enum.map(& &1.content)
        end

      assert [_] = Enum.uniq(starts)
    end

    test "cuts the middle of one long message, and only says it's kept when it is" do
      long = "START " <> String.duplicate("filler ", 20_000) <> " END"

      {[_, %{content: c}], said} =
        Fit.fit([%{role: "system", content: "R"}, %{role: "user", content: long}], [], 16_000, 4_000, keep: false)

      assert String.starts_with?(c, "START") and String.ends_with?(c, "END")
      assert c =~ "The middle is left out" and not (c =~ "expand")
      assert Fit.tokens(c) <= 12_000
      assert said =~ "the middle of 1 long message"
    end

    test "never sends more than fits, whatever's in it" do
      for sizes <- [[1], [50, 1, 9000], [9000, 9000, 9000], [40_000]], limit <- [4_096, 16_000, 65_536] do
        m = [%{role: "system", content: "R"} | for(n <- sizes, do: %{role: "user", content: String.duplicate("wörd ", n)})]
        {fitted, _} = Fit.fit(m, [tool()], limit, 8_192, keep: false)
        assert Fit.tokens(fitted) + Fit.tokens([tool()]) <= limit
      end
    end
  end

  describe "a long file" do
    test "is written again a part at a time, with nothing lost" do
      text = Enum.map_join(1..60, "\n\n", &"Paragraph #{&1}. #{String.duplicate("Some words here. ", 12)}")
      parts = Long.parts(text)
      assert length(parts) > 3 and Enum.all?(parts, &(String.length(&1) <= 3_000))
      assert Enum.join(parts) == String.trim(text)
      assert {:ok, out, nil} = Long.ask(%{"name" => "plain", "only" => "text"}, text, &{:ok, String.trim(&1)})
      assert out =~ "Paragraph 1." and out =~ "Paragraph 60."
      assert Enum.join(Long.parts(String.duplicate("x", 7_000))) == String.duplicate("x", 7_000)

      assert {:error, "Part 2 of " <> _} =
               Long.ask(%{"only" => "text"}, text, &if(&1 =~ "Paragraph 1.", do: {:ok, "a"}, else: {:error, "No."}))

      assert {:error, "That's too long for plain" <> _} =
               Long.ask(%{"name" => "plain", "only" => "text"}, String.duplicate("a b ", 20_000), & &1)
    end

    test "for a short answer is its start and end, and says so" do
      text = "START " <> String.duplicate("filler ", 3_000) <> "END"
      assert {:ok, given, note} = Long.ask(%{"kind" => "text"}, text, &{:ok, &1})
      assert given =~ "START" and given =~ "END" and given =~ "left out here"
      assert note =~ ~r/\d+ characters in the middle weren't/
      assert {:ok, "short", nil} = Long.ask(%{"kind" => "text"}, "short", &{:ok, &1})
      # A larger model reads more of it well.
      assert {:ok, ^text, nil} = Long.ask(%{"kind" => "text", "size" => "medium"}, text, &{:ok, &1})
      assert {:ok, _, "Only the start" <> _} = Long.ask(%{"size" => "medium"}, String.duplicate(text, 12), &{:ok, &1})
    end

    test "with whittle run reaches the model whole, or says what didn't", %{dir: dir} do
      me = self()

      at =
        serve(fn a ->
          send(me, {:asked, JSON.encode!(a["messages"])})
          {200, %{choices: [%{message: %{content: "bug"}, finish_reason: "stop"}]}}
        end)

      for size <- ~w(tiny small medium), do: Engine.put(size, "openai", at: at)
      file = Path.join(dir, "long.txt")
      File.write!(file, String.duplicate("line of it. ", 18_000) <> "THE-END")
      run = fn model -> CLI.command(["run", "--json", "--model", model, "--file", file, "--", "do it"]) end

      capture_io(fn -> send(me, {:out, run.("triage")}) end)
      assert_received {:out, {:ok, json}}
      assert %{"model" => "triage", "note" => "Only the start and end were read" <> _} = JSON.decode!(json)
      assert_received {:asked, asked}
      assert asked =~ "THE-END" and asked =~ "long.txt contains: "

      mail()
      File.write!(file, String.duplicate("line of it. ", 800) <> "THE-END")
      # One that writes it again gets every part of it, and nothing that isn't in it.
      capture_io(fn -> send(me, {:out, run.("plain")}) end)
      assert_received {:out, _}
      assert_received {:asked, asked}
      refute asked =~ "contains: line"
    end

    test "attached in a chat, with others, is all given to the model asked" do
      me = self()

      at =
        serve(fn a ->
          send(me, {:asked, List.last(a["messages"])["content"]})
          {200, %{choices: [%{message: %{content: "bug"}, finish_reason: "stop"}]}}
        end)

      for size <- ~w(tiny small medium), do: Engine.put(size, "openai", at: at)
      file = &%{"type" => "resource", "resource" => %{"uri" => "file:///#{&1}", "text" => &2}}
      long = String.duplicate("line of it. ", 300) <> "END-OF-FIRST"
      prompt = [%{"type" => "text", "text" => "sort it"}, file.("a.txt", long), file.("b.txt", "THE-SECOND")]
      ACP.Answer.give(%{prompt: prompt, pending: nil, cwd: "/tmp", task: make_ref(), named: "triage"}, me)
      asked = for {:asked, a} <- mail(), do: a
      assert Enum.any?(asked, &(&1 =~ "END-OF-FIRST" and &1 =~ "THE-SECOND"))
    end

    test "goes to the large model with what's asked", %{dir: dir} do
      me = self()

      large(fn a ->
        send(me, {:asked, List.last(a["messages"])["content"]})
        {200, %{choices: [%{message: %{content: "Fine."}, finish_reason: "length"}]}}
      end)

      Orchestrator.set(true)
      Application.put_env(:whittle, :orchestrator_chat, fn _, _, _ -> {:error, "no"} end)
      on_exit(fn -> Application.delete_env(:whittle, :orchestrator_chat) end)
      file = Path.join(dir, "notes.txt")
      File.write!(file, "The meeting is on Tuesday.")

      capture_io(:stderr, fn -> send(me, {:out, CLI.command(["run", "zxqv summarise the quarterly minutes", "--file", file])}) end)

      assert_received {:out, out}
      assert_received {:asked, asked}, inspect(out)
      assert asked =~ "The meeting is on Tuesday."
      assert {:ok, "Fine.\n\n[It stopped here, at the most it writes at once.]"} = out
    end
  end

  test "text is cleaned whole, or not at all" do
    long = String.duplicate("word ", 24_000) <> "THE-END"
    assert {:ok, out} = Desk.look("hide private things", "leak-guard", long)
    assert out =~ "THE-END"
    assert {:error, "That's too long to clean at once" <> _} = Desk.look("hide", "leak-guard", String.duplicate("word ", 41_000))

    # The model's shown the words it's asked about, wherever in a line they are.
    assert %{text: _} = Cleaner.clean(long, fn _ -> false end)
  end
end
