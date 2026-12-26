defmodule Whittle.Eval.Suite do
  @moduledoc """
  The eval suites, as data, in `priv/evals/NAME.json`: what each case asks a
  large model, the tools it's offered, and what's expected (see
  `Whittle.Eval.Check`), or, for speed, what's measured.

  A suite has `cases`, and may have a `system` message for each, and `tools`,
  by name, which a case offers by naming them. `expand` is always Whittle's
  own (`Whittle.Service.Kept.tool/0`).

  Your own, that `whittle eval make` wrote, are in `~/.whittle/evals`, in the
  same format, and are looked in first.

  The refs suite has `documents`, each made here (`make/1`) and kept as a ref
  would be (`Whittle.Refs.keep/2`), in a refs.db of the run's own. Its cases
  say `{{ref NAME}}` where the ref's description goes, as an agent would get
  it, `{{id NAME}}` for its id, and `{{fact NAME KEY}}` for what's in it.
  """
  alias Whittle.{Models, Refs, Service.Kept}

  # Measured first, so the rest don't wait on loading.
  @order ~w(speed tools refs json)

  @doc "Whittle's own suites, by name, in the order they're run."
  def builtin do
    found = for f <- Path.wildcard(Path.join(dir(), "*.json")), do: Path.basename(f, ".json")
    Enum.filter(@order, &(&1 in found)) ++ Enum.sort(found -- @order)
  end

  @doc "Your own suites, by name: those `whittle eval make` saved, in `~/.whittle/evals`."
  def yours do
    for(f <- Path.wildcard(Path.join(user_dir(), "*.json")), do: Path.basename(f, ".json"))
    |> Enum.filter(&name?/1)
    |> Enum.sort()
  end

  @doc "The suites there are, by name: Whittle's own, then yours."
  def names, do: Enum.uniq(builtin() ++ yours())

  @doc "Whether `name` can be a suite's: lowercase letters, digits and dashes."
  def name?(name), do: is_binary(name) and name =~ ~r/\A[a-z0-9][a-z0-9-]{0,47}\z/

  @doc """
  The suite called `name`: `{:ok, suite}` or `{:error, why}`. Yours are looked
  in first, then Whittle's own. Its `from` says which: `"yours"` or `"whittle"`.
  """
  def load(name) do
    found =
      cond do
        not name?(name) -> nil
        name in yours() -> {Path.join(user_dir(), "#{name}.json"), "yours"}
        name in builtin() -> {Path.join(dir(), "#{name}.json"), "whittle"}
        true -> nil
      end

    with {file, from} <- found,
         {:ok, text} <- File.read(file),
         {:ok, suite} <- decode(text, name) do
      {:ok, Map.put(suite, "from", from)}
    else
      _ -> {:error, "There's no suite called #{String.slice(to_string(name), 0, 40)}. There are: #{Enum.join(names(), ", ")}"}
    end
  end

  @doc "A suite from its JSON, named `name`: `{:ok, suite}`, or `:error` if it has no cases."
  def decode(text, name) do
    case JSON.decode(text) do
      {:ok, %{"cases" => [_ | _]} = suite} -> {:ok, Map.put(suite, "name", name)}
      _ -> :error
    end
  end

  defp dir, do: Path.join(Models.priv(), "evals")

  @doc "Where your own suites are kept."
  def user_dir, do: Path.join(Models.home(), "evals")

  @doc """
  What tells one version of a suite from another: `%{"sha", "cases"}`, the
  start of a SHA-256 of it all, and of each case by name, with all that case is
  asked with: its messages, the system message, the tools it's offered, what's
  expected, and any document it names. Kept with a run (`Whittle.Eval.Store`),
  so numbers are only set side by side when they're from the same cases.
  """
  def checks(suite) do
    docs = Map.new(suite["documents"] || %{}, fn {name, d} -> {name, [d["source"], elem(make(d["make"]), 0)]} end)

    cases =
      Map.new(suite["cases"], fn c ->
        said = JSON.encode!(c)
        tools = for name <- c["tools"] || [], do: [name, if(name == "expand", do: plain(Kept.tool()), else: suite["tools"][name])]
        named = for {name, d} <- docs, said =~ ~r/\{\{(ref|id|fact) #{Regex.escape(name)}[ }]/, do: [name, d]
        {c["id"], sha([Map.delete(c, "about"), suite["system"], tools, Enum.sort(named)])}
      end)

    %{"sha" => sha([Enum.sort(cases)]), "cases" => cases}
  end

  # The same for the same data, whatever order a map's keys come in.
  defp sha(data),
    do: :crypto.hash(:sha256, data |> ordered() |> JSON.encode!()) |> Base.encode16(case: :lower) |> binary_part(0, 16)

  defp ordered(%{} = map), do: map |> Enum.map(fn {k, v} -> [to_string(k), ordered(v)] end) |> Enum.sort() |> then(&["map", &1])
  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> ordered()
  defp ordered(other), do: other

  defp plain(data), do: data |> JSON.encode!() |> JSON.decode!()

  @doc """
  A case ready to ask: its messages and what's expected with every `{{…}}`
  filled in from `docs` (see `keep/2`), and the tools it offers, as OpenAI
  functions.
  """
  def prepare(suite, kase, docs \\ %{}) do
    system = if suite["system"], do: [%{"role" => "system", "content" => suite["system"]}], else: []

    tools =
      for name <- kase["tools"] || [] do
        if name == "expand",
          do: Kept.tool(),
          else: %{type: "function", function: Map.put(Map.fetch!(suite["tools"], name), "name", name)}
      end

    %{
      kase
      | "messages" => filled(system ++ kase["messages"], docs)
    }
    |> Map.put("tools", tools)
    |> Map.put("expect", filled(kase["expect"] || %{}, docs))
  end

  defp filled(text, docs) when is_binary(text) do
    Regex.replace(~r/\{\{(ref|id|fact) ([a-z0-9-]+)(?: ([a-z0-9-]+))?\}\}/, text, fn whole, what, name, key ->
      case {what, docs[name]} do
        {_, nil} -> whole
        {"ref", d} -> Refs.described(d.ref)
        {"id", d} -> d.ref.id
        {"fact", d} -> d.facts[key] || whole
      end
    end)
  end

  defp filled(list, docs) when is_list(list), do: Enum.map(list, &filled(&1, docs))
  defp filled(%{} = map, docs), do: Map.new(map, fn {k, v} -> {k, filled(v, docs)} end)
  defp filled(other, _), do: other

  @doc """
  Keeps the suite's documents in the refs.db at `file`, as `%{name => %{ref:, facts:}}`.
  """
  def keep(suite, file) do
    Map.new(suite["documents"] || %{}, fn {name, d} ->
      {text, facts} = make(d["make"])
      {:ok, ref} = Refs.keep(text, source: d["source"], file: file)
      {name, %{ref: ref, facts: facts}}
    end)
  end

  @doc """
  A document for the refs suite, `{text, facts}`, the same every time: it's
  made from hashes, not chance.
  """
  def make("depots") do
    sections =
      for n <- 1..60 do
        """
        ## Depot #{n}

        #{filler({"a", n}, 60)}.

        The gate code for depot #{n} is #{gate(n)}. Depot #{n} is managed by #{manager(n)}.

        #{filler({"b", n}, 60)}.
        """
      end

    facts = for n <- 1..60, {k, v} <- [{"gate-#{n}", "#{gate(n)}"}, {"manager-#{n}", manager(n)}], into: %{}, do: {k, v}
    {"# Depot handbook\n\n" <> Enum.join(sections, "\n"), facts}
  end

  def make("build-log") do
    errors = %{
      120 => "ERROR test payments_test.exs:88 expected 200, got 503",
      233 => "ERROR lint: unused variable rate in billing.ex:41"
    }

    errors = Map.put(errors, 341, "ERROR deploy health check failed on node 3")
    deploy = "d-" <> hex({"deploy"}, 6)

    lines =
      for n <- 1..400 do
        at = "2027-01-10T09:#{pad(div(n, 60))}:#{pad(rem(n, 60))}"

        cond do
          errors[n] ->
            "#{at} #{errors[n]}"

          n == 288 ->
            "#{at} INFO release built, deploy id #{deploy}"

          true ->
            "#{at} INFO #{Enum.at(~w(compiling fetching linking packing caching checking), :erlang.phash2({"step", n}, 6))} #{filler({"log", n}, 6)}"
        end
      end

    {Enum.join(lines, "\n"), %{"deploy" => deploy, "errors" => "3"}}
  end

  def make("inventory") do
    items = for n <- 1..300, do: %{"sku" => sku(n), "name" => String.capitalize(filler({"item", n}, 2)), "count" => count(n)}
    text = JSON.encode!(%{"warehouse" => "North", "updated" => "2027-01-09", "items" => items})
    facts = for n <- [17, 217, 288], into: %{"items" => "300"}, do: {String.downcase(sku(n)), "#{count(n)}"}
    {text, facts}
  end

  @words ~w(river stone ledger harbour copper lantern orchard signal quarry meadow ferry anvil beacon thicket valley)
  @first ~w(Ana Rui Marta Tiago Inês João Sofia Pedro Clara Duarte)
  @last ~w(Silva Costa Moreira Lopes Faria Sousa Neves Pires Rocha Vieira)

  defp filler(seed, n), do: Enum.map_join(1..n, " ", &Enum.at(@words, :erlang.phash2({seed, &1}, length(@words))))
  defp gate(n), do: 1000 + :erlang.phash2({"gate", n}, 9000)
  defp manager(n), do: Enum.at(@first, :erlang.phash2({"first", n}, 10)) <> " " <> Enum.at(@last, :erlang.phash2({"last", n}, 10))
  defp sku(n), do: "N-" <> String.pad_leading("#{n}", 4, "0")
  defp count(n), do: 1 + :erlang.phash2({"count", n}, 500)
  defp pad(n), do: String.pad_leading("#{n}", 2, "0")

  defp hex(seed, n),
    do: :erlang.phash2(seed, Integer.pow(16, n)) |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(n, "0")
end
