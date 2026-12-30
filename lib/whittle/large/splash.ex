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

  @doc "Where any splash of yours keeps what it has read, as long as it isn't told another folder."
  def cache, do: Path.join(Application.get_env(:whittle, :home, System.user_home!()), "Library/Caches/Splash/prefix-cache")

  @doc "How many bytes of the disk that takes."
  def cached do
    with true <- File.dir?(cache()),
         {out, _} <- System.cmd("/usr/bin/du", ["-sk", cache()], stderr_to_stdout: true),
         [_, kb] <- Regex.run(~r/^(\d+)\s/m, out) do
      String.to_integer(kb) * 1024
    else
      _ -> 0
    end
  end

  @doc """
  Deletes what splash has read, once whoever asked agrees: `{:ok, said}` or
  `{:error, why}`. Not while a splash runs, Whittle's or not, as it has those
  files open. Options: `:yes` agrees, `:ask` is how to ask (nil when nobody can
  be), and `:running` says whether one runs.
  """
  def clear(opts) do
    running = opts[:running] || (&running?/0)
    size = cached()
    much = Whittle.Large.Recipe.size(size)

    cond do
      size == 0 ->
        {:ok, "Splash has nothing kept on disk."}

      running.() ->
        in_use()

      opts[:yes] || (opts[:ask] && opts[:ask].(question(much) <> " Go ahead? [y/N] ")) ->
        # One may have started while it was being asked.
        if running.(), do: in_use(), else: delete(much)

      opts[:ask] ->
        {:error, "Nothing was deleted."}

      true ->
        {:error, "#{question(much)}\nRun it in a terminal to be asked, or agree now with: whittle engine cache clear --yes"}
    end
  end

  defp question(much),
    do:
      "This deletes the #{much} splash keeps in #{cache()}, for every model and for the Splash app if you use it. " <>
        "No chat or model is deleted: a large model reads each older chat once more when you go back to it."

  defp in_use,
    do:
      {:error,
       "A large model is running on splash, and it's using what's kept, so nothing was deleted. " <>
         "Stop it first with whittle engine stop, or quit the Splash app."}

  defp delete(much) do
    case File.rm_rf(cache()) do
      {:ok, _} -> {:ok, "Deleted #{much} of what splash had read."}
      {:error, why, file} -> {:error, "Couldn't delete #{file}: #{:file.format_error(why)}."}
    end
  end

  # Its engine, or the launcher or server that's about to start one.
  defp running? do
    {out, _} = System.cmd("/bin/ps", ["-axww", "-o", "command="])
    running?(out)
  end

  @doc "Whether splash is among these commands, one on each line, as `ps` gives them."
  def running?(commands), do: commands =~ ~r{(?:^|/)splash serve|install/launcher\.py serve|-m server\.server }m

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
