defmodule Whittle.TUI do
  @moduledoc """
  `whittle tui`, or `whittle` on its own in a terminal: a chat, your
  models, what Whittle did, and what it missed, a screen each. The
  screens are `Whittle.TUI.View`, drawn by `Whittle.TUI.Draw` from
  `Whittle.TUI.State`, with Breeze.

  It needs a terminal it can draw in, so it says why not, rather than start,
  when it's run from a script or an editor, or TERM is unset or dumb; bare
  `whittle` prints its help then instead.
  """

  @doc "Why it can't start, or nil: given whether stdin and stdout are a terminal, and TERM."
  def refusal(stdin?, stdout?, term) do
    cond do
      not (stdin? and stdout?) ->
        "whittle tui needs a terminal to draw in. For other programs: whittle list --json, or whittle stats --json"

      term in [nil, "", "dumb"] ->
        "whittle tui needs a terminal that can draw, and TERM is #{if term in [nil, ""], do: "unset", else: "dumb"}. Try: TERM=xterm-256color whittle tui"

      true ->
        nil
    end
  end

  @doc """
  Runs it until q or Ctrl+C, and puts the terminal back as it was. `:tty`,
  given `:stdin` or `:stdout`, says whether it's a terminal, for tests.
  `:screen` is the one it opens on, such as `:stats`, instead of the chat.
  """
  def run(opts \\ []) do
    case refused(opts) do
      nil -> start(opts[:screen])
      why -> {:error, why}
    end
  end

  @doc """
  Why it can't start here and now, or nil: `refusal/3` for this process's
  stdin, stdout and TERM. `whittle` on its own opens it when it's nil, and
  prints the help otherwise. `:tty` is as `run/1` takes it.
  """
  def refused(opts \\ []) do
    tty = opts[:tty] || (&(:prim_tty.isatty(&1) == true))
    refusal(tty.(:stdin), tty.(:stdout), System.get_env("TERM"))
  end

  defp start(screen) do
    {:ok, _} = Application.ensure_all_started(:breeze)
    # A log line would be drawn over the screen.
    %{level: level} = :logger.get_primary_config()
    :logger.set_primary_config(:level, :none)
    encoding = unicode()
    pastes(true)
    Whittle.Host.errors_to(Path.join([Whittle.Models.home(), "run", "tui.log"]))

    try do
      # Packed, Ctrl+C comes as SIGTERM, which ends Whittle at once (see Whittle.Interrupt), so the
      # session is stopped first, which leaves the alternate screen and shows the cursor again.
      # Where Ctrl+C comes as a key instead, it's bound here.
      {:ok, session} =
        Breeze.Server.start_link(
          view: Whittle.TUI.View,
          start_opts: [screen: screen],
          mouse: true,
          terminal_opts: [adapter: Whittle.TUI.Terminal],
          global_keybindings: [{"^c", fn _, term -> {:stop, term} end}]
        )

      Process.unlink(session)

      Whittle.Interrupt.on_stop(fn ->
        Breeze.Server.stop(session)
        pastes(false)
        mouse(false)
      end)

      ref = Process.monitor(session)

      receive do
        {:DOWN, ^ref, :process, _, why} when why in [:normal, :shutdown] -> :ok
        {:DOWN, ^ref, :process, _, {:shutdown, _}} -> :ok
        {:DOWN, ^ref, :process, _, why} -> {:error, "whittle tui stopped: #{inspect(why)}"}
      end
    after
      Whittle.Interrupt.on_stop(nil)
      Whittle.Host.errors_to(nil)
      pastes(false)
      mouse(false)
      :logger.set_primary_config(:level, level)
      :io.setopts(:standard_io, encoding: encoding)
    end
  end

  # The terminal marks what's pasted, so a line of it isn't taken for Enter, nor a letter for a key.
  # Said to the terminal itself: once Breeze has had stdout, nothing written to it the usual way gets there.
  defp pastes(on), do: File.write("/dev/tty", "\e[?2004#{if on, do: "h", else: "l"}")

  @doc """
  Has the terminal send clicks and the wheel here, or keep them, to select text and scroll with.
  """
  def mouse(on), do: File.write("/dev/tty", if(on, do: "\e[?1000h\e[?1006h", else: "\e[?1006l\e[?1000l"))

  @doc """
  Has the terminal take UTF-8, and gives the encoding it had, to put back.

  Erlang's terminal driver takes UTF-8 only when LC_ALL, LC_CTYPE or LANG says
  UTF-8. Under LANG=C, or a locale it doesn't know, it's latin1: it drops each
  character past latin1 and sends `·` as a byte that isn't UTF-8, so borders,
  bars, arrows and dots go missing. Setting standard_io's encoding has the
  driver take UTF-8 whatever the locale.
  """
  def unicode do
    was = Keyword.get(:io.getopts(:standard_io), :encoding, :latin1)
    :io.setopts(:standard_io, encoding: :unicode)
    was
  end
end
