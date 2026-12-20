defmodule Whittle.Large.LlamaCpp do
  @moduledoc """
  The llama.cpp that runs the large models Whittle installs from a recipe.
  Which build, where from and its SHA-256 are pinned here, in Whittle's own
  code, so a recipe or the index can never have Whittle download and run a
  different program. It's unpacked into `~/.whittle/llama.cpp/BUILD/`, with
  its libraries beside `llama-server`.

  Homebrew's llama.cpp may be too old for a new model (0.9.0 can't load Muse
  Glimmer 1.5), which is why Whittle keeps its own.
  """
  alias Whittle.Models

  @pin %{
    build: 13468,
    url: "https://github.com/ggml-org/llama.cpp/releases/download/b13468/llama-b13468-bin-macos-arm64.tar.gz",
    size: 17_826_253,
    sha256: "933d0ac3a2725b55c5a672f616f2169a35ef071d559323f1de818e7eaeb99b3e"
  }

  @doc "Which build Whittle runs, where it's from, its size and SHA-256."
  def pin, do: @pin

  @doc "Its build number, such as 13468."
  def build, do: @pin.build

  @doc "What it's called, with its build, as people are told."
  def named(pin \\ @pin), do: "llama.cpp b#{pin.build}"

  @doc "Where it's unpacked."
  def dir(pin \\ @pin), do: Path.join([Models.home(), "llama.cpp", "b#{pin.build}"])

  @doc "Its `llama-server`."
  def server(pin \\ @pin), do: Path.join(dir(pin), "llama-server")

  @doc "Whether it's there to run."
  def installed?(pin \\ @pin), do: File.regular?(server(pin))

  @doc """
  Downloads it with `fetch` (`fetch.(url, path)`, as `Whittle.Large.fetch/2`),
  checks its SHA-256 and unpacks it: `:ok` or `{:error, why}`. Nothing is
  kept unless it's what was pinned. `pin` is for tests.
  """
  def install(fetch, pin \\ @pin) do
    root = Path.dirname(dir(pin))
    tmp = Path.join(root, ".new-#{System.unique_integer([:positive])}")
    tarball = Path.join(tmp, "llama.cpp.tar.gz")
    unpacked = Path.join(tmp, "unpacked")
    File.mkdir_p!(unpacked)

    try do
      with :ok <- fetch.(pin.url, tarball),
           true <-
             Whittle.Large.sha256(tarball) == pin.sha256 ||
               {:error, "llama.cpp b#{pin.build} isn't what Whittle pinned, so it wasn't kept."},
           {_, 0} <- System.cmd("/usr/bin/tar", ["-xzf", tarball, "-C", unpacked], stderr_to_stdout: true),
           server when is_binary(server) <- found(unpacked) || {:error, "llama.cpp b#{pin.build} has no llama-server in it."} do
        File.rm_rf!(dir(pin))
        File.rename!(Path.dirname(server), dir(pin))
        :ok
      else
        {:error, _} = error ->
          error

        {out, _} when is_binary(out) ->
          {:error, "llama.cpp b#{pin.build} couldn't be unpacked: #{String.slice(String.trim(out), 0, 200)}"}
      end
    after
      File.rm_rf(tmp)
    end
  end

  # It unpacks to llama-bBUILD/llama-server, with its libraries beside it. A link is never followed.
  defp found(unpacked) do
    Enum.find(Path.wildcard(Path.join(unpacked, "*/llama-server")) ++ [Path.join(unpacked, "llama-server")], fn path ->
      match?({:ok, %{type: :regular}}, File.lstat(path))
    end)
  end
end
