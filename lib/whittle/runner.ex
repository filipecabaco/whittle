defmodule Whittle.Runner do
  @moduledoc "Answers requests with micro models. Keeps one model process open once it's needed, and takes requests in turn."
  use GenServer
  alias Whittle.{Decide, Harness, Look, Missed, Models, Router, Shell, Talk, Worker, Writer}

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Options: :model, to skip the router, and :data, a sample of what the request is about.
  The answer is only text; nothing here runs it.
  """
  def ask(request, opts \\ []), do: GenServer.call(__MODULE__, {:ask, request, opts}, 120_000)

  @doc "Which model something's for, by asking a small one. Nil if that can't be done."
  def sort(request) do
    if Process.whereis(__MODULE__) == nil, do: GenServer.start(__MODULE__, [], name: __MODULE__)
    GenServer.call(__MODULE__, {:sort, request}, 6_000)
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    {:ok, fresh(%{port: nil, seen: nil})}
  end

  @impl true
  def handle_call({:ask, request, opts}, from, s) do
    case opts[:model] == nil && Look.asked(request) do
      text when is_binary(text) -> {:reply, {:ok, %{model: "looks", answer: text}}, s}
      _ -> pick(request, opts, from, fresh(s))
    end
  end

  def handle_call({:sort, request}, _, s) do
    case worker(s.port) do
      {:ok, port} -> {:reply, Decide.sort(port, request), %{s | port: port}}
      _ -> {:reply, nil, s}
    end
  end

  defp pick(request, opts, _, s) do
    with {:ok, name} <- choose(s.router, request, opts),
         {:ok, model} <- Models.get(name),
         {:ok, port} <- worker(s.port) do
      {:reply, reply(name, answer(port, model, request, opts[:data])), %{s | port: port}}
    else
      error -> {:reply, error, s}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, _}}, %{port: port} = s), do: {:stop, :model_process_stopped, s}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s), do: Worker.close(s.port)

  # Started once something needs answering.
  defp worker(nil), do: Worker.open()
  defp worker(port), do: {:ok, port}

  defp reply(name, {:ok, answer}), do: {:ok, %{model: name, answer: answer}}
  defp reply(_, error), do: error

  # The router is rebuilt when a model, or what's known about one, changes.
  defp fresh(s) do
    seen =
      for file <- Path.wildcard(Path.join(Models.home(), "models/*/{model.json,requests.txt,practice.jsonl}")),
          {:ok, stat} <- [File.stat(file)],
          do: {file, stat.mtime, stat.size}

    if seen == s.seen, do: s, else: Map.merge(s, %{router: Router.build(), seen: seen})
  end

  defp input(request, nil), do: "Request: #{request}"
  defp input(request, data), do: "#{data}\n\nRequest: #{request}"

  defp choose(router, request, opts) do
    if opts[:model] do
      {:ok, opts[:model]}
    else
      case Router.pick(router, Router.text(request, opts[:data])) do
        {nil, _} -> missed(request)
        {name, _} -> {:ok, name}
      end
    end
  end

  # Failing to note it shouldn't hide the answer.
  defp missed(request) do
    Missed.add(request)

    case Missed.draft_for(request) do
      nil -> {:error, "No micro model is right for this. Whittle has noted it."}
      name -> {:error, "No micro model is right for this yet, but #{name} may be when it's built. Whittle has noted it."}
    end
  rescue
    _ -> {:error, "No micro model is right for this."}
  end

  # Each kind has its own way to ask and check.
  defp answer(_, %{"kind" => "cli"}, request, _), do: {:error, "Run it with: whittle do \"#{request}\""}
  defp answer(_, %{"kind" => "tool"} = model, _, _), do: {:error, "Use #{model["name"]} with: #{model["use"]}"}
  defp answer(port, %{"kind" => "text"} = model, request, _), do: Talk.say(port, model, request)

  defp answer(port, %{"kind" => "writer"} = model, request, _), do: Writer.say(port, model, request)

  defp answer(port, %{"kind" => "command"} = model, request, data) do
    fields = %{
      model: model["base"],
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
