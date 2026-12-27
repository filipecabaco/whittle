defmodule Whittle.Cleaner do
  @moduledoc """
  Hides private things in text, so it's safer to paste somewhere else.

  Patterns find secrets and numbers. For names and addresses, this finds anything
  with a capital letter, and a small model says whether each is private. The model
  only answers yes or no, so it can't change the text. Nothing is saved.
  """
  alias Whittle.{Models, Secrets, Worker}

  # In order: the first to match wins, so a key in a link is hidden as a key.
  @patterns [
    {"KEY", ~r/-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)/s},
    {"SECRET", ~r/\beyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]*/},
    {"SECRET",
     ~r/\b(?:sk|pk|rk)[-_][\w-]{16,}|\bgh[pousr]_\w{20,}|\bgithub_pat_\w{20,}|\bglpat-[\w-]{16,}|\bxox[a-z]-[\w-]{10,}|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\bAIza[\w-]{30,}|\blin_(?:api|oauth)_\w{16,}|\bsbp_\w{20,}|\bsb_secret_\w{10,}|\bhf_\w{20,}|\bnpm_\w{20,}/},
    {"SECRET",
     ~r/(?:password|passwd|pwd|passphrase|secret|token|api[ _-]?key|access[ _-]?key|private[ _-]?key)["']?\s*[:=]\s*["']?\K[^\s"',;]{4,}/i},
    # As people say it: "my github token is …", "password …". What follows has a digit in it, so it isn't
    # a word, and it isn't a name such as GITHUB_TOKEN_2, which is what a memory should say.
    {"SECRET",
     ~r/\b(?:password|passphrase|passcode|secret|token|(?:api|access|private|secret)[ _-]?key)\s+(?:is|was)(?:\s+now)?:?\s+["'`“]?\K(?!(?-i:[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+)(?![\w-]))(?=[^\s"'`”,;]*\d)[^\s"'`”,;]{8,}(?<!\.)/iu},
    {"SECRET",
     ~r/\b(?:password|passphrase|passcode|token|(?:api|access|private|secret)[ _-]?key)\s+["'`“]?\K(?!(?-i:[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+)(?![\w-]))(?=[^\s"'`”,;\/.]*\d)(?=[^\s"'`”,;\/.]*[a-z])[^\s"'`”,;\/.]{8,}/iu},
    {"SECRET", ~r/\b(?:bearer|basic)\s+\K[\w.~+\/=-]{8,}/i},
    {"SECRET", ~r{://[^\s:/@]+:\K[^\s/@]+(?=@)}},
    {"EMAIL", ~r/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/u},
    {"BANK", ~r/\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){3,7}(?: ?[A-Z0-9]{1,3})?\b/},
    {"CARD", ~r/\b(?:\d[ -]?){12,18}\d\b/},
    {"IP", ~r/\b(?:\d{1,3}\.){3}\d{1,3}\b/},
    {"PHONE",
     ~r/(?<![\w.])(?<!\d[ -])(?:\+\d{1,3}[ -]?)?(?:\(\d{2,4}\)[ -]?|\d{2,5}[ -])\d{3,4}[ -]?\d{3,4}(?!\w|\.\d|[ -]?\d)|(?<![\w.])\+\d{9,14}\b/},
    {"SECRET", ~r/\b(?=[\w\/+]*[a-z])(?=[\w\/+]*[A-Z])(?=[\w\/+]*\d)[\w\/+]{28,}\b/}
  ]

  # The most it takes, in characters: more would take minutes.
  @longest 200_000

  # The model is asked about this many words.
  @most 200
  @dates ~w(monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september october november december)

  @doc "`text`, if it isn't too long to clean whole. A part of it left out would look like all of it, cleaned."
  def fits(text) do
    if String.length(text) > @longest,
      do:
        {:error,
         "That's too long to clean at once: it takes #{@longest} characters, and this has #{String.length(text)}. Clean it in pieces."},
      else: :ok
  end

  @doc "Returns `%{text, hidden, warning}`. `judge` says whether each `{line, words}` is private."
  def clean(text, judge \\ &judge/1) do
    text = if String.valid?(text), do: text, else: ""
    {text, seen} = Enum.reduce(@patterns, {text, %{}}, &hide_pattern/2)
    common = common()
    asked = text |> String.split("\n") |> Enum.flat_map(&candidates(&1, common)) |> Enum.uniq_by(&elem(&1, 1))
    {now, later} = Enum.split(asked, @most)

    {found, warning} =
      case now != [] and judge.(now) do
        false ->
          {[], nil}

        {:ok, verdicts} ->
          found = for {{_, words}, verdict} <- Enum.zip(now, verdicts), private?(words, verdict, common), do: words
          # One it said neither of is hidden if it's an unusual word, but it was never judged.
          odd = Enum.count(verdicts, &match?({nil, _}, &1))

          {found,
           cond do
             later != [] -> "Only the start was checked for names."
             odd > 0 -> "The model didn't say whether #{odd} of #{length(now)} names are private, so look over what's left."
             true -> nil
           end}

        {:error, _} ->
          {[], "Names weren't checked, because the model didn't run."}
      end

    # Longest first, so a full name goes before the first name in it.
    {text, seen} = found |> Enum.sort_by(&(-String.length(&1))) |> Enum.reduce({text, seen}, &hide_name/2)
    %{text: text, hidden: seen |> Map.keys() |> Enum.frequencies_by(&elem(&1, 0)), warning: warning}
  end

  @doc "Hides only what's plainly a key, for text such as code that's mostly not about anyone."
  def keys(text), do: text |> plain_keys() |> elem(0)

  @doc "How many plainly keys there are in `text`, as `keys/1` finds them. Nothing is changed."
  def count_keys(text), do: text |> plain_keys() |> elem(1) |> map_size()

  defp plain_keys(text) do
    @patterns
    |> Enum.filter(&(elem(&1, 0) in ["KEY", "SECRET"]))
    |> Enum.take(3)
    |> Enum.reduce({text, %{}}, &hide_pattern/2)
  end

  @doc """
  Hides every kind of key and secret the patterns know, and the tokens a person
  saved (`Whittle.Secrets`) whatever they look like, and nothing else, for text
  that's kept, such as a memory. Names, addresses and numbers stay.
  Returns the text and how many were hidden.
  """
  def secrets(text) do
    {text, saved} = saved(text)

    {text, seen} =
      @patterns
      |> Enum.filter(&(elem(&1, 0) in ["KEY", "SECRET"]))
      |> Enum.reduce({text, %{}}, &hide_pattern/2)

    {text, map_size(seen) + saved}
  end

  # Nothing shorter than a token can have one in it.
  defp saved(text) when byte_size(text) < 8, do: {text, 0}

  defp saved(text) do
    Enum.reduce(Secrets.all(), {text, 0}, fn s, {text, n} ->
      hidden = Secrets.hide(text, [s])
      {hidden, if(hidden == text, do: n, else: n + 1)}
    end)
  end

  # Runs of words with capitals, and any house number before them. An everyday
  # word at the start is dropped: "The Acme" is Acme.
  defp candidates(line, common) do
    for [words] <- Regex.scan(~r/(?:\b\d+[A-Za-z]? )?(?<![\[\p{L}])\p{Lu}[\p{L}]+(?:[ ’'-]\p{Lu}[\p{L}]+)*/u, line),
        words = trim(String.split(words), common),
        words != "" and not label?(words),
        do: {line, words}
  end

  defp trim([first, second | rest], common) do
    if first =~ ~r/^\p{L}/u and common?(first, common) and not common?(second, common),
      do: trim([second | rest], common),
      else: Enum.join([first, second | rest], " ")
  end

  defp trim(words, _), do: Enum.join(words, " ")

  # Acronyms, dates, and the labels put in by the patterns.
  defp label?(words), do: words =~ ~r/^\p{Lu}+$/u or (words |> String.downcase() |> String.replace(~r/\A\d+ /, "")) in @dates

  # Better to hide too much: an unusual word goes unless the model is fairly
  # sure it's ordinary, and an everyday one stays unless it's fairly sure it isn't.
  defp private?(words, {answer, sure}, common) do
    everyday? = words |> String.split() |> Enum.all?(&common?(&1, common))

    if everyday? and not (words =~ " "),
      do: answer == "private" and sure >= 0.6,
      else: answer == "private" or (not everyday? and sure < 0.6)
  end

  defp common?(word, common), do: MapSet.member?(common, String.downcase(word))

  # Everyday words, from the list on every Mac. Without it, more is hidden.
  defp common do
    case File.read("/usr/share/dict/words") do
      {:ok, text} -> for word <- String.split(text, "\n"), word =~ ~r/^[a-z]/, into: MapSet.new(), do: word
      _ -> MapSet.new()
    end
  end

  defp hide_pattern({kind, pattern}, {text, seen}) do
    pattern
    |> Regex.scan(text, return: :index)
    |> Enum.map(fn [{at, size} | _] -> binary_part(text, at, size) end)
    |> Enum.uniq()
    |> Enum.filter(&real?(kind, &1))
    |> Enum.sort_by(&(-byte_size(&1)))
    |> Enum.reduce({text, seen}, fn value, {text, seen} ->
      {label, seen} = label(kind, value, seen)
      {String.replace(text, value, label), seen}
    end)
  end

  # Not inside another word, or a label already put in.
  defp hide_name(name, {text, seen}) do
    whole = ~r/(?<![\p{L}\p{N}\[])#{Regex.escape(name)}(?![\p{L}\p{N}]|\x20\d+\])/u

    if text =~ whole do
      {label, seen} = label("NAME", name, seen)
      {Regex.replace(whole, text, label), seen}
    else
      {text, seen}
    end
  end

  # The same thing gets the same label, so the text still makes sense.
  defp label(kind, value, seen) do
    seen = Map.put_new_lazy(seen, {kind, value}, fn -> 1 + Enum.count(seen, fn {{k, _}, _} -> k == kind end) end)
    {"[#{kind} #{seen[{kind, value}]}]", seen}
  end

  # Long numbers are only cards if their check digit is right.
  defp real?("CARD", text) do
    digits = for <<c <- text>>, c in ?0..?9, do: c - ?0

    sum =
      digits
      |> Enum.reverse()
      |> Enum.with_index()
      |> Enum.sum_by(fn {d, i} -> if rem(i, 2) == 1, do: rem(d * 2, 10) + div(d * 2, 10), else: d end)

    rem(sum, 10) == 0
  end

  defp real?("IP", text),
    do: text not in ["127.0.0.1", "0.0.0.0"] and text |> String.split(".") |> Enum.all?(&(String.to_integer(&1) < 256))

  defp real?("SECRET", "[" <> _), do: false
  defp real?(_, _), do: true

  # The 300 characters the words are in: a line can be a whole page.
  defp around(line, words) do
    [before | _] = String.split(line, words, parts: 2)
    from = max(String.length(before) + String.length(words) - 200, 0)

    if String.length(line) <= 300 or String.length(before) + String.length(words) <= 300,
      do: String.slice(line, 0, 300),
      else: String.slice(line, from, 300)
  end

  defp judge(asked) do
    with %{} = model <- Whittle.Capabilities.model("clean") || {:error, "No model that hides private things has been added."},
         fields = %{
           model: Models.base(model),
           adapter: Models.adapter(model),
           instructions: model["instructions"],
           labels: model["labels"],
           examples: model["examples"],
           inputs: Enum.map(asked, fn {line, words} -> "Text: #{around(line, words)}\nMarked: #{words}" end)
         },
         {:ok, %{"results" => results}} <- Worker.with(&Worker.call(&1, "predict", fields)),
         do: {:ok, Enum.map(results, &{&1["label"], &1["confidence"]})}
  end
end
