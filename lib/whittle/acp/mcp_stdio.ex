defmodule Whittle.ACP.MCPStdio do
  @moduledoc """
  An MCP server that's a program, spoken to in lines of JSON. A process of its
  own, as it holds the program's pipe for as long as a session uses it. Closing
  it, or Whittle ending, stops the program. Only those in
  `Whittle.MCPServers` are started.
  """
  use GenServer, restart: :temporary

  # The longest line read whole.
  @line 1_000_000

  @doc "Starts the program, with `env`, `{name, value}` each, in its environment: `{:ok, pid}`."
  def start([program | args], path, env \\ []) do
    with {:error, _} <- GenServer.start(__MODULE__, {program, args, path, env, self()}), do: {:error, "It couldn't be started."}
  end

  @doc "Sends a request and waits for its answer: `{:ok, message}` or `{:error, why}`."
  def request(pid, %{id: _} = body, wait) do
    GenServer.call(pid, {:request, body, wait}, wait + 1_000)
  catch
    :exit, _ -> {:error, "It stopped."}
  end

  def notify(pid, body), do: GenServer.cast(pid, {:notify, body})

  def stop(pid) do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
  end

  @impl true
  def init({program, args, path, env, starter}) do
    # A session closed while it was still connecting stops it too.
    Process.monitor(starter)
    Process.flag(:trap_exit, true)
    env = if(path, do: [{"PATH", path}], else: []) ++ env
    env = for {name, value} <- env, do: {String.to_charlist(name), String.to_charlist(value)}

    case opened(program, args, env) do
      nil -> {:stop, :normal}
      port -> {:ok, %{port: port, part: ""}}
    end
  end

  # What goes wrong here would say the environment, token and all, so it isn't passed on.
  defp opened(program, args, env) do
    Whittle.Host.open(program, args, input: :pipe, env: env, port: [{:line, @line}])
  rescue
    _ -> nil
  end

  @impl true
  def handle_call({:request, body, wait}, _from, state) do
    write(state.port, body)
    deadline = System.monotonic_time(:millisecond) + wait

    case await(state, body.id, deadline) do
      {:stop, why} -> {:stop, :normal, {:error, why}, state}
      {reply, state} -> {:reply, reply, state}
    end
  end

  @impl true
  def handle_cast({:notify, body}, state) do
    write(state.port, body)
    {:noreply, state}
  end

  @impl true
  def handle_info({port, {:exit_status, _}}, %{port: port} = state), do: {:stop, :normal, state}
  def handle_info({:DOWN, _, :process, _, why}, state) when why != :normal, do: {:stop, :normal, state}
  # What it says on its own, between requests, isn't needed.
  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, state), do: Whittle.Host.close(state.port)

  defp write(port, body), do: Port.command(port, JSON.encode!(body) <> "\n")

  defp await(%{port: port} = state, id, deadline) do
    receive do
      {^port, {:data, {:noeol, part}}} ->
        await(%{state | part: state.part <> part}, id, deadline)

      {^port, {:data, {:eol, rest}}} ->
        line = state.part <> rest
        state = %{state | part: ""}

        case JSON.decode(line) do
          # Its own requests: a ping is answered, the rest isn't offered.
          {:ok, %{"method" => method, "id" => asked}} ->
            answer = if method == "ping", do: %{result: %{}}, else: %{error: %{code: -32_601, message: "Not offered."}}
            write(port, Map.merge(%{jsonrpc: "2.0", id: asked}, answer))
            await(state, id, deadline)

          {:ok, %{"id" => ^id} = message} ->
            {{:ok, message}, state}

          _ ->
            await(state, id, deadline)
        end

      {^port, {:exit_status, _}} ->
        {:stop, "It stopped."}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) -> {{:error, "It didn't answer."}, state}
    end
  end
end
