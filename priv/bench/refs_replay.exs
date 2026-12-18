# What context by reference would save, measured on agent conversations
# recorded on this Mac. See priv/bench/README.md.
#
#   mix run priv/bench/refs_replay.exs [--dir DIR] [--threshold N] [--age N] [--age-steps N] [--json]
#   mix run priv/bench/refs_replay.exs --live [--json]
#
# It only reads the recordings, and prints aggregates: never their text,
# titles, paths or ids. Refs are kept in a temporary WHITTLE_HOME, removed
# when it's done, so your own refs.db is never touched.

defmodule RefsReplay do
  alias Whittle.Refs

  @sources [:claude_code, :opencode, :acp]

  def main(argv) do
    {opts, _} =
      OptionParser.parse!(argv,
        strict: [
          dir: :string,
          threshold: :integer,
          age: :integer,
          age_steps: :integer,
          json: :boolean,
          live: :boolean,
          model: :string
        ]
      )

    # Read before WHITTLE_HOME is pointed elsewhere.
    real_home = Whittle.Models.home()
    tmp = Path.join(System.tmp_dir!(), "whittle-refs-replay-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    System.put_env("WHITTLE_HOME", tmp)

    try do
      if opts[:live], do: Live.run(opts, real_home), else: replay(opts)
    after
      File.rm_rf!(tmp)
    end
  end

  ## The offline replay

  defp replay(opts) do
    threshold = opts[:threshold] || Refs.threshold()
    steps = opts[:age_steps]
    # Two user turns unless only --age-steps is given.
    age = opts[:age] || if(steps, do: nil, else: 2)
    policy = %{age: age, steps: steps}
    :ets.new(:descs, [:named_table, :public, read_concurrency: true])
    :persistent_term.put({__MODULE__, :threshold}, threshold)

    jobs = jobs(opts[:dir])

    convs =
      jobs
      |> Task.async_stream(fn {source, job} -> {source, safely(source, job, threshold, policy)} end,
        max_concurrency: System.schedulers_online(),
        timeout: :infinity,
        ordered: false
      )
      |> Enum.flat_map(fn {:ok, {source, convs}} -> Enum.map(convs, &{source, &1}) end)

    {skipped, convs} = Enum.split_with(convs, fn {_, c} -> c == :skipped end)
    convs = Enum.reject(convs, fn {_, c} -> c.calls == [] end)

    per = for s <- @sources, cs = for({^s, c} <- convs, do: c), cs != [], into: %{}, do: {s, aggregate(cs)}

    report = %{
      skipped: length(skipped),
      threshold: threshold,
      age: age,
      age_steps: steps,
      tokens: "characters / 4",
      sources: per,
      overall: aggregate(Enum.map(convs, &elem(&1, 1)))
    }

    if opts[:json], do: IO.puts(JSON.encode!(report)), else: print(report)
  end

  # Each job is one or more conversations from one source.
  defp jobs(nil) do
    home = Path.expand("~")

    claude =
      for root <- [Path.join(home, ".claude-personal/projects"), Path.join(home, ".claude/projects")],
          File.dir?(root),
          f <- Path.wildcard(Path.join(root, "**/*.jsonl")),
          do: {:claude_code, f}

    opencode = Path.join(home, ".local/share/opencode/opencode.db")
    opencode = if File.regular?(opencode), do: opencode_jobs(opencode), else: []
    acp = for f <- Path.wildcard(Path.join(home, ".whittle/acp/sessions/*.json")), do: {:acp, f}
    claude ++ opencode ++ acp
  end

  # A folder of recordings: .jsonl read as Claude Code's, .json as Whittle ACP
  # sessions, and an opencode.db in it as opencode's.
  defp jobs(dir) do
    db = Path.join(dir, "opencode.db")

    for(f <- Path.wildcard(Path.join(dir, "**/*.jsonl")), do: {:claude_code, f}) ++
      for(f <- Path.wildcard(Path.join(dir, "**/*.json")), do: {:acp, f}) ++
      if(File.regular?(db), do: opencode_jobs(db), else: [])
  end

  # A recording that can't be read is counted, not shown.
  defp safely(source, job, threshold, policy) do
    simulate(events(source, job), threshold, policy)
  rescue
    _ -> [:skipped]
  end

  ## Reading recordings into events
  #
  # A conversation is a list of events, in order:
  #   {:user, chars}        the person says something: a new user turn
  #   {:add, chars}         anything else in context (assistant text, tool calls)
  #   :call                 a model call, sent everything so far
  #   {:result, full, desc} a tool result, and what it'd be as a ref
  #   {:reset, chars}       compacted: the context is now a summary this long

  defp events(:claude_code, file), do: [claude(file)]
  defp events(:acp, file), do: [acp(file)]
  defp events(:opencode, {db, session}), do: [opencode(db, session)]

  defp claude(file) do
    sub? = String.contains?(file, "/subagents/")

    {events, _} =
      file
      |> File.stream!(:line)
      |> Enum.reduce({[], %{last: nil, names: %{}}}, fn line, {acc, st} ->
        case JSON.decode(line) do
          {:ok, %{"type" => t, "message" => %{"content" => content} = msg} = e}
          when t in ["user", "assistant"] ->
            if sub? or e["isSidechain"] != true, do: claude_entry(t, msg, content, e, acc, st), else: {acc, st}

          _ ->
            {acc, st}
        end
      end)

    Enum.reverse(events)
  end

  defp claude_entry("user", _, content, %{"isCompactSummary" => true}, acc, st), do: {[{:reset, size(content)} | acc], st}

  defp claude_entry("user", _, content, e, acc, st) when is_binary(content),
    do: {[if(e["isMeta"] == true, do: {:add, len(content)}, else: {:user, len(content)}) | acc], st}

  defp claude_entry("user", _, blocks, e, acc, st) when is_list(blocks) do
    results = for %{"type" => "tool_result"} = b <- blocks, do: b
    texts = for %{"type" => "text", "text" => t} <- blocks, do: len(t)

    acc =
      Enum.reduce(results, acc, fn b, acc ->
        [result(text(b["content"]), st.names[b["tool_use_id"]]) | acc]
      end)

    acc =
      cond do
        texts == [] -> acc
        results == [] and e["isMeta"] != true -> [{:user, Enum.sum(texts)} | acc]
        true -> [{:add, Enum.sum(texts)} | acc]
      end

    {acc, st}
  end

  defp claude_entry("assistant", msg, blocks, _, acc, st) when is_list(blocks) do
    # One reply is written as several entries, a block each, with the same id.
    {acc, st} = if msg["id"] && msg["id"] == st.last, do: {acc, st}, else: {[:call | acc], %{st | last: msg["id"]}}

    Enum.reduce(blocks, {acc, st}, fn
      %{"type" => "text", "text" => t}, {acc, st} ->
        {[{:add, len(t)} | acc], st}

      %{"type" => "tool_use", "id" => id, "name" => name} = b, {acc, st} ->
        {[{:add, len(name) + len(JSON.encode!(b["input"] || %{}))} | acc], put_in(st.names[id], name)}

      # Thinking and images aren't counted: providers drop or price them apart.
      _, s ->
        s
    end)
  end

  defp claude_entry(_, _, _, _, acc, st), do: {acc, st}

  defp acp(file) do
    with {:ok, body} <- File.read(file), {:ok, %{"turns" => turns} = s} when is_list(turns) <- JSON.decode(body) do
      earlier = if is_binary(s["earlier"]), do: [{:reset, len(s["earlier"])}], else: []

      {events, _} =
        turns
        |> List.flatten()
        |> Enum.flat_map_reduce(%{}, fn
          %{"role" => "user", "content" => c}, names ->
            {[{:user, size(c)}], names}

          %{"role" => "assistant"} = m, names ->
            calls = m["tool_calls"] || []
            names = Enum.reduce(calls, names, &Map.put(&2, &1["id"], get_in(&1, ["function", "name"])))
            {[:call, {:add, size(m["content"]) + if(calls == [], do: 0, else: len(JSON.encode!(calls)))}], names}

          %{"role" => "tool"} = m, names ->
            {[result(text(m["content"]), names[m["tool_call_id"]])], names}

          _, names ->
            {[], names}
        end)

      earlier ++ events
    else
      _ -> []
    end
  end

  defp opencode_jobs(db) do
    read(db, "select id from session order by time_created", [], fn rows -> for [id] <- rows, do: {:opencode, {db, id}} end)
  end

  defp opencode(db, session) do
    sql = """
    select json_extract(m.data, '$.role'), p.data from message m join part p on p.message_id = m.id
    where m.session_id = ?1 order by m.time_created, m.id, p.id
    """

    read(db, sql, [session], fn rows ->
      Enum.flat_map(rows, fn [role, data] ->
        part = JSON.decode!(data)

        case {role, part["type"]} do
          {"user", "text"} -> [{:user, len(part["text"] || "")}]
          {_, "step-start"} -> [:call]
          {"assistant", "text"} -> [{:add, len(part["text"] || "")}]
          {_, "tool"} -> opencode_tool(part)
          _ -> []
        end
      end)
    end)
  end

  defp opencode_tool(%{"tool" => name, "state" => state}) do
    out = state["output"] || state["error"] || ""
    [{:add, len(name) + len(JSON.encode!(state["input"] || %{}))}, result(text(out), name)]
  end

  defp opencode_tool(_), do: []

  defp read(path, sql, args, fun) do
    {:ok, db} = Exqlite.Sqlite3.open(path, mode: :readonly)

    try do
      fun.(Whittle.SQLite.all(db, sql, args))
    after
      Exqlite.Sqlite3.close(db)
    end
  end

  ## Sizes and descriptors

  defp result(text, source) do
    full = len(text)
    {:result, full, if(full > threshold(), do: desc(text, source), else: full)}
  end

  defp threshold, do: :persistent_term.get({__MODULE__, :threshold})

  # What the model gets instead: Refs.described, made by keeping it as /v1 would.
  defp desc(text, source) do
    key = {:crypto.hash(:sha256, text), source}

    case :ets.lookup(:descs, key) do
      [{_, d}] ->
        d

      [] ->
        opts = if is_binary(source), do: [source: source], else: []

        d =
          case Refs.keep(text, opts) do
            {:ok, ref} -> len(Refs.described(ref))
            {:error, _} -> len(text)
          end

        :ets.insert(:descs, {key, d})
        d
    end
  end

  defp text(s) when is_binary(s), do: s
  defp text(list) when is_list(list), do: Enum.map_join(list, "\n", &text/1)
  defp text(%{"type" => "text", "text" => t}), do: t
  defp text(%{"text" => t}) when is_binary(t), do: t
  defp text(_), do: ""

  defp size(c), do: len(text(c))
  defp len(s) when is_binary(s), do: String.length(s)
  defp len(_), do: 0

  ## The /v1 policy, replayed

  # At each model call the context is everything so far, except that tool
  # results over the threshold are their descriptor once they're old enough:
  # `age` or more user turns ago, or `steps` or more model calls ago, either
  # one, whichever is given.
  defp simulate(convs, _threshold, policy) do
    Enum.map(convs, &simulate1(&1, policy))
  end

  defp simulate1(events, policy) do
    init = %{
      full: 0,
      with: 0,
      turn: 0,
      step: 0,
      pending: [],
      calls: [],
      results: 0,
      over: 0,
      rchars: 0,
      ochars: 0,
      descs: [],
      origs: [],
      refd: 0,
      same_turn: 0,
      early: 0
    }

    events
    |> Enum.reduce(init, fn
      {:user, n}, s ->
        swap(%{s | turn: s.turn + 1, full: s.full + n, with: s.with + n}, policy)

      {:add, n}, s ->
        %{s | full: s.full + n, with: s.with + n}

      :call, s ->
        s = swap(%{s | step: s.step + 1}, policy)
        %{s | calls: [{s.full, s.with} | s.calls]}

      {:reset, n}, s ->
        %{s | full: n, with: n, pending: []}

      {:result, f, d}, s ->
        s = %{s | full: s.full + f, with: s.with + f, results: s.results + 1, rchars: s.rchars + f}

        if f == d do
          s
        else
          swap(
            %{
              s
              | pending: [{s.turn, s.step, f, d} | s.pending],
                over: s.over + 1,
                ochars: s.ochars + f,
                descs: [d | s.descs],
                origs: [f | s.origs]
            },
            policy
          )
        end
    end)
    |> Map.drop([:full, :with, :turn, :step, :pending])
  end

  # Results old enough become their descriptor, counted by how young they
  # were: still in their own user turn, or under 2 turns old.
  defp swap(s, policy) do
    {old, young} = Enum.split_with(s.pending, fn {t, st, _, _} -> old?(s, t, st, policy) end)
    swapped = Enum.reduce(old, 0, fn {_, _, f, d}, acc -> acc + f - d end)

    %{
      s
      | pending: young,
        with: s.with - swapped,
        refd: s.refd + length(old),
        same_turn: s.same_turn + Enum.count(old, fn {t, _, _, _} -> t == s.turn end),
        early: s.early + Enum.count(old, fn {t, _, _, _} -> s.turn - t < 2 end)
    }
  end

  defp old?(s, turn, step, %{age: age, steps: steps}),
    do: (age != nil and s.turn - turn >= age) or (steps != nil and s.step - step >= steps)

  ## Adding up

  defp aggregate(convs) do
    calls = Enum.flat_map(convs, & &1.calls)
    full = Enum.map(calls, &elem(&1, 0))
    with_ = Enum.map(calls, &elem(&1, 1))
    descs = Enum.flat_map(convs, & &1.descs)
    origs = Enum.flat_map(convs, & &1.origs)
    results = sum(convs, :results)
    sent_full = Enum.sum(full)
    sent_with = Enum.sum(with_)

    %{
      conversations: length(convs),
      calls: length(calls),
      tool_results: results,
      over_threshold: sum(convs, :over),
      over_share: share(sum(convs, :over), results),
      over_chars_share: share(sum(convs, :ochars), sum(convs, :rchars)),
      refd: sum(convs, :refd),
      refd_same_turn: sum(convs, :same_turn),
      refd_under_2_turns: sum(convs, :early),
      context_chars: %{without: dist(full), with: dist(with_)},
      peak_chars: %{without: Enum.max(full, fn -> 0 end), with: Enum.max(with_, fn -> 0 end)},
      sent_chars: %{without: sent_full, with: sent_with},
      sent_tokens: %{without: div(sent_full, 4), with: div(sent_with, 4)},
      saved_share: share(sent_full - sent_with, sent_full),
      kept_chars: dist(origs),
      descriptor_chars: dist(descs)
    }
  end

  defp sum(convs, k), do: convs |> Enum.map(&Map.fetch!(&1, k)) |> Enum.sum()
  defp share(_, 0), do: 0.0
  defp share(a, b), do: Float.round(a / b, 4)

  defp dist([]), do: %{mean: 0, p50: 0, p90: 0, max: 0}

  defp dist(xs) do
    s = Enum.sort(xs)
    n = length(s)
    at = fn p -> Enum.at(s, min(n - 1, floor(p * n))) end
    %{mean: div(Enum.sum(s), n), p50: at.(0.5), p90: at.(0.9), max: List.last(s)}
  end

  ## The table

  defp print(r) do
    old =
      [r.age && "#{r.age}+ user turns", r.age_steps && "#{r.age_steps}+ model calls"]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" or ")

    IO.puts("Refs replay: tool results over #{r.threshold} characters, #{old} old, as Refs.described")
    IO.puts("Tokens are characters / 4. Context is messages only: no system prompt, tool list, thinking or images.")
    IO.puts("#{r.skipped} recordings couldn't be read and were skipped.\n")

    rows = Enum.map(r.sources, fn {s, a} -> {to_string(s), a} end) ++ [{"overall", r.overall}]

    table(
      ["", "convs", "calls", "results", "over", "over %", "chars over %"],
      for(
        {n, a} <- rows,
        do: [n, a.conversations, a.calls, a.tool_results, a.over_threshold, pct(a.over_share), pct(a.over_chars_share)]
      )
    )

    IO.puts("")

    table(
      ["context/call (tok)", "p50", "p50 refs", "p90", "p90 refs", "peak", "peak refs"],
      for {n, a} <- rows do
        [
          n,
          t(a.context_chars.without.p50),
          t(a.context_chars.with.p50),
          t(a.context_chars.without.p90),
          t(a.context_chars.with.p90),
          t(a.peak_chars.without),
          t(a.peak_chars.with)
        ]
      end
    )

    IO.puts("")

    table(
      ["sent, all calls (tok)", "without", "with refs", "saved"],
      for({n, a} <- rows, do: [n, a.sent_tokens.without, a.sent_tokens.with, pct(a.saved_share)])
    )

    IO.puts("")

    table(
      ["made refs", "refs", "in own turn", "under 2 turns"],
      for({n, a} <- rows, do: [n, a.refd, a.refd_same_turn, a.refd_under_2_turns])
    )

    IO.puts("")

    table(
      ["kept -> descriptor (chars)", "kept p50", "kept p90", "desc p50", "desc p90", "desc max"],
      for(
        {n, a} <- rows,
        do: [n, a.kept_chars.p50, a.kept_chars.p90, a.descriptor_chars.p50, a.descriptor_chars.p90, a.descriptor_chars.max]
      )
    )
  end

  defp t(chars), do: div(chars, 4)
  defp pct(x), do: :erlang.float_to_binary(x * 100, decimals: 1) <> "%"

  defp table(head, rows) do
    all = [head | Enum.map(rows, fn r -> Enum.map(r, &to_string/1) end)]
    widths = all |> Enum.zip_with(& &1) |> Enum.map(fn col -> col |> Enum.map(&String.length/1) |> Enum.max() end)

    for row <- all do
      row
      |> Enum.zip(widths)
      |> Enum.with_index()
      |> Enum.map_join("  ", fn {{c, w}, i} -> if i == 0, do: String.pad_trailing(c, w), else: String.pad_leading(c, w) end)
      |> IO.puts()
    end
  end
end

defmodule Live do
  @moduledoc false
  # A small A/B against `whittle serve`: the same questions about one long
  # made-up document, once with all of it in context and once with a ref and
  # an expand tool. Temperature 0, the same document every run.
  alias Whittle.Refs

  @url "http://127.0.0.1:4748/v1/chat/completions"
  @rounds 4

  def run(opts, real_home) do
    key = real_home |> Path.join("serve-key") |> File.read!() |> String.trim()
    model = opts[:model] || "whittle"
    {doc, facts} = document()
    {:ok, ref} = Refs.keep(doc, source: "read_file")

    rows =
      for {q, answer} <- facts, mode <- [:full, :ref] do
        {said, used} = ask(mode, q, doc, ref, key, model)
        %{mode: mode, correct: String.contains?(said, answer), expands: used.expands, prompt_tokens: used.prompt}
      end

    summary =
      for mode <- [:full, :ref], into: %{} do
        rs = Enum.filter(rows, &(&1.mode == mode))

        {mode,
         %{
           questions: length(rs),
           correct: Enum.count(rs, & &1.correct),
           expand_calls: rs |> Enum.map(& &1.expands) |> Enum.sum(),
           prompt_tokens: rs |> Enum.map(& &1.prompt_tokens) |> Enum.sum()
         }}
      end

    report = %{
      document_chars: String.length(doc),
      descriptor_chars: String.length(Refs.described(ref)),
      model: model,
      results: summary
    }

    if opts[:json] do
      IO.puts(JSON.encode!(report))
    else
      IO.puts("Live A/B, #{model}: a #{report.document_chars}-character document, its ref #{report.descriptor_chars} characters")

      for {mode, s} <- summary,
          do:
            IO.puts(
              "  #{mode}: #{s.correct}/#{s.questions} correct, #{s.expand_calls} expand calls, #{s.prompt_tokens} prompt tokens"
            )
    end
  end

  defp ask(:full, q, doc, _, key, model) do
    msgs = [%{role: "user", content: "Here is a document.\n\n#{doc}\n\n#{q} Answer with the value only."}]
    {msg, usage} = chat(msgs, nil, key, model)
    {msg["content"] || "", %{expands: 0, prompt: usage}}
  end

  defp ask(:ref, q, _, ref, key, model) do
    msgs = [%{role: "user", content: "Here is a document.\n\n#{Refs.described(ref)}\n\n#{q} Answer with the value only."}]
    loop(msgs, key, model, %{expands: 0, prompt: 0}, @rounds)
  end

  defp loop(msgs, key, model, used, rounds) do
    {msg, tokens} = chat(msgs, [tool()], key, model)
    used = %{used | prompt: used.prompt + tokens}

    case msg["tool_calls"] do
      calls when is_list(calls) and calls != [] and rounds > 0 ->
        answers =
          for c <- calls do
            args =
              case JSON.decode(get_in(c, ["function", "arguments"]) || "{}") do
                {:ok, a} when is_map(a) -> a
                _ -> %{}
              end

            out =
              case Refs.expand(args["ref"] || "", Map.delete(args, "ref")) do
                {:ok, t} -> t
                {:error, why} -> why
              end

            %{role: "tool", tool_call_id: c["id"], content: out}
          end

        loop(msgs ++ [msg] ++ answers, key, model, %{used | expands: used.expands + length(calls)}, rounds - 1)

      _ ->
        {msg["content"] || "", used}
    end
  end

  defp chat(msgs, tools, key, model) do
    body = %{model: model, messages: msgs, temperature: 0, stream: false}
    body = if tools, do: Map.put(body, :tools, tools), else: body

    resp =
      Req.post!(@url, json: body, headers: [{"authorization", "Bearer " <> key}], receive_timeout: 300_000, retry: false)

    reply = if is_binary(resp.body), do: from_sse(resp.body), else: resp.body
    msg = get_in(reply, ["choices", Access.at(0), "message"]) || %{}
    prompt = get_in(reply, ["usage", "prompt_tokens"]) || div(msgs |> JSON.encode!() |> String.length(), 4)
    {msg, prompt}
  end

  # A streamed reply put back together.
  defp from_sse(body) do
    chunks =
      for "data: " <> data <- String.split(body, "\n"), data != "[DONE]", {:ok, c} <- [JSON.decode(data)], do: c

    deltas = Enum.map(chunks, &(get_in(&1, ["choices", Access.at(0), "delta"]) || %{}))
    content = Enum.map_join(deltas, &(&1["content"] || ""))

    calls =
      deltas
      |> Enum.flat_map(&(&1["tool_calls"] || []))
      |> Enum.group_by(& &1["index"])
      |> Enum.sort()
      |> Enum.map(fn {_, parts} ->
        %{
          "id" => Enum.find_value(parts, & &1["id"]),
          "type" => "function",
          "function" => %{
            "name" => Enum.find_value(parts, &get_in(&1, ["function", "name"])),
            "arguments" => Enum.map_join(parts, &(get_in(&1, ["function", "arguments"]) || ""))
          }
        }
      end)

    msg = %{"role" => "assistant", "content" => content}
    msg = if calls == [], do: msg, else: Map.put(msg, "tool_calls", calls)
    %{"choices" => [%{"message" => msg}], "usage" => Enum.find_value(chunks, & &1["usage"])}
  end

  defp tool do
    %{
      type: "function",
      function: %{
        name: "expand",
        description: "Read parts of a kept result (a ref) again, by question, section or lines.",
        parameters: %{
          type: "object",
          properties: %{
            ref: %{type: "string"},
            question: %{type: "string"},
            section: %{type: "string"},
            lines: %{type: "string", description: "A range, such as 120-180"}
          },
          required: ["ref"]
        }
      }
    }
  end

  # 80 sections of filler, each with one fact, made the same way every run.
  defp document do
    :rand.seed(:exsss, {7, 11, 13})
    words = ~w(river stone ledger harbour copper lantern orchard signal quarry meadow ferry anvil beacon thicket valley)
    filler = fn n -> Enum.map_join(1..n, " ", fn _ -> Enum.random(words) end) end

    sections =
      for i <- 1..80 do
        code = 1000 + :rand.uniform(8999)
        {"## Depot #{i}\n\n#{filler.(120)}.\n\nThe gate code for depot #{i} is #{code}.\n\n#{filler.(120)}.\n", {i, code}}
      end

    doc = "# Depot handbook\n\n" <> Enum.map_join(sections, "\n", &elem(&1, 0))

    facts =
      for {_, {i, code}} <- sections, i in [3, 21, 44, 62, 79], do: {"What is the gate code for depot #{i}?", to_string(code)}

    {doc, facts}
  end
end

RefsReplay.main(System.argv())
