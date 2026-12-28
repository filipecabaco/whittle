defmodule Whittle.ACP.Searches do
  @moduledoc """
  Keeps web searches within reason, whoever asks, across every Whittle on this
  Mac: `whittle acp`, `whittle mcp`, the chat and jobs. A model that loops
  would otherwise search until it's turned away.

    * At most 10 searches for one request, its sub-agents' included, 30 a
      minute and 300 a day, each started at least half a second after the last.
    * The same search within 15 minutes gets the answer it had, and nothing is sent.
    * Once the search service says it's had enough, nobody asks for a moment.

  It's kept in `~/.whittle/searches.db`, which only you can read: when each
  search was, and what those of the last 15 minutes found. Each search drops
  what's older.
  """
  alias Whittle.{Models, SQLite}

  @request 10
  @minute 30
  @day 300
  @gap 500
  @kept 15 * 60_000
  @rest 20_000

  @migrations [
    {1,
     """
     create table asked (at integer not null);
     create index asked_at on asked(at);
     create table kept (key text primary key, at integer not null, said text not null);
     create table off (until integer not null);
     """}
  ]

  @doc "Counts one request's searches. It's made once a turn, and its sub-agents have the same one."
  def request, do: :counters.new(1, [])

  def most, do: @request

  @doc "What this search found, if it was made within 15 minutes: `{:ok, said}`, or nil."
  def kept(query, where) do
    open(fn db ->
      case SQLite.all(db, "select said from kept where key = ?1 and at > ?2", [key(query, where), now() - @kept]) do
        [[said]] -> {:ok, said}
        [] -> nil
      end
    end)
  end

  def keep(query, where, said) do
    open(fn db ->
      SQLite.all(db, "insert or replace into kept (key, at, said) values (?1, ?2, ?3)", [key(query, where), now(), said])
    end)

    :ok
  end

  @doc "Whether another search may be made now, with nothing counted: `:ok`, or `{:error, why}`, which says what to do instead."
  def may(request) do
    if request != nil and :counters.get(request, 1) >= @request,
      do: {:error, "That's #{@request} searches for this request, which is the most. " <> instead()},
      else: open(&refused(&1, now())) || :ok
  end

  @doc """
  Counts a search, and waits for its turn: `:ok`, or `{:error, why}`. A search
  tried again counts for the Mac, as it's sent again, but with `request` nil it
  isn't another for the request.
  """
  def take(request) do
    with :ok <- may(request) do
      # Checked again once the file is this one's, as others may have asked since.
      taken =
        open(fn db ->
          SQLite.transaction(db, fn ->
            now = now()
            SQLite.all(db, "delete from asked where at <= ?1 or at > ?2", [now - 86_400_000, now + 60_000])
            SQLite.all(db, "delete from kept where at <= ?1", [now - @kept])
            SQLite.all(db, "delete from off where until <= ?1", [now])

            refused(db, now) ||
              (
                [[last]] = SQLite.all(db, "select max(at) from asked")
                at = max(now, (last || 0) + Application.get_env(:whittle, :search_gap, @gap))
                SQLite.all(db, "insert into asked (at) values (?1)", [at])
                {:wait, at - now}
              )
          end)
        end)

      with {:wait, ms} <- taken do
        if request, do: :counters.add(request, 1, 1)
        Process.sleep(ms)
      end
    end
  end

  @doc "The search service has had enough, so nobody asks for a moment. Says so, as `may/1` does until then."
  def rest do
    open(fn db -> SQLite.all(db, "insert into off (until) values (?1)", [now() + @rest]) end)
    {:error, why} = open(&refused(&1, now()))
    why
  end

  defp refused(db, now) do
    count = fn since ->
      hd(SQLite.all(db, "select count(*), min(at) from asked where at > ?1 and at <= ?2", [since, now + 60_000]))
    end

    [[off]] = SQLite.all(db, "select max(until) from off where until > ?1 and until <= ?2", [now, now + @rest])

    with nil <- off && "The search service says that's enough for now. It's back in #{seconds(off - now)}. ",
         nil <- over(count.(now - 60_000), @minute, "a minute", 60_000, now),
         nil <- over(count.(now - 86_400_000), @day, "a day", 86_400_000, now) do
      nil
    else
      why -> {:error, "Web search is unavailable right now. " <> why <> instead()}
    end
  end

  defp over([n, first], most, each, span, now) when n >= most,
    do: "This Mac has made #{most} searches in #{each}, which is the most. It's back in #{seconds(first + span - now)}. "

  defp over(_, _, _, _, _), do: nil

  defp seconds(ms) when ms > 7_200_000, do: "about #{round(ms / 3_600_000)} hours"
  defp seconds(ms) when ms > 120_000, do: "about #{round(ms / 60_000)} minutes"
  defp seconds(ms), do: "#{max(ceil(ms / 1000), 1)} seconds"

  defp instead do
    "Don't search again for this. Answer from what you've found, and say what you couldn't look up, " <>
      "or use web_fetch on a site you know, such as https://en.wikipedia.org/wiki/TOPIC."
  end

  # Only the hash of what was asked is kept with it.
  defp key(query, where),
    do: :crypto.hash(:sha256, [to_string(where), 0, String.downcase(query)]) |> Base.encode16(case: :lower)

  defp now, do: System.os_time(:millisecond)
  defp open(fun), do: SQLite.open(Path.join(Models.home(), "searches.db"), @migrations, fun)
end
