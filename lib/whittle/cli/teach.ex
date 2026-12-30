defmodule Whittle.CLI.Teach do
  @moduledoc "Teaching and scoring models."
  import Whittle.CLI.Terminal
  alias Whittle.{Capabilities, Decider, Models, Practice, Preflight, Router, Share, Shell, Teacher, Decider.Rules}

  def run(["rules", "--json"]), do: json(Whittle.App.rules())

  def run(["practice" | rest]) do
    case OptionParser.parse(rest, strict: [count: :integer]) do
      {opts, names, []} ->
        with {:ok, name} <- one_name(names), :ok <- safe(), :ok <- Teacher.ready(), :ok <- start_test_server() do
          IO.puts("Press Ctrl-C to stop; everything written is saved.")
          Practice.write(name, opts[:count] || 500, &say/1)
        end

      _ ->
        {:error, "Try: whittle practice --count 500"}
    end
  end

  def run(["review" | names]) do
    with {:ok, name} <- one_name(names) do
      # A shuffle, so checking only a few is still a fair sample.
      unchecked = name |> Practice.load() |> Enum.filter(&(&1["review"] == nil)) |> Enum.sort_by(&:erlang.phash2(&1["id"]))
      review(name, unchecked, length(unchecked))
    end
  end

  def run(["test", "router"]) do
    rows = Router.score(Router.build())

    for r <- rows, not r.pass, do: IO.puts("#{r.got || "none"} (should be #{r.want || "none"}): #{r.request}")

    {:ok,
     for {want, label} <- [
           {Router.shell(), "Sent to #{Router.shell() || "the shell model"} when it should be"},
           {nil, "Left alone when it should be"}
         ],
         into: "" do
       of = Enum.filter(rows, &(&1.want == want))
       "#{label}: #{Enum.count(of, & &1.pass)} of #{length(of)}\n"
     end
     |> String.trim()}
  end

  def run(["test" | names]) do
    with {:ok, name} <- one_name(names),
         {:ok, kit} <- Models.find(name),
         true <- Whittle.Kit.Score.part?(kit) and File.exists?(Path.join(kit["dir"], "tests.json")) do
      picks(kit)
    else
      _ -> scored(names)
    end
  end

  def run(["train" | rest]) do
    case OptionParser.parse(rest, strict: [from: :string, write: :boolean, score: :boolean]) do
      {opts, [name], []} ->
        with {:ok, kit, tests} <- trainee(name, opts[:from]), :ok <- if(opts[:score], do: :ok, else: Preflight.ready()) do
          IO.puts("Press Ctrl-C to stop; nothing half taught is kept.")
          say = &IO.puts/1

          result =
            if opts[:score],
              do: Whittle.Reads.Train.rescore(kit, tests, say: say),
              else: Whittle.Reads.Train.run(kit, tests, say: say, write: opts[:write])

          with {:ok, result} <- result, do: {:ok, "\n" <> Whittle.Reads.Train.said(name, result)}
        end

      _ ->
        {:error, "Try: whittle train NAME, or whittle train NAME --from whittle-models/models/NAME/"}
    end
  end

  def run(["rules"]), do: {:ok, Decider.said()}
  def run(["rules", "remove"]), do: Rules.clear()
  def run(["rules", "remove", name]), do: Rules.clear(name)

  def run(["rules", "learn"]) do
    IO.puts("Press Ctrl-C to stop.")
    Decider.learn(say: &IO.puts/1)
  end

  def run(["rules" | _]), do: {:error, "Try: whittle rules, rules learn, or rules remove [NAME]"}

  def run([word | _]), do: Whittle.CLI.unknown(word)

  # The one that writes shell commands is the one practice and tests are for, unless another's named.
  # A model that picks one of its commands: by its examples, then with a small model picking.
  defp picks(kit) do
    with [_ | _] = tests <-
           Models.read_json(Path.join(kit["dir"], "tests.json"), nil) || {:error, "#{kit["name"]} has no tests.json."},
         :ok <- if(why = Whittle.Kit.Score.wrong(kit, tests), do: {:error, "The #{kit["name"]} model #{why}."}, else: :ok),
         alone = Whittle.Kit.Score.by_examples(kit, tests),
         :ok <- Preflight.ready(),
         {:ok, picked} <- Whittle.Kit.Score.with_model(kit, tests) do
      for r <- picked["rows"], not r["right"], do: IO.puts("#{r["request"]}\n   wanted #{r["want"]}, picked #{r["got"]}")

      {:ok,
       "By its examples alone: #{alone["right"]} of #{alone["tests"]}. " <>
         "With a small model picking: #{picked["right"]} of #{picked["tests"]}."}
    end
  end

  defp scored(names) do
    with {:ok, name} <- one_name(names),
         :ok <- Preflight.ready(),
         :ok <- start_test_server(),
         {:ok, result} <- Shell.Score.run(name, &progress/1) do
      for r <- result["rows"], not r["pass"], do: IO.puts("#{r["id"]}. #{r["why"]}\n   #{String.slice(r["command"], 0, 160)}")

      # The second set says which skill each is for, and the first doesn't.
      {fresh, first} = Enum.split_with(result["rows"], & &1["skill"])
      IO.puts("\nThe first set: #{passed(first)}")
      tally(first, "kind")
      IO.puts("The second set, which is wider: #{passed(fresh)}")
      tally(fresh, "skill")

      {:ok, "#{passed(result["rows"])} passed, in #{result["seconds"]} s using #{result["peak_gb"]} GB."}
    end
  end

  defp tally(rows, by) do
    for {what, rs} <- rows |> Enum.group_by(& &1[by]) |> Enum.sort_by(fn {_, rs} -> Enum.count(rs, & &1["pass"]) / length(rs) end),
        do: IO.puts("  #{what}: #{passed(rs)}")
  end

  defp passed(rows), do: "#{Enum.count(rows, & &1["pass"])} of #{length(rows)}"

  defp one_name([]), do: if(name = Capabilities.name("shell"), do: {:ok, name}, else: {:error, "Name one model."})
  defp one_name([name]), do: with({:ok, m} <- Models.get(name), do: {:ok, m["name"]})
  defp one_name(_), do: {:error, "Name one model."}

  # The larger model is already running by now, so there's less to check than for training.
  defp safe do
    case Preflight.unsafe() do
      nil -> :ok
      why -> {:error, "Not started, as #{why}."}
    end
  end

  # A model to train, and its tests: as added, or from a folder like whittle-models/models/NAME/.
  defp trainee(name, nil) do
    with {:ok, kit} <- Models.get(name) do
      case Models.read_json(Path.join(kit["dir"], "tests.json"), []) do
        [_ | _] = tests ->
          {:ok, kit, tests}

        _ ->
          {:error, "#{name} was added without its tests.json. Try: whittle train #{name} --from whittle-models/models/#{name}/"}
      end
    end
  end

  defp trainee(name, folder) do
    with {:ok, text} <- File.read(Path.join(folder, "model.json")),
         {:ok, %{"name" => ^name} = kit} <- Share.check(text),
         [_ | _] = tests <- Models.read_json(Path.join(folder, "tests.json"), []) do
      {:ok, kit, tests}
    else
      {:ok, %{}} -> {:error, "The model in #{folder} isn't called #{name}."}
      {:error, why} when is_binary(why) -> {:error, why}
      _ -> {:error, "#{folder} needs the model's model.json and tests.json."}
    end
  end

  defp start_test_server do
    case Shell.Server.start() do
      {:ok, _} -> :ok
      _ -> {:error, "Port #{Shell.port()} is in use, perhaps by another Whittle."}
    end
  end

  defp say(%{error: why}), do: IO.puts("skipped a batch: #{why}")
  defp say(b), do: IO.puts("#{b.count} of #{b.target}  #{b.kind}: kept #{b.kept}, dropped #{b.dropped}")

  defp progress(%{"done" => done, "total" => total}), do: IO.puts(:stderr, "#{done} of #{total}")

  defp review(_, [], _), do: {:ok, "Nothing left to check."}

  defp review(name, [e | rest], total) do
    IO.puts(
      "\n#{total - length(rest)} of #{total}\n\n  #{e["about"]}: #{String.slice(e["sample"], 0, 300)}\n\n  #{e["request"]}\n  #{e["answer"]}\n"
    )

    case IO.gets("Keep, remove, skip or quit? [k/r/s/q] ") do
      answer when is_binary(answer) ->
        case String.trim(answer) do
          "k" ->
            Practice.review(name, e["id"], "ok")
            review(name, rest, total)

          "r" ->
            Practice.review(name, e["id"], "removed")
            review(name, rest, total)

          "s" ->
            review(name, rest, total)

          "q" ->
            {:ok, "Saved."}

          _ ->
            review(name, [e | rest], total)
        end

      _ ->
        {:ok, "Saved."}
    end
  end
end
