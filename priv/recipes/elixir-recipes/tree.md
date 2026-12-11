# A tree or other nested data, by recursion
One clause for the end, and one for the rest. A map for each node.
```elixir
def add(nil, n), do: %{value: n, left: nil, right: nil}
def add(node, n) when n < node.value, do: %{node | left: add(node.left, n)}
def add(node, n), do: %{node | right: add(node.right, n)}

def all(nil), do: []
def all(node), do: all(node.left) ++ [node.value] ++ all(node.right)
```
