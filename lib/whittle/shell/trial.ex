defmodule Whittle.Shell.Trial do
  @moduledoc """
  Tries a jq command on the files it's about, before anyone's given it.

  Only when the files came with the request, and only jq, which can't change
  them: it runs on a copy, in the sandbox `Whittle.Shell.Command` has, with no
  network. A curl command is never tried, as it could change something or go
  online.

  One that prints the right thing in the wrong shape, such as an array for
  separate lines, is put right here, with no model. One that fails is written
  again once, by a model that's told what happened. Whoever asked is told of a
  second try, and of what's still wrong. A model isn't asked to put a shape right:
  it gets the shape, by leaving some of what was asked for out.
  """
  alias Whittle.{Device, Long, Models}
  alias Whittle.Shell.Command

  # More than this isn't copied just to try a command on it.
  @most 20_000_000
  # What the model's shown of what it printed.
  @shown 600

  @doc """
  The command to give, and what to say of it, or nil: `{:ok, command, note}`.

  `files` is what each is called, as the model was told, and its text. `again`
  is given the request with what happened, and returns `{:ok, command}` or an error.
  """
  def better(command, request, files, again) do
    case check(command, request, files) do
      {:wrong, :fails, why} ->
        with {:ok, second} <- again.(retold(request, command, why)),
             checked when not (is_tuple(checked) and elem(checked, 1) == :fails) <- check(second, request, files) do
          {second, wrong} = shaped(second, checked, request, files)

          {:ok, second,
           wrong ||
             "The first command it wrote failed on #{named(files)}. This is its second, which runs. Check it does what you asked."}
        else
          _ -> {:ok, command, note(why, files)}
        end

      checked ->
        {command, wrong} = shaped(command, checked, request, files)
        {:ok, command, wrong}
    end
  end

  @doc "What `model` answered, tried first if it's a command, as `better/4` does. `again` is given a request."
  def of(%{"kind" => "command"}, answer, request, files, again), do: better(answer, request, files, again)
  def of(_, answer, _, _, _), do: {:ok, answer, nil}

  # Put right if it can be, and what to say of it if not.
  defp shaped(command, {:wrong, how, why}, request, files) do
    case reshaped(command, how, request, files) do
      nil -> {command, note(why, files)}
      changed -> {changed, nil}
    end
  end

  defp shaped(command, _, _, _), do: {command, nil}

  defp note(why, files), do: "Whittle tried it on #{named(files)}, and it looks wrong. #{Long.first(why, 300)}"
  defp named(files), do: Enum.map_join(files, " and ", &elem(&1, 0))

  defp retold(request, command, why) do
    """
    #{request}

    This command was tried, and it's wrong:
    #{command}

    #{why}

    Write the command again, put right.
    """
  end

  # The same command, printing in the shape asked for, or nil when that didn't do it. Two
  # steps at most: an array asked for as plain text lines needs both.
  defp reshaped(command, how, request, files, left \\ 2)
  defp reshaped(_, _, _, _, 0), do: nil

  defp reshaped(command, how, request, files, left) do
    with changed when is_binary(changed) <- reshape(command, how) do
      case check(changed, request, files) do
        :ok -> changed
        {:wrong, how, _} -> reshaped(changed, how, request, files, left - 1)
        _ -> nil
      end
    end
  end

  defp reshape(command, how) do
    {:ok, stages} = Command.parse(command)
    {before, [["jq" | args]]} = Enum.split(stages, -1)
    at = Enum.find_index(args, &(not String.starts_with?(&1, "-")))

    args =
      case how do
        :lines -> List.update_at(args, at, &if(&1 == ".", do: ".[]", else: "#{&1} | .[]"))
        :array -> List.update_at(args, at, &"[#{&1}]")
        :plain -> ["-r" | args]
        _ -> nil
      end

    if args, do: Command.written(before ++ [["jq" | args]])
  end

  @doc """
  What came of trying it: `:ok`, `:untried`, or `{:wrong, how, why}`, where
  `how` is `:fails`, or what it should have printed and didn't: `:lines`, `:plain`, `:array` or `:object`.
  """
  def check(command, request, files) do
    with false <- Device.phone?(),
         true <- files != [] and Enum.sum(Enum.map(files, &byte_size(elem(&1, 1)))) <= @most,
         {:ok, stages} <- Command.parse(command),
         true <- Enum.all?(stages, &(hd(&1) == "jq")),
         {:ok, copies} <- copies(files),
         {:ok, stages} <- on_copies(stages, copies, request) do
      stages |> ran(copies) |> judged(request)
    else
      {:wrong, _, _} = wrong -> wrong
      _ -> :untried
    end
  end

  # The copies are flat in one folder, so two of the same name can't both be there.
  defp copies(files) do
    copies = for {name, text} <- files, do: {name, Path.basename(name), text}
    if Enum.uniq_by(copies, &elem(&1, 1)) == copies, do: {:ok, copies}, else: :untried
  end

  # The first jq reads the files, and any after it what it printed.
  defp on_copies([["jq" | args] | rest], copies, request) do
    case Enum.split_with(args, &String.starts_with?(&1, "-")) do
      {flags, [filter | [_ | _] = named]} ->
        cond do
          Enum.any?(flags, &(&1 =~ ~r/\A--(arg|json|slurpf|rawf|from|indent)|\A-[a-zA-Z]*[fL]/)) ->
            :untried

          stranger = Enum.find(named, fn n -> not Enum.any?(copies, &(elem(&1, 0) == n)) end) ->
            # It may be another file the person has, if they said so.
            if String.contains?(request, stranger),
              do: :untried,
              else: {:wrong, :fails, "It reads #{stranger}, and the file is #{Enum.map_join(copies, " or ", &elem(&1, 0))}."}

          true ->
            names = Map.new(copies, &{elem(&1, 0), elem(&1, 1)})
            {:ok, [["jq" | flags ++ [filter | Enum.map(named, &names[&1])]] | rest]}
        end

      _ ->
        :untried
    end
  end

  defp ran(stages, copies) do
    dir = Models.private_dir!("/private/tmp/whittle/try-#{Base.encode16(:crypto.strong_rand_bytes(8))}")

    try do
      for {_, copy, text} <- copies, do: File.write!(Path.join(dir, copy), text)
      Command.run(Command.written(stages), dir, nil, errors: true)
    after
      File.rm_rf!(dir)
    end
  end

  defp judged({:ok, out}, request) do
    case misshapen(out, request) do
      nil -> :ok
      {how, why} -> {:wrong, how, "#{why} It printed:\n#{out |> String.trim() |> Long.first(@shown)}"}
    end
  end

  # What jq itself exits with. Any other is Whittle stopping it, as when it prints too much or takes too long.
  defp judged({:failed, status, out}, _) when status in [2, 3, 5] do
    errors = out |> String.split("\n") |> Enum.filter(&(&1 =~ ~r/\Ajq: /)) |> Enum.uniq() |> Enum.take(3)

    {:wrong, :fails,
     "It failed: #{if errors == [], do: "jq stopped with #{status}", else: errors |> Enum.join("\n") |> Long.first(@shown)}"}
  end

  defp judged(_, _), do: :untried

  ## What it printed, and what was asked for

  @doc "What was asked for and not printed, and why: `{how, why}`, or nil when it was, or that can't be told."
  def misshapen(out, request) do
    values = values(out)
    # What the file is like isn't what to print.
    request = String.replace(request, ~r/\b(has|have|holds|contains|with) (one|each|an?) [^.,;]{0,30}\bper line\b/i, "")

    cond do
      String.trim(out) == "" ->
        nil

      lines?(request) and match?([v] when is_list(v), values) and length(hd(values)) > 1 ->
        {:lines, "It was asked for separate lines, and printed one array."}

      plain?(request) and match?([v | _] when is_list(v) or is_binary(v), values) and quoted?(out) ->
        {:plain, "It was asked for plain text, and printed JSON."}

      lines?(request) ->
        nil

      one?(request, "array") and not match?([v] when is_list(v), values) ->
        {:array, "It was asked for one JSON array, and printed something else."}

      one?(request, "object") and not match?([v] when is_map(v), values) ->
        {:object, "It was asked for one JSON object, and printed something else."}

      true ->
        nil
    end
  end

  defp lines?(request), do: request =~ ~r/\b(one|each)\b[^.,;]{0,20}\b(per|on its own|to a) line\b/i
  defp plain?(request), do: request =~ ~r/\bplain[ -]text\b/i
  defp quoted?(out), do: String.trim_leading(out) =~ ~r/\A["\[]/

  # Only where it says what to print, not what there is: "as a JSON array", "print one JSON object".
  defp one?(request, kind),
    do:
      request =~
        ~r/\b(as|into|print|return|output|make|give me|show) (a|an|one|a single) (flat |single |sorted )?(json )?#{kind}\b(?! per)/i

  # Every JSON value in it, or [] when it isn't all JSON.
  defp values(text), do: values(String.trim(text), [])
  defp values("", all), do: Enum.reverse(all)

  defp values(text, all) do
    {value, _, rest} = JSON.decode(text, nil, [])
    values(String.trim_leading(rest), [value | all])
  catch
    _, _ -> []
  end
end
