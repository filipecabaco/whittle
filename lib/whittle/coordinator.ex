defmodule Whittle.Coordinator do
  @moduledoc """
  The one decision about which model takes a request, whichever way it came:
  `whittle run`, `whittle serve`'s `/ask`, an editor over ACP, or an agent over
  MCP. Each asks here once, and what's decided is passed along, so nothing
  further on guesses again.

  It's `Whittle.Decide.pick/2`, and then, when that leaves it to a larger model,
  a guess from what the request is like (`Whittle.Decide.words/1`). That guess
  is marked `:router`, as it's the least sure. Where there's a larger model to
  hand the request to (an editor's, or the agent asking), a guess like that
  isn't good enough, so those entries go without it.
  """
  alias Whittle.{Capabilities, Decide}

  defmodule Decision do
    @moduledoc """
    What was decided: `model`, or nil if it's for a larger one, what that
    `needs`, `why`, and where the answer came from, its `source`:

      * `:rule`: words that leave no doubt, as a model's model.json says
      * `:learned`: rules learned here (see `Whittle.Decider.Rules`)
      * `:laya`: the decider in use (see `Whittle.Decider`)
      * `:sort`: a small model asked which one it's for
      * `:claim`: a short request that's much like what one model's for,
        when nothing above was asked
      * `:router`: only a guess from what the request is like
      * `:none`: no small model takes it
    """
    defstruct model: nil, needs: "large", why: nil, source: :none
  end

  # Where there's a larger model to hand the request to.
  @sure [:acp, :mcp, :local_agent]

  @doc """
  Which model takes `request`, as a `Decision`. `ctx` is a keyword list:

    * `:entry`: which way it came, such as `:run`, `:serve`, `:acp`, `:mcp`
      or `:local_agent`. ACP and MCP, and the local agent, don't take a
      `:router` guess
    * `:router`: false to go without the `:router` guess, or true to take it,
      whatever the entry
    * `:exclude`: names of models not to use
    * `:data`: what the request is about. JSON goes to the model that picks
      from it, if there is one
    * `:sort`, `:decider`, `:claim` and `:learned`, as `Whittle.Decide.pick/2`
      takes them, and `:words`, in place of `Whittle.Decide.words/1`, for tests
  """
  def decide(request, ctx \\ []) do
    request = String.trim(request)

    case jq(ctx) do
      nil -> request |> Decide.pick(ctx) |> guessed(request, ctx) |> decision()
      jq -> decision(%{model: jq, why: "It's about JSON, which #{jq} picks from.", source: :rule})
    end
  end

  # What's attached is JSON, and there's a model to pick from it that may be used.
  defp jq(ctx) do
    with data when is_binary(data) <- ctx[:data],
         {:ok, x} when is_list(x) or is_map(x) <- JSON.decode(data),
         jq when is_binary(jq) <- Capabilities.name("jq"),
         false <- jq in List.wrap(ctx[:exclude]),
         do: jq,
         else: (_ -> nil)
  end

  # Left to a larger one, the one that says a few words may do, where a guess is good enough.
  defp guessed(%{model: nil} = d, request, ctx) do
    name = if router?(ctx), do: (ctx[:words] || (&Decide.words/1)).(request)

    if name && name not in List.wrap(ctx[:exclude]),
      do: %{model: name, why: "It's like what that's for.", source: :router},
      else: d
  end

  defp guessed(d, _, _), do: d

  defp router?(ctx), do: Keyword.get_lazy(ctx, :router, fn -> ctx[:entry] not in @sure end)

  defp decision(d), do: struct(Decision, Map.merge(Decide.of(d.model), Map.take(d, [:model, :why, :source])))
end
