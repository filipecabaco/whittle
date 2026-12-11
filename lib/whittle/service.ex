defmodule Whittle.Service do
  @moduledoc """
  Lets other programs on this Mac, such as Pi, use the micro models.

      GET  /models
      POST /ask     {"request": "...", "model": "...", "data": "..."}
      POST /sort    {"request": "..."}, which model a small one says it's for

  It hands back text and never runs it. Web pages are refused.

  Anyone on this Mac can reach its address, so every request but `/status`
  needs a key. Programs that run as you, such as Whittle itself and Raycast,
  send the one in `~/.whittle/serve-key`, which only you can read, in the
  `x-whittle-key` header.

  Started with `whittle serve --pi`, it's also beside a sandboxed Pi, such as
  `pi-local`, and decides what becomes of what's said there: see `Whittle.Desk`.

      GET  /status
      POST /turn    {"text": "...", "folder": "...", "token": "..."}
      POST /here    {"pid": 123, "token": "..."}, from whoever starts a Pi

  A sandbox can't read `serve-key`. Whoever starts Pi sends `/here` with the key
  in `pi-key` instead, and the token it gives Pi. From then on, that token is
  Pi's key, for `/turn` and `/here`. See `Whittle.Consent`.
  """
  import Plug.Conn

  @port 4748
  def port, do: @port

  @doc "The key every caller sends."
  def key, do: Whittle.Models.secret("serve-key")

  def start(opts \\ []) do
    # Made before anyone needs it.
    key()

    with {:ok, _} <- Whittle.Runner.start_link(),
         {:ok, _} <- Bandit.start_link(plug: {__MODULE__, opts}, port: @port, ip: :loopback, startup_log: false),
         {:ok, _} <- if(opts[:pi], do: Whittle.Large.start_link(opts), else: {:ok, nil}),
         {:ok, _} <- if(opts[:pi], do: Whittle.Consent.start_link(Keyword.take(opts, [:online])), else: {:ok, nil}),
         do: :ok
  end

  @doc "Asks a Whittle that's already serving."
  def ask(request, opts) do
    body = %{request: request, model: opts[:model], data: opts[:data]}
    headers = [{"x-whittle-key", key()}]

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
  `:not_serving`.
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

  def call(conn, opts) do
    # A browser sends Origin, and a rebound web address shows up in Host.
    if get_req_header(conn, "origin") != [] or conn.host not in ["localhost", "127.0.0.1"],
      do: json(conn, 403, %{error: "Not allowed."}),
      else: route(conn, conn.method, conn.path_info, opts)
  end

  defp route(conn, "GET", ["status"], opts) do
    json(conn, 200, %{pi: opts[:pi] == true, large: if(opts[:pi], do: Whittle.Large.status())})
  end

  defp route(conn, "POST", [what], opts) when what in ["turn", "here"] do
    key = conn |> get_req_header("x-whittle-key") |> List.first()

    with true <- opts[:pi] == true,
         {:ok, body, conn} <- read_body(conn, length: 6_000_000),
         {:ok, %{} = said} <- JSON.decode(body),
         who when who != nil <- who(key, said["token"]) do
      {status, reply} = said(what, said, key, who)
      json(conn, status, reply)
    else
      false -> json(conn, 404, %{error: "Not found."})
      nil -> refused(conn)
      {:more, _, conn} -> json(conn, 413, %{error: "That's too much."})
      _ -> json(conn, 400, %{error: "Send JSON."})
    end
  end

  defp route(conn, method, path, _) do
    if mine?(conn |> get_req_header("x-whittle-key") |> List.first()),
      do: route(conn, method, path),
      else: refused(conn)
  end

  # Who it's from: you, whoever starts Pi, or a Pi they started.
  defp who(key, token) do
    cond do
      mine?(key) -> :you
      Whittle.Consent.key?(key) -> :starter
      Whittle.Consent.trusted?(token) -> :pi
      true -> nil
    end
  end

  defp mine?(key), do: is_binary(key) and Plug.Crypto.secure_compare(key, key())

  defp said("here", said, key, :starter) do
    # Only whoever starts Pi can say which it is.
    trusted = Whittle.Consent.trust(key, said["token"])
    pid = if trusted and is_integer(said["pid"]) and said["pid"] > 1, do: said["pid"]
    Whittle.Large.here(pid, said["busy"] == true)
    {if(trusted, do: 200, else: 403), %{}}
  end

  defp said("here", said, _, _) do
    Whittle.Large.here(nil, said["busy"] == true)
    {200, %{}}
  end

  defp said("turn", %{"text" => text} = said, _, _) when is_binary(text) do
    step = Whittle.Desk.turn(said, guarded: true, trusted: Whittle.Consent.trusted?(said["token"]))
    if step.do == "pass", do: Whittle.Large.here(nil, true)
    {200, step}
  end

  defp said(_, _, _, _), do: {400, %{error: "Send JSON with some text."}}

  defp route(conn, "GET", ["models"]),
    do:
      json(conn, 200, %{
        models:
          Whittle.Models.all() |> Enum.reject(&(&1["kind"] in ["tool", "cli"])) |> Enum.map(&Map.take(&1, ["name", "about"]))
      })

  defp route(conn, "POST", ["ask"]) do
    with {:ok, body, conn} <- read_body(conn, length: 200_000),
         {:ok, %{"request" => request} = params} when is_binary(request) <- JSON.decode(body) do
      case Whittle.Runner.ask(request, model: text(params["model"]), data: text(params["data"])) do
        {:ok, result} -> json(conn, 200, result)
        {:error, why} -> json(conn, 422, %{error: why})
      end
    else
      _ -> json(conn, 400, %{error: "Send JSON with a request."})
    end
  end

  defp route(conn, "POST", ["sort"]) do
    with {:ok, body, conn} <- read_body(conn, length: 200_000),
         {:ok, %{"request" => request}} when is_binary(request) <- JSON.decode(body) do
      json(conn, 200, %{model: Whittle.Runner.sort(request)})
    else
      _ -> json(conn, 400, %{error: "Send JSON with a request."})
    end
  end

  defp route(conn, _, _), do: json(conn, 404, %{error: "Not found."})

  defp refused(conn), do: json(conn, 401, %{error: "Send Whittle's key, from ~/.whittle/serve-key, in x-whittle-key."})

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_), do: nil

  defp json(conn, status, body), do: conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(body))
end
