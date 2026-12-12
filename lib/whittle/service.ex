defmodule Whittle.Service do
  @moduledoc """
  Lets other programs on this Mac, such as the apps in whittle-apps, use the micro models.

      GET  /models
      POST /ask     {"request": "...", "model": "...", "data": "..."}
      POST /sort    {"request": "..."}, which model a small one says it's for

  It hands back text and never runs it. Web pages are refused.

  Anyone on this Mac can reach its address, so every request needs a key.
  Programs that run as you, such as Whittle itself and its apps, send the one in
  `~/.whittle/serve-key`, which only you can read, in the `x-whittle-key` header.
  """
  import Plug.Conn

  @port 4748
  def port, do: @port

  @doc "The key every caller sends."
  def key, do: Whittle.Models.secret("serve-key")

  def start do
    # Made before anyone needs it.
    key()

    with {:ok, _} <- Whittle.Runner.start_link(),
         {:ok, _} <- Bandit.start_link(plug: __MODULE__, port: @port, ip: :loopback, startup_log: false),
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

  def call(conn, _) do
    cond do
      # A browser sends Origin, and a rebound web address shows up in Host.
      get_req_header(conn, "origin") != [] or conn.host not in ["localhost", "127.0.0.1"] ->
        json(conn, 403, %{error: "Not allowed."})

      mine?(conn |> get_req_header("x-whittle-key") |> List.first()) ->
        route(conn, conn.method, conn.path_info)

      true ->
        refused(conn)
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
