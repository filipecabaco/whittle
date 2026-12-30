defmodule Whittle.TUI.View do
  @moduledoc """
  `whittle tui`'s Breeze view. It lays out what `Whittle.TUI.Draw` works out
  with Breeze's blocks: a square-cornered `modal` for each question, a
  `spinner` while something's read or done, and a `flash_group` toast for
  what just happened, with the keys along the bottom. Each line is one box of
  styled runs (see `Whittle.TUI.Draw.style/1`): the blue only marks the
  screen shown, the row picked, the answer asked for and how far it's got. It hands keys to
  `Whittle.TUI.State`, and carries out effects with `Whittle.TUI.Effects`,
  each in a process of its own whose output goes to a `Whittle.TUI.Output`,
  not the terminal, so nothing is written over the screen. What it prints,
  and what it reports with `Whittle.Progress`, comes back as how far a job
  has got, for the dialog that shows it, or the bottom line once that's hidden.

  The Chat screen's effects go to `Whittle.TUI.Chat`, in the order they came,
  which is started when it's first needed, and again if it stops.

  `mount/2` takes `screen:`, the one to open on, and for tests `run:`, in place
  of `Whittle.TUI.Effects.run/1`, `async: false`, to carry effects out at once,
  and `chat:`, what `Whittle.TUI.Chat.start/2` is given.
  """
  use Breeze.View
  import Breeze.Blocks
  alias Whittle.TUI.{Chat, Draw, Effects, Mouse, Output, State}

  @every 5_000
  # What a terminal says a paste ends with.
  @pasted "\e[201~"

  def mount(opts, term) do
    {state, effects} = if screen = opts[:screen], do: State.start(screen), else: State.start()

    term =
      assign(term,
        state: state,
        run: opts[:run] || (&Effects.run/1),
        async: Keyword.get(opts, :async, true),
        chat: nil,
        chat_opts: opts[:chat] || [],
        pasting: nil
      )

    if term.assigns.async, do: Process.send_after(self(), :tick, @every)
    {:ok, carry(term, effects)}
  end

  def render(assigns) do
    assigns = assign(assigns, frame: Draw.frame(assigns.state, assigns.breeze.terminal))

    ~H"""
    <box id="screen" implicit={Whittle.TUI.EveryKey} focusable class={"w-#{@frame.width} h-#{@frame.height}"}>
      <.line pieces={@frame.tabs} width={@frame.width} />
      <.line pieces={@frame.rule} width={@frame.width} />
      <box class={"w-#{@frame.width} h-#{@frame.height - 3} overflow-hidden"}>
        <.line :for={l <- Draw.screen_lines(@frame.rows)} pieces={l} width={@frame.width} />
      </box>
      <.footer frame={@frame} />
      <.modal :if={@frame.dialog} id="dialog" br-change="closed" width={@frame.dialog.width} height={@frame.dialog.height} dim class="border-line bg-none">
        <:title> {@frame.dialog.title} </:title>
        <box id="in-dialog" implicit={Whittle.TUI.EveryKey} focusable class="pt-1 pl-2">
          <.line :for={l <- @frame.dialog.lines} pieces={l} width={@frame.dialog.width - 6} />
        </box>
      </.modal>
      <.flash_group
        :if={@frame.flash && !@frame.dialog}
        id="flash"
        flash={[%{kind: :info, message: @frame.flash, highlight: 8}]}
        width={min(Draw.width(@frame.flash) + 6, max(60, min(@frame.width - 10, 90)))}
        offset={2}
        variant="default"
        class="bg-none"
      />
    </box>
    """
  end

  attr(:pieces, :list, required: true)
  attr(:width, :integer, required: true)

  # A line of `{text, tone}` pieces, each in its own colour.
  defp line(assigns) do
    ~H"""
    <box class={"h-1 w-#{@width} overflow-hidden"}>{spans(@pieces)}</box>
    """
  end

  # One box a line, its pieces styled runs of text in it: a box a piece made each key take far longer.
  defp spans([]), do: ""
  defp spans(pieces), do: Enum.map(pieces, fn {text, tone} -> BackBreeze.TextSpan.new(text, Draw.style(tone)) end)

  attr(:frame, :map, required: true)

  # The keys on the left; on the right, a spinner and what's being done.
  defp footer(assigns) do
    busy = assigns.frame.busy
    right = if busy, do: min(Draw.width(busy) + 5, div(assigns.frame.width, 2)), else: 0

    assigns =
      assign(assigns,
        right: right,
        left: assigns.frame.width - right
      )

    ~H"""
    <box class={"inline h-1 w-#{@frame.width}"}>
      <box class={"h-1 w-#{@left} overflow-hidden"}>{spans(Draw.line(@frame.footer, @left))}</box>
      <box :if={@frame.busy} class={"inline h-1 w-#{@right} overflow-hidden"}>
        <.spinner id="busy" active class="w-1 h-1 bg-none" style={Draw.style(:accent)} />
        <box class={"h-1 w-#{@right - 1} overflow-hidden"}>{spans(Draw.line([{" ", :plain} | @frame.busy_pieces], @right - 2))}</box>
      </box>
    </box>
    """
  end

  # A dialog's lines start a line under its title and two columns in, as its box in render/1 has it.
  def handle_event(:input, %{"mouse" => mouse} = event, term) do
    inside = if event["target"] == "in-dialog", do: {event["col"] - 2, event["row"] - 1}
    %{state: state} = term.assigns
    %{state | size: size(term, state.size)} |> Mouse.event(mouse, inside) |> done(term)
  end

  def handle_event(:input, event, term) do
    case pasted(term.assigns.pasting, key(event)) do
      {:more, so_far} ->
        {:noreply, assign(term, pasting: so_far)}

      # Typed faster than it's read, a line and its Enter come as one.
      {:key, {:line, text}} ->
        with {:noreply, term} <- pressed({:text, text}, assign(term, pasting: nil)), do: pressed("Enter", term)

      {:key, key} ->
        pressed(key, assign(term, pasting: nil))
    end
  end

  # Esc on a dialog comes as Breeze's modal closing.
  def handle_event("closed", _, term), do: handle_event(:input, "Escape", term)
  def handle_event(_, _, term), do: {:noreply, term}

  defp pressed(key, term) do
    %{state: state} = term.assigns
    %{state | size: size(term, state.size)} |> State.key(key) |> done(term)
  end

  defp done({state, effects}, term) do
    if :quit in effects,
      do: {:stop, term},
      else: {:noreply, term |> assign(state: state) |> carry(effects)}
  end

  defp size(%{terminal: %{size: %{width: w, height: h}}}, _), do: {w, h}
  defp size(_, size), do: size

  @doc """
  What's pasted comes between two marks, in one part or several, so none of it
  is taken for a key: `{:more, so_far}` until the end of it, then `{:key,
  {:text, all}}`. Anything else is the key it is.
  """
  def pasted(nil, "200~" <> text), do: pasted("", text)
  def pasted(nil, key), do: {:key, key}

  def pasted(so_far, part) do
    part = %{"Enter" => "\n", "NewLine" => "\n", "201~" => @pasted}[part] || part

    part =
      case part do
        {:line, text} -> text <> "\r"
        {:text, text} -> text
        key -> key
      end

    case String.split(so_far <> part, @pasted, parts: 2) do
      [all, _] -> {:key, {:text, all}}
      [so_far] -> {:more, so_far}
    end
  end

  def handle_info({:DOWN, _, :process, pid, why}, %{assigns: %{chat: pid}} = term),
    do: handle_info({:tui, {:chat, {:broke, inspect(why)}}}, assign(term, chat: nil))

  def handle_info({:tui, found}, term) do
    {state, effects} = State.got(term.assigns.state, found)
    {:noreply, term |> assign(state: state) |> carry(effects)}
  end

  def handle_info({:tui_progress, updates}, term),
    do: {:noreply, assign(term, state: State.progress(term.assigns.state, updates))}

  def handle_info(:tick, term) do
    Process.send_after(self(), :tick, @every)
    {state, effects} = State.tick(term.assigns.state)
    {:noreply, term |> assign(state: state) |> carry(effects)}
  end

  def handle_info(_, term), do: {:noreply, term}

  @doc "A key as `Whittle.TUI.State.key/2` takes it, from Breeze's event."
  def key(%{"key" => key} = event) do
    cond do
      event["ctrlKey"] && key == "i" -> "\t"
      event["__batched_printable__"] && String.length(key) > 1 -> {:text, key}
      key in ["\d", "\b", "Backspace"] -> "Backspace"
      key == "Enter" and (event["shiftKey"] || event["altKey"]) -> "NewLine"
      # Only from terminals that tell it apart: from the others it's Enter.
      key == "Enter" and event["ctrlKey"] -> "SendNow"
      event["ctrlKey"] && key == "j" -> "NewLine"
      key in ["ArrowLeft", "ArrowRight"] and (event["ctrlKey"] || event["altKey"]) -> "Word" <> String.trim_leading(key, "Arrow")
      event["ctrlKey"] && key =~ ~r/\A[a-z]\z/ -> "^" <> key
      key == "Space" -> " "
      true -> key
    end
  end

  # Option with Enter or an arrow, as a terminal that sends Esc for it has them.
  def key(key) when key in ["\e\r", "\n"], do: "NewLine"
  def key("\eb"), do: "WordLeft"
  def key("\ef"), do: "WordRight"
  def key("\d"), do: "Backspace"
  def key("\e" <> _ = key), do: key
  def key("200~" <> _ = key), do: key

  # Several keys at once, with a line break in them. Only one line that ends in Enter is sent;
  # more is a paste from a terminal that doesn't mark one.
  def key(key) when is_binary(key) and byte_size(key) > 1 do
    case String.split(key, ["\r\n", "\r", "\n"]) do
      [_] -> key
      _ -> several(key)
    end
  end

  def key(key) when is_binary(key), do: key
  def key(_), do: ""

  defp several(key) do
    case String.split(key, "\r") do
      [line, ""] -> if String.contains?(line, ["\n", @pasted]), do: {:text, key}, else: {:line, line}
      _ -> {:text, key}
    end
  end

  defp carry(term, []), do: term

  # In the order they came, as what's asked in a chat and then stopped must be.
  defp carry(term, [{:chat, what} | effects]), do: what |> tell(term) |> carry(effects)

  defp carry(%{assigns: %{async: false}} = term, effects) do
    Enum.reduce(effects, term, fn effect, term ->
      {state, more} = State.got(term.assigns.state, term.assigns.run.(effect))
      term |> assign(state: state) |> carry(more)
    end)
  end

  defp carry(term, effects) do
    {chat, effects} = Enum.split_with(effects, &match?({:chat, _}, &1))
    term = Enum.reduce(chat, term, fn {_, what}, term -> tell(what, term) end)
    view = self()
    run = term.assigns.run

    for effect <- effects do
      Task.start(fn ->
        # Whatever it prints, and reports, goes to the view as how far it's got, never over the screen.
        out = Output.start(view)
        Process.group_leader(self(), out)
        found = Whittle.Progress.with(Output.reporter(out), fn -> safely(run, effect) end)
        Output.stop(out)
        send(view, {:tui, found})
      end)
    end

    term
  end

  defp tell(what, term) do
    term =
      if term.assigns.chat do
        term
      else
        pid = Chat.start(self(), term.assigns.chat_opts)
        Process.monitor(pid)
        assign(term, chat: pid)
      end

    Chat.tell(term.assigns.chat, what)
    term
  end

  defp safely(run, effect) do
    run.(effect)
  rescue
    e -> failed(effect, Exception.message(e))
  catch
    kind, why -> failed(effect, "#{kind}: #{inspect(why)}")
  end

  defp failed({:load, :installed}, _why), do: {:installed, []}
  defp failed({:load, :index}, why), do: {:index, {:error, why}}
  defp failed({:load, :stats}, why), do: {:stats, {:error, why}, System.os_time(:second)}
  defp failed({:session, id}, why), do: {:session, id, {:error, why}}
  defp failed({:load, :retro}, why), do: {:retro, {:error, why}}
  defp failed({:load, :settings}, why), do: {:settings, {:error, why}}
  defp failed({:load, :evals}, why), do: {:evals, {:error, why}}
  defp failed({:load, :memory}, why), do: {:memory, {:error, why}}
  defp failed({:load, :projects}, why), do: {:projects, {:error, why}}
  defp failed({:save_project, input, _}, why), do: {:saved_project, input, {:error, why}}
  defp failed({:load, :jobs}, why), do: {:jobs, {:error, why}}
  defp failed({:load, :chat}, why), do: {:flash, "Couldn't read your chats: #{why}"}
  defp failed({:setting, key, value}, why), do: {:set, key, value, {:error, why}}
  defp failed({:details, name}, why), do: {:details, name, {:error, why}}
  defp failed({:fetch, name, :details}, why), do: {:details, name, {:error, why}}
  defp failed({:fetch, name, :add}, why), do: {:prepared, name, {:error, why}}
  defp failed({:suggest, name}, why), do: {:suggested, name, {:error, why}}
  defp failed(:teach_offers, _why), do: {:offered, []}
  defp failed({:not_kept, _, _}, _why), do: :noted
  defp failed(_, why), do: {:done, "That didn't work", {:error, why}, []}
end
