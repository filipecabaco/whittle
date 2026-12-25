defmodule Whittle.Orchestrator.Split do
  @moduledoc """
  Whether a request for the large model is several jobs, each for an agent of
  its own, such as looking up three things to compare. The medium model is
  asked, on its own, once the orchestrator hands the request on. The agents
  (`Whittle.ACP.Together`) each do one, with tools, and the large model then
  writes the one answer from what they found (`Whittle.ACP.Answer.large/2`).

  It's asked apart from the orchestrator's own tools, not as one more thing
  `hand_to_large` takes: the adapter the medium model has for those was taught
  without it, and never used it when it was tried.

  It says what each job does and whether it waits for another, and that's checked
  here: 2 to 4 jobs, all different, that only look and wait for nothing, or the
  request isn't split, so agents never share out a change to files. Any doubt, or an answer that isn't JSON, means one large
  model does it all, as before.

  It's off until the person runs `whittle orchestrator agents on`, and it's only
  asked where the large model has tools: an editor or app over ACP. On a chat's
  first message only, as an agent isn't told what was said before.
  """
  alias Whittle.{Asks, Models}
  alias Whittle.Orchestrator.Server

  @most 4
  @longest 500
  @wait 10_000

  @system """
  You list the jobs in a request, so that those that only look something up can be done by agents working at the same time.
  A job is one thing to find out. When a request names several things to find out about, or to compare, such as three products or two files, write a "look" job for each of them, repeating what the request wants to know, even if it says it only once. Never put two of them in one job, nor one of them in two jobs.
  For each job say:
  - job: one sentence that makes sense on its own, with every name and detail it needs from the request, and everything the request wants to know about that one thing. Whoever does it sees nothing else
  - does: "look" if it looks something up or reads something; "change" if it edits, fixes, adds, renames, deletes, runs or sends something; "write" if it writes a text; "decide" if it compares, recommends, ranks or sums up what other jobs found
  - after: true if it can't start until another job has its result, such as finding more about a person another job finds; otherwise false
  Reply with JSON only, such as:
  {"jobs": [{"job": "Find the price of the Kindle", "does": "look", "after": false}, {"job": "Find the price of the Kobo Clara", "does": "look", "after": false}, {"job": "Say which is better value", "does": "decide", "after": true}]}
  {"jobs": [{"job": "Find out who directed Alien", "does": "look", "after": false}, {"job": "Find that director's other films", "does": "look", "after": true}]}
  {"jobs": [{"job": "Read a.py and say what it does and who calls it", "does": "look", "after": false}, {"job": "Read b.py and say what it does and who calls it", "does": "look", "after": false}, {"job": "Say which one to delete", "does": "decide", "after": true}]}
  {"jobs": [{"job": "Fix the login page", "does": "change", "after": false}, {"job": "Run the tests", "does": "change", "after": true}]}\
  """

  ## The setting

  defp file, do: Path.join(Models.home(), "orchestrator.json")
  defp settings, do: Models.read_json(file(), %{})

  @doc "Whether it's on, as the person said with `whittle orchestrator agents on`."
  def on?, do: settings()["agents"] == true

  @doc "Turns it on or off."
  def set(on?) do
    Models.write_json(file(), Map.put(settings(), "agents", on?))
    {:ok, said()}
  end

  @doc "Whether it's on, for someone to read."
  def said do
    cond do
      on?() and Whittle.Orchestrator.on?() ->
        "In an editor or app, a request that's several things to look up is split between agents, up to #{@most}, and the large model writes one answer from what they found. To stop that: whittle orchestrator agents off"

      on?() ->
        "Agents are on, but it's the orchestrator that splits a request between them, and it's off. Turn it on with: whittle orchestrator on"

      true ->
        "One large model does all of a request. To have one that's several things to look up split between agents, whose answers the large model puts together: whittle orchestrator agents on"
    end
  end

  ## Splitting

  @doc """
  The jobs `request` is split into, or `[]` when it isn't. `facts` are what
  specialists already found: only what they left is split, and nothing is when
  one of them would change something, as the person's yes comes first.
  `opts`: `:chat`, in place of the medium model, for tests.
  """
  def of(request, facts \\ [], opts \\ []) do
    chat = opts[:chat] || Application.get_env(:whittle, :split_chat) || (&Server.chat/3)

    with left when is_binary(left) <- left(request, facts),
         messages = [%{"role" => "system", "content" => @system}, %{"role" => "user", "content" => left}],
         {:ok, %{text: text}} <- chat.(messages, [], @wait) do
      jobs(text)
    else
      _ -> []
    end
  end

  defp left(request, []), do: request

  defp left(request, facts) do
    if Enum.any?(facts, &(&1[:kind] == :proposal)) do
      nil
    else
      case Asks.unanswered(request, Enum.map(facts, & &1.request)) do
        [] -> nil
        parts -> Enum.join(parts, ". ")
      end
    end
  end

  @doc """
  The jobs for agents in what the medium model said: 2 to 4 different ones
  that only look, none waiting for another. Deciding from what they found, or
  writing it up, is the large model's, so it's left out. `[]` when any changes or writes
  something, or for anything else.
  """
  def jobs(text) do
    text = text |> to_string() |> String.trim() |> String.replace(~r/\A```\w*\s*|\s*```\z/, "")

    with {:ok, %{"jobs" => [_ | _] = all}} <- JSON.decode(text),
         true <- Enum.all?(all, &job?/1),
         jobs = Enum.reject(all, &unites?/1),
         true <- Enum.all?(jobs, &(&1["does"] in ["look", "read"] and &1["after"] == false)),
         jobs = jobs |> Enum.map(&String.trim(&1["job"])) |> Enum.uniq_by(&String.downcase/1),
         true <- length(jobs) in 2..@most do
      jobs
    else
      _ -> []
    end
  end

  defp job?(%{"job" => job, "does" => _}) when is_binary(job), do: job =~ ~r/\S/ and String.length(job) <= @longest
  defp job?(_), do: false

  # What's made of what the others found, which is the large model's: deciding, or writing it up.
  defp unites?(%{"does" => "decide"}), do: true
  defp unites?(j), do: j["does"] == "write" and j["after"] == true

  ## Scoring

  @doc "The requests it's scored on, as `%{request, jobs}`, from `priv/orchestrator/agents.json`."
  def cases do
    %{"requests" => rows} = [Models.priv(), "orchestrator", "agents.json"] |> Path.join() |> File.read!() |> JSON.decode!()
    for %{"request" => request, "jobs" => jobs} <- rows, do: %{request: request, jobs: jobs}
  end

  @doc """
  Asks it of each of `cases/0`, and says how many were right: split into as
  many jobs as it should be, or left whole. `opts`: `:chat` and `:cases`, for
  tests.
  """
  def score(opts \\ []) do
    rows =
      for c <- opts[:cases] || cases() do
        at = System.monotonic_time(:millisecond)
        Map.merge(c, %{got: of(c.request, [], opts), ms: System.monotonic_time(:millisecond) - at})
      end

    {whole, split} = Enum.split_with(rows, &(&1.jobs == 0))
    wrong = Enum.reject(rows, &(length(&1.got) == &1.jobs))
    ms = rows |> Enum.map(& &1.ms) |> Enum.sort()

    said = [
      "Split into the right number of jobs: #{Enum.count(split, &(length(&1.got) == &1.jobs))} of #{length(split)}.",
      "Left whole when it should be: #{Enum.count(whole, &(&1.got == []))} of #{length(whole)}.",
      "Median #{Enum.at(ms, div(length(ms), 2))} ms, at most #{List.last(ms)} ms."
    ]

    {:ok, Enum.join(said ++ Enum.map(wrong, &"  wanted #{&1.jobs}, got #{length(&1.got)}: #{&1.request}"), "\n")}
  end
end
