defmodule Whittle.Orchestrator.Tools do
  @moduledoc """
  What the orchestrator's medium model is shown, all in one place: its system
  prompt, its tools, and each message of the conversation, in the exact shape
  sent to `mlx_lm.server`. Training data for its adapter is written with these
  same functions, so what it's taught on is what it's asked with.

  The tools:

    * one for each small model another model may ask (`Whittle.MCP.model_tools/0`),
      which only looks: `request`, and `data` for those that take it. Each is
      described by what it's for and the examples it's asked with, so it's
      asked in its own words
    * `memory_search`, what agents on this Mac remembered
    * `hand_to_large`, the task for the large model, with the facts found,
      and, when there are two or more large models, which one, by name
      (`Whittle.Large.Choice`), and, when the large model can be told how
      much to think first, `effort`, on `Whittle.Large.Effort`'s scale. Both
      are left out of `tools/1`, which the adapter's fingerprint is made from
      (`Whittle.Orchestrator.Teach.fingerprint/1`), so an adapter taught
      without them still fits: it leaves them out, which means the default

  A call's `arguments` are an object, not a JSON string: `mlx_lm.server` takes
  either, and Qwen's chat template, which training uses, only an object.
  """

  @system """
  You are Whittle's orchestrator, on this Mac. Each specialist tool is a small model that looks one thing up and says whether a program checked its answer.
  Call a specialist for each part of the request it fits, at most 6 calls in all. A request may ask several things: call every specialist it needs before you answer or hand over. memory_search finds what agents here remembered.
  Ask each specialist in its own words, as its examples put them: "how much battery is left", not "is my laptop going to die soon". If one fails, you may ask it once more in other words.
  If a part needs writing, reasoning or code, no specialist fits, or a result failed or wasn't checked, call hand_to_large with the task and the facts you found.
  Answer yourself, in a sentence or two, only from checked results that cover the whole request.\
  """

  @most_request 1000

  @doc "The system prompt."
  def system, do: @system

  @doc "The specialists offered: each small model another model may ask, as `%{tool, model, spec}`."
  def specialists, do: Whittle.MCP.model_tools()

  @doc """
  The messages and tools sent for `request`, as `%{"messages" => [system, user],
  "tools" => tools}`. Options: `:specialists`, as `specialists/0` gives them,
  `:large`, the large models it may choose between, as
  `Whittle.Large.Choice.offered/1` gives them (none, unless said), `:effort`,
  true to offer how much the large model thinks first, `:effort_said`, what
  it's told of that, from the evals (`Whittle.Large.EffortPick.said/1`), nil
  for the usual wording, and `:data`, what the request is about.
  """
  def render(request, opts \\ []) do
    specialists = Keyword.get_lazy(opts, :specialists, &specialists/0)

    %{
      "messages" => [%{"role" => "system", "content" => @system}, user(request, opts[:data])],
      "tools" => tools(specialists, opts[:large] || [], opts[:effort] == true && (opts[:effort_said] || true))
    }
  end

  @doc "The person's message: the request, and what it's about, if anything."
  def user(request, nil), do: %{"role" => "user", "content" => request}
  def user(request, data), do: %{"role" => "user", "content" => "#{request}\n\nAttached:\n#{Whittle.Long.sample(data)}"}

  @doc """
  The tools, OpenAI-style: the specialists', then `memory_search` and
  `hand_to_large`, which has a `model` to choose by only when `large` has two
  or more, and an `effort` only with `effort` true, or what it says of it.
  """
  def tools(specialists, large \\ [], effort \\ false),
    do: Enum.map(specialists, &specialist/1) ++ [memory(), hand(large, effort)]

  @doc "The schema each tool's arguments are checked against, by name."
  def schemas(tools), do: Map.new(tools, &{&1["function"]["name"], &1["function"]["parameters"]})

  defp specialist(%{tool: tool, spec: spec} = s) do
    schema = spec[:inputSchema] || spec["inputSchema"] || %{}
    data? = is_map_key(schema[:properties] || %{}, :data) or is_map_key(schema["properties"] || %{}, "data")

    properties =
      %{
        "request" => %{
          "type" => "string",
          "maxLength" => @most_request,
          "description" => "What to ask it, worded as its examples are."
        }
      }
      |> Map.merge(if data?, do: %{"data" => %{"type" => "string", "description" => "What it's about, such as JSON."}}, else: %{})

    required = Enum.map(schema[:required] || schema["required"] || ["request"], &to_string/1)

    function(tool, described(s), properties, required)
  end

  # What it's for and how it's asked, with its examples: not the rest of what an agent's told of it.
  defp described(%{spec: spec} = s), do: short(s[:brief] || spec[:description] || spec["description"] || s.tool)

  defp memory do
    function(
      "memory_search",
      "Finds what agents on this Mac remembered: decisions, facts and notes. Unchecked.",
      %{
        "query" => %{"type" => "string", "maxLength" => 200, "description" => "What to look for."},
        "limit" => %{"type" => "integer", "description" => "How many, 5 at most."}
      },
      ["query"]
    )
  end

  @effort %{
    "type" => "string",
    "enum" => Whittle.Large.Effort.scale(),
    "description" =>
      "How much the large model thinks first: high or xhigh for long multi-step code or agent work, none or low for a short answer or rewrite. Leave it out for its default."
  }

  @handed "Hands the task to the large model, with the facts you found, each with who said it and whether it was checked."

  defp hand(large, effort) do
    properties = %{
      "task" => %{"type" => "string", "maxLength" => 2000, "description" => "What the large model is to do."},
      "facts" => %{
        "type" => "array",
        "items" => %{"type" => "string"},
        "description" => ~s[Such as "Helsinki: Europe/Helsinki, now 13:30 (timezone, checked)".]
      }
    }

    properties =
      case effort do
        said when is_binary(said) -> Map.put(properties, "effort", %{@effort | "description" => said})
        true -> Map.put(properties, "effort", @effort)
        _ -> properties
      end

    case large do
      [_, _ | _] ->
        default = Enum.find_value(large, &(&1[:default] && &1.name))

        model = %{
          "type" => "string",
          "enum" => Enum.map(large, & &1.name),
          "description" =>
            "Which large model: the one best at tool calls for a long coding or agent task, a faster one for a quick rewrite or short answer. Leave it out for the default#{if default, do: ", #{default}"}."
        }

        described = Enum.map_join(large, "\n", &("- " <> &1.said))
        function("hand_to_large", "#{@handed} The large models:\n#{described}", Map.put(properties, "model", model), ["task"])

      _ ->
        function("hand_to_large", @handed, properties, ["task"])
    end
  end

  defp function(name, description, properties, required) do
    %{
      "type" => "function",
      "function" => %{
        "name" => name,
        "description" => description,
        "parameters" => %{"type" => "object", "properties" => properties, "required" => required, "additionalProperties" => false}
      }
    }
  end

  @doc "What the model said, with the tools it called, as `%{id, name, arguments}` each."
  def assistant(text, calls) do
    said = %{"role" => "assistant", "content" => text || ""}

    case calls do
      [] ->
        said

      calls ->
        Map.put(
          said,
          "tool_calls",
          for(
            c <- calls,
            do: %{"id" => c.id, "type" => "function", "function" => %{"name" => c.name, "arguments" => c.arguments}}
          )
        )
    end
  end

  @doc "What a tool gave back, for the model."
  def result(id, name, said), do: %{"role" => "tool", "tool_call_id" => id, "name" => name, "content" => said}

  @doc """
  A fact found, for the model and for the large one: what was asked, what was
  said, who said it, and whether it was checked, such as
  "time in Helsinki: It's 13:30 (timezone, checked)".
  """
  def fact(%{request: request, text: text, model: model} = f) do
    "#{one_line(request, 200)}: #{one_line(text, 600)} (#{model}, #{checked(f)})"
  end

  @doc "Whether a fact was checked, in a few words."
  def checked(%{kind: :proposal}), do: "not run: it would change something or go online"
  def checked(%{verified: true}), do: "checked"
  def checked(_), do: "unchecked"

  @doc """
  The same, for a person or the large model, who can use more than `checked/1`
  says. The medium model is only told `checked/1`, as that's what its adapter
  is taught on.
  """
  def trusted(%{kind: :proposal} = fact), do: checked(fact)
  def trusted(%{verified: true}), do: "checked"
  def trusted(%{how: :suggested}), do: "suggested, not run"
  def trusted(%{how: :looked}), do: "looked up"
  def trusted(%{looked: true}), do: "looked up"
  def trusted(_), do: "unchecked"

  @doc "One training row: the whole conversation, ending with the model's last message, and the tools."
  def row(messages, tools), do: %{"messages" => messages, "tools" => tools}

  defp short(text), do: one_line(to_string(text), 300)

  @doc "Its words on one line, `most` characters of them at most."
  def one_line(text, most), do: text |> to_string() |> String.replace(~r/\s+/, " ") |> String.trim() |> String.slice(0, most)
end
