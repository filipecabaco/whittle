defmodule Whittle.Service.Kept do
  @moduledoc """
  Large tool results kept out of what `whittle serve` passes to a large model,
  behind refs it reads again with `expand` (see `Whittle.Refs`).

  A tool's result over `Refs.threshold/0` characters is given as a ref once
  it's older than the person's last `turns/0` messages. The latest turns are
  passed as they are. The same result is always written the same way, byte for
  byte, and once it's old enough it's written that way in every later request,
  so a prompt cache keeps matching.

  `expand` is added at the end of the tools whenever the request has tools or
  holds a ref. The model's calls to it are answered here, in a hidden loop
  (`answer/2`), and the client only sees the answer that comes after.
  """
  alias Whittle.Refs

  # The person's last messages, and all that came after them, are passed as they are.
  @turns 2
  # The most times the model reads a ref before it answers.
  @rounds 3

  def turns, do: @turns
  def rounds, do: @rounds

  @doc """
  The body to pass on, and whether `expand` was added to it. A client with its
  own tool called expand gets its body back as it was.
  """
  def prepare(body) do
    if Enum.any?(tools(body), &(name(&1) == "expand")) do
      {body, false}
    else
      body = Map.update!(body, "messages", &rewritten/1)

      if tools(body) != [] or Enum.any?(body["messages"], &ref?/1),
        do: {Map.put(body, "tools", tools(body) ++ [tool()]), true},
        else: {body, false}
    end
  end

  @doc "The expand tool, as an OpenAI function."
  def tool do
    %{name: name, description: description, parameters: parameters} = Refs.tool()
    %{type: "function", function: %{name: name, description: description, parameters: parameters}}
  end

  defp tools(body), do: if(is_list(body["tools"]), do: body["tools"], else: [])
  defp name(%{"function" => %{"name" => name}}), do: name
  defp name(_), do: nil

  # Only tool results before the person's last @turns messages.
  defp rewritten(messages) when is_list(messages) do
    users = for {%{"role" => "user"}, i} <- Enum.with_index(messages), do: i

    case Enum.reverse(users) |> Enum.drop(@turns - 1) do
      [cut | _] ->
        named = names(messages)

        messages
        |> Enum.with_index()
        |> Enum.map(fn
          {%{"role" => "tool"} = m, i} when i < cut -> kept(m, named[m["tool_call_id"]])
          {m, _} -> m
        end)

      [] ->
        messages
    end
  end

  defp rewritten(messages), do: messages

  # Each call's tool, by its id, so a ref says which tool it came from.
  defp names(messages) do
    for %{"role" => "assistant", "tool_calls" => [_ | _] = calls} <- messages,
        %{"id" => id, "function" => %{"name" => name}} when is_binary(id) and is_binary(name) <- calls,
        into: %{},
        do: {id, name}
  end

  defp kept(%{"content" => text} = m, source) when is_binary(text), do: %{m | "content" => maybe(text, source)}

  defp kept(%{"content" => [_ | _] = parts} = m, source) do
    %{
      m
      | "content" =>
          Enum.map(parts, fn
            %{"type" => "text", "text" => t} = p when is_binary(t) -> %{p | "text" => maybe(t, source)}
            p -> p
          end)
    }
  end

  defp kept(m, _), do: m

  defp maybe(text, source) do
    if String.starts_with?(text, "[ref r"), do: text, else: Refs.maybe(text, source: source)
  end

  defp ref?(%{"role" => "tool", "content" => text}) when is_binary(text), do: String.starts_with?(text, "[ref r")

  defp ref?(%{"role" => "tool", "content" => parts}) when is_list(parts),
    do: Enum.any?(parts, &match?(%{"text" => "[ref r" <> _}, &1))

  defp ref?(_), do: false

  @doc """
  Asks the model with `ask`, a function that takes a body and gives back
  `{:ok, reply}`, the decoded completion, or `{:error, anything}`. While the
  model only calls expand, each call is answered here and it's asked again, at
  most #{@rounds} times, and not again if it asks for something it already had.

  When it calls expand along with the client's tools, nothing is answered
  here: the reply goes back with only the client's calls, as the client can't
  give a result for expand and the model can ask again next time. Whatever
  reply ends the loop is given back without its expand calls.
  `{:ok, reply}` or what `ask` gave that wasn't.
  """
  def answer(body, ask), do: answer(body, ask, @rounds, MapSet.new())

  defp answer(body, ask, rounds, seen) do
    with {:ok, reply} <- ask.(body) do
      message = get_in(reply, ["choices", Access.at(0), "message"]) || %{}
      calls = if is_list(message["tool_calls"]), do: message["tool_calls"], else: []
      {expands, theirs} = Enum.split_with(calls, &(name(&1) == "expand"))
      asked = MapSet.new(expands, &get_in(&1, ["function", "arguments"]))

      if expands == [] or theirs != [] or rounds == 0 or not MapSet.disjoint?(asked, seen) do
        {:ok, without_expand(reply, theirs, expands != [])}
      else
        results = Enum.map(expands, &%{"role" => "tool", "tool_call_id" => &1["id"], "content" => read(&1)})
        body = Map.update!(body, "messages", &(&1 ++ [message | results]))
        answer(body, ask, rounds - 1, MapSet.union(seen, asked))
      end
    end
  end

  defp without_expand(reply, _, false), do: reply

  defp without_expand(reply, theirs, true) do
    update_in(reply, ["choices", Access.at(0)], fn choice ->
      message =
        if theirs == [], do: Map.delete(choice["message"], "tool_calls"), else: Map.put(choice["message"], "tool_calls", theirs)

      finish = if theirs == [], do: "stop", else: choice["finish_reason"]
      %{choice | "message" => message} |> Map.put("finish_reason", finish)
    end)
  end

  # What expand gives, or why not, as the tool's result.
  defp read(call) do
    args =
      case JSON.decode(get_in(call, ["function", "arguments"]) || "") do
        {:ok, %{} = args} -> args
        _ -> %{}
      end

    case args do
      %{"ref" => id} when is_binary(id) ->
        case Refs.expand(id, Map.take(args, ~w(question section lines jq))) do
          {:ok, text} -> text
          {:error, why} -> why
        end

      _ ->
        "Say which ref, in ref."
    end
  end

  @doc """
  A whole completion as the parts of an OpenAI stream, each a `data:` line,
  ending with `[DONE]`: its words, its tool calls and why it stopped, and how
  much it used when the client asked for that.
  """
  def streamed(reply, asked) do
    choice = get_in(reply, ["choices", Access.at(0)]) || %{}
    message = choice["message"] || %{}
    base = Map.take(reply, ["id", "created", "model", "system_fingerprint"]) |> Map.put("object", "chat.completion.chunk")
    part = fn delta, finish -> Map.put(base, "choices", [%{"index" => 0, "delta" => delta, "finish_reason" => finish}]) end

    said =
      %{"role" => "assistant"}
      |> put_given("content", message["content"])
      |> put_given("reasoning_content", message["reasoning_content"])

    calls =
      for {call, i} <- Enum.with_index(message["tool_calls"] || []) do
        part.(%{"tool_calls" => [Map.put(Map.take(call, ["id", "type", "function"]), "index", i)]}, nil)
      end

    used =
      if get_in(asked, ["stream_options", "include_usage"]) == true and is_map(reply["usage"]),
        do: [Map.merge(base, %{"choices" => [], "usage" => reply["usage"]})],
        else: []

    ([part.(said, nil)] ++ calls ++ [part.(%{}, choice["finish_reason"] || "stop")] ++ used)
    |> Enum.map(&"data: #{JSON.encode!(&1)}\n\n")
    |> Kernel.++(["data: [DONE]\n\n"])
  end

  defp put_given(map, _, nil), do: map
  defp put_given(map, _, ""), do: map
  defp put_given(map, key, value), do: Map.put(map, key, value)
end
