# A GenServer: a process that keeps state, with start_link and a pid
Functions people call are above, and callbacks below. `call` gets an answer, and needs `handle_call` with three arguments.
```elixir
defmodule Box do
  use GenServer

  def start_link(), do: GenServer.start_link(__MODULE__, nil)
  def put(pid, value), do: GenServer.call(pid, {:put, value})
  def get(pid), do: GenServer.call(pid, :get)

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call({:put, value}, _from, _state), do: {:reply, :ok, value}
  def handle_call(:get, _from, state), do: {:reply, state, state}
end
```
