defmodule Whittle.Jobs.Command do
  @moduledoc """
  `whittle jobs`: the scheduled jobs, what each did, and setting, pausing,
  changing and cancelling them. With `--json`, for an app: setting or changing
  one gives back what it would do (`agreed: false`), and only does it with
  `--yes`, once the person has agreed.
  """
  alias Whittle.Jobs
  alias Whittle.Jobs.Runs

  @flags [
    remind: :boolean,
    look: :boolean,
    ask: :boolean,
    folder: :string,
    project: :string,
    when: :string,
    what: :string,
    yes: :boolean,
    json: :boolean
  ]

  @try "Try: whittle jobs, whittle jobs add WHEN WHAT, jobs show ID, jobs history [ID], jobs run ID, jobs pause ID, jobs resume ID, jobs change ID --when WHEN or jobs cancel ID"

  @doc "Runs it. `ask` puts a question to the person and says whether they agreed, or is nil when nobody's there."
  def run(args, ask) do
    case OptionParser.parse(args, strict: @flags) do
      {opts, words, []} -> does(words, opts, ask)
      {_, _, [{flag, _} | _]} -> {:error, "whittle jobs doesn't take #{flag}. #{@try}"}
    end
  end

  defp does([], opts, _), do: out(opts, Jobs.list(), &listed/1)

  defp does(["history" | id], opts, _) when length(id) < 2 do
    out(opts, Runs.all(List.first(id)), fn
      [] -> "Nothing has run yet."
      runs -> Enum.map_join(runs, "\n", &line/1)
    end)
  end

  defp does(["show", id], opts, _) do
    case Runs.get(id) do
      nil -> {:error, if(Jobs.get(id), do: "It hasn't run yet.", else: "There's no job or run called that. See: whittle jobs")}
      run -> out(opts, run, &whole/1)
    end
  end

  defp does(["add", at, what], opts, ask) do
    kinds = for k <- [:remind, :look, :ask], opts[k], do: to_string(k)

    if length(kinds) > 1 do
      {:error, "Pick one of --remind, --look and --ask."}
    else
      parts = %{"when" => at, "what" => what, "kind" => List.first(kinds), "folder" => folder(opts), "project" => opts[:project]}
      with {:ok, job, shown} <- Jobs.draft(parts), do: agreed(job, shown, opts, ask, &Jobs.set/1)
    end
  end

  defp does(["change", id], opts, ask) do
    parts = %{"when" => opts[:when], "what" => opts[:what], "folder" => folder(opts), "project" => opts[:project]}

    case Map.reject(parts, fn {_, v} -> v == nil end) do
      none when none == %{} ->
        {:error, "Say what to change: --when, --what or --folder."}

      parts ->
        with {:ok, job, shown} <- Jobs.redraft(id, parts), do: agreed(job, shown, opts, ask, &Jobs.replace/1)
    end
  end

  defp does(["run", id], opts, _) do
    case Jobs.get(id) do
      nil -> {:error, "There's no job called that. See: whittle jobs"}
      job -> out(opts, Jobs.now(job), &whole/1)
    end
  end

  defp does(["pause", id], opts, _), do: said(opts, Jobs.pause(id))
  defp does(["resume", id], opts, _), do: said(opts, Jobs.resume(id))
  defp does([cancel, id], opts, _) when cancel in ["cancel", "remove"], do: said(opts, Jobs.cancel(id))

  # For an app that shows the notifications: a line of JSON for each run as it's done.
  # It stops when what it reads from closes, so it's gone when the app is, even if that crashed.
  defp does(["watch"], _, _) do
    watching = spawn_link(fn -> Runs.watch(&IO.puts(JSON.encode!(noticed(&1)))) end)
    closed()
    Process.unlink(watching)
    Process.exit(watching, :kill)
    {:ok, ""}
  end

  defp does(_, _, _), do: {:error, @try}

  defp closed, do: if(is_binary(IO.read(:stdio, :line)), do: closed())

  @doc "A run, with what its notification says."
  def noticed(run) do
    {title, text} = Jobs.notice(run, nil)
    Map.put(run, "notice", %{"title" => title, "text" => text})
  end

  # An empty one is none.
  defp folder(opts), do: opts[:folder] && if(opts[:folder] == "", do: "", else: Path.expand(opts[:folder]))

  defp agreed(job, shown, opts, ask, act) do
    cond do
      opts[:yes] ->
        with {:ok, job} <- act.(job),
             do: out(opts, %{"agreed" => true, "job" => job, "does" => shown}, fn _ -> set(job, shown) end)

      opts[:json] ->
        {:ok, JSON.encode!(%{"agreed" => false, "job" => job, "does" => shown})}

      ask == nil ->
        {:error, "#{shown}\n\nNothing is set yet. To agree to it: --yes"}

      ask.("#{shown}\n\nSet it? [y/N] ") ->
        with {:ok, job} <- act.(job), do: {:ok, set(job, shown)}

      true ->
        {:ok, "Nothing was set."}
    end
  end

  defp set(job, shown), do: "#{shown}\nSet, as #{job["id"]}."

  defp said(opts, {:ok, text}), do: out(opts, %{"said" => text}, fn _ -> text end)
  defp said(_, error), do: error

  defp out(opts, data, words), do: {:ok, if(opts[:json], do: JSON.encode!(data), else: words.(data))}

  @doc "The jobs, for someone to read."
  def listed([]), do: ~s(Nothing is scheduled. Try: whittle jobs add "every weekday at 9" "how many PRs do I have open")

  def listed(jobs) do
    Enum.map_join(jobs, "\n\n", fn job ->
      next = if job["paused"], do: "paused", else: "next #{stamp(NaiveDateTime.from_iso8601!(job["next"]))}"

      last =
        case job["latest"] do
          nil -> "hasn't run yet"
          run -> "last ran #{stamp(local(run["at"]))}: #{state(run)}"
        end

      "#{job["id"]}  #{job["what"]}\n          #{kind(job)}, #{job["when"]["says"]}, #{next}, #{last}"
    end)
  end

  defp kind(%{"kind" => "remind"}), do: "reminder"
  defp kind(%{"kind" => "look"}), do: "small model"
  defp kind(%{"folder" => folder}), do: "large model, reads #{folder}"
  defp kind(_), do: "large model, looks online"

  defp line(run), do: "#{run["id"]}  #{stamp(local(run["at"]))}  #{state(run)}  #{run["what"]}"

  defp state(%{"state" => "running"}), do: "running"

  defp state(run) do
    refused = length(run["refused"] || [])
    how = if run["state"] == "done", do: "done", else: "failed"
    took = if run["ms"], do: " in #{Float.round(run["ms"] / 1000, 1)} s", else: ""
    how <> took <> if(refused > 0, do: ", #{refused} refused", else: "")
  end

  @doc "A run in full, for someone to read."
  def whole(run) do
    refused = for r <- run["refused"] || [], do: "\n  #{r["what"]}\n    #{r["why"]}"

    "#{run["what"]}\n#{stamp(local(run["at"]))}, #{state(run)}\n\n#{run["said"] || "It's still running."}" <>
      if(refused == [], do: "", else: "\n\nRefused, as a job only looks:#{refused}")
  end

  defp local(at) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    at |> DateTime.to_unix() |> :calendar.system_time_to_local_time(:second) |> NaiveDateTime.from_erl!()
  end

  defp stamp(at), do: Calendar.strftime(at, "%a %-d %b %H:%M")
end
