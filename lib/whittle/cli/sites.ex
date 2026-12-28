defmodule Whittle.CLI.Sites do
  @moduledoc "Signing in to sites, and the connectors that say how."
  import Whittle.CLI.Terminal
  alias Whittle.{Connect}

  def run(["connect", site]), do: connect(site, [])
  def run(["connect", site, "key"]), do: connect(site, key: true)

  def run(["disconnect", site]) do
    if host = Connect.host(site),
      do: Connect.close(host),
      else: {:error, "Say which site, such as: whittle disconnect linear"}
  end

  def run(["connector", "list"]) do
    {:ok,
     Whittle.Connectors.all() |> Map.values() |> Enum.sort_by(& &1["name"]) |> Enum.map_join("\n\n", &Whittle.Connectors.shown/1)}
  end

  def run(["connector", "show", site]) do
    case Connect.host(site) |> Whittle.Connectors.get() do
      nil -> {:error, "There's no connector for #{site}. Draft one with: whittle connector draft #{site}"}
      c -> {:ok, Whittle.Connectors.shown(c)}
    end
  end

  def run(["connector", "draft", site]) do
    host = site |> String.replace(~r"\Ahttps://", "") |> String.split("/") |> hd() |> String.downcase()

    cond do
      Whittle.Connectors.get(host) ->
        {:error, "Whittle knows #{Connect.name(host)} already: whittle connector show #{host}"}

      Whittle.Connectors.problems(%{"host" => host, "name" => host, "short" => "x"}) != [] ->
        {:error, "Say which site, such as: whittle connector draft api.example.com"}

      true ->
        IO.puts("Finding out how #{host} lets apps in…")
        {:ok, d} = Whittle.Connectors.draft(host)
        notes = Enum.map_join(d.notes, "", &"\n  #{&1}")

        {:ok,
         "#{Whittle.Connectors.shown(d.connector)}#{if notes != "", do: "\n\nWhat was found:" <> notes}" <>
           "\n\nRead it, change what's wrong, then add it with: whittle connector add #{d.saved}"}
    end
  end

  def run(["connector", "add", file]) do
    with {:ok, text} <- File.read(file) |> or_say("There's no file at #{file}."),
         {:ok, %{} = c} <- JSON.decode(text) |> or_say("#{file} isn't a connector."),
         [] <- Whittle.Connectors.problems(c) do
      cond do
        not terminal?() ->
          {:error, "Add it in a terminal, so you can read what it does first."}

        agree?("#{Whittle.Connectors.shown(c)}\n\nOnly add connectors from people you trust. Add #{c["name"]}? [y/N] ") ->
          Whittle.Connectors.add(c)

        true ->
          {:ok, "Not added."}
      end
    else
      [_ | _] = why -> {:error, "It can't be added:\n  " <> Enum.join(why, "\n  ")}
      error -> error
    end
  end

  def run(["connector", "remove", site]), do: Whittle.Connectors.remove(Connect.host(site) || site)

  def run([word | _]), do: Whittle.CLI.unknown(word)

  defp connect(site, opts) do
    case Connect.host(site) do
      nil ->
        {:error, "Say which site, such as: whittle connect linear"}

      host ->
        IO.puts("Finish in your browser…")
        with :ok <- Connect.open(host, opts), do: {:ok, "#{Connect.name(host)} is connected."}
    end
  end
end
