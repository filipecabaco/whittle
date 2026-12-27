defmodule Whittle.Service do
  @moduledoc """
  Lets other programs on this Mac, such as apps built on Whittle, use the models you added.

      GET  /models
      POST /ask     {"request": "...", "model": "...", "data": "..."}
      POST /sort    {"request": "..."}, which model a small one says it's for

  And, for agents such as opencode and pi (`whittle attach opencode`), the
  large models behind an OpenAI-style address:

      GET  /v1/models             each large model, and `whittle`, the default
      POST /v1/chat/completions   passed on to the large model's server, which
                                  Whittle starts if it isn't loaded, as it's written
                                  with "stream": true. Tools and tool calls pass through.

  Large tool results from before the person's last two messages are passed as
  refs, and the model gets an `expand` tool to read them again, which Whittle
  answers itself (see `Whittle.Service.Kept`).

  Unless `whittle serve specialists off` is run, each short message from the
  person that a small model is sure to take is answered by it first, if a program checked
  its answer (see `Whittle.Service.Specialists`). Its `model` is that one's,
  such as `whittle/timezone`, and so is the `x-whittle-model` header.

  How much the large model thinks first (`Whittle.Large.Effort`) is the
  client's, if it says (`reasoning_effort`, or `enable_thinking`, as the
  request's own field or in `chat_template_kwargs`), sent as that model
  takes it. If it doesn't, the orchestrator may choose, and else it's the
  model's default: for Qwen on MLX, not to think first, as Whittle has always
  asked it. The level sent is in the `x-whittle-effort` header.

  It hands back text and never runs it. Web pages are refused.

  Anyone on this Mac can reach its address, so every request needs a key.
  Programs that run as you, such as Whittle itself and apps built on it, send the one in
  `~/.whittle/serve-key`, which only you can read, in the `x-whittle-key` header,
  or as `Authorization: Bearer KEY`, as OpenAI clients do.
  """
  import Plug.Conn
  alias Whittle.{Engine, Engine.Lease, Service.Kept, Service.Specialists, Teacher}
  alias Whittle.Large.Effort

  # An agent sends the whole conversation each time, with its tools.
  @most_asked 32_000_000

  @port 4748
  def port, do: @port

  @doc "The key every caller sends."
  def key, do: Whittle.Models.secret("serve-key")

  def start do
    # Made before anyone needs it.
    key()
    used()

    with {:ok, _} <- Whittle.Runner.start_link(),
         {:ok, _} <- Bandit.start_link(plug: __MODULE__, port: @port, ip: :loopback, startup_log: false),
         do: :ok
  end

  @doc """
  Makes sure a Whittle is serving, starting `whittle serve --auto` on its own
  if none is, and waits up to `wait` ms for it. Agents that use Whittle's
  address call this as they start (`whittle mcp`, and pi's `whittle serve
  --key`), so nobody has to keep it running. `:ok` or `{:error, why}`.
  """
  def ensure(wait \\ 15_000) do
    cond do
      serving?() ->
        :ok

      true ->
        log = Path.join(Whittle.Models.private_dir!(Path.join(Whittle.Models.home(), "servers")), "serve.log")

        case System.cmd(Path.join(Whittle.Models.priv(), "serve_up.sh"), [log], stderr_to_stdout: true) do
          {_, 0} -> up_within(wait)
          {out, _} -> {:error, String.trim(out)}
        end
    end
  end

  defp up_within(wait) when wait <= 0,
    do: {:error, "Whittle didn't start serving. What it said is in ~/.whittle/servers/serve.log"}

  defp up_within(wait) do
    if serving?() do
      :ok
    else
      Process.sleep(250)
      up_within(wait - 250)
    end
  end

  @doc "Stops the Whittle serving at its address, if it's yours. Says what was done."
  def stop do
    with {out, 0} <- System.cmd("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:#{@port}", "-sTCP:LISTEN"], stderr_to_stdout: true),
         [pid | _] <- String.split(out),
         {said, 0} <- System.cmd("/bin/ps", ["-o", "pid=,uid=,command=", "-p", "#{pid},#{System.pid()}"]),
         seen =
           Map.new(
             for(
               l <- String.split(said, "\n", trim: true),
               do: l |> String.split(" ", trim: true, parts: 3) |> then(fn [p, u, c] -> {p, {u, c}} end)
             )
           ),
         {uid, command} <- seen[pid],
         {^uid, _} <- seen[System.pid()],
         true <- command =~ ~r/whittle\S* serve\b/ do
      System.cmd("/bin/kill", [pid])
      {:ok, "Stopped serving. It starts again when an agent needs it."}
    else
      _ -> {:ok, "Whittle isn't serving."}
    end
  end

  @doc """
  For `whittle serve --auto`: stops this Whittle once nobody's asked it
  anything for as long as a model server stays loaded (`Engine.idle/0`).
  """
  def stop_when_unused(check_every \\ 60_000) do
    spawn(fn -> watch(check_every) end)
    :ok
  end

  defp watch(every) do
    Process.sleep(every)

    if System.monotonic_time(:second) - :atomics.get(:persistent_term.get({__MODULE__, :used}), 1) >= Whittle.Engine.idle() * 60 do
      System.halt(0)
    else
      watch(every)
    end
  end

  # When it was last asked, kept where every request can set it cheaply.
  defp used do
    ref =
      case :persistent_term.get({__MODULE__, :used}, nil) do
        nil -> tap(:atomics.new(1, signed: true), &:persistent_term.put({__MODULE__, :used}, &1))
        ref -> ref
      end

    :atomics.put(ref, 1, System.monotonic_time(:second))
  end

  @doc "Whether a Whittle is serving at its address, and takes this key."
  def serving? do
    match?(
      {:ok, %{status: 200}},
      Req.get("http://127.0.0.1:#{@port}/v1/models",
        headers: [{"x-whittle-key", key()}],
        retry: false,
        receive_timeout: 1000,
        connect_options: [timeout: 300]
      )
    )
  end

  @doc "Asks a Whittle that's already serving."
  def ask(request, opts) do
    body = %{request: request, model: opts[:model], data: opts[:data]}
    # It's noted by whoever asked, so the Whittle serving doesn't note it again (see `Whittle.Stats`).
    headers = [{"x-whittle-key", key()}, {"x-whittle-noted", "1"}]

    case Req.post("http://127.0.0.1:#{@port}/ask", json: body, headers: headers, retry: false, receive_timeout: 120_000) do
      {:ok, %{status: 200, body: %{"answer" => answer, "model" => model}}} -> {:ok, %{model: model, answer: answer}}
      {:ok, %{status: 401}} -> :not_serving
      {:ok, %{body: %{"error" => why}}} -> {:error, why}
      {:ok, _} -> :not_serving
      {:error, %{reason: :timeout}} -> {:error, "Whittle took too long to answer."}
      {:error, _} -> :not_serving
    end
  end

  @doc """
  Has a Whittle that's already serving sort a request, with the small model it
  has open, as `Whittle.Runner.sort/1` does: `{:ok, name}`, `{:ok, nil}`, or
  `:not_serving`, also when the one serving couldn't ask it.
  """
  def sort(request) do
    case Req.post("http://127.0.0.1:#{@port}/sort",
           json: %{request: request},
           headers: [{"x-whittle-key", key()}],
           retry: false,
           receive_timeout: 10_000
         ) do
      {:ok, %{status: 200, body: %{"model" => name}}} when is_binary(name) or name == nil -> {:ok, name}
      _ -> :not_serving
    end
  end

  def init(opts), do: opts

  # `opts` are for tests: `:decide` and `:answer`, as `Whittle.Service.Specialists.answer/2` takes them.
  def call(conn, opts) do
    cond do
      # A browser sends Origin, and a rebound web address shows up in Host.
      get_req_header(conn, "origin") != [] or conn.host not in ["localhost", "127.0.0.1"] ->
        json(conn, 403, %{error: "Not allowed."})

      mine?(given(conn)) ->
        used()
        conn |> put_private(__MODULE__, opts) |> route(conn.method, conn.path_info)

      true ->
        refused(conn)
    end
  end

  # In x-whittle-key, or as a bearer token.
  defp given(conn) do
    case {get_req_header(conn, "x-whittle-key"), get_req_header(conn, "authorization")} do
      {[key | _], _} ->
        key

      {[], [auth | _]} ->
        with [scheme, key] <- String.split(auth, " ", parts: 2),
             "bearer" <- String.downcase(scheme),
             do: String.trim(key),
             else: (_ -> nil)

      _ ->
        nil
    end
  end

  defp mine?(key), do: is_binary(key) and Plug.Crypto.secure_compare(key, key())

  defp route(conn, "GET", ["models"]),
    do:
      json(conn, 200, %{
        models:
          Whittle.Models.all()
          |> Enum.reject(&(&1["kind"] in ["tool", "cli", "chain"]))
          |> Enum.map(&Map.take(&1, ["name", "about"]))
      })

  defp route(conn, "POST", ["ask"]) do
    with {:ok, body, conn} <- read_body(conn, length: 200_000),
         {:ok, %{"request" => request} = params} when is_binary(request) <- JSON.decode(body) do
      model = text(params["model"])
      noted = [model: model, stats: get_req_header(conn, "x-whittle-noted") == [], outcome: &asked/1]

      case Whittle.Stats.request(:serve, request, noted, fn ->
             Whittle.Runner.ask(request, model: model, data: text(params["data"]))
           end) do
        {:ok, result} -> json(conn, 200, result)
        {:error, why} -> json(conn, 422, %{error: why})
      end
    else
      {:more, _, conn} -> json(conn, 413, %{error: "That's too much for a small model."})
      _ -> json(conn, 400, %{error: "Send JSON with a request."})
    end
  end

  defp route(conn, "POST", ["sort"]) do
    with {:ok, body, conn} <- read_body(conn, length: 200_000),
         {:ok, %{"request" => request}} when is_binary(request) <- JSON.decode(body) do
      case Whittle.Runner.sort(request) do
        # Not the same as none: whoever asked may still sort it another way.
        :unsorted -> json(conn, 503, %{error: "The small model that sorts couldn't be asked."})
        name -> json(conn, 200, %{model: name})
      end
    else
      _ -> json(conn, 400, %{error: "Send JSON with a request."})
    end
  end

  defp route(conn, "GET", ["v1", "models"]) do
    named = for {name, _} <- Enum.sort(Teacher.all()), do: name
    ids = if Teacher.default() && "whittle" not in named, do: ["whittle" | named], else: named
    json(conn, 200, %{object: "list", data: for(id <- ids, do: %{id: id, object: "model", created: 0, owned_by: "whittle"})})
  end

  defp route(conn, "POST", ["v1", "chat", "completions"]) do
    case read_body(conn, length: @most_asked) do
      {:ok, body, conn} ->
        case JSON.decode(body) do
          {:ok, %{"messages" => [_ | _]} = asked} -> completions(conn, asked)
          _ -> failed(conn, 400, "Send JSON with messages.")
        end

      {:more, _, conn} ->
        failed(conn, 413, "That's more than Whittle takes in one request.")

      {:error, _} ->
        failed(conn, 400, "Send JSON with messages.")
    end
  end

  defp route(conn, _, ["v1" | _]), do: failed(conn, 404, "Not found.")
  defp route(conn, _, _), do: json(conn, 404, %{error: "Not found."})

  defp refused(%{path_info: ["v1" | _]} = conn),
    do: failed(conn, 401, "Send Whittle's key, from ~/.whittle/serve-key, as Authorization: Bearer KEY.")

  defp refused(conn), do: json(conn, 401, %{error: "Send Whittle's key, from ~/.whittle/serve-key, in x-whittle-key."})

  # `whittle` is Whittle deciding, then the default large model. Small models can't be asked for by name here.
  defp completions(conn, asked) do
    name = if asked["model"] in [nil, "", "whittle"] and not is_map_key(Teacher.all(), "whittle"), do: nil, else: asked["model"]

    cond do
      not is_binary(name || "") ->
        failed(conn, 400, "Say which model, as a name from /v1/models.")

      name == nil and Teacher.default() == nil ->
        failed(conn, 404, "There's no large model yet. Add one with: whittle large add NAME mlx MODEL")

      Teacher.engine(name) == nil ->
        failed(conn, 404, "There's no large model called #{String.slice(to_string(name), 0, 40)}. See: whittle large")

      true ->
        Whittle.Stats.client_here(Whittle.Stats.agent(List.first(get_req_header(conn, "user-agent"))))

        # One request, up to the end of the large model's answer, noted only if something was decided of it.
        # What an agent sends back from its tools isn't what was asked, so it isn't kept.
        Whittle.Stats.session_here(session(conn, asked))
        Whittle.Stats.request(:v1, asked_for(asked), [only_seen: true], fn -> completing(conn, asked, name) end)
    end
  end

  defp completing(conn, asked, name) do
    opts = [choose_large: name == nil, choose_effort: not Effort.asked?(asked)] ++ (conn.private[__MODULE__] || [])

    case Specialists.answer(asked, opts) do
      {:ok, model, text} ->
        Whittle.Stats.saw(:answered, model: model)
        specialist(conn, asked, model, text)

      other ->
        Whittle.Stats.saw(:handed, force: true)
        large(conn, asked, name, other)
    end
  end

  # Held while it answers, so another isn't loaded in its place.
  defp large(conn, asked, name, :pass),
    do: Lease.hold(Teacher.engine(name), "a /v1 request", fn -> passed(conn, asked, name) end)

  defp large(conn, asked, name, {:facts, note}), do: large(conn, Specialists.told(asked, note), name, :pass)

  # The orchestrator chose the large model, as only it may where the default would be used,
  # or how much it thinks first, as only it may where the client didn't say.
  defp large(conn, asked, name, {:facts, note, chosen}) do
    asked = if note, do: Specialists.told(asked, note), else: asked
    model = chosen.large || name
    Lease.hold(Teacher.engine(model), "a /v1 request", fn -> passed(conn, asked, model, chosen.effort) end)
  end

  # What answered, as the runner says.
  defp asked({:ok, %{model: model}}), do: %{outcome: "answered", model: model}
  defp asked(_), do: nil

  defp asked_for(%{"messages" => [_ | _] = messages} = asked),
    do: if(match?(%{"role" => "user"}, List.last(messages)), do: last_said(asked), else: "")

  defp asked_for(_), do: ""

  # The chat it's part of, if the client says, in one of the ways they do. Without it, it's on its own.
  defp session(conn, asked) do
    said = Enum.find_value(~w(x-session-id x-session-affinity session_id), &List.first(get_req_header(conn, &1)))
    said || if(is_binary(asked["prompt_cache_key"]), do: asked["prompt_cache_key"])
  end

  defp last_said(asked) do
    case asked["messages"] do
      [_ | _] = messages ->
        case List.last(messages)["content"] do
          text when is_binary(text) -> text
          parts when is_list(parts) -> Enum.map_join(parts, "\n", &((is_map(&1) && is_binary(&1["text"]) && &1["text"]) || ""))
          _ -> ""
        end

      _ ->
        ""
    end
  end

  # A small model's checked answer, as the large model's server would have given it.
  defp specialist(conn, asked, model, text) do
    conn = put_resp_header(conn, "x-whittle-model", model)

    if asked["stream"] == true do
      Enum.reduce_while(Specialists.streamed(model, text), started(conn), fn part, c ->
        case chunk(c, part) do
          {:ok, c} -> {:cont, c}
          {:error, _} -> {:halt, c}
        end
      end)
    else
      json(conn, 200, Specialists.completion(model, text))
    end
  end

  # Readied for each request, so it counts as a use and stays loaded.
  defp passed(conn, asked, name, effort \\ nil) do
    case Teacher.up(name) do
      {:ok, url, engine} ->
        {body, level, _} = asked |> Map.put("model", Teacher.name(url, engine)) |> thinking(engine, effort)
        conn = if level, do: put_resp_header(conn, "x-whittle-effort", level), else: conn
        {body, expand?} = Kept.prepare(body)

        req =
          [url: url <> "/chat/completions", json: body, retry: false, redirect: false, compressed: false] ++
            [receive_timeout: 600_000, decode_body: false] ++ Engine.auth(engine)

        Whittle.Stats.large(engine["name"], [effort: level], fn first ->
          cond do
            expand? and body["stream"] == true -> Kept.relay(conn, req, body)
            expand? -> looped(conn, req, body)
            body["stream"] == true -> streamed(conn, req, first)
            true -> whole(conn, req)
          end
        end)

      {:error, why} ->
        failed(conn, 503, why)
    end
  end

  @doc false
  # How much it thinks first: the client's, if it said, else what the orchestrator chose, else the model's default.
  # `{body, level, by}`, as `Whittle.Large.Effort.request/3` gives it.
  def thinking(body, engine, effort \\ nil), do: Effort.request(body, engine, effort || Effort.default(engine))

  defp whole(conn, req) do
    case Req.post(req) do
      {:ok, %{status: status, body: said}} ->
        counted(said)
        conn |> put_resp_content_type("application/json") |> send_resp(status, said)

      {:error, _} ->
        failed(conn, 502, "The large model's server didn't answer.")
    end
  end

  # How many tokens it took, if its server said, for `Whittle.Stats`.
  defp counted(json) do
    with true <- is_binary(json),
         {:ok, %{} = reply} <- JSON.decode(json),
         do: Whittle.Stats.used(reply["usage"], reply["timings"])
  end

  # Not streamed, with expand: its calls to expand are answered here (`Kept.answer/2`).
  defp looped(conn, req, body) do
    ask = fn body ->
      case Req.post(Keyword.put(req, :json, body)) do
        {:ok, %{status: 200, body: said}} ->
          case JSON.decode(said) do
            {:ok, %{} = reply} -> {:ok, reply}
            _ -> :unanswered
          end

        {:ok, %{status: status, body: said}} ->
          {:said, status, said}

        {:error, _} ->
          :unanswered
      end
    end

    case Kept.answer(body, ask) do
      {:ok, reply} ->
        Whittle.Stats.used(reply["usage"], reply["timings"])
        json(conn, 200, reply)

      {:said, status, said} ->
        conn |> put_resp_content_type("application/json") |> send_resp(status, said)

      :unanswered ->
        failed(conn, 502, "The large model's server didn't answer.")
    end
  end

  @tail 8_192

  # Each part is passed on as it comes. Once the agent has gone, the model is stopped writing.
  # The connection, once it's streaming, is kept aside: an answer cut off part way has no response.
  defp streamed(conn, req, first) do
    Process.put(__MODULE__, conn)

    into = fn {:data, data}, {r, resp} ->
      if resp.status == 200 do
        first.()
        # How many tokens it took comes at the end, so only the last of it is kept to read.
        tail = Process.get({__MODULE__, :tail}, "") <> data
        Process.put({__MODULE__, :tail}, binary_part(tail, max(byte_size(tail) - @tail, 0), min(byte_size(tail), @tail)))
        c = started(Process.get(__MODULE__))
        Process.put(__MODULE__, c)

        case chunk(c, data) do
          {:ok, c} ->
            Process.put(__MODULE__, c)
            {:cont, {r, resp}}

          {:error, _} ->
            {:halt, {r, resp}}
        end
      else
        {:cont, {r, %{resp | body: resp.body <> data}}}
      end
    end

    reply = Req.post(Keyword.put(req, :into, into))
    conn = Process.delete(__MODULE__)
    for "data: " <> json <- String.split(Process.delete({__MODULE__, :tail}) || "", "\n"), do: counted(json)

    case reply do
      {:ok, %{status: 200}} -> started(conn)
      {:ok, %{status: status, body: said}} -> conn |> put_resp_content_type("application/json") |> send_resp(status, said)
      {:error, _} when conn.state == :chunked -> conn
      {:error, _} -> failed(conn, 502, "The large model's server didn't answer.")
    end
  end

  defp started(%{state: :chunked} = conn), do: conn

  defp started(conn) do
    conn |> put_resp_content_type("text/event-stream") |> put_resp_header("cache-control", "no-cache") |> send_chunked(200)
  end

  # As OpenAI says what went wrong.
  defp failed(conn, status, why) do
    type = if status >= 500, do: "server_error", else: "invalid_request_error"
    json(conn, status, %{error: %{message: why, type: type}})
  end

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_), do: nil

  defp json(conn, status, body), do: conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(body))
end
