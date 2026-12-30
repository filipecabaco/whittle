defmodule Whittle.Engine.Served do
  @moduledoc """
  The model servers Whittle starts, by address: started when first wanted, and
  kept on their own (`Whittle.Host.keep/5`), so they outlive the Whittle that
  started them and any later Whittle of yours uses the one that's loaded. Each
  stops itself once nobody has used it for `Whittle.Engine.idle/0` minutes,
  which it judges by its log: a request it logs counts, even one that didn't
  come through Whittle, and so does each time a Whittle readies it. Only a
  server that's Whittle's is used: one at that address that isn't is someone
  else's, and is sent nothing. See `Whittle.Engine`.

  Only one large model Whittle starts runs at a time: starting another stops
  it, once it's answered whoever it's answering and nobody holds it (see
  `Whittle.Engine.Lease`). Until then the new one is held, and so it is while
  this Mac has too little memory free for it (`Whittle.Engine.wants/1`),
  whatever is using it.
  Whoever asked is told what it waits for (`Whittle.Progress.held/1`). If that
  takes longer than `@busy` allows, it isn't started, and that's said. One held
  by whoever asks for another would never be let go, so that's said at once. A
  server you run is never stopped.

  A large model whose settings have changed since it was started is started
  again when it's next wanted, unless someone else is using it.
  """
  use GenServer
  alias Whittle.{Engine, Engine.Lease, Host, Progress}
  alias Whittle.Large.Recipe

  # Loading one can take a while.
  @loading 10 * 60_000
  # How long a large model is held while there's no room for it, before saying it wasn't started.
  @busy 10 * 60_000
  # Memory takes a moment to come back once a server stops, so it's only said after this.
  @settles 5_000

  @doc "Its address once it answers, starting it first if Whittle starts it."
  def ready(engine) do
    url = Engine.at(engine)

    cond do
      Engine.start(engine) == nil ->
        if Engine.answers?(url),
          do: {:ok, url},
          else: {:error, "Nothing answers at #{url}. Start it, or change it with: whittle engine, or whittle large"}

      # One owned by process is asked of what started it.
      engine["kind"] == "mlx" ->
        start(engine)

      true ->
        case Engine.own(engine) do
          :ours -> if(outdated?(engine, self()), do: start(engine), else: used(engine, url))
          :theirs -> {:error, taken(url)}
          :not_yet -> start(engine)
        end
    end
  end

  # One is started at a time, so another may be loading first. What it has to
  # wait for is waited for here, so nobody else waits behind it. The wait is counted from when it's
  # first held, not from when it was asked for: looking can be slow, and it's always said before giving up.
  defp start(engine), do: start(engine, nil, nil)

  defp start(engine, since, told) do
    case with(:ok <- free(engine, self()), do: ask(engine)) do
      {:hold, _, why} = hold ->
        since = since || now()
        waited = now() - since

        if waited > busy() do
          {:error, "#{why} So #{engine["name"]} wasn't started. #{instead(hold)}"}
        else
          told = tell(hold, engine, waited, told)
          Process.sleep(1000)
          start(engine, since, told)
        end

      reply ->
        reply
    end
  end

  defp ask(engine) do
    GenServer.call(server(), {:ready, engine}, @loading + 30_000)
  catch
    :exit, _ -> {:error, "The model server took too long to start."}
  end

  # Said once for each thing it waits for.
  defp tell({:hold, what, _}, _, _, what), do: what
  defp tell({:hold, :memory, _}, _, waited, told) when waited < @settles, do: told

  defp tell({:hold, what, why}, engine, _, _) do
    Progress.held(
      "#{engine["name"]} is on hold. #{why} It starts as soon as there's room, and waits up to #{minutes(busy())}. " <>
        instead({:hold, what, why})
    )

    what
  end

  defp instead({:hold, :memory, _}), do: "To make room, close something that uses a lot of memory."
  defp instead(_), do: "To stop the other one now: whittle engine stop"

  defp minutes(ms), do: Whittle.Said.plural(max(div(ms, 60_000), 1), "minute")

  @doc "Stops it, if a Whittle of yours started it: this one, or another."
  def stop(engine, reason \\ "stopped by Whittle") do
    if Engine.start(engine), do: Engine.halt(engine["port"], reason)
    :ok
  end

  @doc "The addresses of those Whittle starts that are running now, started by any Whittle of yours."
  def running do
    kept = for %{port: port} <- Engine.kept(), do: port
    for {_, e} <- Engine.started(), e["port"] in kept, uniq: true, do: Engine.at(e)
  end

  defp taken(url) do
    "Something else is already at #{url}, and it isn't the server Whittle started, so Whittle won't use it. " <>
      "Stop it, or give this model another port with --port N."
  end

  defp used(engine, url) do
    Engine.used(engine["port"])
    noted(:reuse, engine)
    {:ok, url}
  end

  # For `whittle stats`: what loaded, and how long it took.
  defp noted(event, engine, more \\ []) do
    Whittle.Stats.engine(event, [model: engine["model"] || engine["name"], kind: engine["kind"], port: engine["port"]] ++ more)
  end

  # Started on first use, and not tied to whoever asked first.
  defp server do
    case GenServer.start(__MODULE__, nil, name: __MODULE__) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call({:ready, engine}, {asker, _}, s) do
    # Only one large model at a time, but not by cutting off another's answer, nor one that's held. It's
    # looked at again here, as someone may have taken it since: whoever asked then goes on waiting.
    reply =
      with :ok <- free(engine, asker) do
        if engine["name"], do: make_room(engine)
        if outdated?(engine, asker), do: Engine.halt(engine["port"], "its settings changed")

        with :ok <- fits(engine), do: serving(Engine.own(engine), engine)
      end

    {:reply, reply, s}
  end

  # By whose server is at its port, if any's there.
  defp serving(:ours, engine), do: used(engine, Engine.at(engine))

  # Ours, if it was started, can't have its port: it's stopped.
  defp serving(:theirs, engine) do
    Engine.halt(engine["port"], "something else is at its port")
    {:error, taken(Engine.at(engine))}
  end

  # Loading already, for another Whittle of yours, or starting now.
  defp serving(:not_yet, engine) do
    if Engine.launched(engine["port"]) == [] do
      at = now()

      with {:ok, _} = ready <- started(engine, at) do
        noted(:start, engine, load_ms: now() - at)
        ready
      end
    else
      with {:ok, _} = ready <- up(engine, Engine.at(engine), now() + @loading) do
        noted(:reuse, engine)
        ready
      end
    end
  end

  defp started(engine, at) do
    case launch(engine) do
      {:error, _} = error -> error
      _ -> up(engine, Engine.at(engine), at + @loading)
    end
  end

  defp launch(engine) do
    [program | args] = Engine.start(engine)
    log = Engine.log(engine["port"])
    File.mkdir_p!(Path.dirname(log))
    Engine.note(engine)
    Host.keep(Engine.serve_sh(), ["#{engine["port"]}", program | args], Engine.idle() * 60, log, Engine.env(engine))
  end

  # A large model that's running with settings it no longer has, and that nobody but `asker` is using.
  defp outdated?(engine, asker) do
    engine["name"] != nil and Engine.changed?(engine) and
      Enum.all?(Lease.held(engine["port"]), &Lease.mine?(&1, asker)) and
      Engine.own(engine) == :ours and not Engine.busy?(engine["port"])
  end

  # Stops the other large models Whittle started, by any Whittle of yours. `free/2` said nobody's using them.
  defp make_room(engine) do
    for {_, port} <- others(engine), do: Engine.halt(port, "only one large model runs at a time")
  end

  # Whether there's memory for it, once the others have stopped: `:ok`, or a hold. One that's
  # running has its already, and how much one takes is only known from its files.
  defp fits(%{"name" => name} = engine) when is_binary(name) do
    with need when need > 0 <- Engine.wants(engine),
         [] <- Engine.launched(engine["port"]),
         free when is_integer(free) and free < need <- Engine.memory_free() do
      {:hold, :memory, "It needs about #{Recipe.size(need)} of memory free, and this Mac has #{Recipe.size(free)}."}
    else
      _ -> :ok
    end
  end

  defp fits(_), do: :ok

  # The other large models Whittle started, by any Whittle of yours, running now.
  defp others(engine) do
    for {name, e} <- Whittle.Teacher.all(),
        name != engine["name"],
        Engine.start(e),
        e["port"] != engine["port"],
        Engine.launched(e["port"]) != [],
        do: {name, e["port"]}
  end

  # Whether the other large models can be stopped for it: `:ok`, `{:hold, what, why}` while someone uses
  # one, or an error if that's `asker` itself, who'd never let it go while it waits.
  defp free(%{"name" => name} = engine, asker) when is_binary(name) do
    Enum.find_value(others(engine), :ok, fn {other, port} ->
      held = Lease.held(port)

      cond do
        Enum.any?(held, &Lease.mine?(&1, asker)) ->
          {:error,
           "#{other} is in use by this same turn, and only one large model runs at a time, so #{name} wasn't started. " <>
             "Leave the model out to use #{other}."}

        held != [] ->
          {:hold, other, "#{other} is in use by #{hd(held)["what"]}, and only one large model runs at a time."}

        Engine.busy?(port) ->
          {:hold, other, "#{other} is still answering another request, and only one large model runs at a time."}

        true ->
          nil
      end
    end)
  end

  defp free(_, _), do: :ok

  defp busy, do: Application.get_env(:whittle, :busy_wait, @busy)

  # Waits for it to answer, or to stop. What it said last says why.
  defp up(engine, url, until) do
    port = engine["port"]

    case Engine.own(engine) do
      # What started it says so.
      :ours ->
        Engine.used(port)
        {:ok, url}

      :theirs ->
        Engine.halt(port, "something else is at its port")
        {:error, taken(url)}

      :not_yet ->
        cond do
          Engine.launched(port) == [] ->
            {:error, stopped(engine, url)}

          now() > until ->
            Engine.halt(port, "it took too long to start")
            {:error, "The model server took too long to start."}

          true ->
            Process.sleep(500)
            up(engine, url, until)
        end
    end
  end

  defp stopped(engine, url) do
    lines = engine["port"] |> Engine.log() |> File.read() |> elem(1) |> to_string() |> String.split("\n", trim: true)

    if "whittle: the server stopped (127)" in lines do
      "#{url} needs a program that isn't installed#{installed(engine["kind"])}"
    else
      said = lines |> Enum.reject(&String.starts_with?(&1, "whittle: ")) |> Enum.take(-3) |> Enum.join("\n")
      "The model server stopped: " <> said
    end
  end

  defp installed("mlx"), do: ". Run: whittle setup"
  defp installed(_), do: "."

  defp now, do: System.monotonic_time(:millisecond)
end
