defmodule Whittle.Orchestrator.Schema do
  @moduledoc """
  Checks a tool call's arguments against the tool's JSON schema before anything
  uses them. Only what Whittle's own tool schemas say is checked: an object,
  its `required` fields, each property's `type` (string, integer, number,
  boolean, array or object), its `enum`, a string's `maxLength`, an array's `items` type,
  and, unless `additionalProperties` is true, no fields it doesn't name.
  """

  @doc "`:ok`, or `{:error, why}`, for `args` against `schema`."
  def check(args, schema) when is_map(args) do
    schema = stringed(schema)
    props = schema["properties"] || %{}

    with :ok <- required(args, schema["required"] || []),
         :ok <- known(args, props, schema["additionalProperties"] == true) do
      Enum.reduce_while(args, :ok, fn {key, value}, :ok ->
        case typed(key, value, props[key]) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  def check(_, _), do: {:error, "the arguments aren't an object"}

  defp required(args, required) do
    case Enum.find(required, &(args[&1] in [nil, ""])) do
      nil -> :ok
      key -> {:error, "#{key} is missing"}
    end
  end

  defp known(_, _, true), do: :ok

  defp known(args, props, _) do
    case Enum.find(Map.keys(args), &(not is_map_key(props, &1))) do
      nil -> :ok
      key -> {:error, "there's no #{String.slice(to_string(key), 0, 40)} argument"}
    end
  end

  defp typed(_, _, nil), do: :ok

  defp typed(key, value, prop) do
    cond do
      not type?(value, prop["type"]) ->
        {:error, "#{key} should be #{a(prop["type"])}"}

      is_list(prop["enum"]) and value not in prop["enum"] ->
        {:error, "#{key} should be one of #{Enum.join(prop["enum"], ", ")}"}

      is_binary(value) and is_integer(prop["maxLength"]) and String.length(value) > prop["maxLength"] ->
        {:error, "#{key} is too long"}

      is_list(value) and is_map(prop["items"]) and not Enum.all?(value, &type?(&1, prop["items"]["type"])) ->
        {:error, "#{key} has the wrong kind of items"}

      true ->
        :ok
    end
  end

  defp type?(_, nil), do: true
  defp type?(v, "string"), do: is_binary(v)
  defp type?(v, "integer"), do: is_integer(v)
  defp type?(v, "number"), do: is_number(v)
  defp type?(v, "boolean"), do: is_boolean(v)
  defp type?(v, "array"), do: is_list(v)
  defp type?(v, "object"), do: is_map(v)
  defp type?(_, _), do: false

  defp a(type) when type in ["array", "integer", "object"], do: "an #{type}"
  defp a(type), do: "a #{type}"

  # Schemas are written with atom keys, and arguments come as JSON.
  defp stringed(%{} = m), do: Map.new(m, fn {k, v} -> {to_string(k), stringed(v)} end)
  defp stringed(list) when is_list(list), do: Enum.map(list, &stringed/1)
  defp stringed(atom) when is_atom(atom) and atom not in [nil, true, false], do: to_string(atom)
  defp stringed(v), do: v
end
