# A struct with functions that change it and return ok or error
A struct is a map. Changing it makes a new one, which must be returned.
```elixir
defmodule Cart do
  defstruct items: %{}

  def new(), do: %Cart{}

  def rename(%Cart{} = cart, from, to) do
    case Map.pop(cart.items, from) do
      {nil, _} -> {:error, :missing}
      {value, rest} -> {:ok, %Cart{cart | items: Map.put(rest, to, value)}}
    end
  end
end
```
