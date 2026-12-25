defmodule Whittle.Coordinator.Trail do
  @moduledoc """
  What's been tried for one task, such as an editor's turn over ACP: each
  `%{request, model, size, outcome, why}`, oldest first. `outcome` is
  `:passed`, `:unverified`, `:proposed` (a change put to the person, unrun),
  `:wrong` or `:error`, and for the orchestrator's own steps (see
  `Whittle.Orchestrator`), `:answered`, `:handed`, `:composed` or `:split`, with `ms`.

  It's kept by a small process of its own, so whichever process a tool call
  runs in sees the same trail. A task's trail goes when it's `done/1`, and
  only the last few tasks are kept, in case one never is.
  """

  @most_tasks 100
  @most_tries 50

  @doc "Notes one try for `task`. A nil task is noted nowhere."
  def note(nil, _), do: :ok

  def note(task, entry) do
    Agent.update(holder(), fn all ->
      all = if map_size(all) >= @most_tasks and not Map.has_key?(all, task), do: drop_oldest(all), else: all
      Map.update(all, task, {now(), [entry]}, fn {at, list} -> {at, Enum.take(list ++ [entry], -@most_tries)} end)
    end)
  end

  @doc "What's been tried for `task`, oldest first."
  def get(nil), do: []
  def get(task), do: Agent.get(holder(), &elem(Map.get(&1, task, {nil, []}), 1))

  @doc "The models that were wrong, or couldn't answer, for `task`."
  def failed(task), do: for(%{outcome: o, model: m} <- get(task), o in [:wrong, :error], uniq: true, do: m)

  @doc "Forgets `task`, and gives back what was tried."
  def done(nil), do: []

  def done(task),
    do: Agent.get_and_update(holder(), fn all -> {elem(Map.get(all, task, {nil, []}), 1), Map.delete(all, task)} end)

  @doc ~S(What was tried, for a larger model to read, such as "tiny jq failed: not json".)
  def summary(entries) do
    entries |> Enum.map(&line/1) |> Enum.join("; ")
  end

  @doc ~S(A size for people to read: what rules settle, with no model, is "rules".)
  def size(size) when size in [nil, "none", :none], do: "rules"
  def size(size), do: to_string(size)

  defp line(e) do
    who = Enum.join(Enum.reject([e.size && size(e.size), e.model], &is_nil/1), " ")
    "#{who} #{said(e.outcome)}" <> if(e.why, do: ": #{e.why}", else: "")
  end

  defp said(:passed), do: "passed"
  defp said(:unverified), do: "answered, unchecked"
  defp said(:proposed), do: "proposed a change"
  defp said(:wrong), do: "failed"
  defp said(:error), do: "couldn't run"
  defp said(:answered), do: "answered"
  defp said(:handed), do: "handed it on"
  defp said(:composed), do: "put the answers together"
  defp said(:split), do: "split it between agents"

  # Started once it's needed, and not linked, so it outlives whoever started it.
  defp holder do
    case Agent.start(fn -> %{} end, name: __MODULE__) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  defp drop_oldest(all), do: Map.delete(all, all |> Enum.min_by(fn {_, {at, _}} -> at end) |> elem(0))

  defp now, do: System.monotonic_time()
end
