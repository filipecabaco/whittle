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

  What it says on stderr goes where Whittle's own does, unless `errors_to/1` has set a file for it.
  """
  def open(program, args, opts \\ []) do
    Port.open({:spawn_executable, Path.join(Whittle.Models.priv(), "until_closed.sh")}, [
      :binary,
      :exit_status,
      {:args, ["#{opts[:input] || "none"}", in_priv(program) | args]},
      {:env, errors(opts[:port] || []) ++ (opts[:env] || [])} | opts[:port] || []
    ])
  end

  @doc """
  Has what programs opened from now on say on stderr go to `file`, started afresh and only yours to
  read, or with nil, where Whittle's own goes. The TUI sets it, as an MCP server's would be drawn over the screen.
  """
  def errors_to(nil), do: Application.delete_env(:whittle, :errors_to)

  def errors_to(file) do
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, "")
    File.chmod!(file, 0o600)
    Application.put_env(:whittle, :errors_to, file)
  end

  # One whose stderr is read with what it prints keeps it.
  defp errors(port) do
    file = Application.get_env(:whittle, :errors_to)
    if file && :stderr_to_stdout not in port, do: [{~c"WHITTLE_ERRORS", String.to_charlist(file)}], else: []
  end

  @doc """
  The first of these files (or, with `:any`, files and folders) that's on the Mac, or nil. Packed, Whittle itself
  sees only the folders it was given, so `find` looks, which runs outside.
  """
  def first(paths, what \\ :file) do
    case Enum.filter(paths, &String.starts_with?(&1, "/")) do
      [] ->
        nil

      paths ->
        # It gives them in the order they're asked for, and complains about those that aren't there.
        {out, _} =
          System.cmd("/usr/bin/find", ["-L"] ++ paths ++ ["-maxdepth", "0"] ++ if(what == :file, do: ["-type", "f"], else: []),
            stderr_to_stdout: true
          )

        Enum.find(String.split(out, "\n"), &(&1 in paths))
    end
  end

  @doc """
  Waits for a program opened with `open/3` to end, or for `:stop`, which ends
  it: how it ended, the last `most` bytes of what it printed, as an ACP
  terminal keeps it, and whether the start of that is gone.
  """
  def collect(port, most), do: collect(port, "", false, most)

  defp collect(port, out, cut, most) do
    receive do
      {^port, {:data, data}} ->
        out = out <> data
        over = byte_size(out) - 2 * most
        if over > 0, do: collect(port, latest(out, most), true, most), else: collect(port, out, cut, most)

      {^port, {:exit_status, status}} ->
        {%{"exitCode" => status}, out |> latest(most) |> String.replace_invalid(), cut or byte_size(out) > most}

      :stop ->
        close(port)
        {%{"signal" => "SIGTERM"}, out |> latest(most) |> String.replace_invalid(), cut or byte_size(out) > most}
    end
  end

  defp latest(out, most), do: binary_part(out, max(byte_size(out) - most, 0), min(byte_size(out), most))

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
