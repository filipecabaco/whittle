defmodule Whittle.Decider.Generate do
  @moduledoc """
  Requests that learned rules are checked against, written by a model on this Mac: the
  default large model (`whittle large`), else the medium model. For each model
  `Whittle.Decide.offered/0` offers, it writes:

    * requests people would type to it, short and casual, some with typos, a
      few in capitals or mixing in another language
    * near misses: requests that mention its topic but are for a coding
      assistant (writing or fixing code about it, explaining, comparing,
      configuring), which are for none

  And, once for the models offered, a few hundred everyday requests to a coding
  assistant that are for no helper: writing, explaining, refactoring,
  debugging, comparing tools, how things work, opinions and chit-chat, some
  about a helper's topic, with typos.

  About half of what a model writes is for something else, so each is then
  labelled again, blind, against the whole list of options, and only those
  where both agree are kept.

  What's kept is in `~/.whittle/decider/data/generated/NAME.jsonl`, under a key
  made from that model's `route` and requests. Only a model that's new, or
  whose key changed, is written for again, and a model that's gone is dropped,
  so adding one costs one model's worth. The everyday ones are in `none.jsonl`,
  under a key made from the names of the models offered.
  """
  alias Whittle.{Models, Teacher, Worker}

  # Changed when what's asked changes, so everything is written again.
  @version 1
  @per 10
  @near 8
  @check 8

  # Each batch asks for another mix, so a model that always says the likeliest still varies.
  @styles [
    "very short and casual, a few words each, some polite, some as commands",
    "lowercase with no punctuation, some with a typo or two, one or two in ALL CAPS",
    "how someone types in a hurry, and a couple that mix in another language, such as Portuguese or Spanish"
  ]
  @angles [
    "writing or fixing code about it, or configuring it",
    "explaining how it works, or comparing it with something else"
  ]

  # Everyday requests that are for no helper, @everyday of each.
  @everyday 25
  @kinds [
    "asking it to write something: a function, a script, a commit message, an email, a README section",
    "asking it to explain some code, an error message, or an idea",
    "asking it to refactor, rename, tidy or speed up code",
    "asking it to debug something: a failing test, a crash, a stack trace, something slow",
    "asking it to compare tools, libraries or languages, such as curl with wget, or postgres with sqlite",
    "asking how something works, such as docker networking, dns, git rebase or tls",
    "asking its opinion or advice: which to pick, what's best practice, what to name something",
    "chit-chat: thanks, hellos, small talk, and reactions to its last answer"
  ]

  def dir, do: Path.join([Models.home(), "decider", "data", "generated"])
  defp file(name), do: Path.join(dir(), "#{name}.jsonl")

  @doc "What a model's rows are kept under: a hash of what it's for, its route's examples and its requests."
  def key({name, about, said}) do
    [@version, name, about, said, Models.requests(name)]
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "The rows kept for `name`, as `{text, label}`, and the key they were written under."
  def cached(name) do
    case File.read(file(name)) do
      {:ok, text} ->
        [head | rows] = for line <- String.split(text, "\n", trim: true), {:ok, row} <- [JSON.decode(line)], do: row

        {head["key"], for(%{"text" => t, "label" => l} <- rows, is_binary(t) and is_binary(l), do: {t, l})}

      _ ->
        {nil, []}
    end
  rescue
    _ -> {nil, []}
  end

  @doc "Every row kept for the models offered, and the everyday ones, as `{text, label}`."
  def rows(offered) do
    for {name, _, _} <- offered, row <- elem(cached(name), 1), do: row
  end

  @doc "What the everyday requests are kept under: a hash of the names of the models offered."
  def everyday_key(offered) do
    [@version, offered |> Enum.map(&elem(&1, 0)) |> Enum.sort()]
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  defp everyday_stale?(offered), do: elem(cached("none"), 0) != everyday_key(offered)

  @doc "The models offered whose rows are missing, or were written for what they were before."
  def stale(offered), do: for(m = {name, _, _} <- offered, name != "none", elem(cached(name), 0) != key(m), do: m)

  @doc """
  Writes rows for each model that's stale, drops the rows of models that are
  gone, and says what it did. `ask` is given instructions, what to say, and
  `:write`, `:check` or `:rules`, and returns `{:ok, text}` or `{:error, why}`; nil when
  there's no model to ask, and what's kept is used as it is.
  """
  def refresh(offered, ask, say \\ fn _ -> :ok end) do
    names = for {name, _, _} <- offered, do: name

    for f <- Path.wildcard(Path.join(dir(), "*.jsonl")), Path.basename(f, ".jsonl") not in names, do: File.rm(f)

    stale = stale(offered) ++ if(everyday_stale?(offered), do: [{"none", nil, nil}], else: [])

    case stale do
      [] ->
        :ok

      stale when ask == nil ->
        say.("No model to write requests for #{names(stale)}, so it's taught with what was written before.")
        :ok

      stale ->
        say.("Writing requests for #{names(stale)}, and checking each…")

        Enum.reduce_while(stale, :ok, fn {name, _, _} = m, :ok ->
          written = if name == "none", do: everyday(offered, ask), else: write(m, offered, ask)

          case written do
            {:ok, rows} ->
              save(name, if(name == "none", do: everyday_key(offered), else: key(m)), rows)
              say.("  #{name}: kept #{length(rows)}")
              {:cont, :ok}

            {:error, why} ->
              say.("Stopped writing requests (#{why}), so it's taught with what was written before.")
              {:halt, :ok}
          end
        end)
    end
  end

  defp names(models),
    do: Enum.map_join(models, ", ", fn {name, _, _} -> if name == "none", do: "everyday requests for none", else: name end)

  defp save(name, key, rows) do
    lines = [%{"key" => key} | Enum.map(rows, fn {t, l} -> %{"text" => t, "label" => l} end)]
    Models.write(file(name), Enum.map(lines, &[JSON.encode!(&1), "\n"]), private: true)
  end

  @doc "Writes requests for one model and near misses, and keeps those the blind check agrees with, as `{text, label}`."
  def write({name, about, said} = _model, offered, ask) do
    shown = said |> Enum.take(6) |> Enum.map_join("\n", &"- #{&1}")
    helper = "A helper on a Mac called #{name}: #{about}. It only looks things up, or says a few words."

    asks =
      Enum.map(@styles, fn style ->
        {name,
         "#{helper}\nRequests it takes, for example:\n#{shown}\n\nWrite #{@per} more that people would type to it, each different from those: #{style}. Answer with a numbered list, one request to a line, and nothing else."}
      end) ++
        Enum.map(@angles, fn angle ->
          {"none",
           "#{helper}\nRequests it takes, for example:\n#{shown}\n\nWrite #{@near} requests someone would type to a coding assistant that mention what it's about, but aren't for it, as it can't do them: #{angle}. Short, as people type. Answer with a numbered list, one request to a line, and nothing else."}
        end)

    with {:ok, written} <- written(asks, ask), do: checked(written, offered, ask)
  end

  @doc """
  Writes everyday requests to a coding assistant that are for no helper, some
  about what a helper does, and keeps those the blind check agrees are for
  none, as `{text, "none"}`.
  """
  def everyday(offered, ask) do
    topics = for {name, about, _} <- offered, name != "none", do: "- #{about}"
    style = "Short and casual, as people type, some lowercase without punctuation, some with a typo or two."

    asks =
      Enum.map(@kinds, fn kind ->
        {"none",
         "Write #{@everyday} different requests someone would type to a coding assistant, that belong to no helper: #{kind}. #{style} Answer with a numbered list, one request to a line, and nothing else."}
      end) ++
        Enum.map(Enum.chunk_every(topics, max(div(length(topics) + 1, 2), 1)), fn some ->
          {"none",
           "Small helpers on a Mac each only look one thing up, or say a few words:\n#{Enum.join(some, "\n")}\n\nWrite #{@everyday} different requests someone would type to a coding assistant that mention one of these topics but belong to no helper: explaining how it works, comparing tools, writing or fixing code about it, or an opinion. #{style} Answer with a numbered list, one request to a line, and nothing else."}
        end)

    with {:ok, written} <- written(asks, ask), do: checked(written, offered, ask)
  end

  # Each once, in an order that doesn't depend on what was asked, labelled blind in batches.
  defp checked(written, offered, ask) do
    written
    |> Enum.uniq_by(&normal(elem(&1, 0)))
    |> Enum.sort_by(&:crypto.hash(:sha256, elem(&1, 0)))
    |> Enum.chunk_every(@check)
    |> Enum.reduce_while({:ok, []}, fn batch, {:ok, kept} ->
      case agreed(batch, offered, ask) do
        {:ok, more} -> {:cont, {:ok, kept ++ more}}
        error -> {:halt, error}
      end
    end)
  end

  @write "You write test data: requests people type, one to a line, numbered."

  defp written(asks, ask) do
    Enum.reduce_while(asks, {:ok, []}, fn {label, prompt}, {:ok, all} ->
      case ask.(@write, prompt, :write) do
        {:ok, text} -> {:cont, {:ok, all ++ Enum.map(numbered(text) |> Map.values(), &{&1, label})}}
        error -> {:halt, error}
      end
    end)
  end

  # Asked as the sorting model is, without what each was written for.
  defp agreed(batch, offered, ask) do
    options = Enum.map_join(offered, "\n", fn {name, about, _} -> "#{name}: #{about}" end)
    listed = batch |> Enum.with_index(1) |> Enum.map_join("\n", fn {{text, _}, i} -> "#{i}. #{text}" end)

    instructions =
      "Someone typed each of these to a coding assistant, maybe with typos. Say which helper each is for, by name. Each helper only looks things up, or says a few words. If one isn't plainly for a helper, say none.\n" <>
        options

    case ask.(instructions, "#{listed}\n\nAnswer with the same numbers, one to a line, as \"1. name\", and nothing else.", :check) do
      {:ok, text} ->
        said = numbered(text)
        chose = fn i -> said[i] |> to_string() |> String.downcase() |> String.trim(".") |> String.split() |> List.first() end
        {:ok, for({{t, label}, i} <- Enum.with_index(batch, 1), chose.(i) == label, do: {t, label})}

      error ->
        error
    end
  end

  @doc """
  The numbered lines of `text`, by number, without quotes or marks around
  them. A line that isn't numbered, or is too long, is left out.
  """
  def numbered(text) do
    for line <- String.split(text, "\n"),
        [_, n, said] <- [Regex.run(~r/\A\s*(\d{1,3})\s*[.):\-]\s*(.+?)\s*\z/u, line)],
        said = said |> String.trim("*") |> String.trim() |> String.trim(~s(")) |> String.trim("`") |> String.trim(),
        said != "" and String.length(said) <= 200,
        into: %{},
        do: {String.to_integer(n), said}
  end

  @doc "A request as it's compared: lowercase, letters and digits only."
  def normal(text), do: text |> String.downcase() |> String.replace(~r/[^[:alnum:]]/u, "")

  @doc """
  Runs `fun` with a way to ask the writer and what it's called: the default
  large model, or, if there's none ready, the medium model. Nil for both when
  neither can be asked.
  """
  def with_writer(fun) do
    if Teacher.default() && Teacher.ready() == :ok do
      fun.(&large/3, "the large model")
    else
      case Worker.with(fn port -> fun.(&medium(port, &1, &2, &3), "the medium model") end) do
        {:error, _} -> fun.(nil, nil)
        result -> result
      end
    end
  end

  @doc "Asks the large model, as `with_writer/1` does."
  def large(instructions, prompt, how) do
    messages = [%{role: "system", content: instructions}, %{role: "user", content: prompt}]

    case Teacher.ask(messages, temperature: if(how == :write, do: 0.8, else: 0), most: 800, wait: 120_000) do
      text when is_binary(text) -> {:ok, text}
      _ -> {:error, "the large model didn't say anything"}
    end
  rescue
    _ -> {:error, "the large model stopped, or took too long"}
  end

  defp medium(port, instructions, prompt, _how) do
    fields = %{model: Models.base(%{"size" => "medium"}), instructions: instructions, examples: [], inputs: [prompt], most: 600}

    case Worker.call(port, "generate", fields) do
      {:ok, %{"texts" => [text]}} -> {:ok, text}
      {:error, why} -> {:error, "the medium model: #{why}"}
      _ -> {:error, "the medium model didn't say anything"}
    end
  end
end
