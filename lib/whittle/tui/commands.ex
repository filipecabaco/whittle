defmodule Whittle.TUI.Commands do
  @moduledoc """
  What a `/` starts in the chat of `whittle tui`: Whittle's own commands, which
  are done here and never sent to a model, then the person's skills.
  """

  # Each is `{name, what it does, what it is for Whittle.TUI.ChatState or Whittle.TUI.State}`.
  @own [
    {"new", "Start a new chat here", :new},
    {"chats", "Go to your chats, to carry on with one", :chats},
    {"model", "Pick the large model for this chat", {:choose, "model"}},
    {"effort", "Pick how much the large model thinks first", {:choose, "effort"}},
    {"project", "Start a chat in one of your projects", {:choose, "project"}},
    {"stop", "Stop the answer being written", :stop},
    {"steps", "Show or hide what each step gave", :steps},
    {"picture", "Open the latest picture a step gave", :picture},
    {"servers", "List your MCP servers", {:screen, {:read, "MCP servers", ["servers"]}}},
    {"tokens", "List the tokens commands can use", {:screen, {:read, "Tokens", ["secret"]}}},
    {"settings", "Change settings, such as auto mode", {:screen, {:go, :settings}}},
    {"models", "See and add small models", {:screen, {:go, :models}}},
    {"memory", "Read what's saved in the shared memory", {:screen, {:go, :memory}}},
    {"projects", "See, make and change your projects", {:screen, {:go, :projects}}},
    {"jobs", "See what's scheduled, or schedule something", {:screen, {:go, :jobs}}},
    {"stats", "See where the time went", {:screen, {:go, :stats}}},
    {"missed", "See the requests no model was right for", {:screen, {:go, :retro}}},
    {"evals", "Compare how the large models scored", {:screen, {:go, :evals}}},
    {"mouse", "Let go of the mouse, to select text with it, or use it again", {:screen, :mouse}},
    {"help", "Show the keys", {:screen, :help}},
    {"quit", "Quit Whittle", {:screen, :quit}}
  ]

  @doc "Whittle's own, as `%{name, about, kind: :own}`."
  def own, do: for({name, about, _} <- @own, do: %{name: name, about: about, kind: :own})

  @doc """
  What a line asks to be done here: `{what, argument}`, or nil when it's for
  Whittle to answer. Only `/model`, `/effort` and `/project` take
  anything after them, a project's name being as many words as it has.
  """
  def asked(line) do
    with [_, name | rest] <- Regex.run(~r/\A\/([a-z]+)(?:\s+(\S.*?))?\s*\z/, line),
         {_, _, what} <- List.keyfind(@own, name, 0),
         given = List.first(rest),
         true <- given == nil or what == {:choose, "project"} or (match?({:choose, _}, what) and not (given =~ ~r/\s/)),
         do: {what, given},
         else: (_ -> nil)
  end

  @doc """
  Those of `list` that `typed` could be the start of: names that start with it,
  then those with a word that does, then those with it anywhere. The name
  itself comes first.
  """
  def matching(list, typed) do
    typed = String.downcase(typed)

    list
    |> Enum.map(&{rank(String.downcase(&1.name), typed), &1})
    |> Enum.reject(&(elem(&1, 0) == nil))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp rank(name, typed) do
    cond do
      typed == "" -> 1
      name == typed -> 0
      String.starts_with?(name, typed) -> 1
      name |> String.split(~r/[-_:.]/) |> Enum.any?(&String.starts_with?(&1, typed)) -> 2
      String.contains?(name, typed) -> 3
      true -> nil
    end
  end
end
