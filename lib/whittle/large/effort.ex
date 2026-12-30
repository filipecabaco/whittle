defmodule Whittle.Large.Effort do
  @moduledoc """
  How much a large model thinks before it answers, on one scale for every
  model: `none`, `low`, `medium`, `high`, `xhigh`. How a level is sent
  depends on the model:

    * a model whose recipe has `effort` levels (`Whittle.Large.Recipe`), such
      as Muse Glimmer, is sent `reasoning_effort`, as the request's own field
      and in `chat_template_kwargs`. A level it doesn't have is sent as the
      nearest it has, the lower one on a tie, so `none` is its lowest
    * a model on MLX, such as Qwen, only thinks or doesn't:
      `chat_template_kwargs.enable_thinking` is false for `none`, else true
    * any other is sent `enable_thinking` the same way, and
      `reasoning_effort` as it's given, unless it's `none`

  Whittle's own work (writing examples, building models, `whittle eval
  make`) asks for the lowest. Answering a person or an agent (`whittle run`,
  ACP, `/v1`) uses the model's default: the one set with `whittle large
  effort NAME LEVEL`, kept on its entry in `engines.json` as `effort`, or else
  `medium` for a model with levels and `none` for the rest, as Whittle has
  always asked Qwen. The levels a model has are kept on its entry too, as
  `thinking`, from its recipe.
  """

  @scale ~w(none low medium high xhigh)
  @person "medium"

  @doc "Whittle's scale, lowest first."
  def scale, do: @scale

  @doc "Whether `level` is on the scale."
  def level?(level), do: level in @scale

  @doc "Where a level is on the scale: 0 for none."
  def rank(level), do: Enum.find_index(@scale, &(&1 == level))

  @doc """
  How the model `engine` is told: `{:levels, levels}`, lowest first,
  `:switch`, on or off, or `:unknown`.
  """
  def way(%{"thinking" => %{"levels" => [_ | _] = levels}}), do: {:levels, levels}
  def way(%{"kind" => "mlx"}), do: :switch
  def way(_), do: :unknown

  @doc "Whether it can be told how much to think: it has levels, or thinks or doesn't."
  def settable?(engine), do: way(engine) != :unknown

  @doc """
  Whether the orchestrator may say how much the large model thinks first:
  when the default, or any of `large` it may choose between (as
  `Whittle.Large.Choice.offered/1` gives them), can be told.
  """
  def offered?(large \\ []) do
    names = [Whittle.Teacher.default() | Enum.map(large, & &1.name)]
    Enum.any?(names, &(&1 && settable?(Whittle.Teacher.engine(&1))))
  rescue
    _ -> false
  end

  @doc "The level a model with `levels` is sent for `level`: the nearest it has, the lower on a tie."
  def nearest(level, levels), do: Enum.min_by(levels, &{abs(rank(&1) - rank(level)), rank(&1)})

  @doc "The lowest it can be asked for, as Whittle's own work asks."
  def lowest(engine) do
    case way(engine) do
      {:levels, [first | _]} -> first
      _ -> "none"
    end
  end

  @doc """
  What it's asked with for a person or an agent, unless they say: the
  level set for it, else `medium` for a model with levels, else `none`.
  """
  def default(engine), do: set(engine) || made(engine)

  @doc "The level set for it with `whittle large effort`, or nil."
  def set(%{"effort" => level}) when level in @scale, do: level
  def set(_), do: nil

  # Whittle's default for a person, when nobody set one.
  defp made(engine) do
    case way(engine) do
      {:levels, levels} -> nearest(@person, levels)
      _ -> "none"
    end
  end

  @doc """
  The fields that ask `engine` for `level`, to merge into a chat request, with
  string keys: `reasoning_effort` and `chat_template_kwargs`.
  """
  def fields(engine, level) do
    case way(engine) do
      {:levels, levels} ->
        sent = nearest(level, levels)
        %{"reasoning_effort" => sent, "chat_template_kwargs" => %{"reasoning_effort" => sent}}

      :switch ->
        %{"chat_template_kwargs" => %{"enable_thinking" => level != "none"}}

      :unknown when level == "none" ->
        %{"chat_template_kwargs" => %{"enable_thinking" => false}}

      :unknown ->
        %{"reasoning_effort" => level, "chat_template_kwargs" => %{"enable_thinking" => true}}
    end
  end

  @doc """
  `fields/2`, with the date the chat began. Some models' templates, such as Glimmer's, put today's at the very
  top, so at midnight its server would read the whole chat again. A template without one takes no notice, and a
  server Whittle doesn't start isn't sent it.
  """
  def dated(fields, %{"kind" => kind}, day) when kind in ~w(splash llama.cpp) and is_binary(day),
    do: Map.update(fields, "chat_template_kwargs", %{"current_date" => day}, &Map.put(&1, "current_date", day))

  def dated(fields, _, _), do: fields

  @doc """
  Whether `engine` is asked the same way at levels `a` and `b`, as a model
  with levels is at two that are sent as the same one. Never for nil, a level
  that wasn't kept.
  """
  def same?(engine, a, b) when is_binary(a) and is_binary(b), do: fields(engine, a) == fields(engine, b)
  def same?(_, _, _), do: false

  @doc "`level`, said for `engine`: as it's sent, if that's another level, such as \"none (sent as low)\"."
  def said(engine, level) do
    case way(engine) do
      {:levels, levels} -> if (sent = nearest(level, levels)) != level, do: "#{level} (sent as #{sent})", else: level
      :switch -> if level == "none", do: "none (it doesn't think first)", else: "#{level} (it thinks first)"
      :unknown -> level
    end
  end

  @doc """
  A chat request from a client, such as one to `/v1`, asking `engine` for
  `level` unless the client said how much itself, which is then sent as
  `engine` takes it. `{body, level, by}`: `by` is `"client"` when the client
  said, else `"given"`. A level the client gave that isn't on the scale, or
  `enable_thinking` alone to a model Whittle can't tell the way of, is passed
  on as it is.
  """
  def request(body, engine, level) do
    case asked(body) do
      nil ->
        {merge(body, fields(engine, level)), level, "given"}

      {:level, asked} ->
        {merge(body, fields(engine, asked)), asked, "client"}

      {:on, on} ->
        case way(engine) do
          :unknown ->
            {body, if(on, do: nil, else: "none"), "client"}

          _ ->
            asked = if on, do: on_level(engine), else: "none"
            {merge(body, fields(engine, asked)), asked, "client"}
        end

      {:other, _} ->
        kwargs = kwargs(body)

        body =
          if is_map_key(kwargs, "enable_thinking"),
            do: body,
            else: Map.put(body, "chat_template_kwargs", Map.put(kwargs, "enable_thinking", true))

        {body, nil, "client"}
    end
  end

  @doc "Whether a client's chat request says how much to think first, itself."
  def asked?(body), do: asked(body) != nil

  # Thinking on, with no level said: its default, unless that's none.
  defp on_level(engine), do: if((d = default(engine)) == "none", do: @person, else: d)

  # What the client asked for, if anything: a level, on or off, or a level Whittle doesn't know.
  defp asked(body) do
    kwargs = kwargs(body)
    effort = body["reasoning_effort"] || kwargs["reasoning_effort"]
    on = Enum.find([body["enable_thinking"], kwargs["enable_thinking"]], &is_boolean/1)

    cond do
      effort in @scale -> {:level, effort}
      # OpenAI's lowest.
      effort == "minimal" -> {:level, "low"}
      is_binary(effort) -> {:other, effort}
      is_boolean(on) -> {:on, on}
      true -> nil
    end
  end

  defp kwargs(body), do: if(is_map(body["chat_template_kwargs"]), do: body["chat_template_kwargs"], else: %{})

  defp merge(body, fields) do
    Enum.reduce(fields, body, fn
      {"chat_template_kwargs", more}, b -> Map.put(b, "chat_template_kwargs", Map.merge(kwargs(b), more))
      {k, v}, b -> Map.put(b, k, v)
    end)
  end
end
