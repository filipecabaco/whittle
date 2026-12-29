defmodule Whittle.Shell.Score do
  @moduledoc "Scores the shell helper on its 100 tests."
  alias Whittle.{Harness, Models, Shell, Worker}

  def run(name, on_event \\ fn _ -> :ok end) do
    tests = Shell.tests()

    with {:ok, model} <- Models.get(name),
         fields = fields(model, tests),
         {:ok, reply} <- Worker.with(&answers(&1, model, fields, on_event)) do
      rows =
        for {test, {command, tries}} <- Enum.zip(tests, reply["answers"]) do
          why =
            case Shell.mark(test, command) do
              :pass -> nil
              {:fail, why} -> why
            end

          %{"id" => test.id, "kind" => test.kind, "command" => command, "pass" => why == nil, "why" => why, "tries" => tries}
        end

      result = %{
        "passed" => Enum.count(rows, & &1["pass"]),
        "seconds" => reply["seconds"],
        "peak_gb" => reply["peak_gb"],
        "rows" => rows
      }

      file = Models.work(name, "results/last.json")
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, JSON.encode!(result))
      {:ok, result}
    end
  end

  @doc "What the worker is asked: all the tests at once, of what the model is made from."
  def fields(model, tests) do
    %{
      model: Models.base(model),
      adapter: Models.adapter(model),
      instructions: Shell.instructions(),
      examples: Shell.examples(),
      inputs: Enum.map(tests, &Shell.prompt/1)
    }
  end

  # As it would answer anyone, with what's wrong put right.
  defp answers(port, model, fields, on_event) do
    with {:ok, reply} <- Worker.call(port, "generate", fields, on_event) do
      ask = Harness.asking(port, Map.delete(fields, :inputs))

      answers =
        for {input, text} <- Enum.zip(fields.inputs, reply["texts"]) do
          case Harness.run(Harness.of(model), input, ask, first: text) do
            {:ok, command, info} -> {command, info.tries}
            {:wrong, text, _, info} -> {Shell.extract(text), info.tries}
            _ -> {Shell.extract(text), 0}
          end
        end

      {:ok, Map.put(reply, "answers", answers)}
    end
  end

  def last(name) do
    case File.read(Models.work(name, "results/last.json")) do
      {:ok, text} -> JSON.decode!(text)
      _ -> nil
    end
  end
end
