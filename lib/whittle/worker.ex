defmodule Whittle.Worker do
  @moduledoc """
  Talks to the Python process that runs models. Answering goes to the one kept
  between runs (`Whittle.Worker.Kept`), so its models stay loaded; training, or
  answering when that one can't be started, to one opened for the job, which
  closing frees.
  """
  alias Whittle.{Engine, Host, Models, Worker.Kept}

  # Nothing it reads can leave the Mac, whatever a model or a library tries.
  @no_network "(version 1)(allow default)(deny network*)"
  # What the kept worker does; anything else gets a worker of its own.
  @asking ~w(embed generate predict ping)

  @doc """
  `{:ok, :kept}` when answering goes to the kept worker, which starts when it's
  first asked. `{:ok, port}`, a worker opened for this job, when it can't be.
  """
  def open do
    with {:ok, python, script} <- installed() do
      if Kept.socket(script), do: {:ok, :kept}, else: spawn(python, script)
    end
  end

  # A worker for this job alone.
  defp spawn(python, script) do
    {:ok,
     Host.open("/usr/bin/sandbox-exec", ["-p", @no_network, python, script],
       input: "pipe",
       env: [{~c"HF_HUB_OFFLINE", ~c"1"}],
       port: [{:line, 1_000_000}]
     )}
  end

  defp installed do
    python = Path.join(Models.home(), "worker/.venv/bin/python")

    if File.lstat(python) |> elem(0) == :ok do
      script = Path.join(Models.home(), "worker/worker.py")
      # The script is this version's, so what an update adds to it, such as embed, is there.
      own = Path.join([Models.priv(), "worker", "worker.py"])
      with {:ok, new} <- File.read(own), false <- File.read(script) == {:ok, new}, do: Models.write(script, new)
      {:ok, python, script}
    else
      # Without MLX, what other engines run still can be.
      if Engine.all() == %{}, do: {:error, "Whittle isn't set up yet. Run: whittle setup"}, else: {:ok, nil}
    end
  end

  def close(port), do: Host.close(port)

  @doc "Stops the kept worker, freeing what it holds. Whether one was running."
  def stop do
    with {:ok, _, script} <- installed(),
         sock when is_binary(sock) <- Kept.socket(script),
         do: Kept.stop(sock),
         else: (_ -> false)
  end

  @doc """
  Sends one request, to MLX or whichever engine runs its size: see
  `Whittle.Engine`. Calls `on_event` for progress, and returns the final reply.
  """
  def call(port, op, fields, on_event \\ fn _ -> :ok end) do
    case Engine.which(op, fields) do
      {:server, engine} ->
        Engine.call(engine, op, fields, on_event)

      # Each has its own id, so what's left of a job that stopped or took too long isn't taken for the next one's.
      :mlx when is_port(port) ->
        id = System.unique_integer([:positive])
        Port.command(port, [JSON.encode!(Map.merge(fields, %{op: op, id: id})), "\n"])
        wait(port, id, on_event)

      :mlx when port == :kept ->
        kept(op, fields, on_event)

      :mlx ->
        {:error, "This needs MLX, which isn't set up. Run: whittle setup"}
    end
  end

  defp kept(op, fields, on_event) do
    with {:ok, python, script} <- installed() do
      sock = op in @asking && Kept.socket(script)
      request = Map.merge(fields, %{op: op, id: System.unique_integer([:positive])})

      case sock && Kept.call(sock, python, script, request, on_event) do
        result when result not in [nil, false, :unavailable] -> result
        _ -> opened(&call(&1, op, fields, on_event), fn -> spawn(python, script) end)
      end
    end
  end

  @doc """
  Runs `fun` with a worker. Where the Runner's going, as for `whittle serve`,
  ACP and MCP, it's the one it keeps, so the model needn't load again. If not,
  one is opened for this job.
  """
  def with(fun) do
    case Process.whereis(Whittle.Runner) do
      pid when is_pid(pid) and pid != self() -> kept(fun)
      _ -> own(fun)
    end
  end

  defp kept(fun) do
    Whittle.Runner.with(fun)
  catch
    # It stopped just then.
    :exit, {:noproc, {GenServer, :call, [Whittle.Runner | _]}} -> own(fun)
  end

  # An iPhone has no worker: its models are servers the app runs (see `Whittle.Engine`), which `call/4` asks.
  defp own(fun) do
    if Whittle.Device.phone?(), do: fun.(nil), else: opened(fun)
  end

  defp opened(fun, open \\ &open/0) do
    with {:ok, port} <- open.() do
      try do
        fun.(port)
      after
        close(port)
      end
    end
  end

  defp wait(port, id, on_event) do
    receive do
      {^port, {:data, {:eol, line}}} ->
        case JSON.decode(line) do
          {:ok, %{"id" => ^id, "event" => _} = event} ->
            on_event.(event)
            wait(port, id, on_event)

          {:ok, %{"id" => ^id, "ok" => true} = reply} ->
            {:ok, reply}

          {:ok, %{"id" => ^id, "error" => error}} ->
            {:error, error}

          _ ->
            wait(port, id, on_event)
        end

      {^port, {:exit_status, status}} ->
        {:error, "the model process stopped (exit #{status})"}
    after
      300_000 -> {:error, "no answer for five minutes"}
    end
  end
end
