defmodule Whittle.Jobs.Runs do
  @moduledoc """
  What each scheduled job did, each time it ran: when, how long it took, the
  whole of what it said or why it failed, and what it was refused. Kept on this
  Mac, where only you can read it, a file for each run, so two jobs at once
  never write over each other.

  A job's latest 50 runs are kept. Those of a job that's gone are kept for 30 days.

  An app that shows the notifications itself listens with `watch/2`. While it
  does, `heard?/1` is true, and Whittle leaves them to it.
  """
  alias Whittle.Models

  @kept 50
  @days 30
  @fresh 20

  @doc "Notes that a job started, `timed` when it's because its time came. `finish/2` says how it went."
  def start(job, timed \\ false) do
    at = DateTime.utc_now()
    order = free(job["id"], DateTime.to_unix(at, :millisecond))

    run = %{
      "id" => "#{job["id"]}-#{order}",
      "job" => job["id"],
      "kind" => job["kind"],
      "what" => job["what"],
      "project" => job["project"],
      "timed" => timed,
      "at" => DateTime.to_iso8601(at),
      "state" => "running",
      "pid" => System.pid()
    }

    write(run)
    prune(job["id"])
    run
  end

  # When it started, or the next moment no other run of the job has, so one never writes over another.
  defp free(job, ms) do
    order = ms |> to_string() |> String.pad_leading(14, "0")
    if File.exists?(Path.join(dir(), "#{job}-#{order}.json")), do: free(job, ms + 1), else: order
  end

  @doc "How a run went: `said`, whether it went well, `ok`, and what it was `refused`."
  def finish(run, %{ok: ok, said: said} = done) do
    {:ok, at, _} = DateTime.from_iso8601(run["at"])

    run =
      run
      |> Map.delete("pid")
      |> Map.merge(%{
        "state" => if(ok, do: "done", else: "failed"),
        "said" => said,
        "refused" => done[:refused] || [],
        "by" => done[:by],
        "ms" => max(DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)
      })

    write(run)
    run
  end

  @doc "The runs kept, the latest first: of one job, or of all."
  def all(job \\ nil) do
    names(job)
    |> Enum.sort_by(&order/1, :desc)
    |> Enum.map(&read/1)
    |> Enum.reject(&(&1 == nil))
  end

  @doc "One run by its id, or the latest of a job by the job's."
  def get(id) do
    if safe?(id), do: read(id <> ".json") || List.first(all(id))
  end

  # One that was cut off, as when the Mac restarted, says so.
  defp read(name) do
    case Models.read_json(Path.join(dir(), name), %{}) do
      %{"state" => "running", "pid" => pid} = run ->
        if alive?(pid),
          do: Map.delete(run, "pid"),
          else: run |> Map.delete("pid") |> Map.merge(%{"state" => "failed", "said" => "It stopped before it was done."})

      %{"id" => _} = run ->
        run

      _ ->
        nil
    end
  end

  defp write(run), do: Models.write_json(Path.join(dir(), run["id"] <> ".json"), run, private: true)

  defp names(job) do
    files = with {:ok, files} <- File.ls(dir()), do: files, else: (_ -> [])
    for f <- files, f =~ ~r/\A[a-z0-9]+-\d+\.json\z/, job == nil or owner(f) == job, do: f
  end

  defp owner(name), do: name |> String.split("-") |> hd()
  defp order(name), do: name |> String.split("-") |> List.last()
  defp safe?(id), do: is_binary(id) and id =~ ~r/\A[a-z0-9]+(?:-\d+)?\z/

  defp prune(job) do
    here = MapSet.new(Whittle.Jobs.all(), & &1["id"])
    old = DateTime.utc_now() |> DateTime.add(-@days, :day) |> DateTime.to_unix(:millisecond)
    gone = for f <- names(nil), owner(f) not in here, String.to_integer(Path.rootname(order(f))) < old, do: f
    more = names(job) |> Enum.sort_by(&order/1, :desc) |> Enum.drop(@kept)
    for f <- Enum.uniq(gone ++ more), do: File.rm(Path.join(dir(), f))
  end

  ## An app that listens

  @doc """
  Gives `tell` each run that's finished from now on, until this program is
  stopped. While it goes on, the app shows the notifications, not Whittle.
  """
  def watch(tell, wait \\ 1_000) do
    File.mkdir_p!(dir())
    listening()
    watching(tell, wait, done(), 0)
  end

  defp watching(tell, wait, seen, n) do
    Process.sleep(wait)
    if rem(n, 5) == 0, do: listening()
    now = done()
    for name <- Enum.sort_by(now -- seen, &order/1), run = read(name), do: tell.(run)
    watching(tell, wait, now, n + 1)
  end

  # A running one is looked at again until it's done; the rest are read once.
  defp done do
    known = Process.get({__MODULE__, :done}, MapSet.new())
    names = names(nil)
    done = for f <- names, f in known or match?(%{"state" => s} when s != "running", read(f)), do: f
    Process.put({__MODULE__, :done}, MapSet.new(done))
    done
  end

  defp listening, do: File.write!(listener(), System.pid())

  @doc "Whether an app is listening now, so it's the one to show a notification."
  def heard? do
    with {:ok, %{mtime: at}} <- File.stat(listener(), time: :posix),
         true <- System.os_time(:second) - at < @fresh,
         {:ok, pid} <- File.read(listener()),
         do: alive?(pid),
         else: (_ -> false)
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("/bin/kill", ["-0", to_string(pid)], stderr_to_stdout: true))

  defp listener, do: Path.join(dir(), "listening")
  defp dir, do: Path.join(Models.home(), "jobs")
end
