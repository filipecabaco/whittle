defmodule Whittle.Host do
  @moduledoc "Starts long-running programs that can't outlive Whittle."

  @doc """
  Opens a port to a program. Closing the port, or Whittle dying, stops it.

  Packed, a program in `priv/` has another path on the Mac than inside Whittle,
  and only the program Whittle starts is given the Mac's. So one from `priv/`
  is passed on by where it is in there, and `until_closed.sh` finds it beside itself.
  """
  def open(program, args, opts \\ []) do
    Port.open({:spawn_executable, Path.join(Whittle.Models.priv(), "until_closed.sh")}, [
      :binary,
      :exit_status,
      {:args, ["#{opts[:input] || "none"}", in_priv(program) | args]},
      {:env, opts[:env] || []} | opts[:port] || []
    ])
  end

  @doc "A program in `priv/` as `priv:PATH`, for `until_closed.sh`. Any other as it is."
  def in_priv(program) do
    case Path.relative_to(program, Whittle.Models.priv()) do
      ^program -> program
      inside -> "priv:" <> inside
    end
  end

  def close(port), do: if(is_port(port) and Port.info(port) != nil, do: Port.close(port))
end
