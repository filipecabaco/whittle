defmodule Whittle.Service do
  @moduledoc """
  Lets other programs on this Mac, such as Pi, use the micro models.

      GET  /models
      POST /ask     {"request": "...", "model": "...", "data": "..."}

  It hands back text and never runs it. Web pages are refused.
  """
  import Plug.Conn

  @port 4748
  def port, do: @port

  def start do
    with {:ok, _} <- Whittle.Runner.start_link(),
         {:ok, _} <- Bandit.start_link(plug: __MODULE__, port: @port, ip: :loopback, startup_log: false),
         do: :ok
  end

  @doc "Asks a Whittle that's already serving."
  def ask(request, opts) do
    body = %{request: request, model: opts[:model], data: opts[:data]}

    case Req.post("http://127.0.0.1:#{@port}/ask", json: body, retry: false, receive_timeout: 120_000) do
      {:ok, %{status: 200, body: %{"answer" => answer, "model" => model}}} -> {:ok, %{model: model, answer: answer}}
      {:ok, %{body: %{"error" => why}}} -> {:error, why}
      {:ok, _} -> :not_serving
      {:error, %{reason: :timeout}} -> {:error, "Whittle took too long to answer."}
      {:error, _} -> :not_serving
    end
  end

  def init(opts), do: opts

  def call(conn, _) do
    # A browser sends Origin, and a rebound web address shows up in Host.
    if get_req_header(conn, "origin") != [] or conn.host not in ["localhost", "127.0.0.1"],
      do: json(conn, 403, %{error: "Not allowed."}),
      else: route(conn, conn.method, conn.path_info)
  end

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

  defp route(conn, _, _), do: json(conn, 404, %{error: "Not found."})

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_), do: nil

  defp json(conn, status, body), do: conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(body))
end
