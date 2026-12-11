defmodule Whittle.Teacher do
  @moduledoc """
  A larger model, that writes practice examples for the small ones, and answers
  for models that are too much for a small one. It can be any
  that runs on this Mac behind an OpenAI-style address, such as llama.cpp,
  Ollama, LM Studio or vLLM. You start it, and say where it is: `whittle teacher URL`.
  """
  alias Whittle.Models

  @doc "Where it is, or nil."
  def url, do: with({:ok, text} <- File.read(file()), {:ok, %{"url" => url}} <- JSON.decode(text), do: url, else: (_ -> nil))

  @doc "Says where it is. What it's asked can be about your own work, so it must be on this Mac."
  def use(url) do
    case URI.new(url) do
      {:ok, %{scheme: scheme, host: host, userinfo: nil, query: nil}}
      when scheme in ["http", "https"] and host in ["localhost", "127.0.0.1", "::1"] ->
        File.mkdir_p!(Models.home())
        File.write!(file(), JSON.encode!(%{url: String.trim_trailing(url, "/")}))
        {:ok, "Practice examples will come from #{url}."}

      _ ->
        {:error, "Give an address on this Mac, such as http://localhost:8080/v1."}
    end
  end

  @doc "Whether it's there to be asked, as `:ok` or why not."
  def ready do
    case url() && models() do
      nil ->
        {:error, "This needs a larger model. Start one, and say where it is: whittle teacher http://localhost:8080/v1"}

      {:ok, [_ | _]} ->
        :ok

      {:ok, []} ->
        {:error, "The larger model's server has no model loaded."}

      {:error, 401} ->
        {:error, "The larger model wants a key. Save it with: whittle connect #{site()}"}

      {:error, _} ->
        {:error, "The larger model isn't running at #{url()}. Start it first."}
    end
  end

  def ask(messages, opts \\ []) do
    {:ok, [model | _]} = models()

    body = %{
      model: model,
      messages: messages,
      temperature: opts[:temperature] || 0,
      max_tokens: opts[:most] || 3500,
      # Models that can think first needn't. Others pay no attention to this.
      chat_template_kwargs: %{enable_thinking: false}
    }

    reply = Req.post!(url() <> "/chat/completions", [json: body, receive_timeout: opts[:wait] || 180_000] ++ settings())
    200 = reply.status
    get_in(reply.body, ["choices", Access.at(0), "message", "content"])
  end

  @doc "Its answer, as a small model's would be. `fields` are what `Whittle.Harness.asking/2` was given."
  def answer(fields, request) do
    with :ok <- ready() do
      said = for [a, b] <- fields[:examples] || [], m <- [%{role: "user", content: a}, %{role: "assistant", content: b}], do: m
      messages = [%{role: "system", content: fields[:instructions] || ""} | said] ++ [%{role: "user", content: request}]

      case ask(messages, most: max(fields[:most] || 200, 1000), wait: 110_000) do
        text when is_binary(text) -> {:ok, text}
        _ -> {:error, "The larger model didn't say anything."}
      end
    end
  rescue
    _ -> {:error, "The larger model stopped, or took too long."}
  end

  defp models do
    case Req.get(url() <> "/models", [receive_timeout: 2000, connect_options: [timeout: 500]] ++ settings()) do
      {:ok, %{status: 200, body: %{"data" => list}}} when is_list(list) -> {:ok, for(%{"id" => id} <- list, do: id)}
      {:ok, %{status: status}} when status in [401, 403] -> {:error, 401}
      _ -> {:error, :gone}
    end
  end

  # A key must not follow a redirect somewhere else.
  defp settings, do: [retry: false, redirect: false] ++ if(key = key(), do: [auth: {:bearer, key}], else: [])

  # Most need no key. It's kept in the Keychain, if so.
  defp key do
    case System.cmd("/usr/bin/security", ["find-generic-password", "-s", "whittle", "-a", site(), "-w"], stderr_to_stdout: true) do
      {key, 0} -> String.trim(key)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp site do
    uri = URI.parse(url())
    "#{uri.host}:#{uri.port}"
  end

  defp file, do: Path.join(Models.home(), "teacher.json")
end
