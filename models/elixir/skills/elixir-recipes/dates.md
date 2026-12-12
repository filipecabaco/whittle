# Dates and days
```elixir
Date.add(date, 1)
Date.diff(later, earlier)
Date.day_of_week(date)
Date.compare(a, b) == :lt
{date.year, date.month, date.day}
```
Monday is 1 and Sunday is 7. Never compare dates with < or >. Tuples such as `{date.month, date.day}` can be.
