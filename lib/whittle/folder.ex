defmodule Whittle.Folder do
  @moduledoc """
  A model as a folder, which carries everything it needs, so it can be shared:

      NAME/
        model.json   what it's for, its instructions, examples and harness, and its lab's `needs`
        lab/         the program that tries its answers: see `Whittle.Lab`
        skills/      its own skills, each a folder with a SKILL.md, offered to it as added ones are
        tests.json   requests, each with what tries the answer, that its score comes from

  Only model.json must be there. Someone else's folder is only read through
  `read/2`, which refuses what could be more than it looks: links, anything but
  plain text, files that can be run on their own, names that lead elsewhere,
  and too much of it. `check/2` then refuses a lab that could do more than its
  model.json says: a way in but the one it names, install scripts, and
  dependencies that aren't locked to the npm registry.

  What's agreed to is `digest/1` of all of it, so a change to any file means
  agreeing again.
  """

  import Whittle.Said, only: [plural: 2]

  @top %{"model.json" => :file, "tests.json" => :file, "README.md" => :file, "lab" => :dir, "skills" => :dir}
  @segment ~r/\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z/
  @lab_files ~w(.mjs .js .cjs .exs .ex .json .md .txt .sql .css .html)
  @deepest 6
  @most_files 300
  @biggest_file 2_000_000
  @biggest 6_000_000
  # What npm writes, never what's shared.
  @installed "lab/node_modules"
  @registry "https://registry.npmjs.org/"
  @package_keys ~w(name version private type description license dependencies devDependencies optionalDependencies engines)

  @doc """
  Every file in a model's folder, as a map of where it is in there to what's in
  it, or why it can't be. With `installed: true` it's a copy Whittle keeps, so
  the lab's node_modules, which npm installed, is left out.
  """
  def read(dir, opts \\ []) do
    with {:ok, %{type: :directory}} <- File.lstat(dir),
         {:ok, files} <- walk(dir, "", opts, %{}),
         true <- is_map_key(files, "model.json") || {:error, "It has no model.json."},
         :ok <- sized(files) do
      {:ok, files}
    else
      {:ok, _} -> {:error, "#{dir} isn't a folder."}
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "Couldn't read #{dir}."}
    end
  end

  defp walk(dir, at, opts, acc) do
    case File.ls(Path.join(dir, at)) do
      {:ok, names} ->
        names
        |> Enum.reject(&(&1 == ".DS_Store"))
        |> Enum.sort()
        |> Enum.reduce_while({:ok, acc}, fn name, {:ok, acc} ->
          rel = if at == "", do: name, else: Path.join(at, name)

          case one(dir, rel, opts, acc) do
            {:ok, acc} -> {:cont, {:ok, acc}}
            error -> {:halt, error}
          end
        end)

      _ ->
        {:error, "Couldn't read #{at}."}
    end
  end

  defp one(dir, rel, opts, acc) do
    parts = Path.split(rel)
    stat = File.lstat(Path.join(dir, rel))
    top = @top[hd(parts)]

    cond do
      rel == @installed and opts[:installed] ->
        {:ok, acc}

      # What Whittle keeps beside a model, such as its requests, isn't part of it.
      top == nil and opts[:installed] ->
        {:ok, acc}

      rel == @installed ->
        {:error, "Its lab has node_modules. Share package-lock.json instead: what's in it is installed from that."}

      not Enum.all?(parts, &(&1 =~ @segment)) ->
        {:error,
         "It has a file Whittle won't take, #{inspect(rel)}. Names are letters, numbers, - _ and ., and don't start with a dot."}

      top == nil ->
        {:error, "It has #{rel}, which a model's folder doesn't. It has model.json, and may have lab/, skills/ and tests.json."}

      length(parts) > @deepest ->
        {:error, "#{rel} is too deep in its folder."}

      map_size(acc) >= @most_files ->
        {:error, "It has too many files."}

      true ->
        case stat do
          {:ok, %{type: :symlink}} -> {:error, "#{rel} is a link. Links could lead anywhere, so they aren't taken."}
          {:ok, %{type: :directory}} when length(parts) > 1 or top == :dir -> walk(dir, rel, opts, acc)
          {:ok, %{type: :regular} = s} when length(parts) > 1 or top == :file -> file(dir, rel, s, acc)
          {:ok, %{type: :regular}} -> {:error, "#{rel} should be a folder."}
          {:ok, %{type: :directory}} -> {:error, "#{rel} should be a file."}
          _ -> {:error, "#{rel} isn't a plain file."}
        end
    end
  end

  defp file(dir, rel, stat, acc) do
    ext = rel |> Path.extname() |> String.downcase()

    cond do
      stat.size > @biggest_file ->
        {:error, "#{rel} is too big."}

      Bitwise.band(stat.mode, 0o111) != 0 ->
        {:error, "#{rel} can be run on its own. A lab is only run by what it needs, so take that away: chmod -x #{rel}"}

      String.starts_with?(rel, "lab/") and ext not in @lab_files ->
        {:error, "#{rel} isn't a kind of file a lab can have: #{Enum.join(@lab_files, " ")}."}

      String.starts_with?(rel, "skills/") and ext != ".md" ->
        {:error, "#{rel} isn't Markdown. Skills are only words."}

      true ->
        case File.read(Path.join(dir, rel)) do
          {:ok, text} ->
            if String.valid?(text) and not String.contains?(text, <<0>>),
              do: {:ok, Map.put(acc, rel, text)},
              else: {:error, "#{rel} isn't text. A model's folder has nothing that's been built."}

          _ ->
            {:error, "Couldn't read #{rel}."}
        end
    end
  end

  defp sized(files) do
    if files |> Map.values() |> Enum.map(&byte_size/1) |> Enum.sum() > @biggest,
      do: {:error, "It's too big to be a model."},
      else: :ok
  end

  @doc "Why what's in a model's folder doesn't go with its model.json, or :ok."
  def check(model, files) do
    lab = for {"lab/" <> rel, text} <- files, into: %{}, do: {rel, text}
    entry = model["lab"]

    cond do
      lab != %{} and entry == nil ->
        {:error, "It has a lab, and its model.json doesn't say which file in it to run, as \"lab\": \"run.mjs\"."}

      entry != nil and not is_map_key(lab, entry) ->
        {:error, "Its model.json says to run lab/#{entry}, and there's no such file."}

      why = package(lab, model["needs"] || []) ->
        {:error, why}

      bad = Enum.find(Map.keys(lab), &(&1 =~ ~r/\.exs?\z/ and lab[&1] =~ ~r/^\s*Mix\.install\b/m)) ->
        {:error, "lab/#{bad} installs what it uses as it runs, which it can't: a lab never reaches the internet."}

      why = skills(files) ->
        {:error, why}

      why = tests(files["tests.json"]) ->
        {:error, why}

      true ->
        :ok
    end
  end

  # Only what's locked to the npm registry, with nothing that runs as it's installed.
  defp package(lab, needs) do
    case {lab["package.json"], lab["package-lock.json"]} do
      {nil, nil} ->
        nil

      {nil, _} ->
        "Its lab has a package-lock.json, and no package.json."

      {_, nil} ->
        "Its lab has a package.json, and no package-lock.json. What it uses is only installed from a lockfile."

      {package, lock} ->
        with {:ok, %{} = p} <- JSON.decode(package), {:ok, %{} = l} <- JSON.decode(lock) do
          cond do
            "node" not in needs ->
              "Its lab has a package.json, and doesn't say it needs node."

            p["scripts"] ->
              "Its package.json has scripts, which npm could run. A lab has none."

            (odd = Map.keys(p) -- @package_keys) != [] ->
              "Its package.json has #{Enum.join(odd, ", ")}, which a lab doesn't need."

            not (is_integer(l["lockfileVersion"]) and l["lockfileVersion"] >= 2) ->
              "Its package-lock.json is too old. Make it again with npm 7 or later."

            not is_map(l["packages"]) ->
              "Its package-lock.json isn't right."

            why = locked(l["packages"]) ->
              why

            true ->
              nil
          end
        else
          _ -> "Its package.json or package-lock.json isn't JSON."
        end
    end
  end

  defp locked(packages) do
    Enum.find_value(packages, fn
      {"", _} ->
        nil

      {name, %{} = p} ->
        cond do
          not String.starts_with?(name, "node_modules/") ->
            "Its package-lock.json has #{name}, which isn't from npm."

          p["link"] ->
            "Its package-lock.json links to #{name}, which isn't from npm."

          not (is_binary(p["resolved"]) and String.starts_with?(p["resolved"], @registry)) ->
            "Its package-lock.json gets #{name} from somewhere other than #{@registry}"

          not (is_binary(p["integrity"]) and String.starts_with?(p["integrity"], "sha512-")) ->
            "Its package-lock.json has no SHA-512 for #{name}."

          true ->
            nil
        end

      {name, _} ->
        "Its package-lock.json isn't right at #{name}."
    end)
  end

  defp skills(files) do
    names = for {"skills/" <> rel, _} <- files, uniq: true, do: rel |> Path.split() |> hd()

    cond do
      Enum.any?(Map.keys(files), &(&1 =~ ~r{\Askills/[^/]+\z})) -> "Its skills are each a folder, with a SKILL.md."
      bad = Enum.find(names, &(not Whittle.Skills.name?(&1))) -> "Its skill #{bad} is badly named. Use lower case and -."
      bad = Enum.find(names, &(not is_map_key(files, "skills/#{&1}/SKILL.md"))) -> "Its skill #{bad} has no SKILL.md."
      true -> nil
    end
  end

  defp tests(nil), do: nil

  defp tests(text) do
    case JSON.decode(text) do
      {:ok, list} when is_list(list) and length(list) <= 500 ->
        if Enum.all?(list, &match?([a, b] when is_binary(a) and is_binary(b), &1)),
          do: nil,
          else: "Its tests.json must be a list of tests, each a request and what tries the answer."

      _ ->
        "Its tests.json must be a list of tests, each a request and what tries the answer."
    end
  end

  @doc "One SHA-256 for every file, by where it is and what's in it."
  def digest(files) do
    files
    |> Enum.sort()
    |> Enum.map_join(fn {rel, text} -> "#{rel}\0#{sha256(text)}\n" end)
    |> sha256()
  end

  def sha256(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)

  @doc "What's beside model.json, without it."
  def extra(files), do: Map.delete(files, "model.json")

  @doc """
  Puts a model's files in a folder of its own. What was there of its lab,
  skills and tests is removed first, so nothing old is left with the new.
  """
  def write(dir, files) do
    for part <- ["lab", "skills", "tests.json", "README.md"], do: File.rm_rf!(Path.join(dir, part))

    for {rel, text} <- files do
      file = Path.join(dir, rel)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, text)
    end

    :ok
  end

  @doc "What a lab will run, and what it uses, for someone to agree to."
  def said(model, files) do
    lab = for {"lab/" <> rel, _} <- files, do: rel
    skills = for {"skills/" <> rel, _} <- files, uniq: true, do: rel |> Path.split() |> hd()
    lock = files["lab/package-lock.json"]

    packages =
      with text when is_binary(text) <- lock,
           {:ok, %{"packages" => p}} <- JSON.decode(text),
           do: map_size(p) - 1,
           else: (_ -> 0)

    [
      model["lab"] &&
        "Its lab runs lab/#{model["lab"]} on this Mac, with #{Enum.join(model["needs"] || [], " and ")}, to try what it writes. " <>
          "It has #{plural(length(lab), "file")}: #{Enum.join(lab, ", ")}. " <>
          "It's run in a sandbox: it can't reach the internet, read your files, or write anywhere but a folder of its own.",
      lock &&
        "Before it can run, npm installs the #{packages} packages in its package-lock.json, as they're locked there, " <>
          "with npm ci --ignore-scripts, so none of them runs anything as it's installed.",
      skills != [] && "Its own skills: #{Enum.join(skills, ", ")}.",
      files["tests.json"] && "It comes with tests."
    ]
    |> Enum.filter(&is_binary/1)
  end
end
