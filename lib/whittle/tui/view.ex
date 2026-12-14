defmodule Whittle.TUI.View do
  @moduledoc """
  `whittle tui`'s Breeze view. It lays out what `Whittle.TUI.Draw` works out
  with Breeze's blocks: rounded `panel`s, a `modal` for each question, a
  `keybinding_bar`, a `spinner` while something's read or done, and a
  `flash_group` toast for what just happened. It hands keys to
  `Whittle.TUI.State`, and carries out effects with `Whittle.TUI.Effects`,
  each in a process of its own whose output goes nowhere, so nothing is
  written over the screen.

  `mount/2` takes `run:`, in place of `Whittle.TUI.Effects.run/1`, and
  `async: false`, to carry effects out at once, for tests.
  """
  use Breeze.View
  import Breeze.Blocks
  alias Whittle.TUI.{Draw, Effects, State}

  @every 5_000

  def mount(opts, term) do
    {state, effects} = State.start()
    term = assign(term, state: state, run: opts[:run] || (&Effects.run/1), async: Keyword.get(opts, :async, true))
    if term.assigns.async, do: Process.send_after(self(), :tick, @every)
    {:ok, carry(term, effects)}
  end

  def render(assigns) do
    assigns = assign(assigns, frame: Draw.frame(assigns.state, assigns.breeze.terminal))

    ~H"""
    <box class={"w-#{@frame.width} h-#{@frame.height}"}>
      <.line pieces={@frame.tabs} width={@frame.width} />
      <.line pieces={@frame.rule} width={@frame.width} />
      <box class={"w-#{@frame.width} h-#{@frame.height - 3} overflow-hidden"}>
        <box :for={row <- @frame.rows} class={"inline w-#{@frame.width}"}>
          <.region :for={p <- row} panel={p} />
        </box>
      </box>
      <.footer frame={@frame} />
      <.modal :if={@frame.dialog} id="dialog" br-change="closed" width={@frame.dialog.width} height={@frame.dialog.height} dim class="border-rounded border-accent bg-none">
        <:title> {@frame.dialog.title} </:title>
        <box class="pt-1 pl-2">
          <.line :for={l <- @frame.dialog.lines} pieces={l} width={@frame.dialog.width - 6} />
        </box>
      </.modal>
      <.flash_group
        :if={@frame.flash && !@frame.dialog}
        id="flash"
        flash={[%{kind: :info, message: @frame.flash, highlight: "accent"}]}
        width={min(Draw.width(@frame.flash) + 6, 60)}
        offset={2}
        variant="rounded"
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
    <box class={"inline h-1 w-#{@width} overflow-hidden"}>
      <box :for={{text, tone} <- @pieces} class={"h-1 w-#{Draw.width(text)} #{Draw.class(tone)}"}>{text}</box>
    </box>
    """
  end

  attr(:panel, :map, required: true)

  # A rounded panel with its title on the border, and what's beside the title on the right.
  defp region(assigns) do
    ~H"""
    <box class={"w-#{@panel.width} h-#{@panel.height}"}>
      <.panel class={"w-#{@panel.width} h-#{@panel.height} border-rounded border-8 bg-none"} title_class="bold text-none bg-none" hide_focus_indicator>
        <:title> {@panel.title} </:title>
        <box class="pl-1">
          <.line :for={l <- @panel.lines} pieces={l} width={@panel.width - 4} />
        </box>
      </.panel>
      <box :if={@panel.aside} class="absolute top-0 right-2 layer-2 text-accent"> {@panel.aside} </box>
    </box>
    """
  end

  attr(:frame, :map, required: true)

  # The keys on the left; on the right, a spinner and what's being done.
  defp footer(assigns) do
    busy = assigns.frame.busy
    right = if busy, do: min(Draw.width(busy) + 5, div(assigns.frame.width, 2)), else: 0

    assigns =
      assign(assigns,
        right: right,
        left: assigns.frame.width - right,
        keys: Enum.map(assigns.frame.keys, fn {key, label} -> %{key: key, label: label} end)
      )

    ~H"""
    <box class={"inline h-1 w-#{@frame.width}"}>
      <box class={"h-1 w-#{@left} overflow-hidden"}>
        <.keybinding_bar keybindings={@keys} class={"inline h-1 w-#{@left} overflow-hidden pl-2"} />
      </box>
      <box :if={@frame.busy} class={"inline h-1 w-#{@right} overflow-hidden"}>
        <.spinner id="busy" active class="w-1 h-1 text-accent bg-none" />
        <box class={"h-1 w-#{@right - 1} text-8 overflow-hidden"}> {Draw.cut(@frame.busy, @right - 3)}</box>
      </box>
    </box>
    """
  end

  def handle_event(:input, event, term) do
    {state, effects} = State.key(term.assigns.state, key(event))

    if :quit in effects,
      do: {:stop, term},
      else: {:noreply, term |> assign(state: state) |> carry(effects)}
  end

  # Esc on a dialog comes as Breeze's modal closing.
  def handle_event("closed", _, term), do: handle_event(:input, "Escape", term)
  def handle_event(_, _, term), do: {:noreply, term}

  def handle_info({:tui, found}, term) do
    {state, effects} = State.got(term.assigns.state, found)
    {:noreply, term |> assign(state: state) |> carry(effects)}
  end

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
      key in ["\d", "\b"] -> "Backspace"
      key == "Space" -> " "
      true -> key
    end
  end

  def key(key) when is_binary(key), do: key
  def key(_), do: ""

  defp carry(term, []), do: term

  defp carry(%{assigns: %{async: false}} = term, effects) do
    Enum.reduce(effects, term, fn effect, term ->
      {state, more} = State.got(term.assigns.state, term.assigns.run.(effect))
      term |> assign(state: state) |> carry(more)
    end)
  end

  defp carry(term, effects) do
    view = self()
    run = term.assigns.run

    for effect <- effects do
      Task.start(fn ->
        # Whatever it prints goes nowhere, so it can't be written over the screen.
        {:ok, io} = StringIO.open("")
        Process.group_leader(self(), io)
        send(view, {:tui, safely(run, effect)})
      end)
    end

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
  defp failed({:load, :retro}, why), do: {:retro, {:error, why}}
  defp failed({:details, name}, why), do: {:details, name, {:error, why}}
  defp failed({:fetch, name, :details}, why), do: {:details, name, {:error, why}}
  defp failed({:fetch, name, :add}, why), do: {:prepared, name, {:error, why}}
  defp failed(_, why), do: {:done, "That didn't work", {:error, why}, []}
end
