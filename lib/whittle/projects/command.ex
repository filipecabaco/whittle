defmodule Whittle.Projects.Command do
  @moduledoc """
  `whittle projects`: the projects chats can be in, and making, changing and
  removing them. With `--json`, for an app.
  """
  alias Whittle.Projects

  @flags [name: :string, brief: :string, folder: :keep, json: :boolean]
  @try "Try: whittle projects, whittle projects show NAME, add NAME, change NAME, remove NAME or import"

  def run(args) do
    case OptionParser.parse(args, strict: @flags) do
      {opts, words, []} -> does(words, opts)
      {_, _, [{flag, _} | _]} -> {:error, "whittle projects doesn't take #{flag}. #{@try}"}
    end
  end

  defp does([], opts) do
    with {:ok, projects} <- Projects.all(), do: out(opts, %{"projects" => projects}, fn _ -> listed(projects) end)
  end

  defp does(["show", name], opts) do
    with {:ok, project} <- Projects.find(name),
         {:ok, memories} <- Projects.memories(project),
         do: out(opts, %{"project" => project, "memories" => memories}, fn _ -> whole(project, memories) end)
  end

  defp does(["add", name], opts) do
    with {:ok, given} <- given(opts),
         {:ok, project} <- Projects.add(Map.put(given, "name", name)),
         do: said(opts, project, "#{project["name"]} is made. To chat in it: whittle, then /project #{project["name"]}")
  end

  defp does(["change", name], opts) do
    with {:ok, %{"id" => id}} <- Projects.find(name),
         {:ok, given} <- given(opts),
         false <- given == %{} && {:error, "Say what to change: --name, --brief or --folder."},
         {:ok, project} <- Projects.put(id, given),
         do: said(opts, project, "#{project["name"]} is changed. Chats opened from now on have it.")
  end

  defp does(["remove", name], opts) do
    with {:ok, %{"id" => id}} <- Projects.find(name),
         {:ok, project} <- Projects.remove(id),
         do: said(opts, project, "#{project["name"]} is removed. Its chats, folders and memories are still there.")
  end

  defp does(["import"], opts) do
    with {:ok, theirs} <- Projects.theirs(),
         {:ok, new} <- Projects.bring(theirs) do
      out(opts, %{"projects" => new}, fn _ ->
        if new == [],
          do: "Whittle Assistant has no projects that aren't here already.",
          else: "Copied from Whittle Assistant: #{Enum.map_join(new, ", ", & &1["name"])}."
      end)
    end
  end

  defp does(_, _), do: {:error, @try}

  # Folders are given one flag each, and replace those it has. A brief of - is read from stdin.
  defp given(opts) do
    folders = Keyword.get_values(opts, :folder)
    given = for {key, value} when value != nil <- [{"name", opts[:name]}, {"brief", opts[:brief]}], into: %{}, do: {key, value}
    given = if folders == [], do: given, else: Map.put(given, "folders", folders)

    case given do
      %{"brief" => "-"} ->
        case IO.read(:stdio, :eof) do
          text when is_binary(text) -> {:ok, %{given | "brief" => text}}
          _ -> {:error, "There was no brief to read. Pipe one in: whittle projects change NAME --brief - < brief.md"}
        end

      _ ->
        {:ok, given}
    end
  end

  defp said(opts, project, words), do: out(opts, %{"project" => project}, fn _ -> words end)
  defp out(opts, data, words), do: {:ok, if(opts[:json], do: JSON.encode!(data), else: words.(data))}

  defp listed([]), do: "You have no projects yet. Try: whittle projects add NAME --folder ."

  defp listed(projects) do
    Enum.map_join(projects, "\n", fn p -> "#{p["name"]}#{if p["folders"] != [], do: "  " <> Enum.join(p["folders"], ", ")}" end)
  end

  defp whole(p, memories) do
    brief = if p["brief"] == "", do: "It has no brief yet.", else: p["brief"]
    folders = if p["folders"] == [], do: "No folder", else: "Folders: " <> Enum.join(p["folders"], ", ")

    remembered =
      if memories == [],
        do: "Nothing is remembered of it yet.",
        else: "Remembered, the newest first:\n" <> Whittle.MCP.Memory.listed(memories)

    Enum.join([p["name"], brief, folders, remembered], "\n\n")
  end
end
