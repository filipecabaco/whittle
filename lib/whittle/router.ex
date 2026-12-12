defmodule Whittle.Router do
  @moduledoc """
  Decides which micro model should take a request, if any.

  Not a language model: it compares the request's words, and pieces of words,
  with requests each model is known to handle, and picks the closest. If nothing
  is close, or two are about as close, it picks none. It takes well under a
  millisecond once built, and a new model only needs to bring some requests.
  """
  alias Whittle.{Models, Practice, Shell}

  @per_model 60
  @nearest 3
  @alike 0.06

  @doc "Learns the known requests. Build it once and keep it."
  def build(known \\ known(Models.all())) do
    # Working out the cut takes a while, and the same requests come again and
    # again, so a few are kept. Others that land in the same place replace them.
    Models.remember({__MODULE__, :erlang.phash2(known, 8)}, known, fn -> built(known) end)
  end

  defp built(known) do
    texts = Enum.map(known, &elem(&1, 0))
    rarity = texts |> Enum.flat_map(&Map.keys(pieces(&1))) |> Enum.frequencies()
    weigh = %{rarity: rarity, count: length(texts)}
    examples = Enum.map(known, fn {text, name} -> {vector(text, weigh), name} end)
    %{weigh: weigh, examples: examples, cut: cut(examples)}
  end

  @doc "The model's name or nil, and how close each was."
  def pick(router, request) do
    ranked = rank(vector(request, router.weigh), router.examples)
    {decide(ranked, router.cut), ranked}
  end

  @doc """
  Sorts requests into groups that look alike: joins the two closest groups, over
  and over, until none are close. A guess, for someone to check.
  """
  def alike(router, requests) do
    v = Map.new(requests, &{&1, vector(&1, router.weigh)})
    requests = Map.keys(v)
    near = for a <- requests, b <- requests, into: %{}, do: {{a, b}, close(v[a], v[b])}
    join(Enum.map(requests, &[&1]), near)
  end

  defp join(groups, near) do
    pairs = for {a, i} <- Enum.with_index(groups), b <- Enum.drop(groups, i + 1), do: {average(a, b, near), a, b}

    case Enum.max_by(pairs, &elem(&1, 0), fn -> {0, [], []} end) do
      {close, a, b} when close >= @alike -> join([a ++ b | groups -- [a, b]], near)
      _ -> groups
    end
  end

  defp average(a, b, near), do: Enum.sum(for(x <- a, y <- b, do: near[{x, y}])) / (length(a) * length(b))

  @doc "Whichever is closest, or nil if nothing is at all close."
  def nearest(router, request) do
    case rank(vector(request, router.weigh), router.examples) do
      [{name, close} | _] when close > 0.02 -> name
      _ -> nil
    end
  end

  @doc "Which of some texts are closest to a request, best first, by where they are in the list."
  def closest(texts, request, count) do
    rarity = texts |> Enum.flat_map(&Map.keys(pieces(&1))) |> Enum.frequencies()
    weigh = %{rarity: rarity, count: length(texts)}
    v = vector(request, weigh)

    texts
    |> Enum.with_index(fn text, i -> {close(v, vector(text, weigh)), i} end)
    |> Enum.filter(&(elem(&1, 0) > @alike))
    |> Enum.sort(:desc)
    |> Enum.take(count)
    |> Enum.map(&elem(&1, 1))
  end

  @doc "The text to route by: the request, and the name of what it's about."
  def text(request, nil), do: request

  def text(request, data),
    do: "#{request} #{data |> String.split([" contains", " returns", "\n"]) |> hd() |> String.slice(0, 80)}"

  @doc "Each model's own tests should reach it, and the rest should reach none."
  def score(router) do
    cases =
      Enum.map(Shell.tests(), &{text(&1.request, &1.about), shell()}) ++ Enum.map(lines("tests.txt"), &{&1, nil})

    for {request, want} <- cases do
      {got, _} = pick(router, request)
      %{request: request, want: want, got: got, pass: want == got}
    end
  end

  ## Known requests

  @doc "The model that writes shell commands, if one's been added."
  def shell, do: Whittle.Capabilities.name("shell")

  @doc "What models say they handle, and their checked practice requests."
  def known(models) do
    for(m <- models, m["kind"] not in ["tool", "cli"], text <- requests(m), do: {text, m["name"]}) ++
      Enum.map(lines("none.txt"), &{&1, nil})
  end

  defp requests(%{"name" => name}) do
    practice = name |> Practice.load() |> Practice.kept() |> Enum.sort_by(&:erlang.phash2(&1["request"])) |> Enum.take(@per_model)
    Enum.map(Models.requests(name), &text(&1, nil)) ++ Enum.map(practice, &text(&1["request"], &1["about"]))
  end

  defp lines(file) do
    [Models.priv(), "router", file]
    |> Path.join()
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
  end

  ## Comparing

  # Whole words, and runs of three or four letters, so "issue" is close to "issues".
  defp pieces(text) do
    words = Regex.scan(~r/[\p{L}\p{N}]+/u, String.downcase(text)) |> List.flatten()

    runs =
      for word <- words, w = "<#{word}>", n <- 3..4, i <- 0..(String.length(w) - n)//1, do: String.slice(w, i, n)

    Enum.frequencies(Enum.map(words, &{:word, &1}) ++ runs)
  end

  # Rare pieces count for more. Scaled to length one, so long requests don't win.
  defp vector(text, %{rarity: rarity, count: count}) do
    v = Map.new(pieces(text), fn {k, n} -> {k, n * :math.log((count + 1) / (Map.get(rarity, k, 0) + 1))} end)
    size = :math.sqrt(Enum.sum_by(v, fn {_, x} -> x * x end))
    if size == 0, do: %{}, else: Map.new(v, fn {k, x} -> {k, x / size} end)
  end

  defp close(a, b), do: Enum.sum_by(a, fn {k, x} -> x * Map.get(b, k, 0) end)

  # How close each model is: the average of its nearest few.
  defp rank(v, examples) do
    examples
    |> Enum.group_by(&elem(&1, 1), &close(v, elem(&1, 0)))
    |> Enum.map(fn {name, scores} ->
      top = scores |> Enum.sort(:desc) |> Enum.take(@nearest)
      {name, Enum.sum(top) / length(top)}
    end)
    |> Enum.sort_by(&elem(&1, 1), :desc)
  end

  defp decide([{nil, _} | _], _), do: nil
  defp decide([{_, close} | _], {floor, _}) when close < floor, do: nil
  defp decide([{_, first}, {_, second} | _], {_, gap}) when first - second < gap, do: nil
  defp decide([{name, _} | _], _), do: name
  defp decide([], _), do: nil

  # How close is close enough: whatever best sorts the known requests, each judged
  # by the others. The wrong model is worse than none, so it counts double.
  defp cut(examples) do
    ranked = for {{v, name}, i} <- Enum.with_index(examples), do: {name, rank(v, List.delete_at(examples, i))}

    for(floor <- 0..40//2, gap <- 0..10, do: {floor / 100, gap / 100})
    |> Enum.min_by(fn cut ->
      Enum.sum_by(ranked, fn {want, r} ->
        case decide(r, cut) do
          ^want -> 0
          nil -> 1
          _ -> 2
        end
      end)
    end)
  end
end
