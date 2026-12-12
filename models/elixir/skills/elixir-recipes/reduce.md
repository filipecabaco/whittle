# Going through a list or string and keeping something as you go
`Enum.reduce` takes what to start with, and a function of the item and what's kept. A string must be split first.
```elixir
text
|> String.graphemes()
|> Enum.reduce([], fn char, kept -> [char | kept] end)
|> Enum.reverse()
```
To compare with the one before, match it at the front of what's kept:
```elixir
Enum.reduce(list, [], fn
  item, [{item, n} | rest] -> [{item, n + 1} | rest]
  item, kept -> [{item, 1} | kept]
end)
|> Enum.reverse()
```
