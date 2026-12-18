defmodule Whittle.Worker.Kept do
  @moduledoc """
  The model worker kept between runs, so a model loaded for one `whittle run`
  is still loaded for the next. It's `worker.py --keep SOCKET`, started through
  `priv/keep.sh` and `priv/worker/serve.sh`, sandboxed as the worker always is,
  with nothing allowed but answering at its own Unix socket. It stops itself
  once it's been unused as long as the model servers (`whittle engine idle`),
  or with `whittle stop`.

  It's only asked to answer (`predict`, `generate`, `embed`): training runs in
  a worker of its own, which frees all it held once it's done.

  Only you can reach it. The socket is in `~/.whittle/run/`, which only you can
  open, and is used only if it's there, a socket, and yours. Its name carries a
  hash of `worker.py`, so after an update the new worker is started, and the
  old one stops once it's unused.
  """
  alias Whittle.{Engine, Host, Models}

  # Unix socket paths can't be longer than this on macOS.
  @most_path 103
  @starting 120_000

  @doc "Its socket, or nil if it can't have one here (the path would be too long)."
  def socket(script) do
    with {:ok, code} <- File.read(script) do
      hash = :crypto.hash(:sha256, code) |> Base.encode16(case: :lower) |> binary_part(0, 12)
      path = Path.join(dir(), "worker-#{hash}.sock")
      if byte_size(path) <= @most_path, do: path
    else
      _ -> nil
    end
  end

  @doc """
  Sends one request and waits for its reply, starting the worker first if it
  isn't running. `{:ok, reply}`, `{:error, why}`, or `:unavailable` when it
  can't be started, for the caller to run it another way.
  """
  def call(sock, python, script, request, on_event) do
    with {:ok, conn} <- connected(sock, python, script) do
      try do
        :ok = :gen_tcp.send(conn, [JSON.encode!(request), "\n"])
        wait(conn, request.id, on_event, "")
      after
        :gen_tcp.close(conn)
      end
    end
  end

  @doc "Stops the worker, if one of this version is running, and waits for it to go. Whether it was."
  def stop(sock) do
    case connect(sock) do
      {:ok, conn} ->
        :gen_tcp.send(conn, [JSON.encode!(%{op: "quit", id: 0}), "\n"])
        :gen_tcp.recv(conn, 0, 5000)
        :gen_tcp.close(conn)
        gone(sock, 50)
        true

      _ ->
        false
    end
  end

  # Its socket goes as it stops.
  defp gone(sock, tries) do
    if tries > 0 and File.exists?(sock) do
      Process.sleep(100)
      gone(sock, tries - 1)
    end
  end

  @doc "Where what it says goes. When that last changed says when it was last used."
  def log, do: Path.join([Models.home(), "servers", "worker.log"])

  defp dir do
    dir = Path.join(Models.home(), "run")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    dir
  end

  defp connected(sock, python, script) do
    case connect(sock) do
      {:ok, conn} -> {:ok, conn}
      :none -> start(sock, python, script)
      :not_ours -> :unavailable
    end
  end

  defp connect(sock) do
    me = File.stat!(System.user_home!()).uid

    case File.lstat(sock) do
      {:ok, %{type: :other, uid: ^me}} ->
        case :gen_tcp.connect({:local, sock}, 0, [:binary, packet: :raw, active: false], 1000) do
          {:ok, conn} ->
            {:ok, conn}

          _ ->
            # Left by one that stopped.
            File.rm(sock)
            :none
        end

      {:ok, _} ->
        :not_ours

      _ ->
        :none
    end
  end

  defp start(sock, python, script) do
    File.mkdir_p!(Path.dirname(log()))
    serve = Path.join([Models.priv(), "worker", "serve.sh"])

    case Host.keep(serve, [sock, python, script], Engine.idle() * 60, log()) do
      {:ok, keeper} -> up(sock, keeper, System.monotonic_time(:millisecond) + @starting)
      {:error, _} -> :unavailable
    end
  end

  # Waits for it to answer at its socket, while it's running.
  defp up(sock, keeper, until) do
    case connect(sock) do
      {:ok, conn} ->
        {:ok, conn}

      :not_ours ->
        :unavailable

      :none ->
        cond do
          System.monotonic_time(:millisecond) > until ->
            :unavailable

          not alive?(keeper) ->
            :unavailable

          true ->
            Process.sleep(50)
            up(sock, keeper, until)
        end
    end
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("/bin/kill", ["-0", "#{pid}"], stderr_to_stdout: true))

  # Its replies, a line each, for this request's id; progress goes to `on_event`.
  defp wait(conn, id, on_event, buffer) do
    case String.split(buffer, "\n", parts: 2) do
      [line, rest] ->
        case JSON.decode(line) do
          {:ok, %{"id" => ^id, "event" => _} = event} ->
            on_event.(event)
            wait(conn, id, on_event, rest)

          {:ok, %{"id" => ^id, "ok" => true} = reply} ->
            {:ok, reply}

          {:ok, %{"id" => ^id, "error" => error}} ->
            {:error, error}

          _ ->
            wait(conn, id, on_event, rest)
        end

      [partial] ->
        case :gen_tcp.recv(conn, 0, 300_000) do
          {:ok, more} -> wait(conn, id, on_event, partial <> more)
          {:error, :timeout} -> {:error, "no answer for five minutes"}
          {:error, why} -> {:error, "the model process stopped (#{why})"}
        end
    end
  end
end
