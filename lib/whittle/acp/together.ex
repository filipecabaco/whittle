defmodule Whittle.ACP.Together do
  @moduledoc """
  Runs the jobs a request was split into (`Whittle.Orchestrator.Split`), each a
  `task` call for an agent of its own, and gives back what each one said.

  How many run at once is up to what runs the model (`Whittle.Teacher.at_once/1`):
  the rest wait. Each runs in a process linked to the turn's, so stopping the
  turn stops them all.

  The app only knows the turn, so what an agent sends goes through it: what it
  shows, and what it asks of the app. Two agents may want a yes at the same
  time, so the person is asked one thing at a time, and what they always allow
  for one agent is allowed for the others, without asking again.

  The agents only look things up, so they can't get in each other's way: they
  have no tool that writes a file, shows a plan or asks a question.
  """
  alias Whittle.ACP.Tools
  alias Whittle.Stats

  @not_theirs ~w(write_file edit_file update_plan question job_set)

  @doc """
  Runs `calls`, as `Whittle.ACP.Tools.run/2` takes them, `at_once` at a time:
  `{what each said, in order, the tools}`, which remember what's always allowed.
  """
  def run(calls, t, at_once) do
    folder = Process.get(:whittle_folder)
    theirs = %{t | main: self(), builtin: t.builtin -- @not_theirs} |> Map.put(:together, true)

    s = %{
      t: t,
      theirs: theirs,
      folder: folder,
      waiting: Enum.with_index(calls),
      at_once: max(at_once, 1),
      running: %{},
      said: %{},
      # Which agent asked what of the app, by its ref.
      refs: %{},
      # What waits to be put to the person, and what is now.
      asks: [],
      asking: nil
    }

    s = wait(more(s))
    {Enum.map(0..(length(calls) - 1)//1, &s.said[&1]), s.t}
  end

  defp more(%{waiting: [{call, i} | rest]} = s) when map_size(s.running) < s.at_once do
    # An agent that starts later knows what's been allowed since.
    tools = %{s.theirs | allowed: s.t.allowed}

    # What it does is part of the request it's for (see `Whittle.Stats`).
    branch = Stats.branch()

    task =
      Task.async(fn ->
        if s.folder, do: Process.put(:whittle_folder, s.folder)
        Stats.within(branch, fn -> Tools.run(call, tools) end)
      end)

    more(%{s | waiting: rest, running: Map.put(s.running, task.ref, {task.pid, i})})
  end

  defp more(s), do: s

  defp wait(%{running: r} = s) when map_size(r) == 0, do: s

  defp wait(s) do
    receive do
      {ref, {{said, tools}, steps}} when is_map_key(s.running, ref) ->
        Process.demonitor(ref, [:flush])
        Stats.join(steps)
        {{_, i}, running} = Map.pop(s.running, ref)
        s = %{s | running: running, said: Map.put(s.said, i, said)}
        s |> allow(tools.allowed) |> more() |> wait()

      {:call, pid, ref, "session/request_permission", params} ->
        %{s | asks: s.asks ++ [{pid, ref, params}]} |> ask() |> wait()

      {:call, pid, ref, method, params} ->
        send(s.t.main, {:call, self(), ref, method, params})
        wait(put_in(s.refs[ref], pid))

      {:client, ref, said} when is_map_key(s.refs, ref) ->
        {pid, refs} = Map.pop(s.refs, ref)
        send(pid, {:client, ref, said})
        wait(answered(%{s | refs: refs}, ref, said))

      # What it shows, what it was always allowed, and where paths really are.
      {what, pid, more} when what in [:update, :allow, :known] and is_pid(pid) ->
        send(s.t.main, {what, self(), more})
        wait(s)
    end
  end

  # One question to the person at a time. What's allowed by now isn't asked.
  defp ask(%{asking: nil, asks: [{pid, ref, params} | rest]} = s) do
    {tool, params} = Map.pop(params, :ask)
    s = %{s | asks: rest}

    if MapSet.member?(s.t.allowed, tool) do
      send(pid, {:client, ref, {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => "allow_once"}}}})
      ask(s)
    else
      send(s.t.main, {:call, self(), ref, "session/request_permission", params})
      %{s | asking: {ref, tool}, refs: Map.put(s.refs, ref, pid)}
    end
  end

  defp ask(s), do: s

  defp answered(%{asking: {ref, tool}} = s, ref, said) do
    s =
      case said do
        {:ok, %{"outcome" => %{"outcome" => "selected", "optionId" => "allow_always"}}} -> allow(s, MapSet.new([tool]))
        _ -> s
      end

    ask(%{s | asking: nil})
  end

  defp answered(s, _, _), do: s

  defp allow(s, tools), do: put_in(s.t.allowed, MapSet.union(s.t.allowed, tools))
end
