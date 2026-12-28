defmodule Whittle.MCP do
  @moduledoc """
  Lets any agent that speaks the Model Context Protocol use the small models:
  https://modelcontextprotocol.io. It starts `whittle mcp`, and they exchange
  lines of JSON.

  Whoever's asking is another model, so `small_model` only ever looks. It's
  refused whatever changes something, goes online, or uses your accounts: those
  are for a person to ask for. See `Whittle.Desk`.

  Each small model that could ever answer here also has a tool of its own,
  named for it, such as `timezone`, described by what it's for in the words
  someone would ask with, so an agent sees it where it fits. Every answer says
  which model gave it and how long it took.

  `local_agent` takes a whole task, as `whittle acp` does: see
  `Whittle.MCP.Agent`. What a small model would change is put to the person,
  through the client, and refused if the client can't ask them.

  `web_fetch` gets a public web page as readable text, with Whittle's own
  checks, and `web_search` searches with Parallel, or the person's SearXNG (see
  `Whittle.ACP.Web`). Both are always offered, and fail at once when this Mac
  isn't online.

  `eval_brief` and `eval_check` are for an agent writing an eval suite (see
  `Whittle.MCP.Evals`). Neither adds one: that's the person's.
  """
  alias Whittle.{
    ACP,
    Calc,
    Capabilities,
    Coordinator,
    Decide,
    Desk,
    MCP.Agent,
    Jobs,
    MCP.Evals,
    MCP.Memory,
    Models,
    Orchestrator,
    Runner,
    Teacher
  }

  alias Whittle.ACP.Web
  alias Whittle.Refs

  @versions ~w(2025-11-25 2025-06-18 2025-03-26 2024-11-05)
  @most 200_000

  @doc "Serves until the other end goes away."
  def serve do
    ACP.listen()
    # Small models share the Runner's model process, so one needn't load again each time.
    Runner.started()
    # An agent that starts this may use Whittle's address for its model too
    # (whittle attach), so that's started alongside, if there's a large model to serve.
    if Whittle.Teacher.all() != %{} and System.get_env("WHITTLE_NO_SERVE") != "1", do: spawn(fn -> Whittle.Service.ensure() end)
    loop()
  end

  defp loop do
    receive do
      {kind, line} when kind in [:line, :later] ->
        with %{} = reply <- handle(line), do: write(reply)
        loop()

      :done ->
        :ok

      _ ->
        loop()
    end
  end

  defp write(message), do: IO.write([JSON.encode!(message), "\n"])

  @doc """
  The reply to one line, or nil if it needs none. `ask`, and `ctx`, what
  `Whittle.Coordinator.decide/2` is given, are for tests.
  """
  def handle(line, ask \\ &ask/1, ctx \\ []) do
    case JSON.decode(line) do
      {:ok, %{"method" => method, "id" => id} = m} when is_binary(method) ->
        # The request's own id goes along, so a stop for it can be told apart.
        params = Map.put(map(m["params"]), "_id", id)

        case reply(method, params, {ask, ctx}) do
          {:error, code, why} -> error(id, code, why)
          result -> %{jsonrpc: "2.0", id: id, result: result}
        end

      # A notice, or an answer to something never asked.
      {:ok, %{}} ->
        nil

      {:ok, _} ->
        error(nil, -32600, "That isn't a request.")

      _ ->
        if String.trim(line) != "", do: error(nil, -32700, "That isn't JSON.")
    end
  end

  defp error(id, code, why), do: %{jsonrpc: "2.0", id: id, error: %{code: code, message: why}}
  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}

  defp reply("initialize", params, _) do
    # Whether the client can put a question to its person.
    Process.put({__MODULE__, :elicit}, is_map(params["capabilities"]) and is_map(params["capabilities"]["elicitation"]))
    # Who's asking, so what it remembers says so.
    with %{"name" => name} when is_binary(name) <- params["clientInfo"] do
      Process.put({__MODULE__, :client}, name)
      Whittle.Stats.client(name)
    end

    %{
      protocolVersion: if(params["protocolVersion"] in @versions, do: params["protocolVersion"], else: hd(@versions)),
      capabilities: %{tools: %{}},
      serverInfo: %{name: "whittle", version: to_string(Application.spec(:whittle, :vsn))},
      instructions: instructions() <> "\n\n" <> Whittle.Memory.guidance() <> "\n\n" <> Whittle.Secrets.guidance()
    }
  end

  defp reply("ping", _, _), do: %{}
  defp reply("tools/list", _, _), do: %{tools: tools()}

  defp reply("tools/call", %{"name" => "local_agent"} = params, {_, ctx}) do
    if Process.get({__MODULE__, :busy}),
      do: wrong("The local agent is busy with another task."),
      else: agent(params, ctx) |> referred("local_agent")
  end

  defp reply("tools/call", %{"name" => name} = params, io) do
    call(name, map(params["arguments"]), io) |> referred(name)
  rescue
    _ -> wrong("Whittle couldn't do that.")
  catch
    :exit, _ -> wrong("The model took too long, or stopped.")
  end

  defp reply(method, _, _), do: {:error, -32601, "Whittle doesn't do #{String.slice(method, 0, 50)}."}

  # Only the call that took it lets it go, not one turned away meanwhile.
  defp agent(params, ctx) do
    Process.put({__MODULE__, :busy}, true)
    token = get_in(params, ["_meta", "progressToken"])
    io = %{elicit: &elicit/1, progress: &progress(token, &1), line: &meanwhile(&1, params)}

    case Agent.run(map(params["arguments"]), io, ctx) do
      {:ok, text, data} -> right(if(text == "", do: "Done.", else: text), data)
      {:error, why} -> wrong(why)
    end
  rescue
    _ -> wrong("Whittle couldn't do that.")
  after
    Process.delete({__MODULE__, :busy})
  end

  @doc "What an agent's told Whittle is for, and when to use each tool, with the models that are here."
  def instructions(prefix \\ "") do
    listed =
      case model_tools() do
        [] ->
          ""

        tools ->
          "Each has a tool of its own. Use it before working the answer out yourself, " <>
            "and also when code or text you're writing needs what one of them knows, such as a place's time zone:\n" <>
            Enum.map_join(tools, "\n", &"- #{prefix}#{&1.tool}: \"#{&1.example}\"") <> "\n\n"
      end

    web =
      "#{prefix}web_search searches the web and gives each result's title, address and some of its text. " <>
        "#{prefix}web_fetch gets a public web page as clean text, with its title and address. Pass question to get back only the part about it.\n\n" <>
        "A result too big to give in full comes as a ref, such as [ref r1a2b3c4d5 · …], with its outline and how it starts. #{prefix}expand reads more of it, in its own words: the parts about a question, a section, some lines, or a jq filter for JSON. Expand rather than guess what a ref holds."

    "Small models on this Mac, which cost nothing to ask and send nothing anywhere. They only look: they change nothing and don't go online.\n\n" <>
      listed <>
      "For any arithmetic, #{prefix}calculate works the sum out exactly with a program: use it rather than working it out yourself. " <>
      "For anything else a small model might do, #{prefix}small_model picks one. If none can, do it yourself. For a whole self-contained task (draft a doc, explain some code you paste, answer a question), #{prefix}local_agent hands it to a small model or Whittle's large model on this Mac, so it costs you only the answer." <>
      "\n\n" <> web
  end

  ## Tools

  defp tools do
    fixed() ++
      Enum.map(model_tools(), & &1.spec) ++
      [web_tool(), search_tool(), expand_tool()] ++ Jobs.Tools.tools() ++ Memory.tools() ++ Evals.tools()
  end

  defp fixed do
    request = %{type: "string", description: "What's wanted, in plain words, such as: 3pm in tokyo in lisbon time"}
    safe = %{readOnlyHint: true, destructiveHint: false, openWorldHint: false}

    [
      %{
        name: "small_model",
        title: "Ask a small model",
        description:
          "Has a small model on this Mac answer, so you needn't. Whittle picks the one that takes the least work, unless you name one. It only looks: it changes nothing and goes nowhere online.\n\n#{Decide.said()}",
        inputSchema: %{
          type: "object",
          properties: %{
            request: request,
            model: %{type: "string", enum: names(), description: "Which one. Leave out to have Whittle pick."},
            data: %{
              type: "string",
              description:
                "What it's about, such as JSON to pick from, text to rewrite, or what another small_model call answered, to have one model work on another's answer."
            }
          },
          required: ["request"]
        },
        annotations: safe
      },
      %{
        name: "local_agent",
        title: "Hand a task to the local agent",
        description:
          "Hands a whole, self-contained task to Whittle on this Mac, so you spend no tokens on it beyond the answer: a small model if one does it, working in `folder`, or else Whittle's large model. The large model only answers in words: it's given `task` and nothing else, reads no files and changes nothing. A small model asks the person you're working for before it changes anything, goes online or runs Git. Good for: drafting a doc, explaining code you paste in, a question you'd otherwise spend tokens on. Not for work that needs what you know from this conversation: say all it needs in `task`. Returns what it said and what it did.",
        inputSchema: %{
          type: "object",
          properties: %{
            task: %{type: "string", description: "The whole task, with everything it needs to know."},
            folder: %{type: "string", description: "The full path of the folder to work in, usually the project."},
            model: %{
              type: "string",
              enum: Enum.uniq(["large" | Map.keys(Teacher.all())]) ++ names(),
              description:
                "A small model to use, large for the default large model, or a large model by name. Leave out to have Whittle pick."
            }
          },
          required: ["task", "folder"]
        },
        annotations: %{readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false}
      },
      %{
        name: "calculate",
        title: "Work out a sum",
        description:
          "Works out a sum exactly with this Mac's bc, a program, not a model, and gives the exact result. Use it for any arithmetic rather than working it out yourself: numbers, + - * / ^, brackets, % (15% of 80, 80 + 15%, 80 - 20%), sqrt, sin, cos, atan, ln, log, exp and pi.",
        inputSchema: %{
          type: "object",
          properties: %{expression: %{type: "string", description: "The sum, such as 84.50 * 1.15 / 3"}},
          required: ["expression"]
        },
        annotations: safe
      },
      %{
        name: "pick_model",
        title: "Which model would do",
        description:
          "Says which small model would take a request and how much work it'd be, without asking it. `large` means it's for you.",
        inputSchema: %{type: "object", properties: %{request: request}, required: ["request"]},
        annotations: safe
      },
      %{
        name: "stop_large_models",
        title: "Stop the large models",
        description:
          "Stops each large model Whittle started that's loaded, which frees its memory on this Mac. Each starts again when it's next asked, which takes a while to load. " <>
            "The small models, whittle serve and any model server the person runs themselves are left running. Use it when you're done with the large models, or the person asks.",
        inputSchema: %{type: "object", properties: %{}},
        annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false}
      },
      %{
        name: "list_models",
        title: "List the small models",
        description: "Every small model, by what it's for, what it needs, and how it scored.",
        inputSchema: %{type: "object", properties: %{}},
        annotations: safe
      }
    ]
  end

  @fixed ~w(small_model local_agent calculate pick_model list_models web_fetch web_search expand stop_large_models eval_brief eval_check jobs job_set)

  @doc """
  The small models with a tool of their own: each that could ever answer here
  (see `Whittle.Desk.ever?/1`), but not those that need the large model, which
  `local_agent` takes. Each is `%{tool, model, kind, example, brief, spec}`:
  `brief` is the first sentence of its description, what it's for and how
  it's asked, for `Whittle.Orchestrator.Tools`.
  """
  def model_tools do
    for name <- names(), {:ok, m} <- [Models.get(name)], Desk.ever?(m), Decide.of(name).needs != "large" do
      examples = examples(m)

      %{
        tool: tool_name(name),
        model: name,
        kind: m["kind"],
        example: List.first(examples) || name,
        brief: brief(m, examples),
        spec: %{
          name: tool_name(name),
          title: m["about"] |> to_string() |> capitalized() |> String.slice(0, 80),
          description: described(m, examples),
          inputSchema: %{
            type: "object",
            properties:
              Map.merge(%{request: %{type: "string", description: "What's wanted, in plain words#{such(examples)}"}}, data(m)),
            required: ["request" | if(own(m) == "jq", do: ["data"], else: [])]
          },
          annotations: %{readOnlyHint: true, destructiveHint: false, openWorldHint: false}
        }
      }
    end
    |> Enum.uniq_by(& &1.tool)
  end

  # Its name, as tools may be named. One that'd be taken for one of Whittle's own tools has model_ before it.
  defp tool_name(name) do
    safe = name |> String.replace(~r/[^A-Za-z0-9_-]/, "_") |> String.slice(0, 48)
    if safe in @fixed or String.starts_with?(safe, "memory_"), do: "model_" <> safe, else: safe
  end

  defp own(%{"kind" => "tool", "own" => own}), do: own
  defp own(_), do: nil

  # What it's for, first, in the words people ask with, so a description cut short still says it.
  defp described(m, examples) do
    how =
      case {m["kind"], Decide.of(m["name"]).needs} do
        {"chain", _} -> "Whittle's #{m["name"]} chain answers: models on this Mac, each working on what the one before gave."
        {_, "none"} -> "A program on this Mac answers, not a model, in well under a second."
        {_, size} -> "Whittle's #{m["name"]} model answers, a #{size} model on this Mac."
      end

    looks =
      if m["kind"] == "cli" and Enum.any?(m["commands"] || [], & &1["change"]),
        do: " It only looks: asking it to change something is refused, and the person can do that with whittle run.",
        else: ""

    "#{brief(m, examples)} #{how} Free and private: nothing leaves this Mac.#{looks}"
  end

  # What it's for, and how it's asked: the first sentence of its description.
  defp brief(m, examples) do
    lead =
      case own(m) do
        "jq" ->
          "Picks things out of JSON you give in data: some rows, a count, a total, or a few fields"

        "clean" ->
          "Hides private things in text you give in data, such as names, emails and keys, before it's shared"

        # Whichever says more of what it's for.
        _ ->
          [get_in(m, ["route", "about"]), m["about"], m["name"]]
          |> Enum.filter(&is_binary/1)
          |> Enum.max_by(&String.length/1)
          |> capitalized()
      end

    String.trim_trailing(lead, ".") <> if(examples == [], do: ".", else: ", e.g. " <> quoted(examples) <> ".")
  end

  # Requests it takes, as people put them: for one that runs commands, one for
  # each thing it only looks at; for the rest, what its model.json says it's asked.
  defp examples(%{"kind" => "cli"} = m) do
    looking = for c <- m["commands"] || [], !c["change"], do: c["name"]
    asked = for [asked, command] when is_binary(asked) <- List.wrap(m["examples"]), command in looking, do: {command, asked}

    case asked |> Enum.uniq_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)) do
      [] -> some(get_in(m, ["route", "examples"]))
      said -> some(said)
    end
  end

  defp examples(m) do
    case own(m) do
      "jq" -> ["how many are open", "the names of the admins"]
      "clean" -> ["hide what's private in this"]
      _ -> some(List.wrap(get_in(m, ["route", "examples"])) ++ List.wrap(m["requests"]) ++ asks(m))
    end
  end

  defp some(said),
    do: said |> List.wrap() |> Enum.filter(&is_binary/1) |> Enum.map(&shortened(&1, 100)) |> Enum.uniq() |> Enum.take(3)

  # For one asked with set words, such as "plain words:", those and the start of its first example.
  defp asks(%{"route" => %{"asks" => [ask | _]}, "examples" => [[about, _] | _]}) when is_binary(ask) and is_binary(about),
    do: ["#{ask}: #{shortened(about, 60)}"]

  defp asks(_), do: []

  # Cut at a word, so it still reads.
  defp shortened(text, most) do
    text = String.replace(text, ~r/\s+/, " ")

    if String.length(text) <= most,
      do: text,
      else: (text |> String.slice(0, most) |> String.replace(~r/\s+\S*\z/, "")) <> "…"
  end

  defp quoted(examples), do: Enum.map_join(examples, ", ", &"\"#{&1}\"")
  defp such([]), do: "."
  defp such([e | _]), do: ", such as: #{e}"

  # What it's about, for those that take something apart, pass it on, or work on text.
  defp data(m) do
    about =
      case {own(m), m["kind"]} do
        {"jq", _} -> "The JSON to pick from."
        {"clean", _} -> "The text to hide private things in."
        {_, "chain"} -> "What its first step is about, if anything."
        {_, kind} when kind in ["text", "writer", "command"] -> "The text it's about, if it isn't in request."
        _ -> nil
      end

    if about, do: %{data: %{type: "string", description: about}}, else: %{}
  end

  defp capitalized(""), do: ""
  defp capitalized(text), do: String.upcase(String.first(text)) <> String.slice(text, 1..-1//1)

  defp web_tool do
    %{
      name: "web_fetch",
      title: "Fetch a web page as text",
      description:
        "Gets a public https web page and gives it as clean readable text, with its title and the address it came from, at most 20,000 characters, so you don't read raw HTML. Pass question to get back only the parts of the page about it. It only reads: a GET, nothing on this Mac or a private network, and redirects followed only within the same site.",
      inputSchema: %{
        type: "object",
        properties: %{
          url: %{type: "string", description: "The https address, such as https://hexdocs.pm/elixir/Enum.html"},
          question: %{type: "string", description: "What you want from the page, to get only the parts about it."}
        },
        required: ["url"]
      },
      annotations: %{readOnlyHint: true, destructiveHint: false, openWorldHint: true}
    }
  end

  defp expand_tool do
    %{name: name, description: description, parameters: schema} = Refs.tool()

    %{
      name: name,
      title: "Read more of a kept result",
      description: description,
      inputSchema: schema,
      annotations: %{readOnlyHint: true, destructiveHint: false, openWorldHint: false}
    }
  end

  @doc false
  # A result too big for the agent's context is kept, and given as a ref (see `Whittle.Refs`).
  # The brief is what the agent asked to read, so it's given whole.
  def referred(%{isError: false, content: [%{type: "text", text: text}]} = result, tool)
      when tool not in ["expand", "eval_brief"] and byte_size(text) > 4_000 do
    if String.length(text) > Refs.threshold() and not String.starts_with?(text, "[ref r") do
      case Refs.keep(text, source: tool) do
        {:ok, ref} ->
          small = for {k, v} <- result[:structuredContent] || %{}, small?(v), into: %{}, do: {k, v}

          %{result | content: [%{type: "text", text: Refs.described(ref)}]}
          |> Map.put(:structuredContent, Map.put(small, :ref, ref.id))

        {:error, _} ->
          result
      end
    else
      result
    end
  end

  def referred(result, _), do: result

  defp small?(v) when is_binary(v), do: String.length(v) <= 200
  defp small?(v) when is_number(v) or is_boolean(v) or is_nil(v) or is_atom(v), do: true
  defp small?(_), do: false

  defp search_tool do
    %{
      name: "web_search",
      title: "Search the web",
      description:
        "Searches the web and gives up to 10 results, each with its title, address and some of its text. Then use web_fetch on one to read it. " <>
          "The query goes to #{searched_by()}, and nothing else from this Mac does.",
      inputSchema: %{
        type: "object",
        properties: %{query: %{type: "string", description: "What to search for, such as: on-device text to speech models"}},
        required: ["query"]
      },
      annotations: %{readOnlyHint: true, destructiveHint: false, openWorldHint: true}
    }
  end

  defp searched_by do
    case Web.searxng() do
      nil -> "Parallel (parallel.ai), a search service that may learn from it"
      s -> "the person's SearXNG at #{URI.parse(s["searxng"]).host}"
    end
  end

  # Puts a question to the client's person, if it can. Whatever else it says meanwhile waits.
  defp elicit(message) do
    if Process.get({__MODULE__, :elicit}) do
      id = "whittle-ask-#{System.unique_integer([:positive])}"
      go = %{type: "boolean", title: "Go ahead", default: false}

      write(%{
        jsonrpc: "2.0",
        id: id,
        method: "elicitation/create",
        params: %{message: plain_words(message), requestedSchema: %{type: "object", properties: %{go: go}, required: ["go"]}}
      })

      answered(id, [])
    else
      false
    end
  end

  # Part of it may be a model's, so nothing in it can hide or redraw what the person reads.
  defp plain_words(message),
    do: message |> String.replace(~r/\p{Cf}|(?![\n\t])\p{Cc}/u, "") |> String.replace(~r/\n{3,}/, "\n\n") |> String.slice(0, 2000)

  defp answered(id, kept) do
    receive do
      {:line, line} ->
        case JSON.decode(line) do
          {:ok, %{"id" => ^id} = m} when not is_map_key(m, "method") ->
            for l <- Enum.reverse(kept), do: send(self(), {:later, l})
            match?(%{"result" => %{"action" => "accept", "content" => %{"go" => true}}}, m)

          _ ->
            answered(id, [line | kept])
        end

      :done ->
        for l <- Enum.reverse(kept), do: send(self(), {:later, l})
        send(self(), :done)
        false
    end
  end

  defp progress(nil, _), do: :ok

  defp progress(token, said) do
    n = Process.put({__MODULE__, :step}, (Process.get({__MODULE__, :step}) || 0) + 1) || 0
    write(%{jsonrpc: "2.0", method: "notifications/progress", params: %{progressToken: token, progress: n + 1, message: said}})
  end

  # While the agent works: a stop for this call cancels it, and anything else is answered.
  defp meanwhile(line, call) do
    case JSON.decode(line) do
      {:ok, %{"method" => "notifications/cancelled", "params" => %{"requestId" => _} = p}} ->
        if p["requestId"] == call["_id"], do: :cancel, else: :ok

      _ ->
        with %{} = reply <- handle(line), do: write(reply)
        :ok
    end
  end

  @doc "Whether another model may ask for the small model called `name`."
  def askable?(name), do: name in names()

  @doc "Whether a request, and what it's about, aren't too much for a small model."
  def fits?(request, data), do: byte_size(request) + byte_size(data || "") <= @most

  # Those only Whittle asks, such as to lay out an answer, aren't offered.
  defp names do
    inside = for m <- Models.all(), Capabilities.internal?(m), do: m["name"]
    for g <- Decide.all(), m <- g.models, m.name not in inside, do: m.name
  end

  defp call("list_models", _, _), do: right(Decide.said(), %{groups: Decide.all()})

  defp call("stop_large_models", _, _) do
    case Teacher.stop() do
      [] ->
        right("No large model Whittle started is loaded.", %{stopped: []})

      stopped ->
        said = Enum.map_join(stopped, ", ", fn {name, port} -> "#{name} (port #{port})" end)

        right("Stopped #{said}. Each starts again when it's next asked, which takes a while to load.", %{
          stopped: for({name, port} <- stopped, do: %{name: name, port: port})
        })
    end
  end

  defp call("calculate", %{"expression" => e}, _) when is_binary(e) do
    case Calc.evaluate(e) do
      {:ok, r} -> right(Calc.calculated(r), %{expression: r.shown, exact: r.exact, rounded: r.value})
      {:error, why} -> wrong(why)
    end
  end

  defp call("calculate", _, _), do: wrong("Say the sum, in expression.")

  defp call("pick_model", %{"request" => request}, {_, ctx}) when is_binary(request) do
    d = pick(request, ctx)
    right("#{d.model || "none"}: #{d.why}", Map.from_struct(d))
  end

  defp call("small_model", %{"request" => request} = a, io) when is_binary(request) do
    model = if is_binary(a["model"]), do: a["model"]
    noted(request, model, fn -> small_model(request, model, a, io) end)
  end

  defp call("web_fetch", args, _) do
    cond do
      not is_binary(args["url"]) -> wrong("Say which page, in url.")
      not Web.online?() -> wrong(Web.offline())
      true -> fetched(args["url"], args["question"])
    end
  end

  defp call("web_search", args, _) do
    cond do
      not is_binary(args["query"]) -> wrong("Say what to search for, in query.")
      not Web.online?() -> wrong(Web.offline())
      true -> searched(args["query"])
    end
  end

  defp call("expand", %{"ref" => id} = args, _) when is_binary(id) do
    case Refs.expand(id, Map.take(args, ~w(question section lines jq))) do
      {:ok, text} -> right(text, %{ref: id})
      {:error, why} -> wrong(why)
    end
  end

  defp call("expand", _, _), do: wrong("Say which ref, in ref.")

  defp call("jobs", args, _),
    do: with({:ok, text, data} <- Jobs.Tools.look(args), do: right(text, data), else: ({:error, why} -> wrong(why)))

  # Set only once the person says so, whatever auto mode says: whoever's asking here is another agent.
  defp call("job_set", args, _) do
    with {:ok, job, shown} <- Jobs.Tools.draft(args),
         true <-
           elicit("Another agent wants to set this job on this Mac:\n\n#{shown}") ||
             {:error,
              "The person didn't agree, or your client can't ask them, so nothing was set. They can set it themselves with whittle jobs add."},
         {:ok, text, job} <- Jobs.Tools.set(job) do
      right(text, job)
    else
      {:error, why} -> wrong(why)
    end
  end

  defp call("memory_" <> _ = name, args, _), do: Memory.call(name, args, Process.get({__MODULE__, :client}))
  defp call(name, args, _) when name in ~w(eval_brief eval_check), do: Evals.call(name, args)
  defp call(name, _, _) when name in ~w(small_model pick_model), do: wrong("Say what's wanted, in request.")

  defp call(name, args, io) do
    case {Enum.find(model_tools(), &(&1.tool == name)), args["request"]} do
      {nil, _} -> {:error, -32602, "Whittle has no tool called that."}
      {t, request} when is_binary(request) -> noted(request, t.model, fn -> answered(request, t.model, args["data"], io) end)
      _ -> wrong("Say what's wanted, in request.")
    end
  end

  # One request, with what was decided and what answered it (see `Whittle.Stats`).
  defp noted(request, model, fun), do: Whittle.Stats.request(:mcp, request, [model: model, outcome: &said/1], fun)

  defp said(%{isError: false, structuredContent: %{model: model} = s}),
    do: %{outcome: "answered", model: model, size: s[:needs], verified: s[:verified]}

  defp said(%{isError: true, content: [%{text: why} | _]}), do: {:error, why}
  defp said(_), do: nil

  defp small_model(request, model, a, {_, ctx} = io) do
    # With the orchestrator on, what Whittle isn't sure of is looked into by several (see `Whittle.Orchestrator`).
    cond do
      model != nil ->
        answered(request, model, a["data"], io)

      not Orchestrator.on?() ->
        # What else it asks, that the model picked doesn't take, is said, never dropped.
        d = pick(request, ctx)
        answered(request, d.model, a["data"], io, Whittle.Asks.note(d.also))

      true ->
        d = pick(request, ctx)
        data = if is_binary(a["data"]), do: a["data"]
        if Orchestrator.sure?(d), do: answered(request, d.model, data, io), else: orchestrated(request, data, ctx)
    end
  end

  # The answer, saying which model gave it and how long it took, and any part of the request it left.
  defp answered(request, model, data, {ask, ctx}, left \\ nil) do
    {us, said} = :timer.tc(fn -> small(request, model, if(is_binary(data), do: data), ask, ctx) end)
    ms = div(us, 1000)

    case said do
      {:ok, text, model} ->
        meta = %{model: model, ms: ms, needs: Decide.of(model).needs, answer: text}
        shown = "#{text}\n\n(#{model}, on this Mac, #{ms} ms)"
        if left, do: right("#{shown}\n\n#{left}", Map.put(meta, :unanswered, left)), else: right(shown, meta)

      {:error, why} ->
        wrong(why)
    end
  end

  # The medium model's answer from checked specialists, or what they found, for the agent to finish.
  defp orchestrated(request, data, ctx) do
    if not fits?(request, data) do
      wrong("That's too much for a small model.")
    else
      {us, o} =
        :timer.tc(fn ->
          Orchestrator.run(request, [entry: :mcp, data: data, large: [], effort: false] ++ (ctx[:orchestrator] || []))
        end)

      ms = div(us, 1000)
      facts = Enum.map(o.facts, &Orchestrator.Tools.fact/1)
      data = %{model: "orchestrator", ms: ms, facts: facts, steps: Enum.map(o.steps, &Orchestrator.title/1), composed: o.composed}

      cond do
        o.kind == :answer ->
          right("#{o.text}\n\n(orchestrator, on this Mac, #{ms} ms)", Map.merge(data, %{answer: o.text, handed: false}))

        facts == [] ->
          wrong("No small model does that, so do it yourself.")

        true ->
          text = "No small model does all of that, so do the rest yourself. #{Orchestrator.note(o)}"
          right("#{text}\n\n(orchestrator, on this Mac, #{ms} ms)", Map.merge(data, %{handed: true}))
      end
    end
  end

  defp fetched(url, question) do
    {us, got} = :timer.tc(fn -> Web.get(url) end)
    ms = div(us, 1000)

    case got do
      {:ok, page} ->
        whole = String.length(page.text)
        q = if is_binary(question) and String.trim(question) != "", do: String.slice(question, 0, 500)
        from = "(From #{page.url}, #{ms} ms)"
        data = %{url: page.url, title: page.title, chars: whole, ms: ms}

        cond do
          # Only the parts asked about, and the whole page kept, if it's big, for more.
          q ->
            text = Web.relevant(page.text, q)
            title = if page.title && not String.starts_with?(text, "# "), do: "# #{page.title}\n\n", else: ""

            case kept(page) do
              nil ->
                right("#{title}#{text}\n\n#{from}", Map.put(data, :text, text))

              ref ->
                right(
                  "#{title}#{text}\n\n#{from} The whole page is kept as ref #{ref.id}: expand it for more.",
                  Map.put(data, :ref, ref.id)
                )
            end

          ref = kept(page) ->
            right(Refs.described(ref) <> "\n\n" <> from, Map.put(data, :ref, ref.id))

          true ->
            title = if page.title && not String.starts_with?(page.text, "# "), do: "# #{page.title}\n\n", else: ""
            right("#{title}#{page.text}\n\n#{from}", Map.put(data, :text, page.text))
        end

      {:error, why} ->
        wrong(why)
    end
  end

  defp kept(page) do
    with true <- String.length(page.text) > Refs.threshold(),
         {:ok, ref} <- Refs.keep(page.text, source: "web_fetch #{page.url}", title: page.title) do
      ref
    else
      _ -> nil
    end
  end

  defp searched(query) do
    {us, got} = :timer.tc(fn -> Web.search(query) end)
    ms = div(us, 1000)

    case got do
      {:ok, text} -> right("#{text}\n\n(From #{searched_by()}, #{ms} ms)", %{query: query, text: text, ms: ms})
      {:error, why} -> wrong(why)
    end
  end

  # Whoever asks is a model that can do it itself, so a guess isn't good enough (see `Whittle.Coordinator`).
  defp pick(request, ctx), do: Coordinator.decide(request, Keyword.merge([entry: :mcp, sort: &Runner.sort/1], ctx))

  @doc """
  A small model's answer, as `small_model` gives it: `{:ok, text, model}` or
  `{:error, why}`. It only looks: whatever would change something, or go
  online, is refused. `model` nil has Whittle pick, once, as
  `Whittle.Coordinator` decides. Also the ACP agent's `small_model` tool.
  `ask` and `ctx` are for tests.
  """
  def small(request, model, data, ask \\ &ask/1, ctx \\ []) do
    model = model || pick(request, ctx).model

    cond do
      byte_size(request) + byte_size(data || "") > @most -> {:error, "That's too much for a small model."}
      model == nil -> {:error, "No small model does that, so do it yourself."}
      model not in names() -> {:error, "There's no small model called #{String.slice(model, 0, 50)}."}
      true -> {ask.(said(request, model, data)), model} |> done()
    end
  end

  # These take something apart, or pass it on, and the rest are told it.
  defp said(request, model, data) do
    if data == nil or model in [Capabilities.name("jq"), Capabilities.name("clean")] or chain?(model),
      do: {request, model, data},
      else: {"#{request}\n\n#{data}", model, nil}
  end

  defp chain?(name), do: match?({:ok, %{"kind" => "chain"}}, Models.find(name))

  defp ask({text, model, data}), do: Desk.look(text, model, data)

  defp done({{:ok, text}, model}), do: {:ok, text, model}
  defp done({{:error, why}, _}), do: {:error, if(why in [nil, ""], do: "It couldn't answer that.", else: why)}

  defp right(text, data), do: %{content: [%{type: "text", text: text}], structuredContent: data, isError: false}
  defp wrong(why), do: %{content: [%{type: "text", text: why}], isError: true}

  @doc "How to add it to an agent. It's theirs to run."
  def attach(program) do
    tools =
      case model_tools() do
        [] ->
          "No small models have been added yet. To add the starter set: whittle setup"

        list ->
          "Its tools for the small models here, each with a request it takes:\n" <>
            Enum.map_join(list, "\n", &"  #{String.pad_trailing(&1.tool, 14)}#{&1.example}")
      end

    "To add Whittle to Claude Code:\n  claude mcp add --scope user whittle -- #{program} mcp\n\nFor anything else that takes MCP servers:\n  " <>
      JSON.encode!(%{mcpServers: %{whittle: %{command: program, args: ["mcp"], description: description()}}}) <>
      "\n\n#{tools}\n\nAgents can also search the web, with web_search, and read pages, with web_fetch.\n\nModels are kept in #{Models.home()}."
  end

  @doc "One line on what Whittle's for, for an agent's list of MCP servers."
  def description do
    case model_tools() do
      [] ->
        "Small models on this Mac: free, private answers. Ask them before working something out yourself."

      tools ->
        "Small models on this Mac, free and private. Ask them before working it out yourself: " <>
          Enum.map_join(Enum.take(tools, 8), ", ", &"#{&1.tool} (#{&1.example})") <> "."
    end
  end
end
