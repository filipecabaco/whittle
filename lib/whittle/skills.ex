defmodule Whittle.Skills do
  @moduledoc """
  Skills: the folders of advice, each with a SKILL.md, that larger agents follow.

  A small model can't take a whole one in, so each is split into its sections,
  and a model's given only the one that suits what it was asked, or what was
  wrong with its answer. A skill's only ever read. What it says to run isn't.
  """
  alias Whittle.Models

  @places ~w(.agents/skills .claude/skills .pi/agent/skills)
  @name ~r/\A[a-z][a-z0-9-]{0,63}\z/
  # What a small model can make use of.
  @longest 1800
  @shortest 80
  @biggest 200_000
  @most_files 150

  def name?(name), do: is_binary(name) and name =~ @name

  @doc "The skills models can use: those you've added."
  def names do
    for(root <- roots(), file <- Path.wildcard(Path.join(root, "*/SKILL.md")), do: file |> Path.dirname() |> Path.basename())
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp roots(model \\ nil), do: Enum.reject([own_dir(model), dir()], &is_nil/1)

  defp at(skill, model),
    do: Enum.find(Enum.map(roots(model), &Path.join(&1, skill)), &File.exists?(Path.join(&1, "SKILL.md")))

  # A model's folder can have skills of its own, which it always uses.
  defp own_dir(%{"dir" => dir}) when is_binary(dir), do: Path.join(dir, "skills")
  defp own_dir(_), do: nil

  @doc "The skills in a model's own folder."
  def own(model) do
    case own_dir(model) do
      nil ->
        []

      root ->
        for file <- Path.wildcard(Path.join(root, "*/SKILL.md")),
            name = file |> Path.dirname() |> Path.basename(),
            name?(name),
            do: name
    end
  end

  @doc "One line for each."
  def list do
    case names() do
      [] -> "There are none yet. Add one with: whittle skill add NAME"
      names -> Enum.map_join(names, "\n", &"#{&1}: #{length(notes([&1]))} sections#{used(&1)}")
    end
  end

  defp used(name) do
    case for(m <- Models.all(), name in (Whittle.Harness.of(m).skills -- own(m)), do: m["name"]) do
      [] -> ""
      models -> ", used by #{Enum.join(models, ", ")}"
    end
  end

  @doc "Which of some skills aren't here, for a model if it's given."
  def missing(skills, model \\ nil), do: Enum.reject(skills, &at(&1, model))

  @doc "What's in some skills, section by section, as a model's notes are. A model's own come first."
  def notes(skills, model \\ nil) do
    for skill <- skills, name?(skill), at(skill, model), note <- notes_in(at(skill, model)), do: note
  end

  @doc "What's in the skill in folder `dir`, section by section, as `notes/2` gives it."
  def notes_in(dir), do: for(file <- files(dir), note <- file |> File.read!() |> sections(), do: note)

  # READMEs and the like are for people, or are all the rest again.
  defp files(at) do
    Path.wildcard(Path.join(at, "**/*.md"))
    |> Enum.reject(&(Path.basename(&1) =~ ~r/\A_|\A(README|AGENTS|CLAUDE|CHANGELOG|LICENSE)\b/i))
  end

  @doc false
  def sections(text) do
    text = Regex.replace(~r/\A---\n.*?\n---\n/s, text, "")

    # A # in a block of code isn't a heading.
    {parts, _} =
      text
      |> String.split("\n")
      |> Enum.reduce({[], false}, fn line, {parts, code} ->
        code = if line =~ ~r/^\s*```/, do: not code, else: code

        case parts do
          _ when not code and binary_part(line, 0, min(1, byte_size(line))) == "#" -> {[{heading(line), []} | parts], code}
          [{title, lines} | rest] -> {[{title, [line | lines]} | rest], code}
          [] -> {[], code}
        end
      end)

    for {title, lines} <- Enum.reverse(parts),
        body = lines |> Enum.reverse() |> Enum.join("\n") |> String.trim() |> cut(),
        String.length(body) >= @shortest,
        # A small model would take what not to do as what to do.
        not (title =~ ~r/❌|\b(?:bad|wrong|incorrect|anti-?patterns?|don.t)\b/iu),
        do: %{"title" => title, "words" => "", "text" => body}
  end

  defp heading(line), do: line |> String.replace(~r/^#+\s*|[*`]/, "") |> String.trim()

  # At the end of a paragraph, and never inside a block of code.
  defp cut(text) do
    if String.length(text) <= @longest do
      text
    else
      text
      |> String.split(~r/\n\n+/)
      |> Enum.scan("", &if(&2 == "", do: &1, else: &2 <> "\n\n" <> &1))
      |> Enum.filter(&(String.length(&1) <= @longest and rem(length(String.split(&1, "```")), 2) == 1))
      |> List.last() || ""
    end
  end

  @doc """
  Copies a skill you have, by its name or where it is, for models to use. Only
  its words are copied, and only once you ask. `run` is for tests.
  """
  def add(source, run \\ &System.cmd/3) do
    name = source |> Path.basename() |> String.downcase()
    home = System.user_home!()
    places = if source =~ "/", do: [Path.expand(source)], else: Enum.map(@places, &Path.join([home, &1, source]))

    with true <- name?(name) || {:error, "That isn't a skill's name."},
         {:ok, from, files} <- find(places, run) do
      to = Path.join(dir(), name)
      File.rm_rf!(to)

      for file <- files, {text, 0} <- [run.("/bin/cat", [file], [])], String.valid?(text) do
        target = Path.join(to, Path.relative_to(file, from))
        File.mkdir_p!(Path.dirname(target))
        File.write!(target, text)
      end

      {:ok,
       "Added #{name}, with #{length(notes([name]))} sections. Have a model use it with \"skills\": [\"#{name}\"] in its harness."}
    else
      {:error, why} ->
        {:error, why}

      nil ->
        {:error,
         "There's no skill called #{name} in #{Enum.map_join(@places, ", ", &"~/#{&1}")}. Give the folder it's in instead."}
    end
  end

  # Whittle itself can't see most folders, so programs that can are asked.
  defp find(places, run) do
    Enum.find_value(places, fn place ->
      case run.("/usr/bin/find", ["-L", place, "-type", "f", "-name", "*.md", "-size", "-#{div(@biggest, 1000)}k"],
             stderr_to_stdout: true
           ) do
        {out, 0} ->
          files = out |> String.split("\n", trim: true) |> Enum.reject(&(&1 =~ ~r{/\.\.?/})) |> Enum.take(@most_files)
          if Path.join(place, "SKILL.md") in files, do: {:ok, place, files}

        _ ->
          nil
      end
    end)
  end

  @doc "Where an agent's skills are kept, in each folder it works in and at home, in the order they're looked in."
  def places, do: @places

  @doc """
  The skills an agent can use, from the `SKILL.md` files found in
  `.agents/skills`, `.claude/skills` and `.pi/agent/skills` under its folders
  and the home folder, each as `{file, text}`, as `%{name, description, dir}`.
  One from a Claude Code plugin is `{file, text, plugin}`, and named `plugin:name`.

  They're given in this order, and the first of a name wins: the session's
  folders, as given (its own first), then home; in each, `.agents`, `.claude`,
  then `.pi`; and in one place, by folder name. Plugins' come last. So a project's skill wins over
  one at home. `Whittle.ACP.SkillFinder` finds and reads them through the app.
  """
  def pick(read) do
    for found <- read,
        {file, text, plugin} = with({file, text} <- found, do: {file, text, nil}),
        about = about(text),
        own = about["name"] || file |> Path.dirname() |> Path.basename(),
        name = if(plugin, do: "#{plugin}:#{own}", else: own),
        reduce: [] do
      acc ->
        if Enum.any?(acc, &(&1.name == name)),
          do: acc,
          else: acc ++ [%{name: name, description: String.slice(about["description"] || "", 0, 400), dir: Path.dirname(file)}]
    end
  end

  @doc "What a SKILL.md's frontmatter says, such as its name and description."
  def about(text) do
    case Regex.run(~r/\A---\r?\n(.*?)\r?\n---/s, text) do
      [_, front] ->
        front
        |> String.split(~r/\r?\n/)
        |> Enum.chunk_while(nil, &field/2, &{:cont, &1, nil})
        |> Enum.reject(&is_nil/1)
        |> Map.new(fn {k, lines} ->
          {k, lines |> Enum.reverse() |> Enum.join(" ") |> String.trim() |> String.trim("\"") |> String.trim("'")}
        end)

      _ ->
        %{}
    end
  end

  # A key starts a field. Indented lines after it, as in `description: >`, are more of it.
  defp field(line, acc) do
    case Regex.run(~r/\A([a-zA-Z][\w-]*):\s*(.*)\z/, line) do
      [_, k, v] -> {:cont, acc, {k, if(v in [">", "|", ">-", "|-"], do: [], else: [v])}}
      nil when acc != nil -> {:cont, {elem(acc, 0), [String.trim(line) | elem(acc, 1)]}}
      nil -> {:cont, acc}
    end
  end

  def remove(name) do
    cond do
      not (name?(name) and File.dir?(Path.join(dir(), name))) ->
        {:error, "You haven't added a skill called #{name}."}

      used(name) != "" ->
        {:error, "#{name} is#{String.trim_leading(used(name), ",")}. Change that first."}

      true ->
        File.rm_rf!(Path.join(dir(), name))
        {:ok, "Removed #{name}."}
    end
  end

  def dir, do: Path.join(Models.home(), "skills")
end
