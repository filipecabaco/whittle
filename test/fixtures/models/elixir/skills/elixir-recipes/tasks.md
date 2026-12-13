# Doing things at the same time, with tasks
```elixir
list
|> Enum.map(fn item -> Task.async(fn -> work(item) end) end)
|> Task.await_many(60_000)
```
To take only the first to finish, have each send a message:
```elixir
me = self()
ref = make_ref()
for fun <- funs, do: spawn(fn -> send(me, {ref, fun.()}) end)

receive do
  {^ref, value} -> value
end
```
