defmodule Whittle.Installed do
  @moduledoc """
  Which Whittle is installed, so one that keeps running, as `whittle acp` does
  for as long as the app is open, can say when a newer one has replaced it.

  Every packed Whittle notes its version in `~/.whittle/version` as it starts,
  if it's newer than the one noted. The installer runs `whittle version` once
  it's put the new one in place, so it's noted then. A Whittle that started
  before that sees a version newer than its own, and says to restart it: until
  then it runs as it was, without what came since, such as large models it
  doesn't know how to start.

  Run from the source (`mix`), Whittle notes and sees nothing: its version
  says nothing about what's installed.
  """
  alias Whittle.Models

  @doc "Notes this Whittle's version, if it's newer than the one noted. Options as for `newer/1`."
  def note(opts \\ []) do
    o = options(opts)

    if o.packed and newer?(o.own, noted(o.file)) do
      tmp = o.file <> ".#{System.unique_integer([:positive])}"

      with :ok <- File.mkdir_p(Path.dirname(o.file)),
           :ok <- File.write(tmp, o.own),
           do: File.rename(tmp, o.file)
    end

    :ok
  end

  @doc """
  The version installed since this Whittle started, or nil. Options: `:own`,
  this one's version; `:file`, where it's noted; and `:packed`, whether this
  one is packed.
  """
  def newer(opts \\ []) do
    o = options(opts)
    noted = noted(o.file)
    if o.packed and newer?(noted, o.own), do: noted
  end

  @doc "What to tell someone using a Whittle older than the one installed."
  def restart(installed, own),
    do:
      "Whittle #{installed} is installed, but this is #{own}, which started before it. " <>
        "Restart Whittle (in yaah or Zed, start a new chat or reopen the app) to use #{installed}.\n\n"

  @doc "This Whittle's version."
  def own, do: to_string(Application.spec(:whittle, :vsn))

  @doc "Whether this Whittle is packed: Ampoule runs it from /app."
  def packed?, do: String.starts_with?(Models.priv(), "/app/")

  defp options(opts) do
    %{
      own: Keyword.get_lazy(opts, :own, &own/0),
      file: Keyword.get_lazy(opts, :file, fn -> Path.join(Models.home(), "version") end),
      packed: Keyword.get_lazy(opts, :packed, &packed?/0)
    }
  end

  defp noted(file) do
    case File.read(file) do
      {:ok, text} -> String.trim(text)
      _ -> nil
    end
  end

  # Whether `a` is a version newer than `b`. Anything that isn't one is never newer, and nothing is older.
  defp newer?(a, b) do
    case {parse(a), parse(b)} do
      {{:ok, a}, {:ok, b}} -> Version.compare(a, b) == :gt
      {{:ok, _}, :error} -> true
      _ -> false
    end
  end

  defp parse(v) when is_binary(v), do: Version.parse(v)
  defp parse(_), do: :error
end
