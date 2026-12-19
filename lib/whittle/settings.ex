defmodule Whittle.Settings do
  @moduledoc """
  What `whittle settings` shows: each setting, what it is now and the command
  that changes it. Each value is read the way its own command reads it; this
  only puts them on one screen. Nothing here changes anything.
  """
  alias Whittle.{ACP.Web, Decider, Engine, Orchestrator, Repos, Service, Stats, Teacher}
  alias Whittle.Large.Effort

  @doc "Every setting, as data, for `whittle settings --json`."
  def all do
    {ready, detail, next} = Decider.state()
    stats = Stats.settings()

    %{
      engine: Map.new(["tiny", "medium"], fn size -> {size, Engine.all()[size] || %{"kind" => "mlx"}} end),
      engine_idle_minutes: Engine.idle(),
      large: %{
        default: Teacher.default(),
        models: Teacher.all(),
        # How much each thinks first when it answers a person or an agent, and who set it.
        effort:
          Map.new(Teacher.all(), fn {name, e} ->
            {name, %{level: Effort.default(e), set: Effort.set(e) != nil, levels: levels(e)}}
          end)
      },
      websearch: Web.searxng() || %{"searxng" => nil},
      folders: Repos.folders(),
      decider: %{
        using: Decider.using(),
        taught: get_in(Decider.taught() || %{}, ["date"]),
        ready: ready,
        said: detail,
        next: next
      },
      orchestrator: %{on: Orchestrator.on?(), adapter: adapter()},
      serve_specialists: Service.Specialists.on?(),
      stats: %{on: stats.on, keep_days: stats.days}
    }
  end

  defp levels(e) do
    case Effort.way(e) do
      {:levels, levels} -> levels
      :switch -> ["none", "on"]
      :unknown -> nil
    end
  end

  # The orchestrator's adapter in use: shared, taught here, or none.
  defp adapter do
    case Orchestrator.Teach.in_use() do
      nil -> nil
      dir -> if String.starts_with?(dir, Orchestrator.Teach.shared_dir()), do: "shared", else: "here"
    end
  end

  @doc "Every setting, for someone to read: its value, and under it the command to change it."
  def said(s \\ all()) do
    rows = [
      {"engine", Enum.map_join(["tiny", "medium"], ". ", &"#{&1}: #{engine(s.engine[&1])}"), "whittle engine SIZE KIND [MODEL]"},
      {"engine idle", "a model server stops after #{s.engine_idle_minutes} unused minutes",
       "whittle settings idle MINUTES, or whittle stop now"},
      {"large", large(s.large), "whittle large add NAME KIND MODEL, default NAME, effort NAME LEVEL, remove NAME"},
      {"websearch", if(url = s.websearch["searxng"], do: url, else: "DuckDuckGo"), "whittle websearch URL (or duckduckgo)"},
      {"folders", if(s.folders == [], do: "none yet", else: Enum.join(s.folders, ", ")), "whittle folders FOLDER"},
      {"decider", s.decider.said, s.decider.next || "whittle decider laya, systemone --at URL, or off"},
      {"orchestrator", orchestrator(s.orchestrator), "whittle orchestrator #{on_off(!s.orchestrator.on)}, or teach"},
      {"specialists", "#{on_off(s.serve_specialists)}, for whittle serve's /v1",
       "whittle serve specialists #{on_off(!s.serve_specialists)}"},
      {"stats", "#{on_off(s.stats.on)}, kept #{s.stats.keep_days} days", "whittle stats #{on_off(!s.stats.on)}, or keep DAYS"}
    ]

    Enum.map_join(rows, "\n", fn {name, value, change} ->
      "#{String.pad_trailing(name, 14)}#{value}\n#{String.duplicate(" ", 14)}#{change}"
    end) <> "\n\nMore on each: whittle help settings"
  end

  @doc "What runs a size, in words, as `said/1` shows it."
  def engine(%{"kind" => "mlx"} = e) when map_size(e) == 1, do: "MLX"
  def engine(e), do: Engine.describe(e)

  @doc "The large models, the default marked, as `said/1` shows them."
  def large(%{models: models}) when models == %{}, do: "none yet"

  def large(%{default: default, models: models} = l) do
    models
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map_join(", ", fn name ->
      marks = [name == default && "default", effort(l[:effort][name])] |> Enum.filter(& &1)
      if marks == [], do: name, else: "#{name} (#{Enum.join(marks, ", ")})"
    end)
  end

  # How much it thinks first, when that's known or was set.
  defp effort(%{level: level, set: set, levels: levels}) when set or levels != nil, do: "effort #{level}"
  defp effort(_), do: nil

  @doc "Whether the orchestrator's on, and with which adapter, as `said/1` shows it."
  def orchestrator(%{on: on, adapter: adapter}) do
    "#{on_off(on)}, " <>
      case adapter do
        "shared" -> "with the shared adapter"
        "here" -> "with the adapter taught here"
        nil -> "with no adapter"
      end
  end

  defp on_off(true), do: "on"
  defp on_off(false), do: "off"
end
