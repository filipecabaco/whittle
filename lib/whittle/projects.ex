defmodule Whittle.Projects do
  @moduledoc """
  Projects: what a person is working on, kept in `~/.whittle/projects.json` as
  `%{"id", "name", "brief", "folders", "tag"}`, the shape Whittle Assistant
  keeps its own in, so they can be brought over (`theirs/0`).

  A chat in a project starts with its brief and what's remembered of it, and
  works in its folders (see `Whittle.ACP`). What's remembered is the memory
  every agent on this Mac shares, under the project's `tag`. The tag comes from
  its first name and stays when it's renamed, so nothing remembered is lost.
  """
  alias Whittle.{Host, Memory, Models}

  @most_brief 8_000
  # How much of what's remembered a chat starts with. The model can search the rest.
  @most_memory 6_000
  @most_folders 10

  def file, do: Path.join(Models.home(), "projects.json")

  @doc "Every project, by name: `{:ok, projects}`, or `{:error, why}` when the file can't be read."
  def all, do: with({:ok, projects} <- read(), do: {:ok, Enum.sort_by(projects, &String.downcase(&1["name"]))})

  @doc "Every project, by name, or none if the file can't be read."
  def list, do: with({:ok, projects} <- all(), do: projects, else: (_ -> []))

  @doc "One project by its id, or nil, also when `id` is nil."
  def get(id), do: id && Enum.find(list(), &(&1["id"] == id))

  @doc "One by its id, or its name in any case: `{:ok, project}` or `{:error, why}`."
  def find(said) do
    projects = list()
    name = said |> String.trim() |> String.downcase()

    case Enum.find(projects, &(&1["id"] == said)) || Enum.filter(projects, &(String.downcase(&1["name"]) == name)) do
      %{} = project -> {:ok, project}
      [project] -> {:ok, project}
      [] -> {:error, "There's no project called #{String.slice(said, 0, 60)}. See: whittle projects"}
      several -> {:error, "There's more than one called that. Use its id: #{Enum.map_join(several, ", ", & &1["id"])}."}
    end
  end

  @doc "The project a folder is in: the one with the nearest folder around it, or nil."
  def around(folder, projects) do
    for(p <- projects, f <- p["folders"], folder == f or String.starts_with?(folder, f <> "/"), do: {String.length(f), p})
    |> Enum.max_by(&elem(&1, 0), fn -> {0, nil} end)
    |> elem(1)
  end

  @doc "A new project, with its `\"name\"`, and its `\"brief\"` and `\"folders\"` if it has them."
  def add(%{"name" => _} = given) do
    with {:ok, projects} <- read(),
         tag = tag(given["name"]),
         id = free(tag, projects),
         {:ok, project} <- changed(%{"id" => id, "name" => "", "brief" => "", "folders" => [], "tag" => tag}, given) do
      write(projects ++ [project])
      {:ok, project}
    end
  end

  @doc """
  Changes any of its `"name"`, `"brief"` and `"folders"`. With `"was"`, the brief as
  it was when it was opened, a brief changed meanwhile isn't written over.
  """
  def put(id, %{} = given) do
    with {:ok, projects} <- read(),
         %{} = project <- Enum.find(projects, &(&1["id"] == id)) || gone(),
         :ok <- unchanged(given, project),
         {:ok, project} <- changed(project, given) do
      write(Enum.map(projects, &if(&1["id"] == id, do: project, else: &1)))
      {:ok, project}
    end
  end

  @doc "Removes one. Its chats, its folders and what's remembered of it all stay."
  def remove(id) do
    with {:ok, projects} <- read(),
         %{} = project <- Enum.find(projects, &(&1["id"] == id)) || gone() do
      write(List.delete(projects, project))
      {:ok, project}
    end
  end

  defp gone, do: {:error, "That project is gone."}

  @doc "The newest things remembered of a project, by any agent on this Mac: `{:ok, memories}` or `{:error, why}`."
  def memories(%{"tag" => tag}) do
    with {:ok, all} <- Memory.all(), do: {:ok, Enum.filter(all, &(tag in &1.efforts))}
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc "What the large model is told of a project, before anything's asked."
  def about(project) do
    [
      "This chat is part of their project \"#{project["name"]}\".",
      works(project["folders"]),
      project["brief"] != "" && "Its brief, in their words:\n#{project["brief"]}",
      remembered(project)
    ]
    |> Enum.filter(& &1)
    |> Enum.join("\n\n")
  end

  defp works([]), do: "It has no folder of its own."
  defp works([one]), do: "Its folder is #{one}."
  defp works(folders), do: "Its folders are #{Enum.join(folders, ", ")}."

  defp remembered(project) do
    case memories(project) do
      {:error, _} -> "What's remembered of it couldn't be read."
      {:ok, []} -> "Nothing is remembered of it yet."
      {:ok, memories} -> "What's remembered of it, the newest first:\n" <> whole(memories)
    end
  end

  # As many as fit, each whole, and how many didn't.
  defp whole(memories) do
    {lines, _} =
      Enum.reduce_while(memories, {[], 0}, fn m, {lines, size} ->
        line = "- #{m.kind} ##{m.id}, #{String.slice(m.updated, 0, 10)}: #{m.text}"
        size = size + String.length(line)
        if size > @most_memory and lines != [], do: {:halt, {lines, size}}, else: {:cont, {[line | lines], size}}
      end)

    left = length(memories) - length(lines)
    more = if left > 0, do: ["(#{left} older not shown here: memory_search finds them.)"], else: []
    Enum.join(Enum.reverse(lines) ++ more, "\n")
  end

  @doc """
  Whittle Assistant's projects that aren't here yet: `{:ok, projects}`, none if it
  has none, or `{:error, why}`. Packed, Whittle can't read its folder, so `cat` does.
  """
  def theirs do
    home =
      System.get_env("WHITTLE_ASSISTANT_HOME") ||
        Path.join(Application.get_env(:whittle, :home, System.user_home!()), ".local/share/whittle-assistant")

    file = Path.join(home, "projects.json")
    here = Enum.map(list(), & &1["id"])

    with ^file <- Host.first([file]),
         {out, 0} <- System.cmd("/bin/cat", [file], stderr_to_stdout: true),
         {:ok, projects} <- parsed(out) do
      {:ok, Enum.reject(projects, &(&1["id"] in here))}
    else
      nil -> {:ok, []}
      _ -> {:error, "Whittle Assistant's projects couldn't be read from #{file}."}
    end
  end

  @doc "Keeps projects as `theirs/0` gives them, with the ids and tags they have. Those already here are left as they are."
  def bring(projects) do
    with {:ok, had} <- read() do
      new = Enum.reject(projects, fn p -> Enum.any?(had, &(&1["id"] == p["id"])) end)
      write(had ++ new)
      {:ok, new}
    end
  end

  ## What it takes

  defp changed(project, given) do
    with {:ok, name} <- if(given["name"], do: named(given["name"]), else: {:ok, project["name"]}),
         {:ok, brief} <- if(given["brief"], do: brief(given["brief"]), else: {:ok, project["brief"]}),
         {:ok, folders} <- if(given["folders"], do: folders(given["folders"], project), else: {:ok, project["folders"]}) do
      {:ok, Map.merge(project, %{"name" => name, "brief" => brief, "folders" => folders})}
    end
  end

  defp unchanged(%{"brief" => _, "was" => was}, %{"brief" => brief}) when was != brief,
    do: {:error, "The brief has changed since you opened it, so nothing was written over. Open it again to see it."}

  defp unchanged(_, _), do: :ok

  defp named(name) do
    name = name |> String.split() |> Enum.join(" ")

    cond do
      name == "" -> {:error, "Give the project a name."}
      String.length(name) > 60 -> {:error, "Keep a project's name to 60 characters."}
      true -> {:ok, name}
    end
  end

  defp brief(text) do
    text = String.trim(text)
    long = String.length(text)

    if long > @most_brief,
      do: {:error, "The brief is #{long} characters. Keep it to #{@most_brief}, as every chat starts with it."},
      else: {:ok, text}
  end

  # One that was there already and is gone now can stay while something else is changed.
  defp folders(list, project) do
    given = list |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    folders = given |> Enum.map(&Path.expand/1) |> Enum.uniq()

    cond do
      length(folders) > @most_folders -> {:error, "A project can have up to #{@most_folders} folders."}
      bad = Enum.find(folders, &(&1 not in project["folders"] and not there?(&1))) -> {:error, "There's no folder at #{bad}."}
      true -> {:ok, folders}
    end
  end

  @doc "Whether a folder is on the Mac, also one Whittle can't see itself when it's packed."
  def there?(folder), do: File.dir?(folder) or Host.first([folder], :folder) != nil

  # As the memory writes one, so what it's given is what it keeps.
  defp tag(name) do
    tag =
      name
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\p{N}._-]+/u, "-")
      |> String.slice(0, 60)
      |> String.replace(~r/\A[^\p{L}\p{N}]+|[^\p{L}\p{N}]+\z/u, "")

    if tag == "", do: "project", else: tag
  end

  defp free(tag, projects) do
    taken = Enum.map(projects, & &1["id"])
    [tag] |> Stream.concat(Stream.map(Stream.iterate(2, &(&1 + 1)), &"#{tag}-#{&1}")) |> Enum.find(&(&1 not in taken))
  end

  ## Kept

  # A file that's there and can't be read is said, never taken for none, or the next change would write over it.
  defp read do
    case File.read(file()) do
      {:ok, text} -> with(:error <- parsed(text), do: {:error, "#{file()} couldn't be read, so nothing was changed."})
      {:error, :enoent} -> {:ok, []}
      {:error, why} -> {:error, "#{file()} couldn't be read: #{:file.format_error(why)}."}
    end
  end

  defp parsed(text) do
    with {:ok, %{"projects" => projects}} when is_list(projects) <- JSON.decode(text),
         true <- Enum.all?(projects, &project?/1) do
      {:ok, projects}
    else
      _ -> :error
    end
  end

  defp project?(%{"id" => id, "name" => name, "brief" => brief, "folders" => folders, "tag" => tag}),
    do: Enum.all?([id, name, brief, tag], &is_binary/1) and is_list(folders) and Enum.all?(folders, &is_binary/1)

  defp project?(_), do: false

  defp write(projects), do: Models.write_json(file(), %{"projects" => projects}, private: true)
end
