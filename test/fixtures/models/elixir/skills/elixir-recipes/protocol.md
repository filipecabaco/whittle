# A protocol, with structs that implement it
```elixir
defprotocol Size do
  def size(thing)
end

defmodule Box do
  defstruct [:width]
end

defimpl Size, for: Box do
  def size(box), do: box.width
end
```
