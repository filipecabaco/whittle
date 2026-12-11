defmodule Whittle.Host do
  @moduledoc "Starts long-running programs that can't outlive Whittle."

  @doc "Opens a port to a program. Closing the port, or Whittle dying, stops it."
  def open(program, args, opts \\ []) do
    Port.open({:spawn_executable, Path.join(Whittle.Models.priv(), "until_closed.sh")}, [
      :binary,
      :exit_status,
      {:args, ["#{opts[:input] || "none"}", program | args]},
      {:env, opts[:env] || []} | opts[:port] || []
    ])
  end

  def close(port), do: if(is_port(port) and Port.info(port) != nil, do: Port.close(port))
end
