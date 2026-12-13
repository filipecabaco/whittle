defmodule Whittle.Coordinator.Rungs do
  @moduledoc """
  What runs a decided model for `Whittle.Coordinator.answer/2`, a size at a time.

  Each is given the request, the model and the context, and returns
  `{:ok, text, %{size, verified}}`, `{:wrong, why, %{size}}` or `{:error, why}`.
  `verified` is only true when a program checked the answer and could have
  told it was wrong.

  Text models and writers go up their own ladder, as `Whittle.Ladder.run/3`
  does, which notes each size for `whittle retro`. Other kinds are asked as
  `Whittle.Runner.ask/2` asks them.
  """
  alias Whittle.{Ladder, Runner, Talk, Writer}

  @laddered ["text", "writer"]

  @doc "The model at its own size, after any smaller ones its ladder says to try."
  def small(request, %{"kind" => kind} = model, _ctx) when kind in @laddered, do: climbed(model, request)

  def small(request, model, ctx) do
    case Runner.ask(request, model: model["name"], data: ctx[:data]) do
      {:ok, %{answer: text}} -> {:ok, text, %{size: size(model), verified: Ladder.telling?(model)}}
      {:error, why} -> {:error, why}
    end
  end

  @doc "The same model at medium size. Only for those a ladder can take."
  def medium(request, %{"kind" => kind} = model, _ctx) when kind in @laddered,
    do: model |> Ladder.at("medium") |> Map.put("ladder", []) |> climbed(request)

  def medium(_, model, _), do: {:error, "#{model["name"]} has no medium size"}

  @doc "Whether the medium size may be tried: it's larger, and a program can tell when it's wrong."
  def medium?(%{"kind" => kind} = model) when kind in @laddered,
    do: index(size(model)) < index("medium") and Ladder.telling?(model)

  def medium?(_), do: false

  # Which size answered is only known inside, so it's noted there.
  defp climbed(model, request) do
    Runner.started()

    Runner.with(fn port ->
      write = fn m ->
        Process.put(__MODULE__, size(m))
        written(port, m, request)
      end

      {Ladder.run(model, request, write), Process.delete(__MODULE__)}
    end)
    |> told(model)
  catch
    :exit, why -> {:error, "the model process stopped: #{inspect(why)}"}
  end

  defp written(port, %{"kind" => "writer"} = m, request), do: Writer.write(port, m, request)
  defp written(port, m, request), do: Talk.write(port, m, request)

  defp told({{:ok, text, info}, size}, model),
    do: {:ok, text, %{size: size, verified: info.unchecked == [] and Ladder.telling?(model)}}

  defp told({{:wrong, _, why, _}, size}, _), do: {:wrong, why, %{size: size}}
  defp told({{:error, why}, _}, _), do: {:error, why}
  defp told({other, _}, _), do: {:error, inspect(other)}
  defp told(other, _), do: other

  defp size(model), do: model["size"] || "tiny"
  defp index(size), do: Enum.find_index(Ladder.sizes(), &(&1 == size)) || -1
end
