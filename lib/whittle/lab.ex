defmodule Whittle.Lab do
  @moduledoc """
  Where what a writer wrote is tried out. Only JSON is tried, which needs nothing
  set up and runs nothing it wrote.
  """

  @labs ["json"]

  def all, do: @labs

  @doc "The code in an answer, or nil if there isn't any, or it isn't finished."
  def code(text) do
    case Regex.scan(~r/```\w*\n(.*?)```/s, text) do
      [] -> nil
      blocks -> blocks |> Enum.map(&List.last/1) |> Enum.max_by(&String.length/1)
    end
  end

  def ready?(lab), do: lab in @labs

  @doc """
  Tries some code, with a test if there is one. Returns `:ok`, `{:error, why}`,
  or `:unready` for a lab there isn't.
  """
  def check(lab, code, test \\ nil)

  def check("json", code, test) do
    case {JSON.decode(code || ""), test && JSON.decode(test)} do
      {{:ok, _}, nil} -> :ok
      {{:ok, same}, {:ok, same}} -> :ok
      {{:ok, _}, _} -> {:error, "It isn't the JSON that was asked for."}
      _ -> {:error, "It isn't JSON."}
    end
  end

  def check(_, _, _), do: :unready
end
