defmodule Whittle.Talk do
  @moduledoc "Models that reply with a little text. Their instructions and examples are in model.json."
  alias Whittle.{Models, Worker}

  @doc "Asks one. The reply is checked, so a ramble or the wrong sort of thing is refused."
  def say(port, model, request) do
    fields = %{
      model: model["base"],
      adapter: Models.adapter(model),
      instructions: model["instructions"],
      examples: model["examples"] || [],
      inputs: [request]
    }

    with {:ok, %{"texts" => [text]}} <- Worker.call(port, "generate", fields), do: check(model, text)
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
