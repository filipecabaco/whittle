defmodule Whittle.Actions do
  @moduledoc """
  The only things Whittle can change on this Mac: the volume, whether it stays
  awake, and whether the screen is on. All are easy to undo.

  Plain rules must understand a request, whatever a model makes of it, so a
  model's wrong guess can't do anything. Only someone typing can ask: Pi and other programs can't.
  """
  alias Whittle.Models

  # Starts a program that carries on after Whittle stops, and prints its number.
  @detach ~S|use POSIX; my $p = fork; if ($p) { print $p; exit } POSIX::setsid(); open STDIN, "</dev/null"; open STDOUT, ">/dev/null"; open STDERR, ">/dev/null"; exec @ARGV|

  def detach, do: @detach

  @doc "What a request asks for, or why nothing will be done."
  def parse(request) do
    text = request |> String.downcase() |> String.replace("’", "'")
    wanted = Enum.reject([awake(text), screen(text), volume(text)], &is_nil/1)

    case wanted do
      [{:error, _} = error] -> error
      [action] -> {:ok, action}
      [] -> {:error, "Whittle can change the volume, keep the Mac awake, or turn the screen off."}
      _ -> {:error, "Ask for one thing at a time."}
    end
  end

  @doc "An action, in words."
  def describe({:volume, n}), do: "Set the volume to #{n}%"
  def describe({:volume_by, n}), do: "Turn the volume #{if n > 0, do: "up", else: "down"}"
  def describe({:mute, on}), do: if(on, do: "Mute the sound", else: "Turn the sound on")
  def describe({:awake, minutes}), do: "Keep the Mac awake for #{length_of(minutes)}"
  def describe(:sleep_normally), do: "Let the Mac sleep as normal"
  def describe(:screen_off), do: "Turn the screen off"

  @doc "Does one. Returns what was done."
  def run(action, cmd \\ &cmd/2)

  def run({:volume, n}, cmd) when n in 0..100, do: set_volume(n, cmd)

  def run({:volume_by, step}, cmd) when step in [-10, 10] do
    case Regex.run(~r/output volume:(\d+)/, elem(cmd.("/usr/bin/osascript", ["-e", "get volume settings"]), 0)) do
      [_, now] -> set_volume((String.to_integer(now) + step) |> max(0) |> min(100), cmd)
      nil -> {:error, "These speakers set their own volume."}
    end
  end

  def run({:mute, on}, cmd) when is_boolean(on) do
    done(cmd.("/usr/bin/osascript", ["-e", "set volume output muted #{on}"]), if(on, do: "Muted.", else: "Sound is on."))
  end

  def run(:screen_off, cmd), do: done(cmd.("/usr/bin/pmset", ["displaysleepnow"]), "Screen off.")

  def run({:awake, minutes}, cmd) when minutes in 1..480 do
    stop_awake(cmd)
    args = ["/usr/bin/caffeinate", "-di", "-t", "#{minutes * 60}"]

    case cmd.("/usr/bin/perl", ["-e", @detach | args]) do
      {pid, 0} ->
        File.mkdir_p!(Models.home())
        File.write!(awake_file(), JSON.encode!(%{pid: String.trim(pid), command: Enum.join(args, " ")}))
        {:ok, "Staying awake for #{length_of(minutes)}."}

      _ ->
        {:error, "That didn't work."}
    end
  end

  def run(:sleep_normally, cmd) do
    if stop_awake(cmd), do: {:ok, "Sleeping as normal."}, else: {:error, "Whittle wasn't keeping it awake."}
  end

  ## Requests

  defp awake(text) do
    cond do
      text =~ ~r/\b(don't|do not|never|not)\b.*\b(let|allow)\b.*\bsleep\b/ -> minutes(text)
      text =~ ~r/\b(stop|don't|do not|no longer|end|cancel)\b.*\bawake\b|\b(let|allow)\b.*\bsleep\b/ -> :sleep_normally
      text =~ ~r/\bawake\b|\bcaffeinate\b|\bstay (up|on)\b|\b(don't|do not|no|prevent|stop).*\bsleep(ing)?\b/ -> minutes(text)
      true -> nil
    end
  end

  defp minutes(text) do
    n =
      case Regex.run(~r/(\d+)\s*(h|m)?/, text) do
        [_, n, "h"] -> String.to_integer(n) * 60
        [_, n | _] -> String.to_integer(n)
        nil -> if(text =~ "half an hour", do: 30, else: 60)
      end

    if n in 1..480, do: {:awake, n}, else: {:error, "Between a minute and 8 hours."}
  end

  defp screen(text) do
    if text =~ ~r/\b(screen|display|monitor)s?\b/ and text =~ ~r/\boff\b|\bsleep\b/ and not negative?(text) and
         not (text =~ "awake"),
       do: :screen_off
  end

  defp volume(text) do
    cond do
      not (text =~ ~r/\b(volume|sound|audio|louder|quieter|mute|unmute|silence)\b/) -> nil
      text =~ ~r/\bunmute\b|\b(sound|audio) on\b/ -> {:mute, false}
      negative?(text) -> nil
      text =~ ~r/\bmute\b|\bsilence\b|\b(sound|audio|volume) off\b/ -> {:mute, true}
      number = Regex.run(~r/(\d+)/, text) -> number |> hd() |> String.to_integer() |> level()
      text =~ ~r/\b(louder|up|raise|increase|higher)\b/ -> {:volume_by, 10}
      text =~ ~r/\b(quieter|down|lower|reduce|decrease|softer)\b/ -> {:volume_by, -10}
      true -> {:error, "How loud? From 0 to 100."}
    end
  end

  defp level(n) when n in 0..100, do: {:volume, n}
  defp level(_), do: {:error, "How loud? From 0 to 100."}

  defp negative?(text), do: text =~ ~r/\b(don't|do not|never|not)\b/

  ## Doing

  defp set_volume(n, cmd), do: done(cmd.("/usr/bin/osascript", ["-e", "set volume output volume #{n}"]), "Volume #{n}%.")

  # Only ever stops the one it started: the process must still be that command.
  defp stop_awake(cmd) do
    with {:ok, text} <- File.read(awake_file()),
         {:ok, %{"pid" => pid, "command" => command}} <- JSON.decode(text),
         File.rm(awake_file()),
         true <- pid =~ ~r/^\d+$/,
         {running, 0} <- cmd.("/bin/ps", ["-p", pid, "-o", "args="]),
         true <- String.trim(running) == command,
         {_, 0} <- cmd.("/bin/kill", [pid]) do
      true
    else
      _ -> false
    end
  end

  defp awake_file, do: Path.join(Models.home(), "awake.json")

  defp length_of(minutes) when rem(minutes, 60) == 0 and minutes > 60, do: "#{div(minutes, 60)} hours"
  defp length_of(60), do: "an hour"
  defp length_of(1), do: "a minute"
  defp length_of(minutes), do: "#{minutes} minutes"

  defp done({_, 0}, message), do: {:ok, message}
  defp done(_, _), do: {:error, "That didn't work."}

  defp cmd(program, args) do
    System.cmd(program, args, stderr_to_stdout: true)
  rescue
    _ -> {"", 1}
  end
end
