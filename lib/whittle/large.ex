defmodule Whittle.Large do
  @moduledoc """
  Starts a larger model when it's wanted, and frees its memory when it isn't.

  It's whichever program Whittle was told about, and only one Whittle started is
  ever stopped. Whoever is using it says which process they are. Once the last of
  those closes, however it does, both the model and Whittle stop.
  """
  use GenServer
  alias Whittle.Host

  @tick 2_000
  @idle 15 * 60_000
  @gone 3 * 60_000
  # Loading one can take a while.
  @loading 10 * 60_000

  @doc "Options: :program, :url (OpenAI-style), and :gone, what to do once nobody's here."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "As `:up`, `:starting`, `:off`, or `:failed` with why. It's up whoever started it."
  def status, do: GenServer.call(__MODULE__, :status, 15_000)
  def start, do: GenServer.call(__MODULE__, :start, 15_000)
  def stop, do: GenServer.call(__MODULE__, :stop, 15_000)

  @doc "Someone's here, as a process. `busy` is whether they're waiting on the larger model."
  def here(pid, busy), do: GenServer.cast(__MODULE__, {:here, pid, busy})

  @impl true
  def init(opts) do
    now = now(opts)
    Process.send_after(self(), :tick, @tick)
    {:ok, %{opts: opts, port: nil, said: "", failed: nil, started: nil, seen: now, busy: now, pids: MapSet.new()}}
  end

  @impl true
  def handle_call(:status, _, s), do: {:reply, describe(s), s}

  def handle_call(:start, _, s) do
    cond do
      s.port != nil or up?(s) ->
        {:reply, describe(s), s}

      s.opts[:program] == nil ->
        {:reply, describe(s), s}

      true ->
        now = now(s.opts)
        s = %{s | port: open(s), said: "", failed: nil, started: now, busy: now, seen: now}
        {:reply, describe(s), s}
    end
  end

  def handle_call(:stop, _, s) do
    stopping = s.port != nil
    s = closed(s)
    {:reply, Map.put(describe(s), :stopping, stopping), s}
  end

  @impl true
  def handle_cast({:here, pid, busy}, s) do
    now = now(s.opts)
    {:noreply, %{s | seen: now, busy: if(busy, do: now, else: s.busy), pids: if(pid, do: MapSet.put(s.pids, pid), else: s.pids)}}
  end

  @impl true
  def handle_info({port, {:data, text}}, %{port: port} = s),
    do: {:noreply, %{s | said: String.slice(s.said <> printable(text), -2000, 2000)}}

  def handle_info({port, {:exit_status, _}}, %{port: port} = s),
    do: {:noreply, %{s | port: nil, failed: last(s.said)}}

  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, @tick)
    {:noreply, check(s)}
  end

  def handle_info(_, s), do: {:noreply, s}

  @doc false
  def check(s) do
    now = now(s.opts)
    s = left(s, MapSet.filter(s.pids, s.opts[:alive] || (&alive?/1)))
    stuck = s.port != nil and now - s.started > @loading and not up?(s)

    cond do
      MapSet.size(s.pids) == 0 and now - s.seen > @gone -> leave(s)
      stuck -> %{closed(s) | failed: "It took too long to start."}
      s.port != nil and now - s.busy > @idle -> closed(s)
      true -> s
    end
  end

  # When the last of them closes, there's nothing to stay for.
  defp left(s, pids) do
    s = if MapSet.size(s.pids) > 0 and MapSet.size(pids) == 0, do: leave(s), else: s
    %{s | pids: pids}
  end

  defp leave(s) do
    s = closed(s)
    (s.opts[:gone] || fn -> :ok end).()
    s
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("/bin/ps", ["-o", "pid=", "-p", "#{pid}"]))

  defp closed(s) do
    (s.opts[:close] || (&Host.close/1)).(s.port)
    %{s | port: nil, started: nil}
  end

  defp open(s), do: (s.opts[:open] || (&Host.open(&1, [], port: [:stderr_to_stdout]))).(s.opts[:program])

  defp describe(s) do
    state =
      cond do
        up?(s) -> :up
        s.port != nil -> :starting
        s.failed != nil -> :failed
        true -> :off
      end

    %{state: state, can_start: s.opts[:program] != nil, ours: s.port != nil, why: if(state == :failed, do: s.failed)}
  end

  # Any reply will do: one that wants a key is there all the same.
  defp up?(s), do: (s.opts[:up] || (&answers?/1)).(s.opts[:url])

  defp answers?(nil), do: false

  defp answers?(url) do
    case Req.get(url <> "/models", retry: false, redirect: false, receive_timeout: 2000, connect_options: [timeout: 500]) do
      {:ok, %{status: status}} -> status < 500
      _ -> false
    end
  end

  defp last(said), do: said |> String.split("\n", trim: true) |> Enum.take(-5) |> Enum.join("\n")
  defp printable(text), do: text |> String.replace_invalid("") |> String.replace(~r/\e\[[0-9;?]*[A-Za-z]/, "")
  defp now(opts), do: (opts[:now] || fn -> System.monotonic_time(:millisecond) end).()
end
