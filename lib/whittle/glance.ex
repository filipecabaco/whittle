defmodule Whittle.Glance do
  @moduledoc """
  Widgets that show what a command model finds, as a count or a short list.

  They run by themselves, so only commands that look are ever used.
  """
  alias Whittle.{Kit, Models, Screen, Search}

  @bad ~r/\A(fail|error|exited|crash|dead|unhealthy|evicted)/i
  # GitHub limits how often it's asked, and a widget redraws every few seconds.
  @online 300
  @after_error 60

  @doc "What a widget needs to show a request, `{:choose, plan, names}`, or why not."
  def make(request, opts \\ []) do
    case Kit.plan(request, [look: true] ++ opts) do
      {:ok, plan} ->
        with {:ok, widget} <- widget(request, plan),
             {:ok, _} <- card(widget, opts),
             do: {:ok, widget, plan[:says] || plan.command["about"]}

      {:ask, _} ->
        {:error, "A widget only shows things. It can't change them."}

      {:none, _} ->
        :none

      other ->
        other
    end
  end

  defp widget(request, plan) do
    if safe?(plan) do
      {:ok,
       %{
         "request" => request,
         "model" => plan.kit["name"],
         "command" => plan.command["name"],
         "target" => plan.target,
         "repo" => plan.repo,
         "count" => Search.counting?(request)
       }}
    else
      {:error, "A widget only shows things. It can't change them."}
    end
  end

  defp safe?(plan), do: !plan.command["change"] and not is_map_key(plan, :action)

  @doc "What a widget shows now. An answer from the internet is kept for a few minutes."
  def draw(widget, slot, now \\ System.os_time(:second), opts \\ []) do
    case load(slot) do
      %{"widget" => ^widget, "until" => until, "card" => card} when until > now ->
        {:ok, card}

      %{"widget" => ^widget, "until" => until, "error" => why} when until > now ->
        {:error, why}

      _ ->
        case card(widget, opts) do
          {:ok, {card, true}} -> keep(slot, %{"widget" => widget, "until" => now + @online, "card" => card}, {:ok, card})
          {:ok, {card, false}} -> {:ok, card}
          {:error, why} -> keep(slot, %{"widget" => widget, "until" => now + @after_error, "error" => why}, {:error, why})
        end
    end
  end

  @doc "Forgets what was kept, when a widget changes."
  def forget(slot), do: File.rm(file(slot))

  defp card(widget, opts) do
    opts =
      [look: true, model: widget["model"], command: widget["command"], target: widget["target"], repo: widget["repo"]] ++ opts

    case Kit.plan(widget["request"], opts) do
      {:ok, plan} ->
        if safe?(plan) do
          result = if opts[:run], do: Kit.go(plan, opts[:run]), else: Kit.go(plan)

          with {:ok, out} <- result,
               {:ok, card} <- arrange(widget, plan, out),
               do: {:ok, {card, match?(%{argv: ["gh" | _]}, plan) or is_map_key(plan, :web)}}
        else
          {:error, "A widget only shows things."}
        end

      {:error, why} ->
        {:error, why}

      _ ->
        {:error, "This isn't there any more."}
    end
  end

  defp arrange(_, %{counted: true} = plan, out) do
    case String.split(out, "\t") do
      [_, n] ->
        if n =~ ~r/\A\d+\z/,
          do: {:ok, %{template: "stats", items: [%{title: plan.says, value: n}]}},
          else: {:error, "GitHub didn't say how many."}

      _ ->
        {:error, "GitHub didn't say how many."}
    end
  end

  defp arrange(%{"count" => true} = widget, plan, out) do
    case Screen.count(plan.command, out) do
      nil ->
        arrange(%{widget | "count" => false}, plan, out)

      n ->
        {:ok,
         %{
           template: "stats",
           items: [%{title: title(plan), value: if(n >= 100 and "100" in (plan[:argv] || []), do: "#{n}+", else: "#{n}")}]
         }}
    end
  end

  defp arrange(_, plan, out) do
    items =
      cond do
        Screen.count(plan.command, out) == 0 ->
          []

        view = Screen.view(plan, out) ->
          for row <- view.rows, do: %{title: row.title, value: row.tag || row.subtitle || "", low: (row.tag || "") =~ @bad}

        true ->
          for line <- String.split(out, "\n", trim: true), do: %{title: line, value: ""}
      end

    {:ok, %{template: "list", items: Enum.take(items, 12)}}
  end

  defp title(plan) do
    about = String.capitalize(String.first(plan.command["about"])) <> String.slice(plan.command["about"], 1..-1//1)
    if plan.repo, do: "#{about}: #{Path.basename(plan.repo)}", else: about
  end

  # The card comes back with text keys, as it would from a file.
  defp keep(slot, data, answer) do
    File.mkdir_p!(Models.home())
    File.write!(file(slot), JSON.encode!(data))
    answer
  end

  defp load(slot), do: with({:ok, text} <- File.read(file(slot)), {:ok, %{} = m} <- JSON.decode(text), do: m, else: (_ -> nil))
  defp file(slot), do: Path.join(Models.home(), "widget-#{slot}.json")
end
