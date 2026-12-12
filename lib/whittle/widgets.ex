defmodule Whittle.Widgets do
  @moduledoc """
  Makes widgets from a request, for apps to show through `whittle widget`. There
  are four slots, as Raycast shows at most four widgets, and each holds a short
  description of what to show.
  """
  alias Whittle.{Glance, Kit, Models, Readings, Talk, Worker}

  @slots 1..4

  @doc """
  Fills a slot, or the first empty one, with anything Whittle can look up.
  Returns `{:choose, plan, names}` if it could be one of several things.
  """
  def make(request, slot \\ nil, opts \\ []) do
    with {:ok, slot} <- slot(slot), {:ok, widget, shown} <- find(request, opts) do
      save(Map.put(load(), "#{slot}", widget))
      Glance.forget(slot)
      {:ok, slot, shown}
    end
  end

  # What's read from this Mac can share a widget. Anything else is a model's to find.
  defp find(request, opts) do
    read = Readings.mentioned(request)
    kit = opts[:model] || Kit.claim(request)

    cond do
      opts[:model] == nil and read != [] and (mac?(kit) or (length(read) > 1 and request =~ ~r/\band\b|[,+&]/i)) ->
        {:ok, reading(request, read), read}

      kit ->
        with :none <- Glance.make(request, [model: kit] ++ opts), do: otherwise(request, read)

      true ->
        otherwise(request, read)
    end
  end

  # None, or the one that reads and controls this Mac.
  defp mac?(nil), do: true
  defp mac?(kit), do: Whittle.Capabilities.uses?(Enum.find(Kit.all(), &(&1["name"] == kit)), "actions")

  defp otherwise(request, [_ | _] = read), do: {:ok, reading(request, read), read}

  defp otherwise(request, []) do
    with {:error, why} <- request |> ask_model() |> allowed() do
      case Glance.make(request) do
        {:ok, _, _} = found -> found
        {:choose, _, _} = several -> several
        _ -> {:error, why}
      end
    else
      {:ok, names} -> {:ok, reading(request, names), names}
    end
  end

  defp reading(request, names) do
    widget = %{"request" => request, "show" => names, "ports" => ports(request)}
    if "timer" in names, do: Map.merge(widget, timer(request)), else: widget
  end

  def clear(slot), do: save(Map.delete(load(), "#{slot}"))

  def all, do: load()

  @doc "What a slot shows now."
  def draw(slot, read \\ &Readings.read/2) do
    case load()["#{slot}"] do
      nil ->
        %{template: "empty"}

      %{"model" => _} = widget ->
        case Glance.draw(widget, slot) do
          {:ok, card} -> Map.put(card, :request, widget["request"])
          {:error, why} -> {:error, why}
        end

      widget ->
        widget["show"] |> Enum.filter(&(&1 in Readings.names())) |> template(widget, read) |> Map.put(:request, widget["request"])
    end
  end

  # A timer is the whole card, because the app keeps it ticking.
  defp template(names, widget, read) do
    cond do
      names == [] -> %{template: "empty"}
      "timer" in names -> %{template: "timer", endsAt: widget["ends_at"], duration: widget["duration"]}
      true -> names |> Readings.each(&look(&1, widget, read)) |> arrange()
    end
  end

  defp look(name, widget, read), do: read.(name, ports: widget["ports"])

  defp arrange([{:status, title, subtitle}]), do: %{template: "status", title: title, subtitle: subtitle}

  defp arrange(looks) do
    if Enum.all?(looks, &match?({:numbers, _}, &1)) do
      items = Enum.map(looks, &elem(&1, 1))
      %{template: if(Enum.all?(items, & &1[:fraction]), do: "gauges", else: "stats"), items: items}
    else
      items =
        Enum.flat_map(looks, fn
          {:numbers, item} -> [item]
          {:list, items} -> items
          {:status, title, subtitle} -> [%{title: title, value: subtitle || ""}]
        end)

      %{template: "list", items: Enum.take(items, 12)}
    end
  end

  ## Choosing

  @doc "The names in a model's reply that can be shown. Anything else is dropped."
  def allowed(reply) do
    words = Regex.scan(~r/[a-z]+/, String.downcase(reply)) |> List.flatten()

    case Enum.filter(Readings.names(), &(&1 in words)) do
      [] -> {:error, "A widget can't show that. Whittle has noted it, as something to add."}
      names -> {:ok, names}
    end
  end

  defp ask_model(request) do
    with %{} = model <- Whittle.Capabilities.model("widget"),
         model = Map.update!(model, "instructions", &String.replace(&1, "LIST", Readings.about())),
         {:ok, reply} <- Worker.with(&Talk.say(&1, model, request)) do
      reply
    else
      _ -> ""
    end
  end

  defp ports(request) do
    for [p] <- Regex.scan(~r/\b\d{4,5}\b/, request), port = String.to_integer(p), port in 1024..65_535, uniq: true, do: port
  end

  defp timer(request) do
    minutes =
      case Regex.run(~r/\d+/, request) do
        [n] -> n |> String.to_integer() |> max(1) |> min(24 * 60)
        nil -> 25
      end

    %{"duration" => minutes * 60_000, "ends_at" => System.os_time(:millisecond) + minutes * 60_000}
  end

  ## Slots

  defp slot(nil), do: {:ok, Enum.find(@slots, 4, &(load()["#{&1}"] == nil))}
  defp slot(n) when n in @slots, do: {:ok, n}
  defp slot(_), do: {:error, "There are four widgets: 1 to 4."}

  defp load, do: Models.read_json(file(), %{})
  defp save(widgets), do: Models.write_json(file(), widgets)

  defp file, do: Path.join(Models.home(), "widgets.json")
end
