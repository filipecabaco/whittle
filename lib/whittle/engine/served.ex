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
  `Whittle.Engine.Lease`). If that takes longer than `@busy` allows, the new
  one isn't started, and that's said. One held by whoever asks for another
  would never be let go, so that's said at once. A server you run is never
  stopped.

  A large model whose settings have changed since it was started is started
  again when it's next wanted, unless someone else is using it.
  """
  use GenServer
  alias Whittle.{Engine, Engine.Lease, Host}

  # Loading one can take a while.
  @loading 10 * 60_000
  # How long another large model's answer is waited for before saying it's busy.
  @busy 2 * 60_000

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

  # One is started at a time, so another may be loading first. A hold on
  # another is waited out here, so nobody else waits behind it.
  defp start(engine) do
    with :ok <- unheld(engine, self(), now() + busy()) do
      GenServer.call(server(), {:ready, engine}, @loading + busy() + 30_000)
    end
  catch
    :exit, _ -> {:error, "The model server took too long to start."}
  end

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
    url = Engine.at(engine)
    port = engine["port"]

    # Only one large model at a time, but not by cutting off another's answer, nor one that's held.
    with :ok <- unheld(engine, asker, now()),
         :ok <- if(engine["name"], do: make_room(engine), else: :ok) do
      if outdated?(engine, asker), do: Engine.halt(port, "its settings changed")

      case Engine.own(engine) do
        :ours ->
          {:reply, used(engine, url), s}

        :theirs ->
          # Ours, if it was started, can't have its port: it's stopped.
          Engine.halt(port, "something else is at its port")
          {:reply, {:error, taken(url)}, s}

        :not_yet ->
          # Loading already, for another Whittle of yours, or starting now.
          if Engine.launched(port) == [] do
            at = now()

            case launch(engine) do
              {:error, _} = error ->
                {:reply, error, s}

              _ ->
                ready = up(engine, url, at + @loading)
                if match?({:ok, _}, ready), do: noted(:start, engine, load_ms: now() - at)
                {:reply, ready, s}
            end
          else
            ready = up(engine, url, now() + @loading)
            if match?({:ok, _}, ready), do: noted(:reuse, engine)
            {:reply, ready, s}
          end
      end
    else
      error -> {:reply, error, s}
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

  # Stops the other large models Whittle started, by any Whittle of yours, once
  # each has finished its answer. One still answering after `@busy` is left be.
  defp make_room(engine) do
    others = others(engine)

    case Enum.find(others, fn {_, port} -> not idle?(port, now() + busy()) end) do
      nil ->
        Enum.each(others, fn {_, port} -> Engine.halt(port, "only one large model runs at a time") end)

      {name, _} ->
        {:error,
         "#{name} is still answering another request, and only one large model runs at a time, " <>
           "so #{engine["name"]} wasn't started. Try again once it's done, or stop it with: whittle engine stop"}
    end
  end

  # The other large models Whittle started, by any Whittle of yours, running now.
  defp others(engine) do
    for {name, e} <- Whittle.Teacher.all(),
        name != engine["name"],
        Engine.start(e),
        e["port"] != engine["port"],
        Engine.launched(e["port"]) != [],
        do: {name, e["port"]}
  end

  # Waits, up to `until`, while another large model is held. One `asker` holds
  # itself would never be let go while it waits, so that's said at once.
  defp unheld(%{"name" => name} = engine, asker, until) when is_binary(name) do
    case Enum.find_value(others(engine), fn {other, port} -> if (held = Lease.held(port)) != [], do: {other, held} end) do
      nil ->
        :ok

      {other, held} ->
        cond do
          Enum.any?(held, &Lease.mine?(&1, asker)) ->
            {:error, in_use_here(other, name)}

          now() > until ->
            {:error, in_use(other, hd(held), name)}

          true ->
            Process.sleep(1000)
            unheld(engine, asker, until)
        end
    end
  end

  defp unheld(_, _, _), do: :ok

  defp in_use(other, lease, name) do
    "#{other} is in use by #{lease["what"]}, and only one large model runs at a time, so #{name} wasn't started. " <>
      "Try again once it's done, or stop it with: whittle engine stop"
  end

  defp in_use_here(other, name) do
    "#{other} is in use by this same turn, and only one large model runs at a time, so #{name} wasn't started. " <>
      "Leave the model out to use #{other}."
  end

  defp idle?(port, until) do
    cond do
      not Engine.busy?(port) ->
        true

      now() > until ->
        false

      true ->
        Process.sleep(1000)
        idle?(port, until)
    end
  end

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
