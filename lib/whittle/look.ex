defmodule Whittle.Look do
  @moduledoc """
  How things look. Each is a folder in priv/looks, or in ~/.whittle/looks for
  your own, with `look.css`, which Whittle puts on a component, and `rules.md`,
  which any agent can follow for anything else.
  """
  alias Whittle.{CSS, Models}

  @usual "plain"

  def names do
    for(dir <- dirs(), file <- Path.wildcard(Path.join(dir, "*/look.css")), do: file |> Path.dirname() |> Path.basename())
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "One line for each."
  def list, do: Enum.map_join(names(), "\n", &"#{&1}: #{about(&1)}")

  defp about(name), do: name |> rules() |> String.split("\n", trim: true) |> Enum.at(1, "")

  @doc "The rules to design by, for someone or something to follow."
  def rules(name) do
    case file(name, "rules.md") do
      nil -> ""
      path -> path |> File.read!() |> String.trim()
    end
  end

  @doc "The CSS, or why it can't be used."
  def css(name) do
    case file(name || @usual, "look.css") do
      nil ->
        {:error, "There's no look called #{name}. There's: #{Enum.join(names(), ", ")}."}

      path ->
        own = File.read!(path)

        if CSS.safe?(own),
          do: {:ok, File.read!(Path.join(Models.priv(), "looks/base.css")) <> "\n" <> own},
          else: {:error, "The #{name} look has something other than CSS in it, or fetches something."}
    end
  end

  @doc "The look a request asks for, such as “in the supabase style”, or nil."
  def named(request) do
    names = Enum.map_join(names(), "|", &Regex.escape/1)

    with nil <- Regex.run(~r/\b(#{names})(?:['’]s)?[ -](?:style[ds]?|look|theme[ds]?|design)\b/i, request),
         nil <-
           Regex.run(~r/\b(?:style[ds]?|look(?:s|ing)?|theme[ds]?|design(?:ed)?) (?:like|of|as|from|by) (#{names})\b/i, request) do
      nil
    else
      [_, name] -> String.downcase(name)
    end
  end

  @doc "What to say to someone asking about the looks themselves, or nil."
  def asked(text) do
    case Regex.run(
           ~r/\A\s*(?:show |list )?(?:me )?(?:the )?(?:looks|look|design rules|design)(?:\s+(?:for\s+|like\s+)?([a-z][\w-]*))?\s*\z/i,
           text
         ) do
      [_] -> list()
      [_, name] -> if String.downcase(name) in names(), do: rules(String.downcase(name))
      nil -> nil
    end
  end

  defp file(name, what) do
    if name =~ ~r/\A[a-z][a-z0-9-]*\z/, do: Enum.find(Enum.map(dirs(), &Path.join([&1, name, what])), &File.regular?/1)
  end

  defp dirs, do: [Path.join(Models.priv(), "looks"), Path.join(Models.home(), "looks")]
end
