defmodule Whittle.Shell.Score do
  @moduledoc "Scores the shell helper on its 100 tests."
  alias Whittle.{Models, Shell, Worker}

  def run(name, on_event \\ fn _ -> :ok end) do
    tests = Shell.tests()

    with {:ok, model} <- Models.get(name),
         fields = %{
           model: model["base"],
           adapter: Models.adapter(model),
           instructions: Shell.instructions(),
           examples: Shell.examples(),
           inputs: Enum.map(tests, &Shell.prompt/1)
         },
         {:ok, reply} <- Worker.with(&Worker.call(&1, "generate", fields, on_event)) do
      rows =
        for {test, text} <- Enum.zip(tests, reply["texts"]) do
          command = Shell.extract(text)

          why =
            case Shell.mark(test, command) do
              :pass -> nil
              {:fail, why} -> why
            end

          %{"id" => test.id, "kind" => test.kind, "command" => command, "pass" => why == nil, "why" => why}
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

  def last(name) do
    case File.read(Models.work(name, "results/last.json")) do
      {:ok, text} -> JSON.decode!(text)
      _ -> nil
    end
  end
end
