defmodule Whittle.Harness do
  @moduledoc """
  What goes around a model to keep it right: what it's reminded of, how its
  answer's checked, how often it may put that right, and what's done to it last.

  Every model has one, from the kind it is. Its model.json can say more, under
  `harness`, but only by naming what's here: a model never brings code of its own.

    * `hint`: something to remember, for one that picks from a list
    * `check`: what an answer must pass, in order
    * `tries`: how often it may put a wrong answer right
    * `finish`: passes over an answer that's already right. Each says what to do
      and what that must pass. An answer it spoils is left as it was. With
      `add`, it only writes something to be added, `css`, or
      with `look` nothing: it gets one of the looks in `Whittle.Look`. `look`
      says which, unless the request does.
    * `skills`: skills to take advice from, the part that suits. See `Whittle.Skills`.
      Those in the model's own `skills/` folder are always used.
    * `like`: another model's harness to start from. A change to that one
      changes this one too.
  """
  import Whittle.Said, only: [plural: 2]

  alias Whittle.Teacher
  alias Whittle.{Cleaner, CSS, Lab, Look, Models, Shell, Skills, Talk, Worker}

  @checks ~w(listed line text emoji command code json lab grounded voice agree private)
  @kinds %{
    "cli" => %{check: ["listed"], tries: 1},
    # Going back was never found to help these two much.
    "command" => %{check: ["command"], tries: 0},
    "writer" => %{check: ["code"], tries: 1}
  }

  def checks, do: @checks

  @doc "The harness a model has, with what it's linked to."
  def of(model) do
    said = flat(model)["harness"]
    base = @kinds[model["kind"]] || %{check: [said_as(model["only"])], tries: 1}

    %{
      hint: said["hint"],
      check:
        Enum.uniq(base.check ++ (said["check"] || []))
        |> Enum.sort_by(&Enum.find_index(~w(agree private), fn x -> x == &1 end), &later/2),
      skills: Enum.uniq((said["skills"] || []) ++ Skills.own(model)),
      tries: said["tries"] || base.tries,
      finish: for(f <- said["finish"] || [], do: %{say: f["say"], check: f["check"] || [], add: f["add"], look: f["look"]}),
      missing: said["missing"]
    }
  end

  defp said_as(only) when only in ["emoji", "text"], do: only
  defp said_as(_), do: "line"

  # These are about what's about to be said, so come last.
  defp later(nil, _), do: true
  defp later(_, nil), do: false
  defp later(a, b), do: a <= b

  ## Links

  @doc """
  A model with everything its harness gets from others put in its own, so it needs
  none of them. `find` is for seeing what a change would do before it's made.
  """
  def flat(model, find \\ &Models.find/1) do
    own = model["harness"] || %{}
    Map.put(model, "harness", from(own, model["kind"], [model["name"]], find))
  end

  defp from(own, kind, seen, find) do
    case parent(own["like"], kind, seen, find) do
      nil ->
        Map.delete(own, "like")

      {:ok, other} ->
        theirs = from(other["harness"] || %{}, kind, [other["name"] | seen], find)
        check = Enum.uniq((theirs["check"] || []) ++ (own["check"] || []))
        theirs |> Map.merge(Map.delete(own, "like")) |> then(&if(check == [], do: &1, else: Map.put(&1, "check", check)))

      # It mustn't lose its checks without anyone knowing.
      {:error, _} ->
        own |> Map.delete("like") |> Map.put("missing", own["like"])
    end
  end

  defp parent(nil, _, _, _), do: nil

  defp parent(name, kind, seen, find) do
    with false <- name in seen,
         {:ok, %{"kind" => ^kind} = other} <- find.(name) do
      {:ok, other}
    else
      true -> {:error, "is linked to a harness that's linked back to it"}
      {:ok, _} -> {:error, "is linked to #{name}'s harness, which is for another kind of model"}
      _ -> {:error, "is linked to #{name}'s harness, and there's no model called that"}
    end
  end

  @doc "Why what a model's harness is linked to can't be used, or nil."
  def broken(model, find \\ &Models.find/1), do: broken(model["harness"]["like"], model["kind"], [model["name"]], find)

  defp broken(name, kind, seen, find) do
    case parent(name, kind, seen, find) do
      nil -> nil
      {:error, why} -> why
      {:ok, other} -> broken(other["harness"]["like"], kind, [name | seen], find)
    end
  end

  @doc "`{:error, why}` if what a model's harness is linked to can't be used, or nil."
  def unlinked(model),
    do: with(why when is_binary(why) <- broken(model), do: {:error, "The #{model["name"]} model #{why}."})

  @doc "The models whose harnesses a change to this one's would change."
  def linked(name, models \\ Models.all(), seen \\ []) do
    direct = for m <- models, m["harness"]["like"] == name, m["name"] not in [name | seen], do: m
    Enum.uniq_by(direct ++ Enum.flat_map(direct, &linked(&1["name"], models, [name | seen])), & &1["name"])
  end

  @doc "What someone making or changing a model should know of the other harnesses."
  def news(model, models \\ Models.all()) do
    own = model["harness"] || %{}
    others = Enum.reject(models, &(&1["name"] == model["name"]))
    twin = (own != %{} and own["like"] == nil) && Enum.find(others, &(&1["kind"] == model["kind"] and alike?(own, &1["harness"])))
    linked = linked(model["name"], models)

    [
      own["like"] && "Its harness is linked to #{own["like"]}'s, and changes when that does.",
      twin && "Its harness has the same parts as #{twin["name"]}'s. Link them instead, with \"like\": \"#{twin["name"]}\".",
      linked != [] && "Changing its harness changes #{Enum.map_join(linked, ", ", & &1["name"])} too."
    ]
    |> Enum.filter(&is_binary/1)
  end

  # Something written out in both, or all that's in it.
  defp alike?(a, b) when is_map(b), do: a == b or Enum.any?(~w(hint finish skills), &(a[&1] not in [nil, []] and a[&1] == b[&1]))
  defp alike?(_, _), do: false

  @doc "Every harness there is, for whoever's making another."
  def known(models \\ Models.all()) do
    for m <- models, m["kind"] != "tool" do
      link = if m["harness"]["like"], do: ", linked to #{m["harness"]["like"]}"
      own = if h = m["harness"], do: ": #{h |> Map.delete("like") |> JSON.encode!() |> String.slice(0, 600)}"
      "- #{m["name"]} (#{m["kind"]}#{link}), checked: #{Enum.join(of(m).check, ", ")}#{own}"
    end
    |> Enum.join("\n")
  end

  @doc "Why what a model says of its harness isn't allowed, or nil."
  def wrong(nil, _), do: nil

  def wrong(%{} = h, kind) do
    finish = h["finish"] || []

    cond do
      Map.keys(h) -- ~w(hint check tries finish like skills) != [] ->
        "has a harness Whittle doesn't know"

      not (is_nil(h["hint"]) or words?(h["hint"], 500)) ->
        "has too long a hint"

      not (is_nil(h["like"]) or (is_binary(h["like"]) and h["like"] =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/)) ->
        "is badly linked"

      not checks?(h["check"]) ->
        "is checked in a way Whittle doesn't know"

      kind not in ["text", "writer"] and Enum.any?(h["check"] || [], &(&1 in ~w(voice private))) ->
        "is checked for how it's said, and says nothing"

      kind != "writer" and "lab" in (h["check"] || []) ->
        "is checked in a lab, and only what writes code has one"

      kind == "writer" and "agree" in (h["check"] || []) ->
        "must agree with itself, which what's written at length never does"

      not skills?(h["skills"]) ->
        "has badly named skills"

      h["skills"] not in [nil, []] and kind not in ["text", "writer"] ->
        "has skills, and can't use them, as it only picks"

      (h["tries"] || 0) not in 0..3 ->
        "tries too often"

      not is_list(finish) or length(finish) > 2 ->
        "is finished in a way Whittle doesn't know"

      finish != [] and kind != "writer" ->
        "has nothing to finish, as it doesn't write"

      not Enum.all?(
        finish,
        &(is_map(&1) and (look?(&1["look"]) and (&1["add"] == "look" or words?(&1["say"], 3000))) and checks?(&1["check"]) and
              &1["add"] in [nil, "css", "look"])
      ) ->
        "has a badly written finish"

      true ->
        nil
    end
  end

  def wrong(_, _), do: "has a badly written harness"

  defp words?(text, most), do: is_binary(text) and String.length(text) <= most
  defp look?(name), do: is_nil(name) or name in Look.names()
  defp skills?(nil), do: true
  defp skills?(list), do: is_list(list) and length(list) <= 3 and Enum.all?(list, &Skills.name?/1)
  defp checks?(nil), do: true
  defp checks?(list), do: is_list(list) and Enum.all?(list, &(&1 in @checks))

  @doc "The `ask` for a model that's open. `fields` are what it's always given."
  def asking(port, fields) do
    fn input, say ->
      fields =
        case say do
          nil ->
            fields

          # The likeliest answer's always the same, so it's asked another way.
          :again ->
            %{
              fields
              | instructions: "#{fields.instructions}\nRead the request twice before answering.",
                examples: Enum.reverse(fields[:examples] || [])
            }

          _ ->
            Map.merge(fields, %{instructions: say, examples: []})
        end

      if fields[:model] == Models.larger(),
        do: Teacher.answer(fields, input),
        else:
          with(
            {:ok, %{"texts" => [text]} = said} <- Worker.call(port, "generate", Map.put(fields, :inputs, [input])),
            do: {if(said["cut"] == [true], do: :cut, else: :ok), text}
          )
    end
  end

  @doc """
  Has a model answer, and put right what's wrong.

  `ask` is given what to say and any instructions in place of its own, and returns
  `{:ok, text}`, `{:cut, text}` when it stopped at the most it may write, or an error. Options: `:names`, for what's on the list, `:first`,
  an answer it's given already, `:help`, which is given what's wrong and returns
  any advice, and `:check`, for tests.

  Returns `{:ok, answer, info}`, `{:wrong, text, why, info}`, or the error. `info` has
  how many `tries` it took to put right, and what was `unchecked`.
  """
  def run(h, request, ask, opts \\ []) do
    opts = opts |> Keyword.put_new(:request, request) |> Keyword.put_new(:ask, ask) |> Keyword.put(:checks, h.check)
    first = if opts[:first], do: {:ok, opts[:first]}, else: ask.(request, nil)

    case right(first, h.check, h.tries, request, nil, ask, opts, %{
           tries: 0,
           unchecked: List.wrap(h[:missing] && "what #{h.missing} would"),
           finished: 0
         }) do
      {:ok, answer, info} -> {:ok, answer, info} |> finish(h, request, ask, opts)
      other -> other
    end
  end

  defp right({:ok, text}, checks, left, request, say, ask, opts, info) do
    case pass(checks, text, opts) do
      {:ok, answer, unchecked} ->
        {:ok, answer, %{info | unchecked: Enum.uniq(info.unchecked ++ unchecked)}}

      {:stop, why} ->
        {:wrong, text, why, info}

      {:error, why} when left > 0 ->
        ask.(again(request, text, why, opts[:help]), say)
        |> right(checks, left - 1, request, say, ask, opts, %{info | tries: info.tries + 1})

      {:error, why} ->
        {:wrong, text, why, info}
    end
  end

  # It'd write as much again, so it isn't asked to. What the checks keep may not need the
  # end, such as the first line of a ramble.
  defp right({:cut, text}, checks, _, _, _, _, opts, info) do
    ending = text |> String.trim() |> String.slice(-40..-1//1)

    with {:ok, answer, unchecked} <- pass(checks, text, opts), false <- String.contains?(answer, ending) do
      {:ok, answer, %{info | unchecked: Enum.uniq(info.unchecked ++ unchecked)}}
    else
      _ -> {:wrong, text, cut(), info}
    end
  end

  defp right({:unsuited, why}, checks, left, request, say, ask, opts, info) when left > 0,
    do:
      ask.("#{request}\n\nYour last answer was wrong: #{why}", say)
      |> right(checks, left - 1, request, say, ask, opts, %{info | tries: info.tries + 1})

  defp right(error, _, _, _, _, _, _, _), do: error

  @doc "What's wrong with an answer that stopped at the most a model may write."
  def cut, do: "it reached the most it can write, so the end is missing"

  defp again(request, text, why, help) do
    advice = help && help.(why)

    """
    #{request}

    An earlier answer was wrong:
    #{Whittle.Long.first(text, 5000)}

    What was wrong with it: #{why}
    #{if advice, do: "\nThis may help:\n#{advice}\n"}
    Answer again, in full, without that.
    """
  end

  # Each starts from the last that was right. It can only make things better.
  defp finish({:ok, answer, info}, h, request, ask, opts) do
    Enum.reduce(h.finish, {:ok, answer, info}, fn f, {:ok, answer, info} = before ->
      input = "It was asked for:\n#{request}\n\nThis is right, and must keep doing all it does:\n#{answer}"
      ask = adding(f[:add], answer, ask, Look.named(request) || f[:look])

      case ask.(input, f.say)
           |> right(Enum.uniq(h.check ++ f.check), 1, input, f.say, ask, [before: answer] ++ opts, %{info | unchecked: []}) do
        {:ok, better, after_info} ->
          {:ok, better, %{after_info | finished: info.finished + 1, unchecked: Enum.uniq(info.unchecked ++ after_info.unchecked)}}

        _ ->
          before
      end
    end)
  end

  # What it wrote is put with the answer, which it can't then spoil.
  defp adding("css", answer, ask, _) do
    fn input, say ->
      with {:ok, text} <- ask.(input, say) do
        case CSS.on(answer, text) do
          {:ok, better} -> {:ok, better}
          {:error, why} -> {:unsuited, why}
        end
      end
    end
  end

  # Nobody's asked: it's always the same.
  defp adding("look", answer, _, look), do: fn _, _ -> with({:error, why} <- CSS.look(answer, look), do: {:unsuited, why}) end
  defp adding(_, _, ask, _), do: ask

  ## Checks

  defp pass(checks, text, opts) do
    check = opts[:check] || (&check/3)

    Enum.reduce_while(checks, {:ok, text, []}, fn name, {:ok, text, unchecked} ->
      case check.(name, text, opts) do
        {:ok, text} -> {:cont, {:ok, text, unchecked}}
        :unready -> {:cont, {:ok, text, unchecked ++ [name]}}
        {:unsure, text} -> {:cont, {:ok, text, unchecked ++ [name]}}
        {_, why} = wrong when is_binary(why) -> {:halt, wrong}
      end
    end)
  end

  @doc "One check. Returns the answer, tidied, why it's wrong, or `:unready`."
  def check("listed", text, opts) do
    name = String.trim(text)

    if name in ["none" | opts[:names]],
      do: {:ok, name},
      else: {:error, "It must be one of: #{Enum.join(opts[:names], ", ")}, none."}
  end

  def check("line", text, _),
    do: with({:error, _} <- Talk.check(%{"name" => ""}, text), do: {:error, "It must be one short line."})

  def check("text", text, _) do
    text = String.trim(text)
    if text == "" or String.length(text) > 6000, do: {:error, "It must say something, and not go on."}, else: {:ok, text}
  end

  def check("emoji", text, _),
    do:
      with(
        {:error, _} <- Talk.check(%{"name" => "", "only" => "emoji"}, text),
        do: {:error, "It must be emoji, and nothing else."}
      )

  def check("command", text, _) do
    command = text |> Shell.extract() |> Shell.Command.fetched()
    with {:ok, _} <- Shell.Command.parse(command), do: {:ok, command}
  end

  def check("code", text, _) do
    cond do
      Lab.code(text) == nil -> {:error, "It must be in one code block, and finish it."}
      true -> {:ok, String.trim(text)}
    end
  end

  def check("json", text, _) do
    text = String.trim(Lab.code(text) || text)
    if match?({:ok, _}, JSON.decode(text)), do: {:ok, text}, else: {:error, "It must be JSON, and nothing else."}
  end

  # The model's own lab tries it, as its folder says. An import it left out it can put right.
  def check("lab", text, opts) do
    code = Lab.code(text) || text
    before = opts[:before] && (Lab.code(opts[:before]) || opts[:before])

    case Lab.try(opts[:model] || %{}, code, request: opts[:request], before: before) do
      :ok -> {:ok, text}
      {:ok, better} -> {:ok, if(better == code, do: text, else: String.replace(text, code, better, global: false))}
      # They asked for it, so it's right to use it.
      {:needs, name} -> needed(name, opts[:request] || "")
      {:unready, _} -> :unready
      other -> other
    end
  end

  # A small model's likeliest lie is a number nobody gave it.
  def check("grounded", text, opts) do
    numbers = fn t ->
      ~r/\d[\d,]*(?:\.\d+)?/
      |> Regex.scan(t)
      |> List.flatten()
      |> Enum.map(&(&1 |> String.replace(",", "") |> String.trim_leading("0")))
    end

    given = numbers.(opts[:request] || "")

    case Enum.reject(numbers.(text), &(&1 in given or &1 in ["", "1"])) do
      [] -> {:ok, text}
      [n | _] -> {:error, "#{n} isn't in what was given. Use only what's there."}
    end
  end

  # Code is only looked through for keys, as names and numbers in it are seldom anyone's.
  def check("private", text, _) do
    if Lab.code(text) do
      {:ok, Cleaner.keys(text)}
    else
      case Cleaner.clean(text) do
        %{text: text, warning: nil} -> {:ok, text}
        %{text: text} -> {:unsure, text}
      end
    end
  end

  # It isn't sure of what it'd say another way.
  def check("agree", text, opts) do
    with {:ok, other} <- opts[:ask].(opts[:request], :again),
         {:ok, other, _} <- pass(opts[:checks] -- ["agree", "private"], other, opts),
         true <- alike(text) == alike(other) do
      {:ok, text}
    else
      _ -> {:stop, "It gave a different answer when asked again."}
    end
  end

  # Nothing the request says itself is refused.
  def check("voice", text, opts) do
    words = Regex.replace(~r/```.*?```/s, text, "")
    asked = String.downcase(opts[:request] || "")

    case Enum.find(
           voice(),
           &(not String.contains?(asked, String.downcase(&1)) and words =~ ~r/(?<![\w-])#{Regex.escape(&1)}(?![\w-])/i)
         ) do
      nil -> {:ok, text}
      word -> {:error, "It says “#{word}”. Say it in plain words instead."}
    end
  end

  defp needed(name, request) do
    first = name |> String.split(".") |> hd()

    # A name this short could be in anything.
    if String.length(first) > 2 and String.downcase(request) =~ ~r/\b#{Regex.escape(String.downcase(first))}\b/,
      do: :unready,
      else: {:error, "It uses #{name}, which isn't part of the language. Use only what is."}
  end

  defp alike(text), do: text |> String.downcase() |> String.replace(~r/[\s.!]+/, " ") |> String.trim()

  defp voice do
    for file <- [Path.join(Models.priv(), "voice.txt"), Path.join(Models.home(), "voice.txt")],
        {:ok, text} <- [File.read(file)],
        line <- String.split(text, "\n"),
        line = String.trim(line),
        line != "" and not String.starts_with?(line, "#"),
        do: line
  end

  @doc "What one does, for someone to read. With the model, its own skills are found."
  def said(h, model \\ nil) do
    [
      h[:missing] && "Some of it is missing: there's no model called #{h.missing} to link to",
      h.hint && "Reminded: #{h.hint}",
      "Checked: #{Enum.join(h.check, ", ")}",
      h.skills != [] &&
        "Skills: #{Enum.join(h.skills, ", ")}#{case Skills.missing(h.skills, model) do
          [] -> ""
          gone -> ". Not here yet, so add with: " <> Enum.map_join(gone, ", ", &"whittle skill add #{&1}")
        end}",
      if(h.tries > 0, do: "Put right: up to #{plural(h.tries, "time")}"),
      for(
        f <- h.finish,
        do:
          "Finished: #{if f[:add] == "look", do: "given the #{f[:look] || "plain"} look, or the one asked for", else: f.say |> String.split("\n") |> hd()} (checked: #{Enum.join(h.check ++ f.check, ", ")})"
      )
    ]
    |> List.flatten()
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n")
  end
end
