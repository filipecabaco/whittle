defmodule Whittle.CLI.Models do
  @moduledoc "The models you have: finding, adding, making, checking and sharing them."
  import Whittle.CLI.Terminal
  alias Whittle.{Chain, Decide, Harness, Maker, Models, Share, Shell, Teacher}
  import Whittle.Said, only: [plural: 2]

  def run(["search", "--json" | words]), do: with({:ok, found} <- Whittle.App.search(Enum.join(words, " ")), do: json(found))

  def run(["add", source, "--json"]), do: with({:ok, preview} <- Whittle.App.preview(source), do: json(preview))
  def run(["add", source, "--agree", agree]), do: with({:ok, said} <- Whittle.App.add(source, agree), do: {:ok, noted(said)})

  def run(["list"]) do
    drafts =
      for m <- Models.drafts(),
          do:
            "  #{String.pad_trailing(m["name"], 14)}#{plural(length(Models.requests(m["name"])), "request")} so far  #{m["about"]}"

    # Whittle has none of its own.
    said = if Decide.all() == [], do: "No models have been added. To add the starter set: whittle setup", else: Decide.said()
    {:ok, Enum.join([said | if(drafts == [], do: [], else: ["Being built\n" <> Enum.join(drafts, "\n")])], "\n\n")}
  end

  def run(["show", name]), do: with({:ok, m} <- Models.find(name), do: {:ok, shown(m)})
  def run(["show" | _]), do: {:error, "Say which model, such as: whittle show NAME. To see them all: whittle list"}

  def run(["list", "--json"]), do: json(Whittle.App.list())

  def run(["make" | rest]) do
    case OptionParser.parse(rest, strict: [brief: :boolean, draft: :string, json: :boolean]) do
      {[brief: true], [about], []} -> {:ok, Maker.brief(about)}
      {opts, [], []} -> if opts[:draft], do: drafted(opts[:draft], opts[:json]), else: run(["make", "", ""])
      {[], [about], []} -> make(about)
      _ -> {:error, ~s(Try: whittle make "answer questions about our releases")}
    end
  end

  def run(["verify", file]) do
    with true <- (File.regular?(file) or File.dir?(file)) || {:error, "There's no file called #{file}."},
         {:ok, [model]} <- Share.fetch(Path.expand(file)),
         nil <- Harness.unlinked(model) do
      {:ok,
       Enum.join(
         ([Share.summary(model)] ++ Harness.news(model) ++ [Share.advice(model), "It passes Whittle's checks."])
         |> Enum.reject(&is_nil/1),
         "\n\n"
       )}
    end
  end

  # A large model's page, which `whittle large add` takes.
  def run(["add", "https://huggingface.co/" <> _ = link]), do: Whittle.CLI.Large.run(["large", "add", link])

  def run(["add", source]) do
    with {:ok, models} <- Share.fetch(source) do
      added =
        Enum.flat_map(models, fn model ->
          {about, question} = Share.asking(model)

          cond do
            # Its lab would run on this Mac, so only someone who's here and has read it can say yes.
            model["lab"] && not terminal?() ->
              IO.puts("#{about}\n\nNot added: #{model["name"]} has a lab, which runs code on this Mac. Add it in a terminal.")
              []

            agree?("#{about}\n\n#{question} [y/N] ") ->
              {ok, message} = Whittle.Progress.on_terminal(fn -> Share.add(model, lab: :agreed) end)
              IO.puts(message)
              if ok == :ok, do: offer_runtime(model["name"])
              if ok == :ok, do: [model["name"]], else: []

            true ->
              IO.puts("Not added.")
              []
          end
        end)

      # Weights only, checked against the index: a reader taught once, so it works from the first request.
      Enum.each(Whittle.Progress.on_terminal(fn -> Share.after_adding(added) end), &IO.puts/1)
      offer_steps(models)
      for said <- changed(), do: IO.puts(said)
      :ok
    end
  end

  def run(["remove", name]), do: with({:ok, said} <- Share.remove(name), do: {:ok, noted(said)})

  def run(["search" | words]) do
    with {:ok, list} <- Whittle.Index.all() do
      case Whittle.Index.search(list, Enum.join(words, " ")) do
        [] ->
          {:ok, "None found."}

        found ->
          {:ok,
           Enum.map_join(found, "\n", fn e ->
             newer = if Whittle.Index.readable?(e), do: "", else: "  (needs a newer Whittle)"
             "#{String.pad_trailing(e["name"], 16)}#{e["about"]}  (by #{e["author"]})#{newer}"
           end) <>
             "\n\nTo add one: whittle add NAME"}
      end
    end
  end

  # For a repository of models to share, such as whittle-models: what its CI runs.
  def run(["models", "check", dir]), do: Whittle.Collection.check(dir)

  def run(["models", "pin", dir | rest]) do
    case OptionParser.parse(rest, strict: [repo: :string, out: :string, online: :boolean]) do
      {opts, [], []} ->
        with {:ok, lists, said} <- Whittle.Collection.pin_all(dir, opts) do
          out = opts[:out] || Path.join(dir, "index.json")
          phone = Path.join(Path.dirname(out), Whittle.Index.file("iphone"))
          File.mkdir_p!(Path.dirname(out))
          File.write!(out, lists["mac"])
          File.write!(phone, lists["iphone"])
          {:ok, "#{said} Wrote #{out}, and #{phone} for an iPhone."}
        end

      _ ->
        {:error, "Try: whittle models pin DIR [--repo OWNER/NAME] [--out FILE] [--online]"}
    end
  end

  def run(["models", "adapter", name | rest]) do
    case OptionParser.parse(rest, strict: [out: :string, repo: :string]) do
      {opts, [], []} ->
        if opts[:out],
          do: with({:ok, _, said} <- Whittle.Shared.package(name, Path.expand(opts[:out]), opts), do: {:ok, said}),
          else: {:error, "Say where to pack it: whittle models adapter #{name} --out DIR"}

      _ ->
        {:error,
         "Try: whittle models adapter NAME --out DIR [--repo OWNER/NAME], or whittle models adapter orchestrator --out DIR"}
    end
  end

  def run(["models" | _]),
    do:
      {:error,
       "Try: whittle models check DIR, or whittle models pin DIR, for a repository with models in models/NAME/, " <>
         "or whittle models adapter NAME --out DIR, to share an adapter taught here. " <>
         "models pin writes index.json for a Mac and iphone.json for an iPhone."}

  # The shared adapters for what's here, again: those that failed, or changed.
  def run(["update"]) do
    lines = Whittle.Progress.on_terminal(fn -> Whittle.Shared.sync(:all) end)

    cond do
      lines == [] -> {:ok, "The shared adapters pinned for your models are here, and up to date."}
      Enum.any?(lines, &String.starts_with?(&1, "Couldn't")) -> {:error, Enum.join(lines, "\n")}
      true -> {:ok, Enum.join(lines, "\n")}
    end
  end

  def run(["publish", name]) do
    with {:ok, text} <- Share.export(name) do
      file = "#{name}.model.json"
      File.write!(file, text)
      IO.puts("This is what everyone will see: #{file}\nYour own requests stay here. Read it, as it can't be taken back.\n")
      Whittle.Publish.run(name, &yes?("#{&1} [y/N] "), &IO.puts/1)
    end
  end

  def run(["share", name]) do
    file = "#{name}.model.json"

    case Share.export_files(name) do
      {:ok, %{"model.json" => text} = files} when map_size(files) == 1 ->
        case File.write(file, text, [:exclusive]) do
          :ok -> {:ok, "Saved #{file}. Whoever you give it to runs: whittle add #{file}"}
          _ -> {:error, "Couldn't save #{file}. Is there one here already?"}
        end

      # Its lab, skills and tests go with it, in a folder.
      {:ok, files} ->
        case File.mkdir(name) do
          :ok ->
            Whittle.Folder.write(name, files)
            {:ok, "Saved #{name}/, with #{map_size(files)} files. Whoever you give it to runs: whittle add ./#{name}"}

          _ ->
            {:error, "Couldn't save #{name}/. Is there one here already?"}
        end

      error ->
        error
    end
  end

  def run([word | _]), do: Whittle.CLI.unknown(word)

  # A chain needs the models it names. Those missing are offered, each asked about as it's added.
  defp offer_steps(models) do
    missing =
      for %{"kind" => "chain"} = m <- models,
          match?({:ok, _}, Models.find(m["name"])),
          name <- Chain.missing(m),
          uniq: true,
          do: name

    if missing != [] do
      names = Enum.join(missing, ", ")

      if yes?(
           "\nIt uses #{names}, which #{if length(missing) == 1, do: "isn't", else: "aren't"} added. Add #{if length(missing) == 1, do: "it", else: "them"} from the shared models? [y/N] "
         ),
         do: Enum.each(missing, &run(["add", &1])),
         else: IO.puts("It won't run until they're added: whittle add #{Enum.join(missing, " ")}")
    end
  end

  # What a lab needs and isn't here, such as Elixir, is offered to whoever's at a terminal, as whittle tui offers it:
  # installed with mise, or Homebrew, if either is here, with the command said first, and only on a yes.
  defp offer_runtime(name) do
    with true <- terminal?(),
         {:ok, %{"lab" => _} = m} <- Models.find(name),
         {:needs, need} <- Whittle.Lab.status(m),
         %{shown: shown, takes: takes} <- Whittle.Lab.installer(need),
         true <- yes?("\nWhittle can install #{need} with: #{shown}\nIt takes #{takes}. Install it now? [y/N] ") do
      print = fn
        %{line: line} -> IO.puts("  " <> line)
        _ -> :ok
      end

      case Whittle.Progress.with(print, fn -> Whittle.Lab.get(need) end) do
        {:ok, said} -> IO.puts(said)
        {:error, why} -> IO.puts(why)
      end

      case Models.find(name) |> then(fn {:ok, m} -> Whittle.Lab.ready(m) end) do
        {:ok, _} -> IO.puts("#{name}'s lab is ready.")
        {:unready, why} -> IO.puts(why)
      end
    end
  end

  defp harness(%{"kind" => "tool"} = m), do: "It's checked by its own rules. Use it with: #{m["use"]}"
  defp harness(m), do: Enum.join([Harness.said(Harness.of(m), m) | Harness.news(m)], "\n")

  @doc "What `whittle show` says of a model, added or not. `whittle tui` shows it too."
  def shown(m) do
    line = fn text -> text |> String.replace(~r/\s+/, " ") |> String.slice(0, 120) end
    pairs = for [asked, said] when is_binary(asked) and is_binary(said) <- m["examples"] || [], do: {asked, said}

    examples =
      case Enum.take(pairs, 3) do
        [] -> m["name"] |> Models.requests() |> Enum.take(3) |> Enum.map(&"  #{line.(&1)}")
        some -> Enum.map(some, fn {asked, said} -> "  #{line.(asked)}\n    #{line.(said)}" end)
      end

    [
      "#{m["name"]}: #{m["about"]}",
      m["kind"] == "cli" && "Getting in: " <> Whittle.Connectors.said(m),
      examples != [] && "Examples\n" <> Enum.join(examples, "\n"),
      "How its answers are checked and put right\n" <> (m |> harness() |> String.replace(~r/^/m, "  ")),
      "Score: " <> score(m),
      Whittle.Reads.drafted(m) &&
        "Its reader: " <>
          (Whittle.Reads.Adapter.said(m) || "untrained. To get it: whittle update, or teach it here: whittle train #{m["name"]}")
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  defp score(m) do
    ours = with [passed, of] <- m["score"], do: "#{passed} of #{of} right in Whittle's tests", else: (_ -> nil)

    here =
      with %{"rows" => rows} = r <- Shell.Score.last(m["name"]),
           do: "passed #{r["passed"]} of #{length(rows)} when last tested here",
           else: (_ -> nil)

    case Enum.filter([ours, here], & &1) do
      [] -> "not scored yet"
      said -> Enum.join(said, ", ")
    end
  end

  defp make(about) do
    with :ok <- Teacher.ready(), {:ok, made} <- Maker.make(about, &IO.puts/1) do
      file = Maker.save(made)
      IO.puts("\n#{Maker.said(made)}\nSaved as #{file}\n")
      run(["add", file])
    end
  end

  # Only ever checked. Adding it is for whoever's here.
  defp drafted(file, json) do
    result =
      case File.read(file) do
        {:ok, text} -> Maker.check(text)
        _ -> {:error, "There's no file called #{file}."}
      end

    case result do
      {:ok, made} when json ->
        {:ok, made |> Maker.told() |> Map.put(:saved, if(made.pass, do: Maker.save(made))) |> JSON.encode!()}

      {:error, why} when json ->
        {:ok, JSON.encode!(%{ok: false, why: why})}

      {:ok, %{pass: true} = made} ->
        {:ok, "#{Maker.said(made)}\nTo add it: whittle add #{Maker.save(made)}"}

      {:ok, made} ->
        {:error, Maker.said(made)}

      error ->
        error
    end
  end
end
