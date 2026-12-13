# A GenServer that remembers time, for expiry, age or a rate limit
Keep the time in milliseconds with each thing, and compare when asked.
```elixir
def handle_call({:seen, key}, _from, state) do
  now = System.monotonic_time(:millisecond)
  {:reply, :ok, Map.put(state, key, now)}
end

def handle_call({:fresh?, key, ms}, _from, state) do
  now = System.monotonic_time(:millisecond)

  case Map.fetch(state, key) do
    {:ok, at} when now - at < ms -> {:reply, true, state}
    _ -> {:reply, false, state}
  end
end
```
