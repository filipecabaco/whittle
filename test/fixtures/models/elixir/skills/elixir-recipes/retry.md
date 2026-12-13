# Trying again until it works, at most so many times
Loops are functions that call themselves. Match the last try first.
```elixir
def again(fun, 1), do: fun.()

def again(fun, left) when left > 1 do
  case fun.() do
    {:ok, value} -> {:ok, value}
    _ -> again(fun, left - 1)
  end
end
```
