defmodule Whittle.Orchestrator.Server do
  @moduledoc """
  The orchestrator's medium model: `mlx_lm.server` with Whittle's medium base,
  at a port of its own, started by Whittle when it's wanted and stopped once
  it's unused, as the large models are (see `Whittle.Engine.Served`). It isn't
  a large model, so it neither stops one nor is stopped by one.

  An adapter in `~/.whittle/orchestrator/adapter/` (`adapter_config.json` and
  `adapters.safetensors`, as `mlx_lm.lora` writes them) is loaded with it, when
  there is one, as `whittle orchestrator teach` writes it (see
  `Whittle.Orchestrator.Teach`), or else the shared one in
  `~/.whittle/orchestrator/shared/`, if it fits these specialists (see
  `Whittle.Shared`); `Whittle.Orchestrator.Teach.in_use/0` says which. A server
  already loaded keeps what it started with, so teaching stops it; after an
  adapter put there by hand: `whittle engine stop`.
  """
  alias Whittle.{Engine, Engine.OpenAI, Engine.Served, Models}

  @port 8089
  # Enough for a few tool calls, or a sentence or two.
  @most_tokens 400

  @doc "Its port."
  def port, do: @port

  @doc "Where an adapter taught for it here is kept."
  def adapter, do: Path.join([Models.home(), "orchestrator", "adapter"])

  @doc "Whether there's an adapter to load, taught here or shared."
  def adapter?, do: Whittle.Orchestrator.Teach.in_use() != nil

  @doc """
  What runs it, as `Whittle.Engine` takes it: with the adapter in use, or
  with `adapter`, a folder, or nil for none, as it's scored.
  """
  def engine(adapter \\ :installed) do
    model = Models.base(%{"size" => "medium"})
    adapter = if adapter == :installed, do: Whittle.Orchestrator.Teach.in_use(), else: adapter

    %{"kind" => "mlx", "model" => model, "port" => @port, "hub" => Engine.hub(model), "adapter" => adapter}
    |> Map.reject(fn {_, v} -> v == nil end)
  end

  @doc "Stops it, so it's loaded again, with whatever adapter is there, next time."
  def stop, do: Served.stop(engine())

  @doc """
  Its reply to `messages`, offered `tools`, waiting at most `wait` ms:
  `{:ok, %{text, calls}}`, each call `%{id, name, arguments}`, or `{:error, why}`.
  Without thinking first, as Whittle asks Qwen. `opts`: `:adapter`, as for
  `engine/1`. A server already loaded keeps its own, so stop it first.
  """
  def chat(messages, tools, wait, opts \\ []) do
    with {:ok, url} <- Served.ready(engine(Keyword.get(opts, :adapter, :installed))) do
      # "default_model" is the one it was started with, and its adapter with it.
      body = %{model: "default_model", messages: messages, tools: tools, max_tokens: @most_tokens}

      case OpenAI.chat(url, body, receive_timeout: max(wait, 1000)) do
        {:ok, reply} -> {:ok, said(reply)}
        error -> error
      end
    end
  end

  @doc false
  # What it said, and the tools it called, with their arguments as an object.
  def said(reply) do
    message = get_in(reply, ["choices", Access.at(0), "message"]) || %{}

    calls =
      for {c, i} <- Enum.with_index(List.wrap(message["tool_calls"])), is_map(c) do
        f = c["function"] || %{}
        %{id: c["id"] || "call-#{i}", name: f["name"], arguments: arguments(f["arguments"])}
      end

    %{text: message["content"] |> to_string() |> String.replace(~r|<think>.*?</think>|s, "") |> String.trim(), calls: calls}
  end

  defp arguments(%{} = args), do: args
  defp arguments(nil), do: %{}

  defp arguments(text) when is_binary(text) do
    case JSON.decode(text) do
      {:ok, %{} = args} -> args
      _ -> {:bad, text}
    end
  end

  defp arguments(other), do: {:bad, inspect(other)}
end
