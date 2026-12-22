defmodule Whittle.Own do
  @moduledoc """
  Requests about Whittle itself, or what it never does, answered at once with no
  model. Nothing is run: what would change something is named, for the person to
  run.

  The whole request must be one of these, so anything more, such as "stop the
  big model from swearing", is left to be decided as usual.
  """
  alias Whittle.Plainly

  @polite ["please", "can you", "could you"]

  @doc "What to say to `request`, or nil when it isn't one of these."
  def asked(request) do
    case words(request) do
      [verb | rest] -> about(verb, without(rest, ["the", "my", "this"]))
      _ -> nil
    end
  end

  defp about(verb, [size, model | rest])
       when verb in ["stop", "unload", "kill"] and size in ["big", "large"] and model in ["model", "models"] and
              rest in [[], ["now"]],
       do: "That's Whittle's own to do: `whittle stop` unloads every model, the large one too, and they start again when needed."

  defp about(verb, [what]) when verb in ["restart", "reboot"] do
    if Enum.any?(["computer", "mac", "laptop", "macbook"], &Plainly.near?(&1, what)),
      do: "Whittle doesn't restart your Mac. Restart it from the Apple menu."
  end

  defp about(_, _), do: nil

  defp without([word | rest], words), do: if(word in words, do: rest, else: [word | rest])
  defp without([], _), do: []

  @doc "A request as words, without its punctuation or what's only politeness."
  def words(request) do
    text =
      request
      |> String.downcase()
      |> String.replace(~r/[?!.,]+(?=\s|\z)/u, " ")
      |> String.split()
      |> Enum.join(" ")

    text = Enum.reduce(@polite, text, &(&2 |> String.replace_prefix(&1 <> " ", "") |> String.replace_suffix(" " <> &1, "")))
    String.split(text)
  end
end
