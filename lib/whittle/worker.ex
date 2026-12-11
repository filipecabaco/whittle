defmodule Whittle.Worker do
  @moduledoc "Talks to the Python process that runs models. Closing it frees its memory."
  alias Whittle.{Host, Models}

  # Nothing it reads can leave the Mac, whatever a model or a library tries.
  @no_network "(version 1)(allow default)(deny network*)"

  def open do
    python = Path.join(Models.home(), "worker/.venv/bin/python")

    if File.lstat(python) |> elem(0) == :ok do
      script = Path.join(Models.home(), "worker/worker.py")

      {:ok,
       Host.open("/usr/bin/sandbox-exec", ["-p", @no_network, python, script],
         input: "pipe",
         env: [{~c"HF_HUB_OFFLINE", ~c"1"}],
         port: [{:line, 1_000_000}]
       )}
    else
      {:error, "Whittle isn't set up yet. Run: whittle setup"}
    end
  end

  def close(port), do: Host.close(port)

  @doc "Sends one request. Calls `on_event` for progress, and returns the final reply."
  def call(port, op, fields, on_event \\ fn _ -> :ok end) do
    Port.command(port, [JSON.encode!(Map.merge(fields, %{op: op, id: 1})), "\n"])
    wait(port, on_event)
  end

  @doc "Opens a worker for one job."
  def with(fun) do
    with {:ok, port} <- open() do
      try do
        fun.(port)
      after
        close(port)
      end
    end
  end

  defp wait(port, on_event) do
    receive do
      {^port, {:data, {:eol, line}}} ->
        case JSON.decode(line) do
          {:ok, %{"event" => _} = event} ->
            on_event.(event)
            wait(port, on_event)

          {:ok, %{"ok" => true} = reply} ->
            {:ok, reply}

          {:ok, %{"error" => error}} ->
            {:error, error}

          _ ->
            wait(port, on_event)
        end

      {^port, {:exit_status, status}} ->
        {:error, "the model process stopped (exit #{status})"}
    after
      300_000 -> {:error, "no answer for five minutes"}
    end
  end
end
