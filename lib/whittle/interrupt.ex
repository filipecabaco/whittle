defmodule Whittle.Interrupt do
  @moduledoc """
  What Ctrl+C does to a command: it ends it, quietly.

  Packed, Ampoule hands Ctrl+C (and SIGTERM) to the VM as SIGTERM, whose
  default is `init:stop()`, a clean shutdown of a release. A command is still
  running then, so Erlang reports it as `Failed to eval: …`. Here SIGTERM ends
  Whittle at once instead, as a command that's interrupted does, with 130.
  Nothing needs stopping first: worker processes see their input close and
  exit, and model servers are kept on their own (see `Whittle.Host`).
  """
  @behaviour :gen_event

  @doc "Takes over SIGTERM from Erlang's default handler, once."
  def install do
    handlers = :gen_event.which_handlers(:erl_signal_server)

    cond do
      __MODULE__ in handlers -> :ok
      :erl_signal_handler in handlers -> :gen_event.swap_handler(:erl_signal_server, {:erl_signal_handler, []}, {__MODULE__, []})
      true -> :gen_event.add_handler(:erl_signal_server, __MODULE__, [])
    end

    :ok
  catch
    _, _ -> :ok
  end

  @impl true
  def init(_), do: {:ok, nil}

  @doc """
  Has `fun` run when Ctrl+C ends Whittle, before it does, for at most a
  second: `whittle tui` puts the screen back with it. `nil` forgets it.
  """
  def on_stop(fun) when is_function(fun, 0) or is_nil(fun), do: :persistent_term.put({__MODULE__, :on_stop}, fun)

  @impl true
  def handle_event(:sigterm, state) do
    if fun = :persistent_term.get({__MODULE__, :on_stop}, nil) do
      task = Task.async(fn -> fun.() end)
      Task.yield(task, 1_000) || Task.shutdown(task, :brutal_kill)
    end

    IO.write(:stderr, "\n")
    System.halt(130)
    {:ok, state}
  end

  # Others as Erlang's own handler does them.
  def handle_event(:sigquit, state) do
    :erlang.halt()
    {:ok, state}
  end

  def handle_event(_, state), do: {:ok, state}

  @impl true
  def handle_call(_, state), do: {:ok, :ok, state}
end
