# Benchmarks

## refs_replay.exs: what context by reference saves

    mix run priv/bench/refs_replay.exs [--dir DIR] [--threshold N] [--age N] [--age-steps N] [--json]

It replays agent conversations recorded on this Mac as if each model call had
gone through `whittle serve`'s /v1: a tool result over `--threshold` characters
(default `Refs.threshold/0`, 4,000) that came `--age` or more user turns before
the call (default 2) is sent as its `Refs.described/1` descriptor instead. The
descriptors are real: each result is kept with `Refs.keep/2` in a temporary
WHITTLE_HOME, removed afterwards, so your refs.db is never touched.

It reads, when they're there, and never writes:

- Claude Code transcripts, `~/.claude-personal/projects/**/*.jsonl` and `~/.claude/projects/**/*.jsonl`
- opencode's `~/.local/share/opencode/opencode.db`, opened read-only
- Whittle ACP sessions, `~/.whittle/acp/sessions/*.json`

`--dir DIR` reads only DIR instead: `.jsonl` files as Claude Code's, `.json`
as ACP sessions, and an `opencode.db` in it. It prints aggregates only, never
text, titles, paths or ids. `--json` prints the same numbers as JSON.

What the numbers are:

- **convs, calls**: conversations with at least one model call, and model calls.
  A call is a new assistant reply; everything before it is its context.
- **results, over, over %**: tool results, how many are over the threshold, and
  **chars over %**, the share of all tool-result characters in those.
- **context/call**: context sent per call, p50 and p90, without and with refs,
  and **peak**, the largest single call.
- **sent, all calls**: every call's context added up, which is what you'd pay
  for input without a prompt cache, and the share refs save.
- **kept -> descriptor**: the size of the results that became refs, and of
  their descriptors.

Tokens are characters / 4, not a tokenizer's count. Context means the
messages only: the system prompt, tool list, thinking and images aren't in it,
so the real totals are larger and the share saved somewhat smaller. A
conversation compacted by Claude Code starts again from its summary.

### Comparing policies

A result can become a ref by user turns, `--age N` (2 if neither is given),
or by model calls, `--age-steps N`: once N or more calls have been made after
it, even in the same turn. Give both and either one is enough. Run one policy
at a time and compare `saved`, `context/call` and `made refs`:

    mix run priv/bench/refs_replay.exs --age 2
    mix run priv/bench/refs_replay.exs --age-steps 4
    mix run priv/bench/refs_replay.exs --age-steps 4 --threshold 8000
    for n in 1 2 4 8 16; do mix run priv/bench/refs_replay.exs --age-steps $n --json; done

**made refs** counts the results that became refs, how many did so while
still in the user turn they came from (**in own turn**), and how many before
they were 2 user turns old (**under 2 turns**): the ones a step-based policy
refs that `--age 2` doesn't yet, and the likeliest to need an `expand`.

### --live: an A/B with a model

    mix run priv/bench/refs_replay.exs --live [--model NAME] [--json]

Needs `whittle serve` up on 127.0.0.1:4748 and a large model; it sends the key
in `~/.whittle/serve-key`. The script makes the same 80-section document every
run, with one gate code per section, and asks five of them at temperature 0:
once with the whole document in the message, once with its ref and an `expand`
tool, whose calls the script answers with `Refs.expand/2`. It prints, for
each, how many it got right, the expand calls and the prompt tokens the
server reported (characters / 4 if it reported none).
