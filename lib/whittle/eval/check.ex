defmodule Whittle.Eval.Check do
  @moduledoc """
  Whether a large model's reply is what an eval case expects, by rule, never by
  asking a model. A reply is `%{text: what_it_said, calls: [%{name:, arguments:}]}`,
  each call's arguments decoded, or `{:invalid, raw}` when they aren't JSON.

  What a case expects, each key checked, all of them to pass:

    * `call`: one call, `%{"name", "args"}`, its arguments matching `args`
    * `calls`: these calls, in any order, and no others
    * `expand`: a call to expand with this ref
    * `no_call`: no call at all
    * `question`: it asks something back: a question mark
    * `answer`: what it said matches each of these
    * `json`: what it said is JSON of this shape: `required` keys, their
      `types`, `values` to match and `count` for a list's length

  A value matches as `fits?/2` says.
  """

  # Each rule, in the order they're checked, and what it wants, as a suite's
  # writer is told (`Whittle.Eval.Make`), so what it's told can't drift from this.
  @rules [
    {"call", ~s(one call, {"name": TOOL, "args": {...}}: its arguments must match args; keys not in args aren't checked)},
    {"calls", ~s(these calls, a list of {"name", "args"}, made at once, in any order, and no others)},
    {"expand", "a call to expand with this ref, for Whittle's own refs suite"},
    {"no_call", "true: no call at all"},
    {"no_expand", "true: no call to expand, for Whittle's own refs suite"},
    {"question", "true: it asks something back, as when what it needs to know wasn't said"},
    {"answer", "a list of values its words must each match, as text"},
    {"json",
     ~s(what it says is a JSON object, nothing else: "required" keys, their "types" \(string, integer, number, boolean, array, object\), "values" to match and "count", the length a list must have)}
  ]
  @order Enum.map(@rules, &elem(&1, 0))

  # How a value can match, other than being equal: see `fits?/2`.
  @matchers [
    {"any_of", "a list: any of these matches"},
    {"all_of", "a list: all of these match"},
    {"contains", "text that has this in it, in any case"},
    {"pattern", "text a regular expression is found in, in any case"},
    {"set", "a list with these items, in any order, and no others"}
  ]

  @doc "The rules a case can expect, as `{name, what it wants}`, in the order they're checked."
  def rules, do: @rules

  @doc "The ways a value can match, other than being equal, as `{name, what it wants}`."
  def matchers, do: @matchers

  @doc "The types `json` can ask for."
  def types, do: ~w(string integer number boolean array object)

  @doc "`:ok`, or `{:fail, what_went_wrong}`."
  def check(expect, reply) do
    # What it did first, then what it said, so a wrong call is what's reported.
    order = fn {key, _} -> Enum.find_index(@order, &(&1 == key)) || length(@order) end

    Enum.reduce_while(Enum.sort_by(expect, order), :ok, fn {key, want}, :ok ->
      case rule(key, want, reply) do
        :ok -> {:cont, :ok}
        {:fail, _} = fail -> {:halt, fail}
      end
    end)
  end

  defp rule("call", want, %{calls: [call]}), do: called(want, call)
  defp rule("call", %{"name" => name}, %{calls: []} = r), do: {:fail, "didn't call #{name}; said: #{said(r)}"}
  defp rule("call", _, %{calls: calls}), do: {:fail, "made #{length(calls)} calls, not one: #{calls(calls)}"}

  defp rule("calls", wants, %{calls: calls}) when length(wants) != length(calls),
    do: {:fail, "made #{length(calls)} calls, not #{length(wants)}: #{calls(calls)}"}

  defp rule("calls", wants, %{calls: calls}) do
    if paired?(wants, calls, &(called(&1, &2) == :ok)),
      do: :ok,
      else: {:fail, "the calls weren't the ones asked for: #{calls(calls)}"}
  end

  defp rule("expand", id, %{calls: calls} = r) do
    cond do
      Enum.any?(calls, &(&1.name == "expand" and arg(&1, "ref") == id)) -> :ok
      calls == [] -> {:fail, "answered without expanding #{id}: #{said(r)}"}
      true -> {:fail, "didn't expand #{id}: #{calls(calls)}"}
    end
  end

  defp rule("no_call", true, %{calls: []}), do: :ok
  defp rule("no_call", true, %{calls: calls}), do: {:fail, "called when it needn't have: #{calls(calls)}"}

  defp rule("no_expand", true, %{calls: calls}) do
    if Enum.any?(calls, &(&1.name == "expand")), do: {:fail, "expanded when the ref said enough: #{calls(calls)}"}, else: :ok
  end

  defp rule("question", true, %{text: text} = r) do
    if asks?(text || ""), do: :ok, else: {:fail, "didn't ask anything: #{said(r)}"}
  end

  defp rule("answer", wants, %{text: text} = r) do
    case Enum.find(List.wrap(wants), &(not fits?(&1, text || ""))) do
      nil -> :ok
      want -> {:fail, "the answer doesn't have #{JSON.encode!(want)}: #{said(r)}"}
    end
  end

  defp rule("json", shape, %{text: text} = r) do
    case decode(text || "") do
      {:ok, %{} = got} -> shaped(shape, got)
      {:ok, _} -> {:fail, "the JSON isn't an object: #{said(r)}"}
      :error -> {:fail, "it isn't JSON: #{said(r)}"}
    end
  end

  defp rule(key, _, _), do: {:fail, "the case expects #{key}, which isn't a rule"}

  defp called(%{"name" => name} = want, %{name: name} = call) do
    case call.arguments do
      {:invalid, raw} -> {:fail, "called #{name} with arguments that aren't JSON: #{short(raw)}"}
      args -> if fits?(want["args"] || %{}, args), do: :ok, else: {:fail, "called #{name} with #{short(JSON.encode!(args))}"}
    end
  end

  defp called(%{"name" => name}, call), do: {:fail, "called #{call.name}, not #{name}"}

  defp arg(%{arguments: %{} = args}, key), do: args[key]
  defp arg(_, _), do: nil

  defp shaped(shape, got) do
    missing = Enum.reject(shape["required"] || [], &is_map_key(got, &1))
    types = for {k, t} <- shape["types"] || %{}, is_map_key(got, k), not type?(t, got[k]), do: "#{k} isn't #{t}"
    values = for {k, v} <- shape["values"] || %{}, not fits?(v, got[k]), do: "#{k} is #{short(JSON.encode!(got[k]))}"
    counts = for {k, n} <- shape["count"] || %{}, not (is_list(got[k]) and length(got[k]) == n), do: "#{k} hasn't #{n}"

    case missing do
      [] ->
        case types ++ values ++ counts do
          [] -> :ok
          wrong -> {:fail, Enum.join(wrong, "; ")}
        end

      _ ->
        {:fail, "it has no #{Enum.join(missing, ", ")}"}
    end
  end

  defp type?("string", v), do: is_binary(v)
  defp type?("integer", v), do: is_integer(v)
  defp type?("number", v), do: is_number(v)
  defp type?("boolean", v), do: is_boolean(v)
  defp type?("array", v), do: is_list(v)
  defp type?("object", v), do: is_map(v)
  defp type?(_, _), do: false

  @doc """
  JSON in what a model said: all of it, or inside a ```json fence. Thoughts
  in <think> are left out first.
  """
  def decode(text) do
    text = text |> unthought() |> String.trim()
    text = with [_, inside] <- Regex.run(~r/\A```(?:json)?\s*\n(.*?)\n?```\z/s, text), do: inside, else: (_ -> text)

    case JSON.decode(String.trim(text)) do
      {:ok, v} -> {:ok, v}
      _ -> :error
    end
  end

  @doc "Text without thoughts some servers leave in."
  def unthought(text), do: String.replace(to_string(text), ~r|<think>.*?</think>|s, "")

  @doc """
  Whether `got` is what's wanted. `want` is a value, or one of these:

    * `%{"any_of" => [...]}`, any of them; `%{"all_of" => [...]}`, all of them
    * `%{"contains" => text}`, text that has it, in any case
    * `%{"pattern" => regex}`, text it's found in, in any case
    * `%{"set" => [...]}`, a list with these, in any order

  Text is equal in any case, without spaces around it or a full stop at the end.
  A number is equal to one written as text. A map wants each of its keys;
  others are let be. A list wants each item, in order.
  """
  def fits?(%{"any_of" => wants}, got), do: Enum.any?(wants, &fits?(&1, got))
  def fits?(%{"all_of" => wants}, got), do: Enum.all?(wants, &fits?(&1, got))

  def fits?(%{"contains" => want}, got) when is_binary(got) or is_number(got),
    do: String.contains?(plain(got), plain(want))

  def fits?(%{"pattern" => pattern}, got) when is_binary(got) or is_number(got),
    do: Regex.match?(Regex.compile!(pattern, "iu"), String.replace(to_string(got), "−", "-"))

  def fits?(%{"set" => wants}, got) when is_list(got), do: length(wants) == length(got) and paired?(wants, got, &fits?/2)
  def fits?(%{} = want, _) when is_map_key(want, "set") or is_map_key(want, "contains") or is_map_key(want, "pattern"), do: false
  def fits?(%{} = want, %{} = got), do: Enum.all?(want, fn {k, v} -> is_map_key(got, k) and fits?(v, got[k]) end)

  def fits?(want, got) when is_list(want) and is_list(got),
    do: length(want) == length(got) and Enum.all?(Enum.zip_with(want, got, &fits?/2))

  def fits?(want, got) when is_binary(want) and is_binary(got), do: plain(want) == plain(got)
  def fits?(want, got) when is_number(want), do: number(got) != nil and abs(number(got) - want) < 1.0e-6
  def fits?(want, got), do: want == got

  defp plain(text),
    do:
      text
      |> to_string()
      |> String.replace("−", "-")
      |> String.replace("\u00A0", " ")
      |> String.trim()
      |> String.trim_trailing(".")
      |> String.downcase()

  defp number(n) when is_number(n), do: n

  defp number(text) when is_binary(text) do
    case Float.parse(String.trim(text)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp number(_), do: nil

  # Whether each of `wants` pairs with one of `gots`, each used once.
  defp paired?([], [], _), do: true
  defp paired?([], _, _), do: false

  defp paired?([want | rest], gots, fits) do
    gots
    |> Enum.with_index()
    |> Enum.any?(fn {got, i} -> fits.(want, got) and paired?(rest, List.delete_at(gots, i), fits) end)
  end

  defp calls(calls) do
    Enum.map_join(calls, ", ", fn c ->
      args = with({:invalid, raw} <- c.arguments, do: raw, else: (a -> JSON.encode!(a)))
      "#{c.name}(#{short(args)})"
    end)
  end

  # A question mark, or asking without one: "Please provide the amount."
  @asking ~r/\b(please (provide|share|tell|let me know|send|specify|confirm|give)|let me know|i('ll| will)? need (to know|the|your)|could you|can you (tell|share|provide|give))\b/i
  defp asks?(text), do: String.contains?(text, "?") or text =~ @asking

  defp said(%{text: text}) do
    case String.trim(unthought(text || "")) do
      "" -> "nothing"
      t -> ~s("#{short(t)}")
    end
  end

  defp short(text) do
    text = String.replace(to_string(text), ~r/\s+/, " ")
    if String.length(text) > 120, do: String.slice(text, 0, 119) <> "…", else: text
  end
end
