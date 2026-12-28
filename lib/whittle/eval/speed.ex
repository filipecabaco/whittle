defmodule Whittle.Eval.Speed do
  @moduledoc """
  How fast a large model reads and writes on this Mac, and how much memory its
  server takes.

  Each request streams, so the time to the first token is timed here. Where
  the server says how fast it was, as llama.cpp does in `timings`, that's what
  counts; otherwise, as with `mlx_lm.server`, it's timed: reading is the
  prompt's tokens over the time to the first token, and writing is the tokens
  after the first over the time from the first to the last. Token counts are
  the server's `usage`, or, without it, the parts it streamed.

  What's read is Whittle's own files in `priv/`, after a line that's new each
  time, so no server can answer from a cache of the last request; llama.cpp is
  also told `cache_prompt: false`.
  """
  import Whittle.Said, only: [plural: 2]

  alias Whittle.{Engine, Engine.OpenAI, Models}

  # About how many characters a token is, in Whittle's files: only to size the text.
  @chars_per_token 3.5

  @doc "Reading about `tokens` tokens: `{:ok, metrics}` or `{:error, why}`."
  def read(ctx, tokens) do
    text = text(round(tokens * @chars_per_token))
    asked = "#{nonce()}\n\nHere are some of Whittle's own files.\n\n#{text}\n\nThat's all of them. Say OK."

    with {:ok, got} <- timed(ctx, asked, 8) do
      timings = got.timings || %{}
      prompt = get_in(got, [:usage, "prompt_tokens"]) || timings["prompt_n"]

      cond do
        got.first == nil ->
          {:error, "it said nothing"}

        is_number(timings["prompt_per_second"]) ->
          {:ok,
           %{
             "tokens" => timings["prompt_n"] || prompt,
             "read_tps" => round1(timings["prompt_per_second"]),
             "ttft_ms" => got.first,
             "from" => "server"
           }}

        true ->
          {tokens, estimated} = if prompt, do: {prompt, false}, else: {div(String.length(asked), 4), true}

          {:ok,
           %{
             "tokens" => tokens,
             "read_tps" => round1(tokens / max(got.first, 1) * 1000),
             "ttft_ms" => got.first,
             "from" => "timed"
           }
           |> then(&if(estimated, do: Map.put(&1, "tokens_estimated", true), else: &1))}
      end
    end
  end

  @doc "Writing about `tokens` tokens: `{:ok, metrics}` or `{:error, why}`."
  def write(ctx, tokens) do
    asked =
      "#{nonce()}\n\nExplain in plain prose how a hash map works: hashing, buckets, collisions and resizing. " <>
        "Write at least #{tokens * 2} words, with no headings."

    with {:ok, got} <- timed(ctx, asked, tokens) do
      timings = got.timings || %{}
      n = get_in(got, [:usage, "completion_tokens"]) || timings["predicted_n"] || got.parts
      span = (got.last || 0) - (got.first || 0)

      metrics =
        cond do
          got.first == nil ->
            nil

          is_number(timings["predicted_per_second"]) ->
            %{"write_tps" => round1(timings["predicted_per_second"]), "from" => "server"}

          n > 1 and span > 0 ->
            %{"write_tps" => round1((n - 1) / span * 1000), "from" => "timed"}

          true ->
            nil
        end

      if metrics,
        do: {:ok, metrics |> Map.merge(%{"tokens" => n, "ttft_ms" => got.first}) |> Map.merge(drafted(timings))},
        else: {:error, "it wrote #{plural(n, "token")}, too few to time"}
    end
  end

  # Speculative decoding, as llama.cpp says it went.
  defp drafted(%{"draft_n" => n, "draft_n_accepted" => ok}) when is_integer(n) and n > 0 and is_integer(ok),
    do: %{"draft_tokens" => n, "draft_accepted" => Float.round(ok / n, 3)}

  defp drafted(_), do: %{}

  # Streams an answer to `asked`, timing its parts in milliseconds from the
  # request: `first` and `last`, and how many `parts` came.
  defp timed(ctx, asked, most) do
    llama? = ctx.engine["kind"] == "llama.cpp"

    body =
      %{
        model: ctx.model,
        messages: [%{role: "user", content: asked}],
        max_tokens: most,
        temperature: ctx[:temperature],
        stream_options: %{include_usage: true},
        # Not ignore_eos: text forced past its end is unlike what a model
        # writes, and a drafter guesses it worse, so writing reads slower.
        cache_prompt: if(llama?, do: false)
      }
      |> Map.reject(&is_nil(elem(&1, 1)))

    {:ok, clock} = Agent.start_link(fn -> %{first: nil, last: nil, parts: 0} end)
    started = System.monotonic_time(:millisecond)

    said = fn _ ->
      t = System.monotonic_time(:millisecond) - started
      Agent.update(clock, fn c -> %{first: c.first || t, last: t, parts: c.parts + 1} end)
    end

    req = [receive_timeout: 900_000, thinking: Whittle.Large.Effort.fields(ctx.engine, Whittle.Eval.effort(ctx))]
    reply = OpenAI.stream(ctx.url, body, req ++ Engine.auth(ctx.engine), said)
    clocked = Agent.get(clock, & &1)
    Agent.stop(clock)

    case reply do
      {:ok, got} -> {:ok, Map.merge(got, clocked)}
      error -> error
    end
  end

  defp nonce, do: "Request #{Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)}."
  defp round1(n), do: Float.round(n / 1, 1)

  @doc """
  About `chars` characters of Whittle's own files in `priv/`, in the same
  order every time, from the start again if they run out.
  """
  def text(chars) do
    files =
      for ext <- ~w(md txt py sh),
          f <- Path.wildcard(Path.join(Models.priv(), "**/*.#{ext}")),
          not String.contains?(f, "/evals/"),
          do: f

    all =
      files
      |> Enum.sort()
      |> Enum.map_join("\n\n", &"# #{Path.relative_to(&1, Models.priv())}\n\n#{File.read!(&1)}")

    all |> String.duplicate(div(chars, max(String.length(all), 1)) + 1) |> String.slice(0, chars)
  end

  @doc """
  Starts watching the memory of a server Whittle started, till `peak/1` is
  asked. Nil for one you run, whose processes Whittle doesn't know.
  """
  def watch(engine) do
    if Engine.start(engine) && is_integer(engine["port"]) do
      port = engine["port"]
      spawn_link(fn -> watching(port, 0) end)
    end
  end

  defp watching(port, most) do
    most = max(most, rss(port))

    receive do
      {:peak, from} -> send(from, {:peak, self(), most})
    after
      1000 -> watching(port, most)
    end
  end

  @doc "The most memory it took while watched, in MB, and stops watching. Nil if it wasn't."
  def peak(nil), do: nil

  def peak(watcher) do
    send(watcher, {:peak, self()})

    receive do
      {:peak, ^watcher, kb} -> if kb > 0, do: round(kb / 1024)
    after
      10_000 ->
        Process.unlink(watcher)
        Process.exit(watcher, :kill)
        nil
    end
  end

  # What the server at `port` and everything it started take now, in KB.
  defp rss(port) do
    case Engine.launched(port) do
      [] ->
        0

      roots ->
        {out, _} = System.cmd("/bin/ps", ["-axo", "pid=,ppid=,rss="])
        tree_rss(out, roots)
    end
  rescue
    _ -> 0
  end

  @doc """
  The resident memory, in KB, of `roots` and every process they started, from
  `ps -axo pid=,ppid=,rss=`.
  """
  def tree_rss(out, roots) do
    rows =
      for line <- String.split(out, "\n", trim: true),
          [p, pp, kb] <- [String.split(String.trim(line), ~r/\s+/)],
          {p, ""} <- [Integer.parse(p)],
          {pp, ""} <- [Integer.parse(pp)],
          {kb, ""} <- [Integer.parse(kb)],
          do: {p, pp, kb}

    children = Enum.group_by(rows, &elem(&1, 1), &elem(&1, 0))
    rss = Map.new(rows, fn {p, _, kb} -> {p, kb} end)
    tree(roots, children, MapSet.new()) |> Enum.map(&Map.get(rss, &1, 0)) |> Enum.sum()
  end

  defp tree([], _, seen), do: seen

  defp tree([p | rest], children, seen) do
    if p in seen, do: tree(rest, children, seen), else: tree(Map.get(children, p, []) ++ rest, children, MapSet.put(seen, p))
  end
end
