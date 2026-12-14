defmodule Whittle.TUI.Output do
  @moduledoc """
  Where an effect of `whittle tui` writes, in place of the terminal, which
  it would be drawn over: each line it prints, and each report it makes with
  `Whittle.Progress`, goes to the view as `{:tui_progress, updates}`, at most
  ten times a second, so a command that prints a lot doesn't keep it from
  answering keys. Nothing can be read from it: a question gets no answer, so
  it's no.
  """

  @every 100

  @doc "Starts one for `view`, linked to the process that calls it."
  def start(view), do: spawn_link(fn -> loop(%{view: view, pending: [], timer: nil, rest: ""}) end)

  @doc "A function for `Whittle.Progress.with/2` that sends reports to it."
  def reporter(out), do: fn update -> send(out, {:update, update}) end

  @doc "Stops it, without sending what's left: what's done is said once the effect's done."
  def stop(out), do: send(out, :stop)

  defp loop(st) do
    receive do
      {:io_request, from, ref, request} ->
        {reply, st} = request(request, st)
        send(from, {:io_reply, ref, reply})
        loop(st)

      {:update, update} ->
        loop(pending(st, update))

      :flush ->
        if st.pending != [], do: send(st.view, {:tui_progress, Enum.reverse(st.pending)})
        loop(%{st | pending: [], timer: nil})

      :stop ->
        :ok
    end
  end

  defp pending(st, update) do
    timer = st.timer || Process.send_after(self(), :flush, @every)
    %{st | pending: [update | st.pending], timer: timer}
  end

  defp request({:put_chars, _encoding, chars}, st), do: put(chars, st)
  defp request({:put_chars, chars}, st), do: put(chars, st)
  defp request({:put_chars, _encoding, m, f, a}, st), do: put(apply(m, f, a), st)
  defp request({:put_chars, m, f, a}, st), do: put(apply(m, f, a), st)

  defp request({:requests, requests}, st) do
    Enum.reduce(requests, {:ok, st}, fn r, {_, st} -> request(r, st) end)
  end

  defp request({:setopts, _}, st), do: {:ok, st}
  defp request(:getopts, st), do: {{:ok, [binary: true, encoding: :unicode]}, st}
  defp request({:get_geometry, _}, st), do: {{:error, :enotsup}, st}
  # Someone asked a question, and nobody's there to answer it here.
  defp request(_, st), do: {:eof, st}

  defp put(chars, st) do
    text = st.rest <> IO.chardata_to_string(chars)
    parts = String.split(text, ~r/[\r\n]/)
    {lines, [rest]} = Enum.split(parts, -1)

    st =
      lines
      |> Enum.map(&Whittle.Progress.plain/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.reduce(st, &pending(&2, %{line: &1}))

    {:ok, %{st | rest: String.slice(rest, -2000, 2000)}}
  rescue
    _ -> {:ok, st}
  end
end
