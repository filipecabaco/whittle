defmodule Whittle.Host do
  @moduledoc """
  Starts long-running programs: most can't outlive Whittle (`open/3`), and the
  model servers are kept on their own until they're unused (`keep/4`).
  """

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

  @doc """
  Starts a model server that outlives this Whittle, through `priv/keep.sh`:
  it stops itself once nobody has used it for `idle` seconds, judged by when
  `log`, where what it says goes, last changed. `env` is added to its
  environment. `{:ok, pid}`, the keeper's, or `{:error, why}`.
  """
  def keep(program, args, idle, log, env \\ []) do
    env = [{"WHITTLE_SERVER_LOG", log} | for({k, v} <- env, do: {to_string(k), to_string(v)})]

    case System.cmd(Path.join(Whittle.Models.priv(), "keep.sh"), ["#{idle}", in_priv(program) | args],
           env: env,
           stderr_to_stdout: true
         ) do
      {out, 0} ->
        case Integer.parse(String.trim(out)) do
          {pid, ""} -> {:ok, pid}
          _ -> {:error, "The model server didn't start: #{String.trim(out)}"}
        end

      {out, status} ->
        {:error, "The model server didn't start (#{status}): #{String.trim(out)}"}
    end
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
