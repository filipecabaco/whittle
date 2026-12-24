defmodule Whittle.Runner do
  @moduledoc "Answers requests with small models. Keeps one model process open once it's needed, and takes requests in turn."
  use GenServer
  alias Whittle.{Coordinator, Decide, Harness, Look, Missed, Models, Own, Shell, Talk, Worker, Writer}

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Options: :model, to skip picking one, :decision, what `Whittle.Coordinator`
  already decided, so it isn't decided again, and :data, a sample of what the
  request is about. Without either, it's decided as `whittle run --why` says.
  The answer is only text; nothing here runs it.
  """
  def ask(request, opts \\ []) do
    Whittle.Stats.span("run", &ran/1, fn -> asked(request, opts) end)
  end

  # Whose time it was, as noted for `whittle stats`.
  defp ran({:ok, %{model: model}}), do: [model: model, size: "tiny"]
  defp ran(_), do: []

  defp asked(request, opts) do
    cond do
      opts[:model] ->
        GenServer.call(__MODULE__, {:ask, request, opts}, 120_000)

      text = Look.asked(request) ->
        {:ok, %{model: "looks", answer: text}}

      text = Own.asked(request) ->
        {:ok, %{model: "whittle", answer: text}}

      name = decided(request, opts).model ->
        GenServer.call(__MODULE__, {:ask, request, Keyword.put(opts, :model, name)}, 120_000)

      true ->
        missed(request)
    end
  end

  # In the caller, as sorting is a call to the runner itself.
  defp decided(request, opts), do: opts[:decision] || Coordinator.decide(request, entry: :serve, sort: &sort/1)

  @doc "Starts it, if it isn't already. It only opens a model process once one's needed."
  def started do
    if Process.whereis(__MODULE__) == nil, do: GenServer.start(__MODULE__, [], name: __MODULE__)
    :ok
  end

  @doc """
  Runs `fun` with the model process it keeps, as `Whittle.Worker.with/1` does
  with one of its own, so the model needn't load again. One job at a time.
  """
  def with(fun) do
    case GenServer.call(__MODULE__, {:with, fun}, :infinity) do
      {:ran, result} -> result
      {:raised, kind, reason, stack} -> :erlang.raise(kind, reason, stack)
      error -> error
    end
  end

  @doc "Which model something's for, by asking a small one: nil for none, or `:unsorted` if that can't be done."
  def sort(request) do
    # An iPhone has no worker to keep: its models are the app's servers (see `Whittle.Worker`).
    if Whittle.Device.phone?() do
      with {:error, _} <- Worker.with(&Decide.sort(&1, request)), do: :unsorted
    else
      kept_sort(request)
    end
  end

  defp kept_sort(request) do
    started()

    # From a job it's running, it would only wait on itself.
    if Process.whereis(__MODULE__) != self(), do: GenServer.call(__MODULE__, {:sort, request}, 6_000), else: :unsorted
  catch
    :exit, _ -> :unsorted
  end

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    {:ok, %{port: nil}}
  end

  @impl true
  def handle_call({:ask, request, opts}, _, s) do
    with {:ok, model} <- Models.get(opts[:model]),
         {:ok, port} <- worker(s.port) do
      {:reply, reply(opts[:model], answer(port, model, request, opts[:data])), %{s | port: port}}
    else
      error -> {:reply, error, s}
    end
  end

  def handle_call({:sort, request}, _, s) do
    case worker(s.port) do
      {:ok, port} -> {:reply, Decide.sort(port, request), %{s | port: port}}
      _ -> {:reply, :unsorted, s}
    end
  end

  def handle_call({:with, fun}, _, s) do
    case worker(s.port) do
      {:ok, port} ->
        ran =
          try do
            {:ran, fun.(port)}
          catch
            kind, reason -> {:raised, kind, reason, __STACKTRACE__}
          end

        {:reply, ran, %{s | port: port}}

      error ->
        {:reply, error, s}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, _}}, %{port: port} = s), do: {:stop, :model_process_stopped, s}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s), do: Worker.close(s.port)

  # Started once something needs answering, and again if it stopped while it was.
  defp worker(nil), do: Worker.open()
  defp worker(port) when is_port(port), do: if(Port.info(port), do: {:ok, port}, else: Worker.open())
  defp worker(kept), do: {:ok, kept}

  defp reply(name, {:ok, answer}), do: {:ok, %{model: name, answer: answer}}
  defp reply(_, error), do: error

  defp input(request, nil), do: "Request: #{request}"
  defp input(request, data), do: "#{data}\n\nRequest: #{request}"

  defp about(request, data) when data in [nil, ""], do: request
  defp about(request, data), do: "#{request}\n\n#{data}"

  # Failing to note it shouldn't hide the answer.
  defp missed(request) do
    Whittle.Stats.saw(:missed, why: "No small model is right for this.")
    Missed.add(request)

    case Missed.draft_for(request) do
      nil -> {:error, "No small model is right for this. Whittle has noted it."}
      name -> {:error, "No small model is right for this yet, but #{name} may be when it's built. Whittle has noted it."}
    end
  rescue
    _ -> {:error, "No small model is right for this."}
  end

  # Each kind has its own way to ask and check.
  defp answer(_, %{"kind" => "cli"}, request, _),
    do: {:error, "Run it with: whittle run \"#{request}\""}

  defp answer(_, %{"kind" => "chain"}, request, _),
    do: {:error, "It's a chain of models. Run it with: whittle run \"#{request}\""}

  defp answer(_, %{"kind" => "tool"} = model, _, _), do: {:error, "Use #{model["name"]} with: #{model["use"]}"}
  # What it's about, such as a page a chain's step before fetched, comes after what's asked,
  # as it would if typed after the colon, so its checks hold the answer to it.
  defp answer(port, %{"kind" => "text"} = model, request, data), do: Talk.say(port, model, about(request, data))

  defp answer(port, %{"kind" => "writer"} = model, request, data), do: Writer.say(port, model, about(request, data))

  defp answer(port, %{"kind" => "command"} = model, request, data) do
    fields = %{
      model: Models.base(model),
      adapter: Models.adapter(model),
      instructions: Shell.instructions(),
      examples: Shell.examples()
    }

    case Harness.run(Harness.of(model), input(request, data), Harness.asking(port, fields)) do
      {:ok, command, _} -> {:ok, command}
      {:wrong, _, why, _} -> {:error, "#{model["name"]} couldn't answer this (#{why})."}
      error -> error
    end
  end
end
