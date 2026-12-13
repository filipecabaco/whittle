defmodule Whittle.Worker do
  @moduledoc "Talks to the Python process that runs models. Closing it frees its memory."
  alias Whittle.{Engine, Host, Models}

  # Nothing it reads can leave the Mac, whatever a model or a library tries.
  @no_network "(version 1)(allow default)(deny network*)"

  def open do
    python = Path.join(Models.home(), "worker/.venv/bin/python")

    if File.lstat(python) |> elem(0) == :ok do
      script = Path.join(Models.home(), "worker/worker.py")
      # The script is this version's, so what an update adds to it, such as embed, is there.
      own = Path.join([Models.priv(), "worker", "worker.py"])
      with {:ok, new} <- File.read(own), false <- File.read(script) == {:ok, new}, do: Models.write(script, new)

      {:ok,
       Host.open("/usr/bin/sandbox-exec", ["-p", @no_network, python, script],
         input: "pipe",
         env: [{~c"HF_HUB_OFFLINE", ~c"1"}],
         port: [{:line, 1_000_000}]
       )}
    else
      # Without MLX, what other engines run still can be.
      if Engine.all() == %{}, do: {:error, "Whittle isn't set up yet. Run: whittle setup"}, else: {:ok, nil}
    end
  end

  def close(port), do: Host.close(port)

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

      :mlx ->
        {:error, "This needs MLX, which isn't set up. Run: whittle setup"}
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

  defp opened(fun) do
    with {:ok, port} <- open() do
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
