defmodule Whittle.Output do
  @moduledoc "Cleans up what a program printed, before anyone sees it."

  # Messages from Supabase's tool that aren't part of an answer.
  @noise ~r/\A(A new version of Supabase|We recommend updating|Cannot find project ref|Stopped services|Connecting to|Using workdir|Initiali[sz]ing|Try rerunning)/
  @private ~r/key|secret|jwt|token|password/i

  @doc """
  Text without a terminal's own codes, such as colours, links and cursor moves,
  which show as `[32m` wherever it isn't a terminal that reads it. Lines and tabs stay.
  """
  def plain(text) do
    text
    |> String.replace_invalid()
    |> String.replace(~r/\e\[[0-9;?<=>]*[A-Za-z~]|\e\][^\a\e]*(?:\a|\e\\)|(?![\n\r\t])\p{Cc}/u, "")
  end

  @doc "Text to draw in the terminal: `plain/1`, with lines ended one way and tabs as spaces."
  def drawable(text) do
    text
    |> String.replace(~r/\r\n?/, "\n")
    |> String.replace("\t", "    ")
    |> plain()
  end

  def tidy(out, program, command, request) do
    out = plain(out)
    out = if program == "supabase", do: supabase(out), else: out
    if command["fields"], do: pick(out, command, request), else: out
  end

  # Its status has the keys to the database. They're never shown, or kept.
  defp supabase(out) do
    out
    |> String.split("\n")
    |> Enum.reject(&(&1 =~ @noise or (&1 =~ ~r/\A[A-Z][A-Z0-9_]*=/ and hd(String.split(&1, "=")) =~ @private)))
    |> Enum.map_join("\n", &Regex.replace(~r/\A([A-Z][A-Z0-9_]*)="?(.*?)"?\z/, &1, "\\1\t\\2"))
    |> String.replace(~r{(postgres(?:ql)?://)[^@\s]*@}, "\\1")
    |> String.trim()
  end

  # Only the fields that matter, and only rows that fit the request.
  defp pick(out, command, request) do
    case JSON.decode(out) do
      {:ok, rows} when is_list(rows) ->
        rows |> narrow(command["narrow"] || [], request) |> Enum.map(&Map.take(&1, command["fields"])) |> JSON.encode!()

      {:ok, %{} = one} ->
        case Enum.find_value(one, fn {_, v} -> if is_list(v), do: v end) do
          nil -> out
          rows -> rows |> JSON.encode!() |> pick(command, request)
        end

      _ ->
        out
    end
  end

  # "Active projects in acme" keeps those with a word of it in each of their fields.
  defp narrow(rows, fields, request) do
    request = request |> String.downcase() |> String.replace(~r/\b(paused|stopped|sleeping)\b/, "inactive")
    # It's in most requests, as the name of the tool.
    request = String.replace(request, ~r/\bsupabase\b(?! (org|organi[sz]ation))/, " ")
    words = Regex.scan(~r/[a-z0-9-]+/, request) |> List.flatten()

    Enum.reduce(fields, rows, fn field, rows ->
      values = rows |> Enum.map(&to_string(&1[field])) |> Enum.uniq()

      wanted =
        for v <- values,
            low = String.downcase(v),
            Enum.any?([low | String.split(low, "_")], &(&1 in words)) or (low =~ " " and request =~ low),
            do: v

      if wanted == [], do: rows, else: Enum.filter(rows, &(to_string(&1[field]) in wanted))
    end)
  end

  @doc "A list to choose from, one to a line. Lists of things with an id and a name become both."
  def lines(out) do
    case JSON.decode(out |> supabase()) do
      {:ok, [%{} | _] = rows} -> Enum.map_join(rows, "\n", &"#{&1["ref"] || &1["id"]} #{&1["name"]}")
      _ -> out
    end
  end
end
