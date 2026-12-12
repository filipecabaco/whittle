defmodule Whittle.Raycast do
  @moduledoc """
  Puts Whittle in Raycast, with commands, and widgets it can fill on request.

  The extension is ready-made JavaScript in priv/raycast. Raycast copies it from
  the folder written here, so installing it needs no Node.
  """
  alias Whittle.Models

  def dir, do: Path.join(Models.home(), "raycast")

  @doc "Writes the extension, for Raycast to import."
  def write do
    # The script commands this replaced.
    for old <- Path.wildcard(Path.join(dir(), "whittle*.sh")), do: File.rm!(old)

    from = Path.join(Models.priv(), "raycast")

    for source <- Path.wildcard(Path.join(from, "**/*.{js,json,png}")) do
      to = Path.join(dir(), Path.relative_to(source, from))
      File.mkdir_p!(Path.dirname(to))
      File.cp!(source, to)
    end

    :ok
  end

  @doc "Writes it again and has Raycast import it, as Raycast keeps its own copy."
  def update do
    write()
    System.cmd("open", [link()], stderr_to_stdout: true)
    {:ok, "Raycast will ask to import Whittle again. If nothing opens, run Import Extension in Raycast and choose:\n#{dir()}"}
  end

  @doc """
  Whether the extension Raycast imported is this Whittle's: `:none` if it was
  never added, `:current`, or `:stale` after an upgrade, until it's imported again.
  """
  def state do
    from = Path.join(Models.priv(), "raycast")
    files = Path.wildcard(Path.join(from, "**/*.{js,json,png}"))

    cond do
      not File.dir?(dir()) -> :none
      Enum.all?(files, &(File.read(&1) == File.read(Path.join(dir(), Path.relative_to(&1, from))))) -> :current
      true -> :stale
    end
  end

  @doc "The link that has Raycast import it. The folder part isn't documented, so it may stop working."
  def link do
    context = JSON.encode!(%{path: dir(), showOnboarding: false})
    "raycast://extensions/raycast/developer/import-extension?" <> URI.encode_query(%{launchContext: context}, :rfc3986)
  end
end
