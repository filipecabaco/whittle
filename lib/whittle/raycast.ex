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

  @doc "The link that has Raycast import it. The folder part isn't documented, so it may stop working."
  def link do
    context = JSON.encode!(%{path: dir(), showOnboarding: false})
    "raycast://extensions/raycast/developer/import-extension?" <> URI.encode_query(%{launchContext: context}, :rfc3986)
  end
end
