defmodule Whittle.Coordinator.Rungs do
  @moduledoc """
  What runs a decided model for `Whittle.Coordinator.answer/2`, a size at a time.

  Each is given the request, the model and the context, and returns
  `{:ok, text, %{size, verified}}`, `{:wrong, why, %{size}}`,
  `{:propose, plan, %{size}}` or `{:error, why}`. `verified` is only true when
  a program checked the answer and could have told it was wrong.

  Text models and writers go up their own ladder, as `Whittle.Ladder.run/3`
  does, which notes each size for `whittle retro`. Models that run commands,
  chains and Whittle's own tools are asked as `Whittle.Desk.look/4` asks them,
  with the person there to agree: what only looks runs, and a command that
  changes something, or goes online, comes back unrun, as a `plan` to put to
  the person. What a program works out from what the model read, as for the
  time, reminders and web addresses, is verified. Other kinds are asked as
  `Whittle.Runner.ask/2` asks them. A command that's only written, as
  shell-helper writes one, is never verified: that it parses says nothing of
  whether it does what was asked.

  `ctx[:desk]` is options for `Whittle.Desk.look/4`, and `ctx[:ask]` is in
  place of `Whittle.Runner.ask/2`, for tests.
  """
  alias Whittle.{Capabilities, Desk, Ladder, Runner, Talk, Writer}

  @laddered ["text", "writer"]
  @desk ["cli", "chain", "tool"]

  @doc "The model at its own size, after any smaller ones its ladder says to try."
  def small(request, %{"kind" => kind} = model, _ctx) when kind in @laddered, do: climbed(model, request)

  def small(request, %{"kind" => kind} = model, ctx) when kind in @desk do
    {text, data} = if kind == "cli" and ctx[:data], do: {"#{request}\n\n#{ctx[:data]}", nil}, else: {request, ctx[:data]}

    case Desk.look(text, model["name"], data, [propose: true] ++ (ctx[:desk] || [])) do
      {:ok, text} -> {:ok, text, %{size: size(model), verified: checked?(model)}}
      {:propose, plan} -> {:propose, plan, %{size: size(model)}}
      {:error, why} -> {:error, why}
    end
  end

  def small(request, model, ctx) do
    case (ctx[:ask] || (&Runner.ask/2)).(request, model: model["name"], data: ctx[:data]) do
      {:ok, %{answer: text}} -> {:ok, text, %{size: size(model), verified: model["kind"] != "command" and Ladder.telling?(model)}}
      {:error, why} -> {:error, why}
    end
  end

  @doc """
  How far an answer from `model` can be trusted: `:checked` by a program,
  `:looked` up by a command, which a model chose, `:suggested`, a command
  nothing has run, or `:unchecked`, a model's own words.
  """
  def how(_, true), do: :checked
  def how(%{"kind" => kind}, _) when kind in ["cli", "tool"], do: :looked
  def how(%{"kind" => "command"}, _), do: :suggested
  def how(_, _), do: :unchecked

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

  # A command's output is only what the model picked, unless a program worked out what to run.
  defp checked?(%{"kind" => "cli"} = model), do: Capabilities.settled?(model)
  defp checked?(model), do: Ladder.telling?(model)

  # One whose commands a program works out needs no model at all.
  defp size(%{"kind" => "cli"} = model), do: if(Capabilities.settled?(model), do: "none", else: model["size"] || "tiny")
  defp size(model), do: model["size"] || "tiny"
  defp index(size), do: Enum.find_index(Ladder.sizes(), &(&1 == size)) || -1
end
