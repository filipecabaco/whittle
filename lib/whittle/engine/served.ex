defmodule Whittle.Engine.Served do
  @moduledoc """
  The model servers Whittle starts, by address: started when first wanted, and
  closed after 15 idle minutes, or when Whittle stops. A request to one that
  it logs counts, even one that didn't come through Whittle. Only a server that's
  Whittle's is used: one at that address that isn't is someone else's, and is
  sent nothing. See `Whittle.Engine`.

  Only one large model Whittle starts runs at a time: starting another stops
  it. A server you run is never stopped.
  """
  use GenServer
  alias Whittle.{Engine, Host}

  @idle 15 * 60_000
  # Loading one can take a while.
  @loading 10 * 60_000

  @doc "Its address once it answers, starting it first if Whittle starts it."
  def ready(engine) do
    url = Engine.at(engine)

    cond do
      Engine.start(engine) == nil ->
        if Engine.answers?(url),
          do: touch(url),
          else: {:error, "Nothing answers at #{url}. Start it, or change it with: whittle engine, or whittle large"}

      # One owned by process is asked of what started it.
      engine["kind"] == "mlx" ->
        start(engine)

      true ->
        case Engine.own(engine) do
          :ours -> touch(url)
          :theirs -> {:error, taken(url)}
          :not_yet -> start(engine)
        end
    end
  end

  # One is started at a time, so another may be loading first.
  defp start(engine) do
    GenServer.call(server(), {:ready, engine}, @loading + 5_000)
  catch
    :exit, _ -> {:error, "The model server took too long to start."}
  end

  @doc "Stops it, if a Whittle of yours started it: this one, or another."
  def stop(engine) do
    if pid = Process.whereis(__MODULE__), do: GenServer.call(pid, {:stop, Engine.at(engine)})
    if Engine.start(engine), do: Engine.halt(engine["port"])
    :ok
  end

  @doc "The addresses of those running now."
  def running do
    case Process.whereis(__MODULE__) do
      nil -> []
      pid -> GenServer.call(pid, :running)
    end
  end

  defp taken(url) do
    "Something else is already at #{url}, and it isn't the server Whittle started, so Whittle won't use it. " <>
      "Stop it, or give this model another port with --port N."
  end

  defp touch(url) do
    if pid = Process.whereis(__MODULE__), do: send(pid, {:used, url})
    {:ok, url}
  end

  # Started on first use, and not tied to whoever asked first.
  defp server do
    case GenServer.start(__MODULE__, nil, name: __MODULE__) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  @impl true
  def init(_) do
    Process.send_after(self(), :tick, 60_000)
    {:ok, %{}}
  end

  @impl true
  def handle_call(:running, _, s), do: {:reply, Map.keys(s), s}
  def handle_call({:stop, url}, _, s), do: {:reply, :ok, closed(s, fn {at, _} -> at == url end)}

  def handle_call({:ready, engine}, _, s) do
    url = Engine.at(engine)
    # Only one large model at a time.
    s = if engine["name"], do: closed(s, fn {at, e} -> e.large and at != url end), else: s
    mine = s[url][:port]

    case Engine.own(engine, pid(mine)) do
      :ours ->
        {:reply, {:ok, url}, if(s[url], do: put_in(s[url].used, now()), else: s)}

      :theirs ->
        Host.close(mine)
        {:reply, {:error, taken(url)}, Map.delete(s, url)}

      :not_yet ->
        # Nor one another Whittle of yours started.
        if engine["name"] && !mine, do: halt_others(engine)
        [program | args] = Engine.start(engine)

        port =
          mine ||
            Host.open(Engine.serve_sh(), ["#{engine["port"]}", program | args],
              port: [:stderr_to_stdout],
              env: Engine.env(engine)
            )

        case up(port, engine, url, now() + @loading, "") do
          :ok -> {:reply, {:ok, url}, Map.put(s, url, %{port: port, used: now(), large: engine["name"] != nil})}
          {:error, _} = error -> {:reply, error, Map.delete(s, url)}
        end
    end
  end

  defp halt_others(engine) do
    for {name, e} <- Whittle.Teacher.all(),
        name != engine["name"],
        Engine.start(e),
        e["port"] != engine["port"],
        do: Engine.halt(e["port"])
  end

  defp closed(s, which) do
    {gone, kept} = Map.split_with(s, which)
    for {_, e} <- gone, do: Host.close(e.port)
    kept
  end

  defp pid(nil), do: nil

  defp pid(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} -> pid
      _ -> nil
    end
  end

  # Waits for it to answer, or to stop. What it said last says why.
  defp up(port, engine, url, until, said) do
    case {Engine.own(engine, pid(port)), now() > until} do
      {:ours, _} ->
        :ok

      {:theirs, _} ->
        Host.close(port)
        {:error, taken(url)}

      {:not_yet, true} ->
        Host.close(port)
        {:error, "The model server took too long to start."}

      {:not_yet, false} ->
        receive do
          {^port, {:data, text}} ->
            up(port, engine, url, until, String.slice(said <> text, -1000, 1000))

          {^port, {:exit_status, 127}} ->
            {:error, "#{url} needs a program that isn't installed#{installed(engine["kind"])}"}

          {^port, {:exit_status, _}} ->
            {:error, "The model server stopped: " <> last(said)}
        after
          500 -> up(port, engine, url, until, said)
        end
    end
  end

  @impl true
  def handle_info({:used, url}, s), do: {:noreply, if(s[url], do: put_in(s[url].used, now()), else: s)}

  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, 60_000)
    {:noreply, closed(s, fn {_, e} -> now() - e.used > @idle end)}
  end

  # What it logs says when it was last asked, by Whittle or by anything else using its address.
  def handle_info({port, {:data, said}}, s) when is_port(port) do
    asked = is_binary(said) and said =~ ~r{POST /\S*completions}
    {:noreply, Map.new(s, fn {url, e} -> {url, if(asked and e.port == port, do: %{e | used: now()}, else: e)} end)}
  end

  def handle_info({port, {:exit_status, _}}, s), do: {:noreply, Map.reject(s, fn {_, e} -> e.port == port end)}
  def handle_info(_, s), do: {:noreply, s}

  defp installed("mlx"), do: ". Run: whittle setup"
  defp installed("laya"), do: ". Run: whittle setup decider"
  defp installed(_), do: "."

  defp last(said), do: said |> String.split("\n", trim: true) |> Enum.take(-3) |> Enum.join("\n")
  defp now, do: System.monotonic_time(:millisecond)
end
