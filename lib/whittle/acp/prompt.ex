defmodule Whittle.ACP.Prompt do
  @moduledoc """
  An ACP prompt, read: what the person asked, what came with it for the agent,
  and the files attached.

  A prompt can have several text blocks, and only one of them is what the
  person typed. An app that switches a chat from another agent sends what was
  said so far first, as yaah does ("You're taking over this chat from …"),
  and one that can't add to the system prompt may send its instructions for
  agents first, as yaah does with its UI guide ("# You are running inside …").
  Those are known by how they start, and never routed.

  Of the rest, the last is what was asked, and those before it are what came
  with it. Text split by a file mentioned in it, as an editor sends "explain
  @parser.ex please", is one: blocks are only apart when one text block
  follows another.
  """

  # What an app says when it hands a chat over: who from, then what was said.
  @handoff ~r/\AYou're taking over this chat from (.+?)\. The conversation so far:\s*/s
  # Instructions for agents, not something asked.
  @instructions [~r/\A#\s*You are running inside\b/]
  # Of a hand-off, the latest is kept; of instructions, the start.
  @handoff_most 12_000
  @instructions_most 8_000
  @request_most 4_000
  @image_types ~w(image/png image/jpeg)
  @image_most 8_000_000
  @images 4

  defstruct request: "", rest: "", before: [], handoff: nil, instructions: [], files: [], images: []

  @typedoc """
  `request`, what was asked, as much as is needed to decide who takes it; `rest`,
  what it goes on to say after that, for the large model; `before`, text that came before it, unmarked;
  `handoff`, `%{from: name, text: what was said}` or nil; `instructions`, for
  the agent; `files`, as `Whittle.ACP.Attached.files/1` gives them: `{uri, text}`,
  text nil for a link and `:binary` for an embedded file that isn't text;
  `images`, each as a `data:` address, for a large model that sees.
  """
  @type t :: %__MODULE__{
          request: String.t(),
          rest: String.t(),
          before: [String.t()],
          handoff: %{from: String.t(), text: String.t()} | nil,
          instructions: [String.t()],
          files: [{String.t(), String.t() | nil | :binary}],
          images: [String.t()]
        }

  @doc "Reads ACP prompt blocks."
  def split(blocks) when is_list(blocks) do
    files = Whittle.ACP.Attached.files(blocks)

    {marked, runs} =
      blocks
      |> Enum.reduce({[], [], :gap}, &take/2)
      |> then(fn {marked, runs, _} -> {Enum.reverse(marked), runs |> Enum.reverse() |> Enum.map(&joined/1)} end)

    {request, before} =
      case runs do
        [] -> {"", []}
        _ -> {List.last(runs), Enum.drop(runs, -1)}
      end

    {request, rest} = request |> String.trim() |> String.split_at(@request_most)

    %__MODULE__{
      request: request,
      rest: rest,
      before: for(t <- before, t = String.trim(t), t != "", do: t),
      handoff: marked |> Enum.filter(&match?({:handoff, _}, &1)) |> List.last() |> handoff(),
      instructions: for({:instructions, t} <- marked, do: t |> String.trim() |> start(@instructions_most)),
      files: files,
      images: images(blocks)
    }
  end

  def split(_), do: %__MODULE__{}

  # Only images llama.cpp reads, only their own bytes (never an address to fetch), and not more than it could use.
  defp images(blocks) do
    for(
      %{"type" => "image", "mimeType" => type, "data" => data} <- blocks,
      type in @image_types and is_binary(data) and byte_size(data) <= @image_most and match?({:ok, _}, Base.decode64(data)),
      do: "data:#{type};base64,#{data}"
    )
    |> Enum.take(@images)
  end

  # Text that's marked is put aside. Other text joins the run it's in, unless
  # text came right before it: then it starts one of its own.
  defp take(%{"type" => "text", "text" => t}, {marked, runs, last}) when is_binary(t) do
    cond do
      Regex.match?(@handoff, t) -> {[{:handoff, t} | marked], runs, :gap}
      Enum.any?(@instructions, &Regex.match?(&1, t)) -> {[{:instructions, t} | marked], runs, :gap}
      last == :between -> {marked, [[t | hd(runs)] | tl(runs)], :text}
      true -> {marked, [[t] | runs], :text}
    end
  end

  # A file between two pieces of text keeps them together; anything marked parts them.
  defp take(_, {marked, runs, :text}), do: {marked, runs, :between}
  defp take(_, acc), do: acc

  # Pieces of one message, as they were written: a space only where neither has one.
  defp joined(pieces) do
    pieces
    |> Enum.reverse()
    |> Enum.reduce(fn t, acc ->
      if acc =~ ~r/\s\z/u or t =~ ~r/\A\s/u or acc == "", do: acc <> t, else: acc <> " " <> t
    end)
  end

  defp start(t, most),
    do: if(String.length(t) > most, do: String.slice(t, 0, most) <> "\n[Whittle cut it here, at #{most} characters.]", else: t)

  defp handoff(nil), do: nil

  defp handoff({:handoff, t}) do
    [whole, from] = Regex.run(@handoff, t)
    said = t |> String.replace_prefix(whole, "") |> String.trim()
    said = if String.length(said) > @handoff_most, do: "…" <> String.slice(said, -@handoff_most, @handoff_most), else: said
    %{from: String.slice(from, 0, 100), text: said}
  end

  @doc """
  What was said before the agent took over, as the large model is told it, or
  nil when there's nothing.
  """
  def earlier(%{from: from, text: text}) when text not in ["", "(nothing yet)"],
    do: "Earlier in this chat, with #{from}, before you took it over:\n\n#{text}"

  def earlier(_), do: nil

  @doc "What was asked, with the text that came before it, as the large model is given it."
  def words(%__MODULE__{before: before, request: request, rest: rest}),
    do: Enum.join(before ++ [request <> rest], "\n\n") |> String.trim()
end
