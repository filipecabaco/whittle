defmodule Whittle.Orchestrator.Advice do
  @moduledoc """
  Which skill the large model should read before it starts, if any, out of
  those the session has (`Whittle.ACP.SkillFinder`), such as one on writing
  release notes when that's what's asked for.

  Someone may have a hundred or more, so the words of the request shortlist
  the closest few, with no model, and the medium model is asked which of those
  the request is the kind of work for. It mostly is for none: a question about
  a file or the time needs no advice. Shown several, it's quick to choose one
  that only shares a word, so it's then shown the one it chose, and asked if it
  really fits. One it leaves out is still listed for the large model to read,
  but one that doesn't fit takes room and misleads. It's asked on its own, once the request
  is the large model's, and not as one more thing `hand_to_large` takes, as
  `Whittle.Orchestrator.Split` is, since the adapter for those was taught
  without it.

  The skill chosen is read as if the model had called `skill` for it, so
  the person sees which, and it's in the chat from then on
  (`Whittle.ACP.Answer.large/2`). Any doubt, or an answer that isn't a name it
  was given, means none, and the model can still look for one itself.

  It's asked only while the orchestrator is on (`whittle orchestrator on`).
  """
  alias Whittle.{Models, Router}
  alias Whittle.Orchestrator.Server

  @near 8
  @about 300
  @wait 10_000
  # Longer is something pasted, or an app's own instructions, whose words say little of the kind of work.
  @longest 2000

  @system """
  You choose the skill that suits a request, if one does. A skill is a page of advice for one kind of work. Another model does the request, and reads the skill you choose first.
  Choose one only when doing the request is the very kind of work its description names. Sharing a word, a tool or a product with it isn't enough: a skill about contributing to a project named in its description is only for that project, by name.
  Most requests need none, such as a question about a fact, a file, this Mac or the time, a small edit, a build or test that fails without saying of what, or a chat. When several would do, choose the one most about the work itself.
  Reply with JSON only: {"skill": "NAME"} or {"skill": null}\
  """

  @fits """
  A skill is a page of advice for one kind of work. Say whether doing the request is that kind of work, going only by what the request says. It is not when the request is a quick look, a question or a small step that anyone could do without advice, when it only shares a word, or when the skill is about a product or project the request does not name.
  Reply with JSON only: {"fits": true} or {"fits": false}\
  """

  @doc "The `skills` (each `%{name, description}`) whose words are closest to `request`, closest first, `most` at most."
  def near(skills, request, most \\ @near) do
    # What it's called counts for more than what else is said of it.
    texts = Enum.map(skills, &"#{&1.name} #{&1.name} #{&1.description}")
    # As with notes: with only one, every word is in all of them, and weighs nothing.
    texts = if length(texts) == 1, do: texts ++ [""], else: texts
    for i <- Router.closest(texts, request, most), i < length(skills), do: Enum.at(skills, i)
  end

  @doc """
  The skill for `request` out of `skills`, by name, or nil. `given` are those
  the chat has read already, which aren't given again. `opts`: `:chat`, in place
  of the medium model, for tests.
  """
  def of(request, skills, given \\ [], opts \\ []) do
    chat = opts[:chat] || Application.get_env(:whittle, :advice_chat) || (&Server.chat/3)

    with true <- is_binary(request) and String.length(request) <= @longest,
         [_ | _] = near <- near(skills, request),
         {:ok, %{text: text}} <- chat.(messages(request, near), [], @wait),
         name when is_binary(name) <- chosen(text),
         %{} = skill <- Enum.find(near, &(&1.name == name and name not in given)),
         {:ok, %{text: text}} <- chat.(fits(request, skill), [], @wait),
         {:ok, %{"fits" => true}} <- JSON.decode(bare(text)) do
      name
    else
      _ -> nil
    end
  end

  defp messages(request, near) do
    list =
      Enum.map_join(near, "\n", &"- #{&1.name}: #{&1.description |> String.replace(~r/\s+/, " ") |> String.slice(0, @about)}")

    [
      %{"role" => "system", "content" => @system},
      %{"role" => "user", "content" => "Skills:\n#{list}\n\nRequest: #{request}"}
    ]
  end

  defp fits(request, skill) do
    [
      %{"role" => "system", "content" => @fits},
      %{"role" => "user", "content" => "Skill: #{skill.name}: #{skill.description}\n\nRequest: #{request}"}
    ]
  end

  # Without the fence some models put round JSON.
  defp bare(text), do: text |> to_string() |> String.trim() |> String.replace(~r/\A```\w*\s*|\s*```\z/, "")

  defp chosen(text) do
    with {:ok, %{"skill" => name}} <- JSON.decode(bare(text)), do: name
  end

  ## Scoring

  @doc "What it's scored on, from `priv/orchestrator/skills.json`: made-up skills, and requests with those that would do, `[]` for none."
  def cases do
    %{"skills" => skills, "requests" => rows} =
      [Models.priv(), "orchestrator", "skills.json"] |> Path.join() |> File.read!() |> JSON.decode!()

    {for(%{"name" => n, "description" => d} <- skills, do: %{name: n, description: d}),
     for(%{"request" => r, "skills" => want} <- rows, do: %{request: r, want: want})}
  end

  @doc "Asks it of each of `cases/0`, and says how many were right. `opts`: `:chat`, for tests."
  def score(opts \\ []) do
    {skills, cases} = cases()

    rows =
      for c <- cases do
        at = System.monotonic_time(:millisecond)
        got = of(c.request, skills, [], opts)

        Map.merge(c, %{got: got, ms: System.monotonic_time(:millisecond) - at, near: Enum.map(near(skills, c.request), & &1.name)})
      end

    {none, some} = Enum.split_with(rows, &(&1.want == []))
    right? = &if(&1.want == [], do: &1.got == nil, else: &1.got in &1.want)
    ms = rows |> Enum.map(& &1.ms) |> Enum.sort()

    said = [
      "Chose a skill that fits: #{Enum.count(some, right?)} of #{length(some)}. In the closest #{@near} by words: #{Enum.count(some, &Enum.any?(&1.want, fn w -> w in &1.near end))}.",
      "Chose none when none fits: #{Enum.count(none, right?)} of #{length(none)}.",
      "Median #{Enum.at(ms, div(length(ms), 2))} ms, at most #{List.last(ms)} ms."
    ]

    wrong =
      for r <- rows,
          not right?.(r),
          do: "  wanted #{if(r.want == [], do: "none", else: Enum.join(r.want, " or "))}, got #{r.got || "none"}: #{r.request}"

    {:ok, Enum.join(said ++ wrong, "\n")}
  end
end
