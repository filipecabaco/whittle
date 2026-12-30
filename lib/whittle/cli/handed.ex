defmodule Whittle.CLI.Handed do
  @moduledoc "What `whittle run` does when no one small model is sure: the orchestrator looks into it, and the large model answers."
  import Whittle.CLI.Given
  alias Whittle.{Orchestrator, Runner, Teacher}
  alias Whittle.Large.{Effort, Fit}

  # Not sure which, so the orchestrator looks into it. What it can't answer from
  # what was checked goes to the large model, with what it found, if there is one.
  def orchestrated(request, opts) do
    with {:ok, data} <- sample(opts[:file], opts[:facts]) do
      Runner.started()

      request
      |> Orchestrator.run([entry: :run, data: data] ++ if(opts[:effort], do: [effort: false], else: []))
      |> given(request, opts)
    end
  end

  # What came with it is for the large model, `why`, so no small one is asked first.
  def at_once(request, why, opts) do
    Whittle.Stats.saw(:handed, why: why)
    unless opts[:json], do: IO.puts(:stderr, why)
    given(%Orchestrator.Outcome{request: request, why: why}, request, opts)
  end

  defp given(o, request, opts) do
    facts = Enum.map(o.facts, &Orchestrator.Tools.fact/1)

    {by, said} =
      if o.kind == :answer,
        do: {"orchestrator", {:ok, o.text}},
        else: {"large", large(request, o, opts)}

    thought = if o.kind == :hand, do: thought(o, opts[:effort])

    shown =
      cond do
        o.composed -> "orchestrator: put together from the specialists' answers, with no model"
        o.large -> "large: #{o.large}, which the orchestrator chose" <> thought_said(thought)
        true -> by <> thought_said(thought)
      end

    json = opts[:json] == true

    case said do
      {:ok, answer} when json ->
        {:ok,
         JSON.encode!(
           Map.merge(%{model: by, large: o.large, answer: answer, facts: facts, composed: o.composed}, thought_json(thought))
         )}

      {:ok, answer} ->
        tap({:ok, answer}, fn _ -> IO.puts(:stderr, shown) end)

      error ->
        error
    end
  end

  @large_said "Answer the person's request. They're asking on their own Mac, running macOS, where Whittle runs: " <>
                "answer for macOS only, never Windows or Linux."

  # The most it writes to answer, in tokens, with what it thinks first.
  @large_most 2000

  # How much the large model thinks first, and who said: `%{effort, effort_by}`, with the level as
  # it's sent. --effort is the person's; else the orchestrator's choice; else the model's default.
  defp thought(o, given) do
    engine = Teacher.engine(o.large)

    {level, by} =
      cond do
        given -> {given, "you"}
        o.effort -> {o.effort, "orchestrator"}
        engine && Effort.set(engine) -> {Effort.set(engine), "model default"}
        true -> {engine && Effort.default(engine), "whittle default"}
      end

    if level, do: %{effort: level, effort_by: by, said: Effort.said(engine, level)}
  end

  defp thought_said(nil), do: ""
  defp thought_said(%{said: said, effort_by: by}), do: ", effort #{said}, #{by_said(by)}"

  defp by_said("you"), do: "as you said"
  defp by_said("orchestrator"), do: "which the orchestrator chose"
  defp by_said("model default"), do: "its default (whittle large effort)"
  defp by_said(_), do: "Whittle's default"

  defp thought_json(nil), do: %{}
  defp thought_json(t), do: Map.take(t, [:effort, :effort_by])

  def large(request, o, opts) do
    note = Orchestrator.note(o)

    cond do
      Teacher.all() == %{} ->
        {:error,
         Enum.join(["No small model does all of that, and there's no large model for the rest." | List.wrap(note)], "\n\n")}

      true ->
        system = Enum.join([@large_said | List.wrap(note)], "\n\n")

        # The large model the orchestrator chose, if it chose one; else the default.
        # As much thinking first as was said, or the orchestrator chose, else the model's default for a person.
        engine = Teacher.engine(o.large)
        effort = opts[:effort] || o.effort || Effort.default(engine)

        asked = [
          %{role: "system", content: system},
          %{role: "user", content: asked(request, opts[:facts], Teacher.sees?(o.large))}
        ]

        # What it can't look up again is only said to be missing.
        {asked, left} = Fit.fit(asked, [], Teacher.reads(o.large), @large_most, keep: false)
        if left, do: IO.puts(:stderr, "That's more than the large model reads at once, so it's given the start and end.")

        # Reading comes before the first word: a large model here took 117 s to read 58,000 tokens.
        wait = max(180_000, Fit.tokens(asked) * 5)

        case Teacher.whole(asked, most: @large_most, model: o.large, effort: effort, wait: wait) do
          {said, cut?} when is_binary(said) ->
            {:ok, String.trim(said) <> if(cut?, do: "\n\n[It stopped here, at the most it writes at once.]", else: "")}

          _ ->
            {:error, "The large model didn't say anything."}
        end
    end
  rescue
    _ -> {:error, "The large model stopped, or isn't ready. See: whittle large"}
  catch
    :exit, _ -> {:error, "The large model stopped, or took too long."}
  end

  # What was found out about the file goes with it, and its pictures to a model that sees.
  defp asked(request, nil, _), do: request

  defp asked(request, facts, sees?) do
    words = "#{request}\n\n#{facts.name} (#{facts.said}):\n```\n#{facts.text}\n```"

    if sees? and facts.pictures != [],
      do: [%{type: "text", text: words} | for(url <- facts.pictures, do: %{type: "image_url", image_url: %{url: url}})],
      else: words
  end

  # What the orchestrator looked into, step by step. It only looks, so it's run.
  def looked(request, d, opts) do
    with {:ok, data} <- sample(opts[:file], opts[:facts]) do
      Runner.started()
      o = Orchestrator.run(request, [entry: :run, data: data, stats: false] ++ if(opts[:effort], do: [effort: false], else: []))
      thought = if o.kind == :hand and not o.composed, do: thought(o, opts[:effort])

      ends =
        cond do
          o.composed ->
            "Every part was answered, so Whittle puts the answers together, with no model:\n#{o.text}"

          o.kind == :answer ->
            "It answers: #{o.text}"

          o.large ->
            "It hands it to the large model #{o.large}, which the orchestrator chose#{thought_said(thought)}: #{o.why}"

          true ->
            "It hands it to the large model#{if Whittle.Large.Choice.offered() != [], do: " it uses by default"}#{thought_said(thought)}: #{o.why}"
        end

      facts = Enum.map(o.facts, &Orchestrator.Tools.fact/1)

      if opts[:json] do
        steps =
          for s <- o.steps,
              do:
                %{step: Orchestrator.title(s), ms: s.ms}
                |> Map.merge(if(s[:large], do: %{large: s.large, chosen_by: "orchestrator"}, else: %{}))
                |> Map.merge(if(s[:effort], do: %{effort: s.effort, effort_chosen_by: "orchestrator"}, else: %{}))

        # `model` is only ever one model, from `whittle list`, as apps look it up: here no one
        # model takes it, so it's nil, and `by` and `asked` say who looked and which were asked.
        {:ok,
         JSON.encode!(%{
           model: nil,
           by: "orchestrator",
           asked: o.facts |> Enum.map(& &1.model) |> Enum.uniq(),
           needs: "medium",
           why: d.why,
           outcome: o.kind,
           composed: o.composed,
           large: o.large,
           large_chosen_by: if(o.large, do: "orchestrator"),
           effort: thought && thought.effort,
           effort_by: thought && thought.effort_by,
           steps: steps,
           facts: facts
         })}
      else
        IO.puts(:stderr, "#{d.why} Not sure enough, so the orchestrator looked into it:\n#{Orchestrator.steps(o)}\n#{ends}")
        {:ok, "orchestrator"}
      end
    end
  end
end
