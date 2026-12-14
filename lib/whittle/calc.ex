defmodule Whittle.Calc do
  @moduledoc """
  Sums and unit conversions, worked out by the Mac's own programs: `bc` for
  sums, exactly, and `units` for conversions. Models are bad at arithmetic, so
  they never do it: the rules, or at most a tiny model, only say what the sum
  is, and the answer shows it, such as "84.50 * 1.15 / 3 = 32.39", so a
  misreading can be seen.

  bc is a programming language, with loops, variables and `read()`, so what
  it's given is never what was typed. A sum is read here into a tree, from a
  short list of things: numbers, `+ - * / ^`, brackets, `%` for a percentage,
  `sqrt`, `sin`, `cos`, `atan`, `ln`, `log`, `exp` and `pi`, and anything else
  turns it down, before bc runs. What bc is given is written from the tree,
  every step in brackets, with Whittle's own `scale`. Percentages are written
  as plain sums here too: "15% of 80" is 0.15 * 80, and "80 + 15%" is 80 * 1.15.

  Each is checked for size before it runs (`@most_digits`, worked out from the
  tree, so 2^99999999 never reaches bc), and bc and units run in a sandbox
  with no network, nothing to read in anyone's folders, nothing to write and
  nothing else to start, for at most 5 seconds and 20 KB of output. A unit
  conversion gives units only names from Whittle's own list, and a number;
  temperatures, which units gets wrong around zero, are sums for bc.

  As a part of Whittle a model can use, `"own": "calc"`, its commands are
  `calculate` and `convert`; see `Whittle.Capabilities`.
  """
  alias Whittle.{Host, Lab, Models, Reads}

  @bc "/usr/bin/bc"
  @units "/usr/bin/units"

  @most_text 300
  @most_number 40
  @most_nodes 120
  @most_depth 24
  @most_power 10_000
  @most_digits 10_000
  @most_output 20_000
  @wait 5_000
  # Digits after the point bc works to.
  @scale 20

  # Names for what bc -l can do, as they may be typed, and what bc calls them.
  @functions %{
    "sqrt" => "sqrt",
    "sin" => "s",
    "cos" => "c",
    "atan" => "a",
    "arctan" => "a",
    "ln" => "l",
    "log" => "log",
    "exp" => "e"
  }

  ## Reading a sum

  @doc """
  Reads a plain sum, such as `84.50 * 1.15 / 3` or `15% of 80`, into
  `{:ok, %{bc: text, shown: text, money: boolean}}`, or `{:error, why}`: what
  bc would be given, how it's shown, and whether it's about money (a number
  with two decimals). Only the things in the moduledoc are taken.
  """
  def expression(text) when is_binary(text) do
    with {:ok, text} <- plain(text),
         {:ok, tokens} <- tokens(text, []),
         {:ok, tree} <- parse(tokens),
         :ok <- sized(tree) do
      {:ok, %{tree: tree, bc: bc(tree), shown: shown(tree), money: money?(tokens)}}
    end
  end

  def expression(_), do: {:error, "That isn't a sum."}

  # Only these characters, and the signs for times, divide and minus, as typed.
  defp plain(text) do
    text = text |> String.replace(["×", "⋅", "·"], "*") |> String.replace("÷", "/") |> String.replace("−", "-") |> String.trim()

    cond do
      text == "" ->
        {:error, "There's no sum to work out."}

      byte_size(text) > @most_text ->
        {:error, "That sum is too long. Whittle works out up to #{@most_text} characters."}

      not (text =~ ~r/\A[0-9a-z .,+\-*\/^%()]+\z/i) ->
        {:error, "Whittle only works out numbers, + - * / ^ %, brackets and #{names()}."}

      true ->
        {:ok, String.downcase(text)}
    end
  end

  defp names, do: "sqrt, sin, cos, atan, ln, log, exp and pi"

  # The words, numbers and signs, in order. Thousands may have commas: 1,000.
  defp tokens("", acc), do: {:ok, Enum.reverse(acc)}
  defp tokens(<<c, rest::binary>>, acc) when c in ~c" ", do: tokens(rest, acc)

  defp tokens(<<c, rest::binary>>, acc) when c in ~c"+-*/^%()",
    do: tokens(rest, [<<c>> | acc])

  defp tokens(text, acc) do
    cond do
      m = Regex.run(~r/\A(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?|\.\d+)(?![\d.,])/, text) ->
        [said | _] = m
        number = String.replace(said, ",", "")
        digits = String.replace(number, ".", "")

        if String.length(digits) > @most_number,
          do: {:error, "That number is too long. Whittle takes up to #{@most_number} digits."},
          else: tokens(binary_part(text, byte_size(said), byte_size(text) - byte_size(said)), [{:num, number} | acc])

      m = Regex.run(~r/\A[a-z]+/, text) ->
        [word] = m
        rest = binary_part(text, byte_size(word), byte_size(text) - byte_size(word))

        cond do
          is_map_key(@functions, word) -> tokens(rest, [{:fun, word} | acc])
          word in ["pi", "of"] -> tokens(rest, [word | acc])
          true -> {:error, "Whittle doesn't know “#{String.slice(word, 0, 20)}” in a sum. It knows #{names()}."}
        end

      true ->
        {:error, "That isn't a sum Whittle can read."}
    end
  end

  # sum := term (("+" | "-") term)*, where "+ 15%" adds 15% of what's before it
  # term := unary (("*" | "/") unary)*
  # unary := "-" unary | "+" unary | power
  # power := postfix ("^" unary)?
  # postfix := primary ("%" ("of" unary)?)?
  # primary := number | pi | "(" sum ")" | function "(" sum ")"
  defp parse(tokens) do
    case sum(tokens, 0) do
      {:ok, tree, []} ->
        tree = value(tree)

        cond do
          not operation?(tree) -> {:error, "That's a number, not a sum."}
          count(tree) > @most_nodes -> {:error, "That sum is too long."}
          true -> {:ok, tree}
        end

      {:ok, _, [next | _]} ->
        {:error, "Whittle couldn't read the sum at “#{token_said(next)}”."}

      error ->
        error
    end
  end

  defp token_said({:num, n}), do: n
  defp token_said({:fun, f}), do: f
  defp token_said(t), do: t

  defp sum(_, depth) when depth > @most_depth, do: {:error, "That sum has too many brackets."}

  defp sum(tokens, depth) do
    with {:ok, left, rest} <- term(tokens, depth), do: more_sum(left, rest, depth)
  end

  defp more_sum(left, [op | rest], depth) when op in ["+", "-"] do
    with {:ok, right, rest} <- term(rest, depth) do
      case right do
        # Adding or taking off a percentage of what's before.
        {:pct, p} -> more_sum({:op, "*", value(left), change(op, p)}, rest, depth)
        _ -> more_sum({:op, op, value(left), right}, rest, depth)
      end
    end
  end

  defp more_sum(left, rest, _), do: {:ok, left, rest}

  defp term(tokens, depth) do
    with {:ok, left, rest} <- unary(tokens, depth), do: more_term(left, rest, depth)
  end

  defp more_term(left, [op | rest], depth) when op in ["*", "/"] do
    with {:ok, right, rest} <- unary(rest, depth), do: more_term({:op, op, value(left), value(right)}, rest, depth)
  end

  defp more_term(left, rest, _), do: {:ok, left, rest}

  defp unary(["-" | rest], depth) do
    with {:ok, x, rest} <- unary(rest, depth + 1), do: {:ok, {:neg, value(x)}, rest}
  end

  defp unary(["+" | rest], depth), do: unary(rest, depth + 1)
  defp unary(tokens, depth), do: power(tokens, depth)

  defp power(tokens, depth) do
    with {:ok, base, rest} <- postfix(tokens, depth) do
      case rest do
        ["^" | rest] ->
          with {:ok, exponent, rest} <- unary(rest, depth + 1),
               {:ok, n} <- whole(value(exponent)),
               do: {:ok, {:pow, value(base), n}, rest}

        _ ->
          {:ok, base, rest}
      end
    end
  end

  # bc only raises to a whole power, and it must be small enough to work out.
  defp whole({:num, n}), do: whole_number(n, 1)
  defp whole({:neg, {:num, n}}), do: whole_number(n, -1)
  defp whole(_), do: {:error, "Whittle only raises to a whole number, such as 2^10. For a root, use sqrt."}

  defp whole_number(n, sign) do
    cond do
      not (n =~ ~r/\A\d+\z/) -> {:error, "Whittle only raises to a whole number, such as 2^10. For a root, use sqrt."}
      String.length(n) > 6 or String.to_integer(n) > @most_power -> {:error, "That power is too big to work out."}
      true -> {:ok, sign * String.to_integer(n)}
    end
  end

  defp postfix(tokens, depth) do
    with {:ok, x, rest} <- primary(tokens, depth) do
      case rest do
        ["%", "of" | rest] ->
          with {:ok, of, rest} <- unary(rest, depth + 1), do: {:ok, {:op, "*", percent(x), value(of)}, rest}

        ["%" | rest] ->
          {:ok, {:pct, x}, rest}

        _ ->
          {:ok, x, rest}
      end
    end
  end

  defp primary([{:num, n} | rest], _), do: {:ok, {:num, n}, rest}
  defp primary(["pi" | rest], _), do: {:ok, :pi, rest}

  defp primary(["(" | rest], depth) do
    case sum(rest, depth + 1) do
      {:ok, x, [")" | rest]} -> {:ok, {:group, value(x)}, rest}
      {:ok, _, _} -> {:error, "A bracket isn't closed."}
      error -> error
    end
  end

  defp primary([{:fun, f}, "(" | rest], depth) do
    case sum(rest, depth + 1) do
      {:ok, x, [")" | rest]} -> {:ok, {:fun, @functions[f], value(x)}, rest}
      {:ok, _, _} -> {:error, "A bracket isn't closed."}
      error -> error
    end
  end

  defp primary([{:fun, f} | _], _), do: {:error, "Put what #{f} is of in brackets, such as #{f}(2)."}
  defp primary([], _), do: {:error, "The sum stops too soon."}
  defp primary([t | _], _), do: {:error, "Whittle couldn't read the sum at “#{token_said(t)}”."}

  # A percentage on its own is that many hundredths.
  defp value({:pct, p}), do: percent(p)
  defp value(x), do: x

  defp percent({:num, n}), do: {:num, decimal(n, -2)}
  defp percent(p), do: {:op, "/", value(p), {:num, "100"}}

  # 1.15 for + 15%, 0.8 for - 20%: worked out exactly, as it's only moving the point.
  defp change(op, {:num, n}) do
    {int, scale} = parsed(decimal(n, -2))
    one = Integer.pow(10, scale)
    factor = if op == "+", do: one + int, else: one - int
    if factor < 0, do: {:neg, {:num, tidy(render(-factor, scale))}}, else: {:num, tidy(render(factor, scale))}
  end

  defp change(op, p), do: {:group, {:op, "/", {:group, {:op, op, {:num, "100"}, value(p)}}, {:num, "100"}}}

  defp operation?({:num, _}), do: false
  defp operation?({:group, x}), do: operation?(x)
  defp operation?(_), do: true

  defp count({:op, _, a, b}), do: 1 + count(a) + count(b)
  defp count({:pow, a, _}), do: 1 + count(a)
  defp count({_, x}) when is_tuple(x), do: 1 + count(x)
  defp count(_), do: 1

  defp money?(tokens), do: Enum.any?(tokens, &cents?/1)
  defp cents?({:num, n}), do: n =~ ~r/\.\d\d\z/
  defp cents?(_), do: false

  ## How big it could be, before it runs

  # At most how many digits the whole part of a step could have.
  defp sized(tree) do
    if digits(tree) > @most_digits, do: {:error, "That would be too big a number to work out."}, else: :ok
  catch
    :too_big -> {:error, "That would be too big a number to work out."}
  end

  defp digits({:num, n}), do: n |> String.split(".") |> hd() |> String.length() |> max(1)
  defp digits(:pi), do: 1
  defp digits({:group, x}), do: digits(x)
  defp digits({:neg, x}), do: digits(x)
  defp digits({:op, op, a, b}) when op in ["+", "-"], do: max(digits(a), digits(b)) + 1
  defp digits({:op, "*", a, b}), do: digits(a) + digits(b)
  defp digits({:op, "/", a, _}), do: digits(a) + @scale
  defp digits({:pow, a, n}), do: limit(digits(a) * max(abs(n), 1))
  defp digits({:fun, "sqrt", x}), do: digits(x)
  defp digits({:fun, f, x}) when f in ["s", "c", "a"], do: limit(digits(x)) && 1
  defp digits({:fun, f, x}) when f in ["l", "log"], do: (digits(x) |> limit() |> Integer.to_string() |> String.length()) + 1

  # e(x) has about 0.43x digits, so x itself must be small.
  defp digits({:fun, "e", x}) do
    d = digits(x)
    if d > 4, do: throw(:too_big), else: limit(div(43 * Integer.pow(10, d), 100) + 1)
  end

  defp limit(d) when d > @most_digits, do: throw(:too_big)
  defp limit(d), do: d

  ## Writing it out

  # For bc: every step in brackets, so its own order of operations never matters.
  defp bc({:num, n}), do: n
  defp bc(:pi), do: "(4*a(1))"
  defp bc({:group, x}), do: bc(x)
  defp bc({:neg, x}), do: "(-#{bc(x)})"
  defp bc({:op, op, a, b}), do: "(#{bc(a)}#{op}#{bc(b)})"
  defp bc({:pow, a, n}) when n < 0, do: "(#{bc(a)}^(#{n}))"
  defp bc({:pow, a, n}), do: "(#{bc(a)}^#{n})"
  defp bc({:fun, "log", x}), do: "(l(#{bc(x)})/l(10))"
  defp bc({:fun, f, x}), do: "#{f}(#{bc(x)})"

  # For people: as few brackets as reading it needs, with what was typed kept.
  defp shown({:num, n}), do: n
  defp shown(:pi), do: "pi"
  # Brackets that were typed are kept only where they change the sum.
  defp shown({:group, x}), do: shown(x)
  defp shown({:neg, x}), do: "-" <> wrap(x, 3)
  defp shown({:op, op, a, b}), do: "#{wrap(a, rank(op))} #{op} #{wrap(b, rank(op) + if(op in ["-", "/"], do: 1, else: 0))}"
  defp shown({:pow, a, n}), do: "#{wrap(a, 5)}^#{n}"
  defp shown({:fun, f, x}), do: "#{shown_name(f)}(#{shown(x)})"

  defp shown_name(f), do: Enum.find_value(@functions, f, fn {name, bc} -> if bc == f and name != "arctan", do: name end)

  defp wrap(x, at), do: if(rank(x) < at, do: "(#{shown(x)})", else: shown(x))

  defp rank(op) when op in ["+", "-"], do: 1
  defp rank(op) when op in ["*", "/"], do: 2
  defp rank({:group, x}), do: rank(x)
  defp rank({:op, op, _, _}), do: rank(op)
  defp rank({:neg, _}), do: 3
  defp rank({:pow, _, _}), do: 4
  defp rank(_), do: 5

  ## Working it out

  @doc """
  Works out a plain sum (see `expression/1`) with bc: `{:ok, result}` or
  `{:error, why}`. A result is `%{shown, exact, value}`: the sum as it's shown,
  what bc gave, to #{@scale} places with trailing zeros taken off, and that
  rounded to read (to 2 places for money, otherwise 10).
  """
  def evaluate(text, opts \\ []) do
    with {:ok, e} <- expression(text), do: work_out(e, opts)
  end

  defp work_out(e, opts) do
    with {:ok, exact} <- (opts[:bc] || (&bc_run/1)).(e.bc) do
      places = if e.money or opts[:money], do: 2, else: opts[:places] || 10
      {:ok, %{shown: e.shown, exact: exact, value: rounded(exact, places, e.money or opts[:money] == true)}}
    end
  end

  @doc "Runs bc on what `expression/1` wrote, in the sandbox: `{:ok, number}` or `{:error, why}`."
  def bc_run(program) do
    # Nothing but what Whittle wrote reaches it, and that's checked once more here.
    if program =~ ~r/\A(?:sqrt\(|[scale]\(|[0-9.+\-*\/^()])+\z/ do
      case sandboxed(@bc, ["-q", "-l", "-e", "scale=#{@scale}", "-e", program]) do
        {:ok, out} -> number(out)
        error -> error
      end
    else
      {:error, "That isn't a sum Whittle can work out."}
    end
  end

  # What bc says: a number, maybe over several lines, or why it couldn't.
  defp number(out) do
    text = out |> String.replace("\\\n", "") |> String.trim()

    cond do
      text =~ ~r/\A-?\d*\.?\d+\z/ -> {:ok, tidy(text)}
      text =~ ~r/divide by 0/i -> {:error, "That divides by zero."}
      text =~ ~r/negative/i -> {:error, "That takes the root of a negative number."}
      true -> {:error, "bc couldn't work that out."}
    end
  end

  # -.50 as -0.5, and 3.000 as 3.
  defp tidy(text) do
    {sign, text} = if String.starts_with?(text, "-"), do: {"-", String.slice(text, 1..-1//1)}, else: {"", text}
    text = if String.starts_with?(text, "."), do: "0" <> text, else: text
    text = if String.contains?(text, "."), do: text |> String.trim_trailing("0") |> String.trim_trailing("."), else: text
    text = String.replace(text, ~r/\A0+(?=\d)/, "")
    if text == "0", do: "0", else: sign <> text
  end

  @doc "A number as text rounded to `places`, half away from zero, keeping `places` for money, else trimming zeros."
  def rounded(text, places, keep \\ false) do
    {int, scale} = parsed(text)

    {int, scale} =
      if scale > places do
        cut = Integer.pow(10, scale - places)
        q = div(abs(int), cut)
        q = if rem(abs(int), cut) * 2 >= cut, do: q + 1, else: q
        {if(int < 0, do: -q, else: q), places}
      else
        {int, scale}
      end

    out = render(int, scale)

    out =
      cond do
        keep -> render(int * Integer.pow(10, places - scale), places)
        true -> tidy(out)
      end

    # Something too small to see at that many places is shown as it is.
    if tidy(out) == "0" and tidy(text) != "0", do: tidy(text), else: out
  end

  # "84.50" as {8450, 2}.
  defp parsed(text) do
    {sign, text} = if String.starts_with?(text, "-"), do: {-1, String.slice(text, 1..-1//1)}, else: {1, text}

    case String.split(text, ".") do
      [int] -> {sign * String.to_integer(int), 0}
      [int, frac] -> {sign * String.to_integer(if(int == "", do: "0", else: int) <> frac), String.length(frac)}
    end
  end

  defp render(int, 0), do: Integer.to_string(int)

  defp render(int, scale) do
    digits = int |> abs() |> Integer.to_string() |> String.pad_leading(scale + 1, "0")
    {whole, frac} = String.split_at(digits, -scale)
    if(int < 0, do: "-", else: "") <> whole <> "." <> frac
  end

  # The point moved: decimal("15", -2) is "0.15".
  defp decimal(n, by) do
    {int, scale} = parsed(n)
    if scale - by >= 0, do: tidy(render(int, scale - by)), else: Integer.to_string(int * Integer.pow(10, by - scale))
  end

  ## Units

  # What people call a unit, and units' own name for it.
  @unit_names [
    {"mm", "mm", ~w(mm millimetre millimetres millimeter millimeters)},
    {"cm", "cm", ~w(cm centimetre centimetres centimeter centimeters)},
    {"m", "m", ~w(m metre metres meter meters)},
    {"km", "km", ~w(km kms kilometre kilometres kilometer kilometers)},
    {"inches", "inch", ~w(in inch inches)},
    {"feet", "ft", ~w(ft foot feet)},
    {"yards", "yard", ~w(yd yds yard yards)},
    {"miles", "mile", ~w(mi mile miles)},
    {"nautical miles", "nmile", ["nautical mile", "nautical miles", "nmi"]},
    {"mg", "milligram", ~w(mg milligram milligrams)},
    {"g", "gram", ~w(g gram grams gramme grammes)},
    {"kg", "kg", ~w(kg kgs kilo kilos kilogram kilograms)},
    {"lb", "lb", ~w(lb lbs pound pounds)},
    {"oz", "oz", ~w(oz ounce ounces)},
    {"stone", "stone", ~w(st stone stones)},
    {"tons", "ton", ~w(ton tons)},
    {"tonnes", "tonne", ["tonne", "tonnes", "metric ton", "metric tons"]},
    {"ml", "ml", ~w(ml millilitre millilitres milliliter milliliters)},
    {"litres", "liter", ~w(l litre litres liter liters)},
    {"gallons", "gallon", ~w(gal gallon gallons)},
    {"imperial gallons", "brgallon", ["imperial gallon", "imperial gallons", "uk gallon", "uk gallons"]},
    {"cups", "cup", ~w(cup cups)},
    {"pints", "pint", ~w(pint pints)},
    {"quarts", "quart", ~w(quart quarts)},
    {"tbsp", "tablespoon", ~w(tbsp tablespoon tablespoons)},
    {"tsp", "teaspoon", ~w(tsp teaspoon teaspoons)},
    {"fl oz", "floz", ["fl oz", "floz", "fluid ounce", "fluid ounces"]},
    {"acres", "acre", ~w(acre acres)},
    {"hectares", "hectare", ~w(ha hectare hectares)},
    {"sq ft", "ft^2", ["sq ft", "sqft", "square foot", "square feet"]},
    {"m²", "m^2", ["sq m", "m2", "square metre", "square metres", "square meter", "square meters"]},
    {"km²", "km^2", ["sq km", "km2", "square kilometre", "square kilometres", "square kilometer", "square kilometers"]},
    {"sq mi", "mile^2", ["sq mi", "square mile", "square miles"]},
    {"mph", "mile/hr", ["mph", "miles per hour", "miles an hour"]},
    {"km/h", "km/hr", ["kph", "kmh", "km/h", "kmph", "kilometres per hour", "kilometers per hour", "km per hour"]},
    {"m/s", "m/s", ["m/s", "metres per second", "meters per second"]},
    {"knots", "knot", ~w(knot knots kt kts)},
    {"seconds", "sec", ~w(s sec secs second seconds)},
    {"minutes", "min", ~w(min mins minute minutes)},
    {"hours", "hr", ~w(h hr hrs hour hours)},
    {"days", "day", ~w(day days)},
    {"weeks", "week", ~w(week weeks)},
    {"years", "year", ~w(yr yrs year years)},
    {"bits", "bit", ~w(bit bits)},
    {"bytes", "byte", ~w(byte bytes)},
    {"KB", "kilobyte", ~w(kb kilobyte kilobytes)},
    {"MB", "megabyte", ~w(mb megabyte megabytes)},
    {"GB", "gigabyte", ~w(gb gigabyte gigabytes)},
    {"TB", "terabyte", ~w(tb terabyte terabytes)},
    {"J", "J", ~w(j joule joules)},
    {"kJ", "kJ", ~w(kj kilojoule kilojoules)},
    {"cal", "cal", ~w(cal calorie calories)},
    {"kcal", "kcal", ~w(kcal kilocalorie kilocalories)},
    {"kWh", "kW hr", ["kwh", "kilowatt hour", "kilowatt hours"]},
    {"W", "W", ~w(w watt watts)},
    {"kW", "kW", ~w(kw kilowatt kilowatts)},
    {"psi", "psi", ~w(psi)},
    {"bar", "bar", ~w(bar bars)},
    {"atm", "atm", ~w(atm atmosphere atmospheres)},
    {"Pa", "Pa", ~w(pa pascal pascals)},
    {"°C", :c, ["c", "°c", "celsius", "centigrade", "degc", "deg c", "degrees c", "degree c", "degrees celsius"]},
    {"°F", :f, ["f", "°f", "fahrenheit", "degf", "deg f", "degrees f", "degree f", "degrees fahrenheit"]},
    {"K", :k, ["k", "kelvin", "kelvins", "degrees kelvin"]}
  ]
  @units_by Map.new(for({shown, name, said} <- @unit_names, word <- said, do: {word, {shown, name}}))
  @unit_words @units_by |> Map.keys() |> Enum.sort_by(&(-String.length(&1))) |> Enum.map_join("|", &Regex.escape/1)

  @doc "The units Whittle converts between, as `%{word => {shown, units' name}}`. Temperatures are `:c`, `:f` and `:k`."
  def units, do: @units_by

  @doc """
  Converts `amount` (a number as text) from one unit to another, each as
  people say it, such as "miles" and "km": `{:ok, %{shown, exact, value}}` or
  `{:error, why}`. Temperatures are worked out by bc, and the rest by units.
  """
  def convert(amount, from, to, opts \\ []) do
    with {:ok, n} <- amount(amount),
         {:ok, {from_shown, from}} <- unit(from),
         {:ok, {to_shown, to}} <- unit(to) do
      cond do
        temperature?(from) != temperature?(to) ->
          {:error, "Whittle can't convert #{from_shown} to #{to_shown}."}

        temperature?(from) ->
          temperature(n, from, to, from_shown, to_shown, opts)

        true ->
          linear(n, from, to, from_shown, to_shown, opts)
      end
    end
  end

  defp amount(n) when is_number(n), do: amount(to_string(n))

  defp amount(n) when is_binary(n) do
    n = String.replace(n, ",", "")

    if n =~ ~r/\A-?(\d{1,15}(\.\d{1,10})?|\.\d{1,10})\z/,
      do: {:ok, tidy(n)},
      else: {:error, "Say a number to convert, such as 5 miles to km."}
  end

  defp amount(_), do: {:error, "Say a number to convert, such as 5 miles to km."}

  defp unit(word) when is_binary(word) do
    case @units_by[word |> String.downcase() |> String.trim() |> String.split() |> Enum.join(" ")] do
      nil -> {:error, "Whittle doesn't know the unit “#{String.slice(word, 0, 30)}”."}
      found -> {:ok, found}
    end
  end

  defp unit(_), do: {:error, "Say which units, such as miles to km."}

  defp temperature?(u), do: u in [:c, :f, :k]

  @temperatures %{
    {:f, :c} => "(N - 32) * 5 / 9",
    {:c, :f} => "N * 9 / 5 + 32",
    {:c, :k} => "N + 273.15",
    {:k, :c} => "N - 273.15",
    {:f, :k} => "(N - 32) * 5 / 9 + 273.15",
    {:k, :f} => "(N - 273.15) * 9 / 5 + 32"
  }

  defp temperature(n, same, same, shown, _, _), do: {:ok, %{shown: "#{n} #{shown}", exact: n, value: n, unit: shown}}

  defp temperature(n, from, to, from_shown, to_shown, opts) do
    sum = String.replace(@temperatures[{from, to}], "N", if(String.starts_with?(n, "-"), do: "(#{n})", else: n))

    with {:ok, r} <- evaluate(sum, Keyword.put(opts, :places, 2)),
         do: {:ok, %{r | shown: "#{n} #{from_shown}"} |> Map.merge(%{unit: to_shown, how: r.shown})}
  end

  # units can't take a minus, or a zero, so it's given the size, and the sign put back.
  defp linear(n, from, to, from_shown, to_shown, opts) do
    {sign, size} = if String.starts_with?(n, "-"), do: {"-", String.slice(n, 1..-1//1)}, else: {"", n}
    run = opts[:units] || (&units_run/2)

    said =
      if tidy(size) == "0",
        do: {:ok, "0"},
        else: run.("#{size} #{from}", to)

    with {:ok, out} <- said do
      exact = if out == "0", do: "0", else: tidy(sign <> out)
      {:ok, %{shown: "#{n} #{from_shown}", exact: exact, value: rounded(exact, 6), unit: to_shown}}
    end
  end

  @doc "Runs units on Whittle's own names, in the sandbox: `{:ok, number}` or `{:error, why}`."
  def units_run(from, to) do
    case sandboxed(@units, ["-t", from, to]) do
      {:ok, out} ->
        said = String.trim(out)

        if said =~ ~r/\A-?\d*\.?\d+(e[+-]?\d+)?\z/i,
          do: {:ok, plain_number(said)},
          else: {:error, "units couldn't convert that."}

      error ->
        error
    end
  end

  # 1e-05 as 0.00001.
  defp plain_number(said) do
    case String.split(String.downcase(said), "e") do
      [n] -> tidy(n)
      [n, e] -> tidy(decimal(n, String.to_integer(e)))
    end
  end

  ## The sandbox

  # No network, nothing of anyone's to read, nothing to write, nothing else to start,
  # and only so long and so much output. Its environment is only what's here, so
  # nothing such as BC_ENV_ARGS can bring it a file to run.
  # It starts in an empty folder of its own, which packed Whittle can reach:
  # /var/empty is outside what its sandbox lets it see.
  defp sandboxed(program, args) do
    work = Models.private_dir!("/private/tmp/whittle/calc-#{Base.encode16(:crypto.strong_rand_bytes(8))}")

    try do
      env = ["PATH=/usr/bin:/bin", "HOME=#{work}", "TMPDIR=#{work}", "LANG=C", "BC_LINE_LENGTH=0"]
      profile = Lab.profile(cd: work, run: [program])

      port =
        Host.open("/usr/bin/env", ["-i"] ++ env ++ ["/usr/bin/sandbox-exec", "-p", profile, program | args],
          port: [:stderr_to_stdout, cd: work]
        )

      timer = Process.send_after(self(), {port, :slow}, @wait)

      try do
        collect(port, [], 0)
      after
        Process.cancel_timer(timer)
        Host.close(port)
        flush(port)
      end
    after
      File.rm_rf(work)
    end
  rescue
    _ -> {:error, "#{Path.basename(program)} couldn't be started."}
  end

  defp collect(port, out, size) do
    receive do
      {^port, {:data, data}} when size + byte_size(data) <= @most_output -> collect(port, [out, data], size + byte_size(data))
      {^port, {:data, _}} -> {:error, "The answer is too long to show."}
      {^port, {:exit_status, 0}} -> {:ok, IO.iodata_to_binary(out)}
      {^port, {:exit_status, _}} -> {:ok, IO.iodata_to_binary(out)}
      {^port, :slow} -> {:error, "That took too long to work out."}
    end
  end

  defp flush(port) do
    receive do
      {^port, _} -> flush(port)
    after
      0 -> :ok
    end
  end

  ## Reading a request, by rules

  # What comes before a sum, and after it, that isn't part of it.
  @lead ~r/\A\s*(?:hey\s+)?(?:please\s+)?(?:(?:can|could|would) you\s+)?(?:please\s+)?(?:tell me\s+|give me\s+)?(?:what(?:'s|’s|s| is| are)\s+|whats\s+|calculate\s+|compute\s+|work out\s+|figure out\s+|how much is\s+|how much are\s+|evaluate\s+|solve\s+|convert\s+|maths?\s*:?\s+|calc\s+)*(?:the answer to\s+|the result of\s+)?/iu
  @tail ~r/(?:\s*(?:=|equals?|is what|please|pls|for me)\s*)*[\s?.!]*\z/iu

  @doc """
  What the words of a request plainly ask, with no model: `{:sum, text}` for
  a sum `expression/1` reads, or `{:convert, amount, from, to}`, or nil.
  """
  def read(request) when is_binary(request) do
    text = request |> String.trim() |> String.replace(@lead, "") |> String.replace(@tail, "")

    cond do
      byte_size(request) > @most_text -> nil
      found = conversion(text) -> found
      sum = summed(text) -> {:sum, sum}
      true -> nil
    end
  end

  def read(_), do: nil

  @doc "Whether the words alone say a sum or a conversion, as `read/1` reads them."
  def sum?(request), do: read(request) != nil

  defp conversion(text) do
    n = "(-?(?:\\d{1,3}(?:,\\d{3})+|\\d+)(?:\\.\\d+)?|-?\\.\\d+)"
    u = "(#{@unit_words})"
    to = "\\s+(?:to|in|into|as|in to)\\s+"

    patterns = [
      {Regex.compile!("\\A#{n}\\s*#{u}#{to}#{u}\\z", "iu"), [:amount, :from, :to]},
      {Regex.compile!("\\Ahow many\\s+#{u}\\s+(?:is|are|in|make|makes|per|for)\\s+#{n}\\s*#{u}\\z", "iu"), [:to, :amount, :from]}
    ]

    Enum.find_value(patterns, fn {p, order} ->
      with [_ | parts] <- Regex.run(p, text) do
        got = Map.new(Enum.zip(order, parts))
        {:convert, got.amount, String.downcase(got.from), String.downcase(got.to)}
      end
    end)
    |> case do
      {:convert, amount, from, to} = found ->
        # 3pm isn't three picometres, and "5 in in cm" isn't either.
        if is_map_key(@units_by, from) and is_map_key(@units_by, to) and String.replace(amount, ",", "") =~ ~r/\d/, do: found

      nil ->
        nil
    end
  end

  # Words for the signs, then the sum itself, if it's one.
  defp summed(text) do
    text =
      text
      |> String.downcase()
      |> String.replace(~r/[$€£¥]|\s*\b(?:dollars?|euros?|bucks|usd|eur|gbp)\b/u, "")
      |> String.replace(~r/\s*\bper\s*cent\b|\s*\bpercent\b|\s*\bpct\b/u, "%")
      |> String.replace(~r/\b(\d+(?:\.\d+)?)\s*%\s*off\s+(?:of\s+)?(\d+(?:\.\d+)?)\b/u, "\\2 - \\1%")
      |> String.replace(~r/\bsquare root of\s+(\d+(?:\.\d+)?)/u, "sqrt(\\1)")
      |> String.replace(~r/\b(\d+(?:\.\d+)?)\s+squared\b/u, "\\1^2")
      |> String.replace(~r/\b(\d+(?:\.\d+)?)\s+cubed\b/u, "\\1^3")
      |> String.replace(~r/\bto the power of\b|\bto the\b(?=\s*\d)|\braised to\b/u, "^")
      |> String.replace(~r/\bmultiplied by\b|\btimes\b/u, "*")
      |> String.replace(~r/\bdivided by\b|\bover\b/u, "/")
      |> String.replace(~r/\bplus\b|\band\b(?=\s*\d)/u, "+")
      |> String.replace(~r/\bminus\b|\btake away\b/u, "-")
      |> String.replace(~r/(?<=\d)\s*x\s*(?=[\d(.])/u, "*")
      |> String.trim()

    # It must say numbers and something to do with them.
    if text =~ ~r/\d/ and match?({:ok, _}, expression(text)), do: text
  end

  ## As a part of Whittle a model uses: see Whittle.Capabilities

  @doc "The job that's plainly meant, or nil."
  def hint(request) do
    case read(request) do
      {:convert, _, _, _} ->
        "convert"

      {:sum, _} ->
        "calculate"

      nil ->
        if request =~ ~r/\d|\b(half|twice|double|triple|dozen|one|two|three|four|five|six|seven|eight|nine|ten)\b/i,
          do: "calculate"
    end
  end

  @doc """
  What will be done, as `{:ok, data}`, or `{:unsure, why}` when the words
  don't plainly say a sum, which a model may read: see `planned/4`.
  """
  def plan(_command, request, _target, _run) do
    case read(request) do
      {:sum, text} -> planned_sum(text, request)
      {:convert, amount, from, to} -> {:ok, %{convert: {amount, from, to}}}
      nil -> {:unsure, "Say the sum, such as 84.50 * 1.15 / 3, or 15% of 80, or 5 miles to km."}
    end
  end

  defp planned_sum(text, request) do
    case expression(text) do
      {:ok, e} -> {:ok, %{sum: %{e | money: e.money or about_money?(request)}}}
      {:error, why} -> {:error, why}
    end
  end

  @doc "Whether a request is about money, so its answer is shown to the cent."
  def about_money?(request) when is_binary(request),
    do:
      request =~
        ~r/[$€£¥]|\b(bill|bills|tip|tips|price|prices|cost|costs|pay|paid|owe|owes|dollars?|euros?|bucks|cents?|salary|rent|budget|discount|vat|tax)\b/iu

  def about_money?(_), do: false

  @doc "What the model's given to read: the request as it is."
  def reading(request), do: request

  @doc """
  The plan for what a model read a request as, checked as strictly as the
  words are: `{"sum": "..."}`, a sum `expression/1` reads, or `{"convert":
  NUMBER, "from": UNIT, "to": UNIT}`. Every number in it must be in the
  request, as typed or as a word such as three (see `grounded?/2`), so a model
  can't bring one of its own, and a unit must be one the request names.
  Anything else is turned down with `{:error, why}`.
  """
  def planned(_command, said, request, _run) do
    case said do
      %{"sum" => text} = said when is_binary(text) and map_size(said) == 1 ->
        with {:ok, _} <- expression(text),
             true <- grounded?(text, request) || {:error, "The sum has a number the request doesn't say."} do
          planned_sum(text, request)
        end

      %{"convert" => n, "from" => from, "to" => to} = said when map_size(said) == 3 ->
        with {:ok, amount} <- amount(n),
             {:ok, _} <- unit(from),
             {:ok, _} <- unit(to),
             true <- grounded?(amount, request) || {:error, "That number isn't in the request."},
             true <- (named?(from, request) and named?(to, request)) || {:error, "Those units aren't the request's."} do
          {:ok, %{convert: {amount, from, to}}}
        end

      _ ->
        {:error, "Whittle couldn't tell what to work out."}
    end
  end

  # Numbers said in words, and what they mean in a sum.
  @spelt %{
    "zero" => ["0"],
    "one" => ["1"],
    "two" => ["2"],
    "three" => ["3"],
    "four" => ["4"],
    "five" => ["5"],
    "six" => ["6"],
    "seven" => ["7"],
    "eight" => ["8"],
    "nine" => ["9"],
    "ten" => ["10"],
    "eleven" => ["11"],
    "twelve" => ["12"],
    "fifteen" => ["15"],
    "twenty" => ["20"],
    "thirty" => ["30"],
    "forty" => ["40"],
    "fifty" => ["50"],
    "hundred" => ["100"],
    "thousand" => ["1000"],
    "million" => ["1000000"],
    "half" => ["2", "0.5"],
    "halve" => ["2"],
    "twice" => ["2"],
    "double" => ["2"],
    "triple" => ["3"],
    "third" => ["3"],
    "quarter" => ["4", "0.25"],
    "dozen" => ["12"],
    "couple" => ["2"],
    "pair" => ["2"],
    "percent" => ["100"],
    "squared" => ["2"],
    "cubed" => ["3"]
  }

  @doc """
  Whether every number in `text` is one the request says: as digits, such as
  84.50 for 84.5, or in words, such as three or half. And, as
  `Whittle.Reads.grounded?/2` has it, every other word too, but the names of
  functions the request asks for. So a sum a model read can't bring numbers
  of its own.
  """
  def grounded?(text, request) do
    said = numbers(request)
    numbers = Regex.scan(~r/\d+(?:\.\d+)?|\.\d+/, String.replace(text, ~r/(?<=\d),(?=\d{3})/, "")) |> List.flatten()
    words = text |> String.replace(~r/\d+(?:\.\d+)?|\.\d+/, " ") |> asked_functions(request)

    Enum.all?(numbers, &(tidy(&1) in said)) and Reads.grounded?(words, request)
  end

  # What's left of a sum once its numbers are out, but the functions the request asks for.
  defp asked_functions(text, request) do
    asked =
      for {word, ask} <- [
            {"sqrt", ~r/\b(root|sqrt)\b|√/iu},
            {"sin", ~r/\bsin(e)?\b/i},
            {"cos", ~r/\bcos(ine)?\b/i},
            {"pi", ~r/\bpi\b|π/iu},
            {"of", ~r/%|percent|\bof\b/i}
          ],
          request =~ ask,
          do: word

    Regex.replace(~r/[a-z]+/i, text, fn word -> if String.downcase(word) in asked, do: " ", else: word end)
  end

  defp numbers(request) do
    text = String.downcase(request)

    digits =
      Regex.scan(~r/\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?|\.\d+/, text)
      |> List.flatten()
      |> Enum.map(&tidy(String.replace(&1, ",", "")))

    spelt = for w <- Regex.scan(~r/[a-z]+/, text) |> List.flatten(), n <- @spelt[w] || [], do: n
    # A percentage is out of 100.
    hundred = if String.contains?(text, "%"), do: ["100"], else: []
    MapSet.new(digits ++ spelt ++ hundred)
  end

  # A unit the request names, by any of its names.
  defp named?(word, request) do
    {_, name} = @units_by[word |> String.downcase() |> String.trim() |> String.split() |> Enum.join(" ")]
    said = request |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}°\/ ]+/u, " ")

    Enum.any?(@unit_names, fn {_, n, words} ->
      n == name and Enum.any?(words, &(said =~ Regex.compile!("(?<![\\p{L}])#{Regex.escape(&1)}(?![\\p{L}])", "u")))
    end)
  end

  @doc "Works out what was planned: the sum or conversion, and the answer, with how it was worked out."
  def go(_command, %{sum: e}, _run) do
    with {:ok, r} <- work_out(e, []), do: {:ok, said(r)}
  end

  def go(_command, %{convert: {amount, from, to}}, _run) do
    with {:ok, r} <- convert(amount, from, to), do: {:ok, said(r)}
  end

  @doc "A result for another model: the sum, its exact answer, and that rounded to read, if it's different."
  def calculated(r) do
    if tidy(r.value) == r.exact,
      do: "#{r.shown} = #{r.exact} (exact, worked out by bc)",
      else: "#{r.shown} = #{r.exact} (worked out by bc to #{@scale} places; rounded, #{r.value})"
  end

  @doc "A result as it's shown: the sum and its answer, and what it was before it was rounded."
  def said(%{unit: unit, how: how} = r), do: "#{r.shown} = #{r.value} #{unit}, worked out as #{how}" <> before(r)
  def said(%{unit: unit} = r), do: "#{r.shown} = #{r.value} #{unit}" <> before(r)
  def said(r), do: "#{r.shown} = #{r.value}" <> before(r)

  defp before(%{exact: exact, value: value}) do
    if tidy(value) == exact, do: "", else: " (rounded from #{exact})"
  end
end
