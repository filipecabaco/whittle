defmodule Whittle.Stats.Writer do
  @moduledoc """
  The one process in a Whittle that writes `Whittle.Stats`. What's noted is
  sent to it and the sender carries on; it's written a moment later, with
  whatever else came meanwhile, in one transaction. What can't be written, as
  the file's broken or another Whittle held it too long, is dropped and
  counted, never said; so is what comes while too much is waiting.

  Each thing noted carries the file it's for, as found where it was noted.
  Nothing's written while `whittle stats off` says so.
  """
  use GenServer
  alias Whittle.Stats
  alias Whittle.Stats.Store

  # How long it waits for more, and the most that waits.
  @wait 200
  @most 2_000
  # A server used again is noted once in this many seconds.
  @reuse 300

  @doc "Hands `row` of `kind` (`:request`, `:engine` or `:training`) over, for `path`."
  def add(path, kind, row), do: GenServer.cast(server(), {:add, path, kind, row})

  @doc "Waits, up to `wait` ms, for what's waiting to be written."
  def flush(wait \\ 5_000) do
    if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :flush, wait), else: :ok
  catch
    :exit, _ -> :ok
  end

  @doc "The ref of the last request this Whittle noted, or nil."
  def last, do: if(Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :last), else: nil)

  @doc "How many things couldn't be written."
  def dropped, do: if(Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :dropped), else: 0)

  # Started on first use, and not linked, so it outlives whoever noted something first.
  defp server do
    case GenServer.start(__MODULE__, nil, name: __MODULE__) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  @impl true
  def init(_), do: {:ok, %{queue: [], count: 0, timer: nil, dropped: 0, last: nil, reused: %{}}}

  @impl true
  def handle_cast({:add, path, kind, row}, s) do
    {row, s} = named(kind, row, s)

    cond do
      row == nil ->
        {:noreply, s}

      s.count >= @most ->
        {:noreply, %{s | dropped: s.dropped + 1}}

      true ->
        timer = s.timer || Process.send_after(self(), :write, @wait)
        last = if kind == :request, do: row.ref, else: s.last
        {:noreply, %{s | queue: [{path, kind, row} | s.queue], count: s.count + 1, timer: timer, last: last}}
    end
  end

  @impl true
  def handle_call(:flush, _, s), do: {:reply, :ok, written(s)}
  def handle_call(:last, _, s), do: {:reply, s.last, s}
  def handle_call(:dropped, _, s), do: {:reply, s.dropped, s}

  @impl true
  def handle_info(:write, s), do: {:noreply, written(%{s | timer: nil})}
  def handle_info(_, s), do: {:noreply, s}

  # A request is given its ref here, so the last is known before it's written.
  defp named(:request, row, s), do: {Map.put_new(row, :ref, Store.ref()), s}

  defp named(:engine, %{event: "reuse"} = row, s) do
    key = {row[:model], row[:port]}
    now = System.os_time(:second)

    if now - Map.get(s.reused, key, -@reuse) < @reuse,
      do: {nil, s},
      else: {row, %{s | reused: Map.put(s.reused, key, now)}}
  end

  defp named(_, row, s), do: {row, s}

  defp written(%{queue: []} = s), do: cancel(s)

  defp written(s) do
    dropped =
      s.queue
      |> Enum.reverse()
      |> Enum.group_by(&elem(&1, 0), fn {_, kind, row} -> {kind, row} end)
      |> Enum.sum_by(fn {path, items} -> write(path, items) end)

    cancel(%{s | queue: [], count: 0, dropped: s.dropped + dropped})
  end

  # How many couldn't be written.
  defp write(path, items) do
    settings = Stats.settings(Path.dirname(path))

    if settings.on, do: Store.write(path, items, settings.days)
    0
  rescue
    _ -> length(items)
  catch
    _, _ -> length(items)
  end

  defp cancel(s) do
    if s.timer, do: Process.cancel_timer(s.timer)
    %{s | timer: nil}
  end
end
