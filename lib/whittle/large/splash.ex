defmodule Whittle.Large.Splash do
  @moduledoc """
  The splash that runs the large models Whittle installs from a recipe whose
  `runtime` is `splash`. Which release, where from and its SHA-256 are pinned
  here, in Whittle's own code, as `Whittle.Large.LlamaCpp` pins llama.cpp, so
  a recipe or the index can never have Whittle download and run a different
  program. It's unpacked into `~/.whittle/splash/VERSION/`: its own Python,
  its engine and the launcher that `splash serve` runs.

  Homebrew's splash may be too old for a new model (1.8 can't load Muse
  Glimmer 1.5), and it updates on its own, which is why Whittle keeps its own.
  """
  alias Whittle.Models

  @pin %{
    version: "1.9.3",
    url: "https://github.com/incoai/splash/releases/download/1.9.3/splash-1.9.3-arm64-macos26.tar.gz",
    size: 130_530_151,
    sha256: "d6af21edb269290b286c270b1e5f9e866561f49c56eb65f7e15e3ed6d1b19756"
  }

  @doc "Which release Whittle runs, where it's from, its size and SHA-256."
  def pin, do: @pin

  @doc "Its version, such as 1.9.3."
  def version, do: @pin.version

  @doc "What it's called, with its version, as people are told."
  def named(pin \\ @pin), do: "splash #{pin.version}"

  @doc "Where it's unpacked."
  def dir(pin \\ @pin), do: Path.join([Models.home(), "splash", pin.version])

  @doc "Its own Python, which runs the launcher."
  def python(dir), do: Path.join(dir, "python/bin/python3")

  @doc "What `splash` runs."
  def launcher(dir), do: Path.join(dir, "install/launcher.py")

  @doc "Whether the splash in `dir`, named by its version, encrypts the cache it keeps on disk: from 1.9.3."
  def encrypts?(dir) do
    case Version.parse(Path.basename(dir)) do
      {:ok, version} -> Version.compare(version, "1.9.3") != :lt
      :error -> false
    end
  end

  @doc "Whether it's there to run."
  def installed?(pin \\ @pin), do: File.regular?(python(dir(pin))) and File.regular?(launcher(dir(pin)))

  @doc """
  Downloads it with `fetch` (`fetch.(url, path)`, as `Whittle.Large.fetch/2`),
  checks its SHA-256 and unpacks it: `:ok` or `{:error, why}`. Nothing is
  kept unless it's what was pinned. `pin` is for tests.
  """
  def install(fetch, pin \\ @pin) do
    root = Path.dirname(dir(pin))
    tmp = Path.join(root, ".new-#{System.unique_integer([:positive])}")
    tarball = Path.join(tmp, "splash.tar.gz")
    unpacked = Path.join(tmp, "unpacked")
    File.mkdir_p!(unpacked)

    try do
      with :ok <- fetch.(pin.url, tarball),
           true <-
             Whittle.Large.sha256(tarball) == pin.sha256 ||
               {:error, "#{named(pin)} isn't what Whittle pinned, so it wasn't kept."},
           {_, 0} <- System.cmd("/usr/bin/tar", ["-xzf", tarball, "-C", unpacked], stderr_to_stdout: true),
           release when is_binary(release) <- found(unpacked) || {:error, "#{named(pin)} has no launcher in it."} do
        File.rm_rf!(dir(pin))
        File.rename!(release, dir(pin))
        :ok
      else
        {:error, _} = error ->
          error

        {out, _} when is_binary(out) ->
          {:error, "#{named(pin)} couldn't be unpacked: #{String.slice(String.trim(out), 0, 200)}"}
      end
    after
      File.rm_rf(tmp)
    end
  end

  # It unpacks to splash-VERSION-arm64-macosNN/, with install/launcher.py and python/ in it. A link is never followed.
  defp found(unpacked) do
    unpacked
    |> Path.join("*/install/launcher.py")
    |> Path.wildcard()
    |> Enum.find(&match?({:ok, %{type: :regular}}, File.lstat(&1)))
    |> case do
      nil -> nil
      launcher -> launcher |> Path.dirname() |> Path.dirname()
    end
  end
end
