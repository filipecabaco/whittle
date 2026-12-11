defmodule Whittle.Engine.Served do
  @moduledoc """
  The model servers Whittle starts, by address: started when first wanted, and
  closed after 15 idle minutes, or when Whittle stops. Each is given Whittle's
  key, and only a server that wants it is used: one at that address that answers
  without it is someone else's, and is sent nothing. See `Whittle.Engine`.
  """
  use GenServer
  alias Whittle.{Engine, Host, Models}

  @idle 15 * 60_000
  # Loading one can take a while.
  @loading 10 * 60_000

  @doc "Its address once it answers, starting it first if Whittle starts it."
  def ready(engine) do
    url = Engine.at(engine)

    if Engine.start(engine) == nil do
      if Engine.answers?(url),
        do: touch(url),
        else: {:error, "Nothing answers at #{url}. Start it, or change it with: whittle engine"}
    else
      case Engine.own(engine) do
        :ours -> touch(url)
        :theirs -> {:error, taken(url)}
        :not_yet -> GenServer.call(server(), {:ready, engine}, @loading + 5_000)
      end
    end
  end

  defp taken(url) do
    "Something else is already at #{url}, and it doesn't want Whittle's key, so Whittle won't use it. " <>
      "Stop it, or give this size another port with: whittle engine SIZE KIND MODEL --port N"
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
  def handle_call({:ready, engine}, _, s) do
    url = Engine.at(engine)
    [program | args] = Engine.start(engine)

    port =
      s[url][:port] ||
        Host.open(serve_sh(), ["#{engine["port"]}", program | args],
          port: [:stderr_to_stdout],
          env: Engine.env(engine)
        )

    case up(port, engine, url, now() + @loading, "") do
      :ok -> {:reply, {:ok, url}, Map.put(s, url, %{port: port, used: now()})}
      {:error, _} = error -> {:reply, error, Map.delete(s, url)}
    end
  end

  # Waits for it to answer, or to stop. What it said last says why.
  defp up(port, engine, url, until, said) do
    case {Engine.own(engine), now() > until} do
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
          {^port, {:data, text}} -> up(port, engine, url, until, String.slice(said <> text, -1000, 1000))
          {^port, {:exit_status, 127}} -> {:error, "#{url} needs a program that isn't installed."}
          {^port, {:exit_status, _}} -> {:error, "The model server stopped: " <> last(said)}
        after
          500 -> up(port, engine, url, until, said)
        end
    end
  end

  @impl true
  def handle_info({:used, url}, s), do: {:noreply, if(s[url], do: put_in(s[url].used, now()), else: s)}

  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, 60_000)
    {idle, kept} = Map.split_with(s, fn {_, e} -> now() - e.used > @idle end)
    for {_, e} <- idle, do: Host.close(e.port)
    {:noreply, kept}
  end

  def handle_info({port, {:exit_status, _}}, s), do: {:noreply, Map.reject(s, fn {_, e} -> e.port == port end)}
  def handle_info(_, s), do: {:noreply, s}

  # Tests put something harmless here, so no real server is ever started.
  defp serve_sh, do: Application.get_env(:whittle, :serve_sh, Path.join(Models.priv(), "engine/serve.sh"))

  defp last(said), do: said |> String.split("\n", trim: true) |> Enum.take(-3) |> Enum.join("\n")
  defp now, do: System.monotonic_time(:millisecond)
end
