defmodule Whittle.Shell.Server do
  @moduledoc "The small local API the curl tests talk to. Remembers each request it gets."
  import Plug.Conn

  def start do
    Supervisor.start_link(
      [
        %{id: :state, start: {Agent, :start_link, [fn -> %{requests: [], pages: %{}} end, [name: __MODULE__]]}},
        {Bandit, plug: __MODULE__, port: Whittle.Shell.port(), ip: :loopback, startup_log: false}
      ],
      strategy: :one_for_one
    )
  end

  @doc "The requests since last asked, oldest first."
  def take_requests, do: Agent.get_and_update(__MODULE__, &{Enum.reverse(&1.requests), %{&1 | requests: []}})

  @doc "Sets extra pages to answer with, as a map of path to JSON text."
  def serve(pages), do: Agent.update(__MODULE__, &%{&1 | pages: pages})

  def init(opts), do: opts

  def call(conn, _) do
    {:ok, body, conn} = read_body(conn)

    request = %{
      method: conn.method,
      path: conn.request_path,
      query: conn.query_string,
      headers: Map.new(conn.req_headers),
      body: body
    }

    Agent.update(__MODULE__, &%{&1 | requests: [request | &1.requests]})
    respond(conn, conn.method, conn.path_info)
  end

  defp respond(conn, m, ["old"]) when m in ~w(GET HEAD), do: conn |> put_resp_header("location", "/health") |> send_resp(302, "")

  defp respond(conn, m, path) when m in ~w(GET HEAD) do
    extra = Agent.get(__MODULE__, & &1.pages)["/" <> Enum.join(path, "/")]

    case path do
      _ when is_binary(extra) -> json(conn, 200, extra)
      ["health"] -> json(conn, 200, ~s({"status": "ok", "version": "2.4.1"}))
      ["report.csv"] -> conn |> put_resp_content_type("text/csv") |> send_resp(200, "day,visits\nmon,12\ntue,30\n")
      ["users", id] -> user(conn, id)
      [name] -> page(conn, name)
      _ -> json(conn, 404, ~s({"error": "not found"}))
    end
  end

  defp respond(conn, _, _), do: json(conn, 200, ~s({"ok": true, "id": 42}))

  # Each of the tests' JSON files has a page of its own.
  defp page(conn, name) do
    if name in Whittle.Shell.data(),
      do: json(conn, 200, Whittle.Shell.file(name <> ".json")),
      else: json(conn, 404, ~s({"error": "not found"}))
  end

  defp user(conn, id) do
    case Enum.find(JSON.decode!(Whittle.Shell.file("users.json")), &(to_string(&1["id"]) == id)) do
      nil -> json(conn, 404, ~s({"error": "not found"}))
      user -> json(conn, 200, JSON.encode!(user))
    end
  end

  defp json(conn, status, body), do: conn |> put_resp_content_type("application/json") |> send_resp(status, body)
end
