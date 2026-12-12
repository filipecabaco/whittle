defmodule Whittle.Desk do
  @moduledoc """
  What a small model does when another model asks, as `small_model` does over
  MCP: it only looks. Whatever changes something, fetches an address, goes
  online, uses an account or runs Git is refused, as nobody is there to agree to
  it. The person can ask Whittle for those themselves.
  """
  alias Whittle.{Capabilities, Chain, Cleaner, Connect, Jq, Kit, Models, Runner, Screen}

  @doc """
  The small model called `name`'s answer to `text`, as `{:ok, text}` or `{:error,
  why}`. `data` is what the models for Whittle's jq and cleaner take apart, and
  what a chain's first step is about. Each step of a chain is looked at as it
  would be alone, so one that changes something or goes online is refused.
  `raw: true` leaves an answer as it came, not laid out to read. Other
  options are for tests.
  """
  def look(text, name, data \\ nil, opts \\ []) do
    opts = Keyword.merge([get: &Models.get/1, plan: &Kit.plan/2, go: &Kit.go/1, ask: &ask/2, needed: &needed/1], opts)

    case opts[:get].(name) do
      {:ok, %{"kind" => "tool", "own" => "jq"}} -> pick(text, data || "", opts[:raw])
      {:ok, %{"kind" => "tool", "own" => "clean"}} -> clean(data || text)
      {:ok, %{"kind" => "cli"} = m} -> kit(m, text, opts)
      {:ok, %{"kind" => "chain"} = m} -> chain(m, text, data, opts)
      {:ok, _} -> with({:ok, %{answer: answer}} <- opts[:ask].(text, name), do: {:ok, answer})
      _ -> {:error, "No small model does that."}
    end
  end

  @doc """
  Whether a model could ever answer here. One that always fetches an address,
  runs Git, goes online or uses an account can't, as that's always refused,
  nor can one only Whittle asks. A chain can if each of its steps can.
  """
  def ever?(%{"kind" => "cli"} = m),
    do:
      Capabilities.local?(m) and not Capabilities.runs?(m, "git") and not Capabilities.uses?(m, "curl") and
        Connect.needed(m) == nil

  def ever?(%{"kind" => "chain", "steps" => [_ | _] = steps}), do: Enum.all?(steps, &step_ever?/1)
  def ever?(%{"kind" => "chain"}), do: false
  def ever?(m), do: not Capabilities.internal?(m)

  defp step_ever?(%{"model" => name}) when is_binary(name) do
    case Models.get(name) do
      {:ok, m} -> m["kind"] != "chain" and ever?(m)
      _ -> false
    end
  end

  defp step_ever?(_), do: false

  defp needed(name), do: Kit.all() |> Enum.find(%{}, &(&1["name"] == name)) |> Connect.needed()

  defp ask(text, name) do
    # It stays, so the model needn't load again for the next.
    Runner.started()
    Runner.ask(text, model: name)
  end

  defp pick(text, data, raw) do
    case Jq.ask(text, data, &System.cmd(&1, &2, stderr_to_stdout: true)) do
      {:ok, _, out} -> {:ok, if(raw, do: String.trim(out), else: out |> Jq.shown() |> String.slice(0, 20_000))}
      error -> error
    end
  end

  # Each step is asked of its model as small_model would ask it, told what the one before gave.
  defp chain(m, text, data, opts) do
    step = fn s ->
      {text, data} =
        if s.data == nil or jq_or_clean?(s.model, opts), do: {s.request, s.data}, else: {"#{s.request}\n\n#{s.data}", nil}

      look(text, s.model, data, Keyword.put(opts, :raw, not s.last))
    end

    case Chain.run(m, text, data, %{step: step}) do
      {:declined, _} -> changes(text)
      other -> other
    end
  end

  defp jq_or_clean?(name, opts),
    do: match?({:ok, %{"kind" => "tool", "own" => own}} when own in ["jq", "clean"], opts[:get].(name))

  defp clean(data) do
    found = Cleaner.clean(String.slice(data, 0, 100_000))
    hidden = Enum.map_join(found.hidden, ", ", fn {kind, n} -> "#{n} #{String.downcase(kind)}" end)
    {:ok, String.trim("#{found.text}\n\nHidden: #{if hidden == "", do: "nothing", else: hidden}. #{found.warning}")}
  end

  ## Those that run commands

  defp kit(%{"name" => name} = m, text, opts) do
    host = opts[:needed].(name)

    cond do
      # A repository's own settings can have Git run programs.
      Capabilities.runs?(m, "git") -> person(text)
      Capabilities.uses?(m, "curl") -> {:error, "Only the person can have that fetched. #{yourself(text)}"}
      not near?(m, text) -> online(text)
      host -> {:error, "That uses the person's #{Connect.name(host)} account. #{yourself(text)}"}
      true -> planned(m, text, opts)
    end
  end

  # What needs nothing but this Mac. Supabase on this Mac isn't online either.
  defp near?(m, text), do: Capabilities.local?(m) or (supabase?(m) and text =~ ~r/\blocal(ly)?\b/i)
  defp supabase?(m), do: Capabilities.runs?(m, "supabase")

  defp planned(%{"name" => name} = m, text, opts) do
    case opts[:plan].(text, model: name, look: true) do
      {:ok, %{key: key}} when key != nil -> {:error, "That uses the person's saved key for #{key}. #{yourself(text)}"}
      {:ok, plan} -> if supabase?(m) and online?(plan), do: online(text), else: go(plan, text, opts)
      {:ask, _} -> changes(text)
      {:choose, _, names} -> {:error, "It could be any of these, so say which: #{names |> Enum.take(30) |> Enum.join(", ")}"}
      {_, why} -> {:error, why}
    end
  end

  defp online?(%{command: %{"run" => [program | _]}} = plan),
    do: program not in ["docker", "/usr/local/bin/docker"] and not inside?(plan)

  defp online?(_), do: true

  # A folder another model chose could have a program do other things.
  defp inside?(%{command: %{"run" => run}}), do: Enum.any?(run, &String.contains?(&1, "{repo}"))
  defp inside?(_), do: false

  # Only this Mac's volume and the like, which are easily put back.
  defp go(%{action: _} = plan, _, opts), do: went(plan, opts)
  defp go(%{command: %{"change" => true}}, text, _), do: changes(text)
  defp go(plan, text, opts), do: if(inside?(plan), do: changes(text), else: went(plan, opts))

  defp went(plan, opts) do
    with {:ok, out} <- opts[:go].(Map.put(plan, :raw, opts[:raw] == true)),
         do: {:ok, if(opts[:raw], do: out, else: Screen.text(plan.command, out))}
  end

  defp changes(text), do: {:error, "That changes something, so only the person can ask. #{yourself(text)}"}
  defp online(text), do: {:error, "That's online, so only the person can ask. #{yourself(text)}"}
  defp person(text), do: {:error, "That needs the person you're working for. #{yourself(text)}"}
  defp yourself(text), do: "They can run: whittle run #{inspect(String.slice(text, 0, 200))}"
end
