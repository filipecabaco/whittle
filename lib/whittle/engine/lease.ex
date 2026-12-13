defmodule Whittle.Engine.Lease do
  @moduledoc """
  A hold on a large model while someone is using it, so another isn't loaded
  in its place between their requests: an ACP turn while it runs a tool or
  waits for the person, a sub-agent's task, or a `/v1` request. Only one large
  model Whittle starts runs at a time (see `Whittle.Engine.Served`), and
  starting another doesn't stop one that's held: it waits a while, then says
  why not.

  Model servers outlive any one Whittle, and several share them (`whittle
  acp`, `whittle mcp`, `whittle serve`), so a hold is a file, one per holder:
  `servers/PORT-OSPID-N.lease` in Whittle's home, saying which process holds
  it, for what, and until when. It's renewed while held, and removed once let
  go or once whoever held it has gone. One whose process isn't running, or
  whose time is up, counts for nothing.

  None lasts longer than a server stays loaded unused (`Whittle.Engine.idle/0`
  minutes), so a hold that's never let go doesn't keep a model loaded for good.
  """
  alias Whittle.{Engine, Models}

  # How long a hold lasts past its last renewal, in seconds, and how often it's renewed.
  @lasts 5 * 60
  @renew 60_000

  @doc """
  Runs `fun` holding `engine`, a large model's, if Whittle starts it. `what`
  says who for, such as "an ACP turn". One Whittle doesn't start is just run.
  """
  def hold(engine, what, fun) do
    if engine && Engine.start(engine) do
      lease = take(engine["port"], what)

      try do
        fun.()
      after
        give_back(lease)
      end
    else
      fun.()
    end
  end

  @doc "Holds the model at `port` for `holder`, until it's given back or `holder` ends."
  def take(port, what, holder \\ self()) do
    File.mkdir_p!(dir())
    file = Path.join(dir(), "#{port}-#{System.pid()}-#{System.unique_integer([:positive])}.lease")
    last = now() + Engine.idle() * 60
    who = %{holder: inspect(holder), what: what}
    write(file, who, last)
    {file, spawn(fn -> watch(file, Process.monitor(holder), who, last) end)}
  end

  @doc "Lets it go."
  def give_back({file, watcher}) do
    send(watcher, :give_back)
    File.rm(file)
    :ok
  end

  @doc """
  The holds on the model at `port` that count: `%{"pid", "holder", "what",
  "until"}` each. Those that don't are removed.
  """
  def held(port) do
    for file <- Path.wildcard(Path.join(dir(), "#{port}-*.lease")), lease = read(file), do: lease
  end

  @doc "Whether `asker`, a process in this Whittle, holds it."
  def mine?(lease, asker), do: lease["pid"] == os_pid() and lease["holder"] == inspect(asker)

  # Renewed each minute, up to its last. Removed once let go, or once whoever holds it ends.
  defp watch(file, ref, who, last) do
    receive do
      {:DOWN, ^ref, _, _, _} -> File.rm(file)
      :give_back -> File.rm(file)
    after
      @renew ->
        if now() < last, do: write(file, who, last)
        watch(file, ref, who, last)
    end
  end

  # Written whole and then moved, so nobody reads half of one.
  defp write(file, who, last) do
    lease = Map.merge(who, %{pid: os_pid(), until: min(now() + @lasts, last)})
    File.write!(file <> ".new", JSON.encode!(lease))
    File.rename!(file <> ".new", file)
  end

  defp read(file) do
    with {:ok, text} <- File.read(file),
         {:ok, %{"pid" => pid, "until" => until} = lease} when is_integer(pid) and is_integer(until) <- JSON.decode(text) do
      if until > now() and alive?(pid), do: lease, else: tap(nil, fn _ -> File.rm(file) end)
    else
      _ -> nil
    end
  end

  defp alive?(pid), do: pid == os_pid() or match?({_, 0}, System.cmd("/bin/kill", ["-0", "#{pid}"], stderr_to_stdout: true))

  defp os_pid, do: String.to_integer(System.pid())
  defp dir, do: Path.join(Models.home(), "servers")
  defp now, do: System.os_time(:second)
end
