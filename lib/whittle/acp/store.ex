defmodule Whittle.ACP.Store do
  @moduledoc """
  The sessions `whittle acp` has had with Pi, so they can be opened again: which
  folder, and which of Pi's session files. What was said is in that file, not here.
  """
  alias Whittle.Models

  @most 500

  defp file, do: Path.join([Models.home(), "acp", "sessions.json"])

  @doc "Every session, the latest first."
  def all do
    Models.read_json(file(), []) |> Enum.filter(&is_map/1) |> Enum.sort_by(&(&1["updatedAt"] || ""), :desc)
  end

  def find(id), do: Enum.find(all(), &(&1["id"] == id))

  @doc "Keeps what's known of a session."
  def put(id, fields) do
    fields = Map.reject(fields, fn {_, v} -> is_nil(v) end)
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    {mine, rest} = Enum.split_with(all(), &(&1["id"] == id))
    one = (List.first(mine) || %{"id" => id}) |> Map.merge(fields) |> Map.put("updatedAt", now)
    Models.write_json(file(), Enum.take([one | rest], @most), private: true)
  end

  @doc "Notes that something was asked, with what it was about if it has no title yet."
  def touched(id, title) do
    case find(id) do
      %{"title" => t} when is_binary(t) -> put(id, %{})
      nil -> :ok
      _ -> put(id, %{"title" => title})
    end
  end
end
