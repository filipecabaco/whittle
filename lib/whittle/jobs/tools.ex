defmodule Whittle.Jobs.Tools do
  @moduledoc """
  The scheduled jobs as tools: `jobs` lists them, or gives all one last said,
  and `job_set` sets one, once the person has agreed to what it does. For
  other agents, through `whittle mcp`, and for the large model in an app.
  Pausing, changing and cancelling are the person's: `whittle jobs`, the TUI or
  Whittle Assistant.
  """
  alias Whittle.Jobs
  alias Whittle.Jobs.{Command, Runs}

  @names ~w(jobs job_set)
  # What's put to the person has to fit in one question.
  @most 1500

  def names, do: @names

  @doc "The tools, as MCP's `tools/list` gives them."
  def tools do
    for name <- @names do
      {about, params, required} = about(name)

      %{
        name: name,
        title: if(name == "jobs", do: "List the scheduled jobs", else: "Schedule a job"),
        description: about,
        inputSchema: %{type: "object", properties: params, required: required},
        annotations: %{readOnlyHint: name == "jobs", destructiveHint: false, idempotentHint: name == "jobs", openWorldHint: false}
      }
    end
  end

  @doc "What a tool is for, what it takes, and what it needs."
  def about("jobs"),
    do:
      {"Lists what's scheduled on this Mac: each job's id, what it does, when it's next and how it last went. Give id for all that one last said, whether it's a job still set or one that's gone.",
       %{id: %{type: "string", description: "A job's id, for its latest answer in full"}}, []}

  def about("job_set"),
    do:
      {"Schedules something on this Mac, once or again and again: a reminder, a look-up a small model does, or a task for Whittle's large model. The person is told how it went in a notification. A job only looks: it can't change anything, and it either reads one folder or looks online, never both. Say all it needs in what: it won't have this conversation. The person is asked first.",
       %{
         when: %{
           type: "string",
           description: "In plain words: every weekday at 9, tomorrow at 14:30, in 20 minutes, every 2 hours"
         },
         what: %{type: "string", description: "What to do, or to be reminded of, on its own. At most #{@most} characters"},
         kind: %{
           type: "string",
           enum: ~w(remind look ask),
           description:
             "remind only says it; look has a small model look it up; ask has the large model do it. Leave out to have Whittle pick look or ask"
         },
         folder: %{
           type: "string",
           description: "For ask: the full path of the one folder it may read. Leave out for one that looks online"
         }
       }, ["when", "what"]}

  @doc "The jobs, or one's latest run, in words: `{:ok, text, data}` or `{:error, why}`."
  def look(%{"id" => id}) when is_binary(id) and id != "" do
    case Runs.get(id) do
      nil -> {:error, if(Jobs.get(id), do: "It hasn't run yet.", else: "There's no job called that.")}
      run -> {:ok, Command.whole(run), run}
    end
  end

  def look(_), do: with(jobs = Jobs.list(), do: {:ok, Command.listed(jobs), %{jobs: jobs}})

  @doc "What setting one would do, before anyone's asked: `{:ok, job, what the person agrees to}` or `{:error, why}`."
  def draft(args) do
    what = if is_binary(args["what"]), do: args["what"], else: ""

    if String.length(what) > @most,
      do:
        {:error, "That's #{String.length(what)} characters. Say it in #{@most}, so the person can read it all before they agree."},
      else: Jobs.draft(Map.take(args, ~w(when what kind folder)))
  end

  @doc "Sets a job the person agreed to: `{:ok, text, job}` or `{:error, why}`."
  def set(job) do
    with {:ok, job} <- Jobs.set(job), do: {:ok, "Set for #{job["when"]["says"]}, as #{job["id"]}.", job}
  end
end
