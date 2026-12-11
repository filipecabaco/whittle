defmodule Whittle.Consent do
  @moduledoc """
  What a sandboxed Pi has been allowed, and how to tell Pi from its agent.

  Whittle's questions are asked in Pi, by its extension. The agent beside it runs
  in the same sandbox, and could send an answer too. So whoever starts Pi gives
  it a token that only Pi's own process ever holds, and an answer without one
  counts for nothing. To give one takes a key that a sandbox can't read. What's
  always allowed is kept where a sandbox can't write.
  """
  use GenServer
  alias Whittle.Models

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: opts[:name] || __MODULE__)

  @doc "Notes a Pi's token, if it's whoever starts Pi saying so."
  def trust(key, token, server \\ __MODULE__), do: GenServer.call(server, {:trust, key, token})

  @doc "Whether something's from Pi itself, or somewhere else in its sandbox."
  def trusted?(token, server \\ __MODULE__), do: GenServer.call(server, {:trusted?, token})

  @doc "Whether something's allowed: \"online\", or a site."
  def allowed?(what, server \\ __MODULE__), do: GenServer.call(server, {:allowed?, what})

  @doc "Allows something, `:now` or `:always`."
  def allow(what, how, server \\ __MODULE__), do: GenServer.call(server, {:allow, what, how})

  @doc "What's always allowed."
  def always(file \\ file()) do
    with {:ok, text} <- File.read(file), {:ok, list} when is_list(list) <- JSON.decode(text), do: list, else: (_ -> [])
  end

  def forget, do: File.rm(file())

  @impl true
  def init(opts) do
    key = Base.encode16(:crypto.strong_rand_bytes(24), case: :lower)
    path = opts[:key_file] || Path.join(Models.home(), "pi-key")
    File.mkdir_p!(Path.dirname(path))
    File.rm(path)
    File.write!(path, "", [:exclusive])
    File.chmod!(path, 0o600)
    File.write!(path, key)

    {:ok, %{file: opts[:file] || file(), key: key, tokens: MapSet.new(), now: if(opts[:online], do: ["online"], else: [])}}
  end

  @impl true
  def handle_call({:trust, key, token}, _, s) do
    if same?(key, s.key) and good?(token),
      do: {:reply, true, %{s | tokens: MapSet.put(s.tokens, token)}},
      else: {:reply, false, s}
  end

  def handle_call({:trusted?, token}, _, s), do: {:reply, good?(token) and Enum.any?(s.tokens, &same?(&1, token)), s}
  def handle_call({:allowed?, what}, _, s), do: {:reply, what in s.now or what in always(s.file), s}
  def handle_call({:allow, what, :now}, _, s), do: {:reply, :ok, %{s | now: [what | s.now]}}

  def handle_call({:allow, what, :always}, _, s) do
    File.mkdir_p!(Path.dirname(s.file))
    File.write!(s.file, JSON.encode!(Enum.uniq(always(s.file) ++ [what])))
    {:reply, :ok, s}
  end

  defp good?(token), do: is_binary(token) and byte_size(token) >= 32
  defp same?(a, b), do: is_binary(a) and is_binary(b) and byte_size(a) == byte_size(b) and :crypto.hash_equals(a, b)
  defp file, do: Path.join(Models.home(), "allowed.json")
end
