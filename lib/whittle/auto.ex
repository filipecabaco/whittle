defmodule Whittle.Auto do
  @moduledoc """
  Auto mode: what would ask first goes ahead without asking, unless it could
  lose something, show a key or change how this Mac works (see
  `Whittle.Danger`). Those still ask. It's on unless a person turns it off, with
  `whittle auto off`, and it's for every app that uses `whittle acp`, and for
  `whittle run`.

  An app opens a session with `"_meta": {"whittle": {"auto": false}}` for what
  nobody just asked for, such as a widget that refreshes itself, and that asks as
  if auto mode were off. No app can turn it on that way once a person has turned it off.

  It never covers connecting an account, or anything Whittle turns down
  whoever agrees. What asks when it's off is still shown as it runs, marked as
  not having asked.
  """
  alias Whittle.{Danger, Models}

  def on?, do: Models.read_json(file(), %{})["auto"] != false

  @doc "Turns it on or off."
  def set(on?) when is_boolean(on?) do
    Models.write_json(file(), Map.put(Models.read_json(file(), %{}), "auto", on?))
    {:ok, said()}
  end

  @doc "Whether it's on, for someone to read."
  def said do
    if on?(),
      do:
        "Auto mode is on: commands and changes go ahead without asking. Whittle still asks before it deletes or writes over files, throws away work in Git, drops data, uses sudo, changes how this Mac works, reads keys or publishes. A script or a make target runs without being read, so it could do any of those. To be asked each time: whittle auto off",
      else:
        "Auto mode is off: Whittle asks before each command or change. To have it ask only before what could lose something: whittle auto on"
  end

  @doc """
  Why one of the large model's calls, as `Whittle.ACP.Tools` plans it, should
  still ask when auto mode is on, or nil. What isn't known here asks.
  """
  def why(%{plan: plan}, _), do: plan(plan)
  # A saved token goes only where the person said it may (see `Whittle.Secrets.Use`).
  def why(%{outside: why}, _) when is_binary(why), do: why
  def why(%{do: {:with_secrets, command, _}}, folder), do: Danger.why(command, folder)
  def why(%{do: {:web_request, _, _}}, _), do: nil
  def why(%{do: {:run, command}}, folder), do: Danger.why(command, folder)
  def why(%{warning: warning}, _) when is_binary(warning), do: "what it writes may have a key in it"

  def why(%{do: {:write, path, _}} = p, _) do
    there? = Enum.any?(p[:content] || [], &(&1[:type] == "diff" and &1[:oldText] not in [nil, ""]))

    cond do
      why = Danger.file(path) -> why
      p.ask != "edit_file" and there? -> "it writes over a whole file"
      true -> nil
    end
  end

  def why(%{do: {:mcp, _, _, _}, safe: true}, _), do: nil
  def why(%{do: {:mcp, _, _, _}, safe: false}, _), do: "its server says that tool may delete or overwrite things"
  def why(%{do: {:mcp, _, _, _}}, _), do: "that tool doesn't say it's safe to run"
  def why(%{do: {:memory, "memory_save", _}}, _), do: nil
  # A job only looks (see `Whittle.Jobs`).
  def why(%{do: {:job, _}}, _), do: nil
  def why(%{ask: "fetch:" <> _}, _), do: nil
  def why(%{ask: "web_search"}, _), do: nil
  def why(_, _), do: "Whittle can't tell what it does"

  @doc "The same, for what a small model would do, as `Whittle.Kit` plans it."
  def plan(plan) do
    cond do
      Danger.says?(plan.command["name"] || "") -> "it says it deletes or cancels something"
      match?(%{argv: [_ | _]}, plan) -> Danger.argv(plan.argv)
      is_map_key(plan, :own) or is_map_key(plan, :action) -> nil
      true -> "Whittle can't tell what it does"
    end
  end

  @doc "Whether a small model's change goes ahead without asking."
  def goes?(plan), do: on?() and plan(plan) == nil

  defp file, do: Path.join(Models.home(), "auto.json")
end
