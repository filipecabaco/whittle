# Reading text: lines, columns, keys and values
```elixir
text
|> String.split("\n", trim: true)
|> Enum.map(&String.trim/1)
|> Map.new(fn line ->
  [key, value] = String.split(line, "=", parts: 2)
  {String.trim(key), String.trim(value)}
end)
```
