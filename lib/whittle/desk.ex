defmodule Whittle.Desk do
  @moduledoc """
  What a small model does when another model asks, as `small_model` does over
  MCP: it only looks. Whatever changes something, fetches an address, goes
  online, uses an account or runs Git is refused, as nobody is there to agree to
  it. The person can ask Whittle for those themselves.
  """
  alias Whittle.{Capabilities, Cleaner, Connect, Jq, Kit, Models, Runner, Screen}

  # Work for a large model, whatever else it mentions.
  @work ~r/\b(fix|implement|write|draft|refactor|edit|tests?|debug|explain|cod(e|ing)|files?|functions?|class|modules?|bugs?|why|should|(?<!my )review|docs?|document|readme|design|plan|change|add|create|make|update|build|install|remove|rename|compare|summari[sz]e|help|improve|how (to|do|does|can|would|could|should)|(this|the|our|my) (project|app|library|codebase)|and then|script|dockerfile|compose|yaml|manifest)\b/i

  @doc "Whether a request is short and plain enough that a small model may be all it needs."
  def quick?(request) do
    length(String.split(request)) in 2..14 and String.length(request) <= 120 and
      not String.contains?(request, ["\n", "`"]) and not (request =~ @work)
  end

  @doc """
  The small model called `name`'s answer to `text`, as `{:ok, text}` or `{:error,
  why}`. `data` is what the models for Whittle's jq and cleaner take apart.
  Options are for tests.
  """
  def look(text, name, data \\ nil, opts \\ []) do
    opts = Keyword.merge([get: &Models.get/1, plan: &Kit.plan/2, go: &Kit.go/1, ask: &ask/2, needed: &needed/1], opts)

    case opts[:get].(name) do
      {:ok, %{"kind" => "tool", "own" => "jq"}} -> pick(text, data || "")
      {:ok, %{"kind" => "tool", "own" => "clean"}} -> clean(data || text)
      {:ok, %{"kind" => "cli"} = m} -> kit(m, text, opts)
      {:ok, _} -> with({:ok, %{answer: answer}} <- opts[:ask].(text, name), do: {:ok, answer})
      _ -> {:error, "No small model does that."}
    end
  end

  defp needed(name), do: Kit.all() |> Enum.find(%{}, &(&1["name"] == name)) |> Connect.needed()

  defp ask(text, name) do
    # It stays, so the model needn't load again for the next.
    Runner.started()
    Runner.ask(text, model: name)
  end

  defp pick(text, data) do
    case Jq.ask(text, data, &System.cmd(&1, &2, stderr_to_stdout: true)) do
      {:ok, _, out} -> {:ok, out |> Jq.shown() |> String.slice(0, 20_000)}
      error -> error
    end
  end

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
    with {:ok, out} <- opts[:go].(plan), do: {:ok, Screen.text(plan.command, out)}
  end

  defp changes(text), do: {:error, "That changes something, so only the person can ask. #{yourself(text)}"}
  defp online(text), do: {:error, "That's online, so only the person can ask. #{yourself(text)}"}
  defp person(text), do: {:error, "That needs the person you're working for. #{yourself(text)}"}
  defp yourself(text), do: "They can run: whittle run #{inspect(String.slice(text, 0, 200))}"
end
