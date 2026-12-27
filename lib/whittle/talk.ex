defmodule Whittle.Talk do
  @moduledoc "Models that reply with a little text. Their instructions and examples are in model.json."
  alias Whittle.{Harness, Ladder, Models, Skills, Writer}

  @doc "Asks one. The reply is checked, so a ramble or the wrong sort of thing is refused."
  def say(port, model, request) do
    case Ladder.run(model, request, &write(port, &1, request)) do
      {:ok, text, %{unchecked: []}} -> {:ok, text}
      {:ok, text, %{unchecked: list}} -> {:ok, "#{text}\n\nWhittle couldn't check: #{Enum.join(list, ", ")}."}
      {:wrong, _, why, _} -> {:error, "#{model["name"]} couldn't answer this#{if why == Harness.cut(), do: ": #{why}"}."}
      error -> error
    end
  end

  @doc "The same, as `Whittle.Harness.run/4` says it."
  def write(port, model, request, opts \\ []) do
    h = Harness.of(model)

    fields = %{
      model: Models.base(model),
      adapter: Models.adapter(model),
      instructions: Writer.instructions(model, h.skills |> Skills.notes(model) |> Writer.suited(request)),
      examples: model["examples"] || [],
      most: if(model["only"] == "text", do: 1000, else: 200)
    }

    Harness.run(h, request, opts[:ask] || Harness.asking(port, fields), Keyword.put_new(opts, :model, model))
  end

  def check(%{"only" => "emoji"} = model, text) do
    # Doubled emoji add nothing.
    case text |> String.graphemes() |> Enum.filter(&emoji?/1) |> Enum.uniq() |> Enum.take(3) do
      [] -> {:error, "#{model["name"]} couldn't answer this."}
      found -> {:ok, Enum.join(found)}
    end
  end

  def check(model, text) do
    line = text |> String.trim() |> String.split("\n") |> hd() |> String.trim("\"")

    if line == "" or String.length(line) > 160,
      do: {:error, "#{model["name"]} couldn't answer this."},
      else: {:ok, line}
  end

  defp emoji?(grapheme), do: grapheme |> String.to_charlist() |> hd() |> then(&(&1 in 0x1F000..0x1FAFF or &1 in 0x2600..0x27BF))
end
