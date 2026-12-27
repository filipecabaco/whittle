"""Whittle's model worker: runs small models with MLX, and trains them: classifiers, adapters
that teach a tiny model to read requests into JSON (`tune`), and the orchestrator's adapter for
the medium model (`tune_chat`).

Speaks JSON lines: one request per line on stdin, one or more replies on stdout,
each carrying the request's "id". Started and supervised by Whittle.Worker, and
exits when stdin closes.

Each label is given a letter, and the model is only ever asked for that letter.
The answer is read straight from the scores of those letters, so it is always a
valid label and comes with a confidence.
"""

import base64
import copy
import json
import os
import random
import sys
import time
import traceback
from pathlib import Path

# Libraries print progress; keep the real stdout for replies only.
REPLIES = os.fdopen(os.dup(1), "w", buffering=1)
os.dup2(2, 1)

import mlx.core as mx  # noqa: E402
import numpy as np  # noqa: E402
import mlx.nn as nn  # noqa: E402
import mlx.optimizers as optim  # noqa: E402
from mlx.utils import tree_flatten, tree_map  # noqa: E402
from mlx_lm import load, stream_generate  # noqa: E402
from mlx_lm.models.cache import make_prompt_cache  # noqa: E402
from mlx_lm.tuner.utils import linear_to_lora_layers  # noqa: E402

LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
LORA = {"rank": 16, "scale": 10.0, "dropout": 0.0}
PAD_TO = 32

# The base models kept loaded, the last used last, each with the shape of the LoRA layers
# put in it (if any) and which adapter's weights are in them now. Two, so a request that
# goes from the medium model to a tiny one, and back, loads neither again.
MOST_BASES = 2
loaded = {}

# What a model has read of the instructions and examples a prompt starts with, kept so the
# next request with the same ones only has its own words read. Kept with its model, so it goes
# when that does. Under FEWEST tokens it's as quick to read them again, and MOST_STARTS_BYTES
# is for each model: the medium one's sorting prompts are about 85 MB each.
FEWEST = 128
MOST_STARTS = 6
MOST_STARTS_BYTES = 400_000_000


def forget(name=None):
    if name is None:
        loaded.clear()
    else:
        loaded.pop(name, None)
    mx.clear_cache()


def reply(id, **fields):
    REPLIES.write(json.dumps({"id": id, **fields}) + "\n")


def lora_names(model):
    return {name for name, _ in tree_flatten(model.trainable_parameters())}


def get_model(name, adapter=None):
    """The model with its adapter, kept loaded between requests. Adapters of the same
    shape on the same base are swapped by their weights alone, so moving between them
    doesn't load the model again; without one, the LoRA layers' weights are zero, which
    adds nothing to what the base model gives."""
    if name in loaded:
        loaded[name] = loaded.pop(name)
    else:
        while len(loaded) >= MOST_BASES:
            forget(next(iter(loaded)))
        model, tokenizer = load(name)
        model.eval()
        mx.eval(model.parameters())
        loaded[name] = {"shape": None, "adapter": None, "model": model, "tokenizer": tokenizer, "starts": {}}

    base = loaded[name]
    model = base["model"]
    if base["adapter"] == adapter:
        return model, base["tokenizer"]

    if adapter is None:
        model.update(tree_map(mx.zeros_like, model.trainable_parameters()))
    else:
        config = json.loads((Path(adapter) / "adapter_config.json").read_text())
        shape = (config["num_layers"], json.dumps(config["lora_parameters"], sort_keys=True))
        weights = mx.load(str(Path(adapter) / "adapters.safetensors"))
        if base["shape"] not in (None, shape) or (base["shape"] and set(weights) != lora_names(model)):
            # Another shape: start again from the base, so nothing of the last one is left.
            forget(name)
            return get_model(name, adapter)
        if base["shape"] is None:
            model.freeze()
            linear_to_lora_layers(model, config["num_layers"], config["lora_parameters"])
            base["shape"] = shape
        model.load_weights(list(weights.items()), strict=False)
        model.eval()
    mx.eval(model.parameters())
    base["adapter"] = adapter
    return model, base["tokenizer"]


def system_prompt(request):
    lines = [request["instructions"].strip(), "", "Reply with one letter:"]
    for letter, label in zip(LETTERS, request["labels"]):
        lines.append(f"{letter}. {label['name']}: {label['description']}")
    return "\n".join(lines)


def encode(tokenizer, system, text, examples=()):
    messages = [{"role": "system", "content": system}]
    for request, answer in examples:
        messages += [{"role": "user", "content": request}, {"role": "assistant", "content": answer}]
    return tokenizer.apply_chat_template(
        messages + [{"role": "user", "content": text}],
        add_generation_prompt=True,
        enable_thinking=False,
    )


def letter_ids(tokenizer, count):
    ids = []
    for letter in LETTERS[:count]:
        tokens = tokenizer.encode(letter, add_special_tokens=False)
        if len(tokens) != 1:
            raise ValueError(f"the model has no single token for {letter}")
        ids.append(tokens[0])
    return mx.array(ids)


def pad(rows):
    """Right-padded batch, and the position of each row's last token."""
    width = PAD_TO * ((max(map(len, rows)) + PAD_TO - 1) // PAD_TO)
    batch = mx.array([row + [0] * (width - len(row)) for row in rows])
    return batch, mx.array([len(row) - 1 for row in rows])


def scores(model, batch, last, letters):
    logits = model(batch)[mx.arange(batch.shape[0]), last]
    return logits[:, letters].astype(mx.float32)


def classify(model, rows, letters, batch_size=16):
    """(label index, confidence) for each row, in order."""
    order = sorted(range(len(rows)), key=lambda i: len(rows[i]))
    results = [None] * len(rows)
    for start in range(0, len(order), batch_size):
        chunk = order[start : start + batch_size]
        batch, last = pad([rows[i] for i in chunk])
        probs = mx.softmax(scores(model, batch, last, letters), axis=-1)
        best, top = mx.argmax(probs, axis=-1), mx.max(probs, axis=-1)
        mx.eval(best, top)
        for i, b, t in zip(chunk, best.tolist(), top.tolist()):
            results[i] = (b, t)
    return results


def predict(request):
    model, tokenizer = get_model(request["model"], request.get("adapter"))
    letters = letter_ids(tokenizer, len(request["labels"]))
    system = system_prompt(request)
    names = [label["name"] for label in request["labels"]]
    # Worked examples come as (text, label); the model sees the label's letter.
    examples = [(text, LETTERS[names.index(label)]) for text, label in request.get("examples", [])]
    rows = [encode(tokenizer, system, text, examples) for text in request["inputs"]]
    results = [
        {"label": names[b], "confidence": round(t, 4)}
        for b, t in classify(model, rows, letters)
    ]
    reply(request["id"], ok=True, results=results, peak_gb=round(mx.get_peak_memory() / 1e9, 2))


def train(request):
    # Training changes the model in memory, so never leave it for predict to reuse.
    forget()
    mx.clear_cache()
    mx.reset_peak_memory()
    seed = request.get("seed", 7)
    rng = random.Random(seed)
    mx.random.seed(seed)

    model, tokenizer = load(request["model"])
    num_layers = len(model.layers)
    model.freeze()
    linear_to_lora_layers(model, num_layers, LORA)
    model.train()

    names = [label["name"] for label in request["labels"]]
    letters = letter_ids(tokenizer, len(names))
    system = system_prompt(request)

    def prepare(examples):
        return [(encode(tokenizer, system, e["input"]), names.index(e["label"])) for e in examples]

    train_rows, valid_rows = prepare(request["train"]), prepare(request["valid"])

    def accuracy(rows):
        model.eval()
        got = classify(model, [r[0] for r in rows], letters)
        model.train()
        return sum(b == want for (b, _), (_, want) in zip(got, rows)) / len(rows)

    batch_size = min(request.get("batch_size", 8), len(train_rows))
    epochs = request.get("epochs", 6)
    per_epoch = len(train_rows) // batch_size
    total = epochs * per_epoch
    warmup = max(1, total // 10)
    peak = request.get("learning_rate", 1e-4)
    schedule = optim.join_schedules(
        [optim.linear_schedule(0.0, peak, warmup), optim.cosine_decay(peak, max(1, total - warmup), peak * 0.05)],
        [warmup],
    )
    optimizer = optim.AdamW(learning_rate=schedule, weight_decay=0.01)

    def loss_fn(model, batch, last, want):
        return nn.losses.cross_entropy(scores(model, batch, last, letters), want, reduction="mean")

    step_fn = nn.value_and_grad(model, loss_fn)

    out = Path(request["out"])
    out.mkdir(parents=True, exist_ok=True)
    (out / "adapter_config.json").write_text(
        json.dumps({"model": request["model"], "num_layers": num_layers, "lora_parameters": LORA, "fine_tune_type": "lora"})
    )

    best, best_epoch, step = -1.0, 0, 0
    for epoch in range(1, epochs + 1):
        rng.shuffle(train_rows)
        for start in range(0, per_epoch * batch_size, batch_size):
            chunk = train_rows[start : start + batch_size]
            batch, last = pad([r[0] for r in chunk])
            loss, grads = step_fn(model, batch, last, mx.array([r[1] for r in chunk]))
            grads, _ = optim.clip_grad_norm(grads, 1.0)
            optimizer.update(model, grads)
            mx.eval(model.parameters(), optimizer.state, loss)
            step += 1
            if step % 5 == 0 or step == total:
                reply(request["id"], event="step", step=step, total=total, loss=round(loss.item(), 4))

        score = accuracy(valid_rows)
        reply(request["id"], event="epoch", epoch=epoch, epochs=epochs, step=step, total=total, accuracy=round(score, 4))
        # Keep the best epoch, not the last: small datasets overfit quickly.
        if score > best:
            best, best_epoch = score, epoch
            weights = dict(tree_flatten(model.trainable_parameters()))
            mx.save_safetensors(str(out / "adapters.safetensors"), weights)
        elif epoch - best_epoch >= request.get("patience", 3):
            break

    peak_gb = round(mx.get_peak_memory() / 1e9, 2)
    del model, optimizer
    mx.clear_cache()
    reply(request["id"], ok=True, accuracy=round(best, 4), best_epoch=best_epoch, adapter=str(out), peak_gb=peak_gb)


def checkpointed(layer, fresh=False):
    """Has every layer of `layer`'s kind worked out again going back, rather than kept for every
    token, until what it returns is called. With `fresh`, each is given a copy of its cache, so
    working it out again starts from the same place."""
    kind = type(layer)
    original = kind.__dict__.get("_whittle_call") or kind.__call__
    kind._whittle_call = original

    def call(self, x, *args, **kwargs):
        def inner(params, x):
            self.update(params)
            given = {**kwargs, "cache": copied(kwargs["cache"])} if fresh and kwargs.get("cache") is not None else kwargs
            return original(self, x, *args, **given)

        return mx.checkpoint(inner)(self.trainable_parameters(), x)

    kind.__call__ = call

    def restore():
        kind.__call__ = original

    return restore


def copied(c, size=1):
    """A copy of one layer's cache, its arrays repeated for a batch of `size`. Using the copy
    leaves the one it was copied from as it was."""
    new = copy.copy(c)
    if isinstance(getattr(c, "cache", None), list):
        new.cache = [None if a is None else mx.repeat(a, size, axis=0) if size > 1 else a for a in c.cache]
    elif getattr(c, "keys", None) is not None:
        # Cut to what's there, so adding to it makes new arrays rather than writing into these.
        keys, values = c.keys[..., : c.offset, :], c.values[..., : c.offset, :]
        new.keys, new.values = (mx.repeat(keys, size, axis=0), mx.repeat(values, size, axis=0)) if size > 1 else (keys, values)
    return new


# A small adapter for reading requests into JSON: the top 8 layers, low rank, as there are a few
# hundred rows. Qwen3.5's linear attention has no fused kernel to learn through, so each step
# steps through the tokens one by one: more layers or longer prompts cost time and memory fast.
TUNE = {"rank": 8, "scale": 20.0, "dropout": 0.0, "layers": 8, "iters": 400, "batch_size": 4, "learning_rate": 1e-4}


def tune_rows(tokenizer, rows):
    """Each row as (tokens, where its answer starts), its prompt exactly as `generate` makes it."""
    out = []
    for row in rows:
        examples = row.get("examples", [])
        prompt = encode(tokenizer, row["instructions"], row["input"], examples)
        answer = tokenizer.encode(row["answer"] + "<|im_end|>", add_special_tokens=False)
        out.append((list(prompt) + answer, len(prompt)))
    return out


def logits_at(model, batch, where):
    """The next-token scores at the positions in `where` only: a whole row's would take
    gigabytes, with a vocabulary of a quarter of a million."""
    lm = getattr(model, "language_model", model)
    hidden = lm.model(batch)
    picked = mx.take_along_axis(hidden, where[:, :, None], axis=1)
    return lm.lm_head(picked) if hasattr(lm, "lm_head") else lm.model.embed_tokens.as_linear(picked)


def answer_loss(model, batch, starts, ends):
    """Cross-entropy on the answer's tokens only, so it learns to answer, not to echo the prompt."""
    width = int(mx.max(ends - starts).item())
    offsets = mx.arange(width)[None, :]
    mask = offsets < (ends - starts)[:, None]
    targets_at = mx.minimum(starts[:, None] + offsets, batch.shape[1] - 1)
    logits = logits_at(model, batch, targets_at - 1).astype(mx.float32)
    targets = mx.take_along_axis(batch, targets_at, axis=1)
    ce = nn.losses.cross_entropy(logits, targets) * mask
    return ce.sum() / mask.sum()


def tune_batch(chunk):
    width = 1 + PAD_TO * ((max(len(t) for t, _ in chunk) + PAD_TO - 1) // PAD_TO)
    batch = mx.array([t + [0] * (width - len(t)) for t, _ in chunk])
    return batch, mx.array([s for _, s in chunk]), mx.array([len(t) for t, _ in chunk])


def tune(request):
    """LoRA on a small model, so it writes `answer` for each row. Its adapter goes to `out`,
    as `get_model` loads it, from the step with the lowest loss on `valid`."""
    forget()
    mx.clear_cache()
    mx.reset_peak_memory()
    p = {**TUNE, **{k: request[k] for k in TUNE if k in request}}
    seed = request.get("seed", 7)
    rng = random.Random(seed)
    mx.random.seed(seed)

    model, tokenizer = load(request["model"])
    lora = {"rank": p["rank"], "scale": p["scale"], "dropout": p["dropout"]}
    layers = min(p["layers"], len(model.layers))
    model.freeze()
    linear_to_lora_layers(model, layers, lora)
    model.train()
    # What each layer works out is worked out again going back, rather than kept for every token.
    restore = checkpointed(model.layers[0])

    train_rows, valid_rows = tune_rows(tokenizer, request["train"]), tune_rows(tokenizer, request.get("valid", []))
    batch_size = max(1, min(p["batch_size"], len(train_rows)))
    total = p["iters"]
    warmup = max(1, total // 10)
    peak = p["learning_rate"]
    schedule = optim.join_schedules(
        [optim.linear_schedule(0.0, peak, warmup), optim.cosine_decay(peak, max(1, total - warmup), peak * 0.1)], [warmup]
    )
    optimizer = optim.AdamW(learning_rate=schedule, weight_decay=0.01)
    step_fn = nn.value_and_grad(model, answer_loss)

    def valid_loss():
        if not valid_rows:
            return None
        model.eval()
        losses = []
        for start in range(0, len(valid_rows), batch_size):
            batch, starts, ends = tune_batch(valid_rows[start : start + batch_size])
            loss = answer_loss(model, batch, starts, ends)
            mx.eval(loss)
            losses.append(loss.item())
        model.train()
        return sum(losses) / len(losses)

    out = Path(request["out"])
    out.mkdir(parents=True, exist_ok=True)
    (out / "adapter_config.json").write_text(
        json.dumps({"model": request["model"], "num_layers": layers, "lora_parameters": lora, "fine_tune_type": "lora", **p})
    )

    def save():
        mx.save_safetensors(str(out / "adapters.safetensors"), dict(tree_flatten(model.trainable_parameters())))

    every = request.get("eval_every", 50)
    order, at = [], 0
    best, best_step, started = None, 0, time.time()
    for step in range(1, total + 1):
        if at + batch_size > len(order):
            order, at = list(range(len(train_rows))), 0
            rng.shuffle(order)
        batch, starts, ends = tune_batch([train_rows[i] for i in order[at : at + batch_size]])
        at += batch_size
        loss, grads = step_fn(model, batch, starts, ends)
        grads, _ = optim.clip_grad_norm(grads, 1.0)
        optimizer.update(model, grads)
        mx.eval(model.parameters(), optimizer.state, loss)
        if step % 10 == 0 or step == total:
            reply(request["id"], event="step", step=step, total=total, loss=round(loss.item(), 4), seconds=round(time.time() - started, 1))
        if step % every == 0 or step == total:
            score = valid_loss()
            reply(request["id"], event="valid", step=step, total=total, loss=None if score is None else round(score, 4))
            # Keep the best, not the last: a few hundred rows are learnt by heart quickly.
            if score is None or best is None or score < best:
                best, best_step = score, step
                save()

    restore()
    peak_gb = round(mx.get_peak_memory() / 1e9, 2)
    del model, optimizer
    mx.clear_cache()
    reply(request["id"], ok=True, adapter=str(out), valid_loss=best, best_step=best_step, seconds=round(time.time() - started, 1), peak_gb=peak_gb)


# The orchestrator's adapter: whole conversations with tools, for the medium model. Each row
# starts with the same long prompt, its system prompt and tools, so that's worked out once a step,
# without learning through it, and only what follows is learnt through.
TUNE_CHAT = {**TUNE, "iters": 300, "learning_rate": 5e-5, "most_seconds": 45 * 60}


def chat_rows(tokenizer, rows):
    """Each {"messages", "tools"} row as (tokens, where each target is): every token of each
    assistant turn, as the chat template writes it after the prompt `mlx_lm.server` gives it,
    without thinking first. A turn its prompt doesn't lead into exactly isn't learnt from."""
    out = []
    for row in rows:
        messages, tools = row["messages"], row.get("tools")

        def tokens(upto, prompt):
            return list(
                tokenizer.apply_chat_template(
                    messages[:upto], tools=tools, add_generation_prompt=prompt, enable_thinking=False, tokenize=True, return_dict=False
                )
            )

        whole = tokens(len(messages), False)
        targets = []
        for i, message in enumerate(messages):
            if message["role"] == "assistant":
                asked, said = tokens(i, True), tokens(i + 1, False)
                if whole[: len(said)] == said and said[: len(asked)] == asked:
                    targets += range(len(asked), len(said))
        if targets:
            out.append((whole, targets))
    return out


def shared(rows):
    """How many tokens every row starts with, up to just before its first target."""
    first = rows[0][0]
    n = min(min(t) for _, t in rows) - 1
    for tokens, _ in rows:
        n = next((i for i in range(n) if tokens[i] != first[i]), n)
    return max(n, 0)


def prefix_cache(model, prefix):
    """The model's cache after `prefix`, worked out as it's asked in use: not learnt through, and
    with the fast kernel."""
    lm = getattr(model, "language_model", model)
    kind = type(lm.model.layers[0])
    now, was = kind.__call__, [layer.training for layer in lm.model.layers]
    kind.__call__ = kind.__dict__.get("_whittle_call") or now
    try:
        for layer in lm.model.layers:
            layer.eval()
        cache = model.make_cache()
        lm.model(mx.array([prefix]), cache)
        mx.eval([a for c in cache for a in (c.cache if isinstance(getattr(c, "cache", None), list) else [c.keys, c.values]) if a is not None])
        return cache
    finally:
        kind.__call__ = now
        for layer, training in zip(lm.model.layers, was):
            layer.train(training)


def chat_batch(chunk, start):
    """What follows the shared prefix, right-padded, where each target is, and which are real."""
    width = PAD_TO * ((max(len(t) - start for t, _ in chunk) + PAD_TO - 1) // PAD_TO)
    batch = mx.array([t[start:] + [0] * (width - len(t) + start) for t, _ in chunk])
    most = max(len(w) for _, w in chunk)
    at = mx.array([[p - start for p in w] + [w[-1] - start] * (most - len(w)) for _, w in chunk])
    real = mx.array([[1.0] * len(w) + [0.0] * (most - len(w)) for _, w in chunk])
    return batch, at, real


def chat_loss(model, batch, at, real, cache):
    """Cross-entropy on what the model says only, after the prefix in `cache`."""
    lm = getattr(model, "language_model", model)
    hidden = lm.model(batch, cache)
    picked = mx.take_along_axis(hidden, (at - 1)[:, :, None], axis=1)
    logits = (lm.lm_head(picked) if hasattr(lm, "lm_head") else lm.model.embed_tokens.as_linear(picked)).astype(mx.float32)
    ce = nn.losses.cross_entropy(logits, mx.take_along_axis(batch, at, axis=1)) * real
    return ce.sum() / real.sum()


def frozen_below(model, layers):
    """The layers below those learnt through only run, with the fast kernel, as in use."""
    for layer in model.layers[: len(model.layers) - layers]:
        layer.eval()


def tune_chat(request):
    """LoRA on the medium model, on the orchestrator's conversations: `train` and `valid` are JSONL
    files of {"messages", "tools"} rows. As `tune`: the top layers, and the step with the lowest
    loss on `valid` kept in `out`, as `mlx_lm.server --adapter-path` loads it. It stops after
    `most_seconds`, keeping the best so far, and says it was cut short."""
    forget()
    mx.clear_cache()
    mx.reset_peak_memory()
    # Hand freed memory back rather than keeping it for later, so what it holds is what it uses.
    was_cache = mx.set_cache_limit(1 << 30)
    p = {**TUNE_CHAT, **{k: request[k] for k in TUNE_CHAT if k in request}}
    seed = request.get("seed", 7)
    rng = random.Random(seed)
    mx.random.seed(seed)

    model, tokenizer = load(request["model"])
    lora = {"rank": p["rank"], "scale": p["scale"], "dropout": p["dropout"]}
    layers = min(p["layers"], len(model.layers))
    model.freeze()
    linear_to_lora_layers(model, layers, lora)
    model.train()
    frozen_below(model, layers)

    def read(path):
        return [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()] if path else []

    train_rows = chat_rows(tokenizer, read(request["train"]))
    valid_rows = chat_rows(tokenizer, read(request.get("valid")))
    if not train_rows:
        raise ValueError("there's nothing to learn from")
    start = shared(train_rows + valid_rows)
    prefix = train_rows[0][0][:start]
    longest = max(len(t) for t, _ in train_rows)
    reply(request["id"], event="rows", train=len(train_rows), valid=len(valid_rows), shared=start, longest=longest)

    batch_size = max(1, min(p["batch_size"], len(train_rows)))
    total = p["iters"]
    warmup = max(1, total // 10)
    peak = p["learning_rate"]
    schedule = optim.join_schedules(
        [optim.linear_schedule(0.0, peak, warmup), optim.cosine_decay(peak, max(1, total - warmup), peak * 0.1)], [warmup]
    )
    optimizer = optim.AdamW(learning_rate=schedule, weight_decay=0.01)
    restore = checkpointed(model.layers[0], fresh=True)

    # The prefix with the adapter as it is now, copied for each batch: its arrays are never written into.
    def batched():
        cache = prefix_cache(model, prefix) if start else None
        return lambda size: [copied(c, size) for c in cache] if cache else None

    def valid_loss():
        if not valid_rows:
            return None
        model.eval()
        copies, said, total = batched(), 0.0, 0.0
        for row in valid_rows:
            batch, at, real = chat_batch([row], start)
            loss = chat_loss(model, batch, at, real, copies(1))
            n = real.sum().item()
            said, total = said + loss.item() * n, total + n
            mx.clear_cache()
        model.train()
        frozen_below(model, layers)
        return said / total

    # One conversation at a time, its gradient weighted by how much it says, summed over the
    # batch: the same update as the batch at once, holding one conversation's working memory.
    grad_of = nn.value_and_grad(model, chat_loss)

    def accumulated(chunk):
        copies = batched()
        sizes = [len(w) for _, w in chunk]
        whole = sum(sizes)
        loss, grads = 0.0, None
        for row, n in zip(chunk, sizes):
            batch, at, real = chat_batch([row], start)
            one, g = grad_of(model, batch, at, real, copies(1))
            g = tree_map(lambda x: x * (n / whole), g)
            grads = g if grads is None else tree_map(mx.add, grads, g)
            mx.eval(grads, one)
            loss += one.item() * n / whole
            mx.clear_cache()
        return loss, grads

    out = Path(request["out"])
    out.mkdir(parents=True, exist_ok=True)
    (out / "adapter_config.json").write_text(
        json.dumps({"model": request["model"], "num_layers": layers, "lora_parameters": lora, "fine_tune_type": "lora", **p})
    )

    def save():
        mx.save_safetensors(str(out / "adapters.safetensors"), dict(tree_flatten(model.trainable_parameters())))

    every = request.get("eval_every", 25)
    order, at, step = [], 0, 0
    best, best_step, started, cut = None, 0, time.time(), False
    try:
        for step in range(1, total + 1):
            if at + batch_size > len(order):
                order, at = list(range(len(train_rows))), 0
                rng.shuffle(order)
            chunk = [train_rows[i] for i in order[at : at + batch_size]]
            at += batch_size
            loss, grads = accumulated(chunk)
            grads, _ = optim.clip_grad_norm(grads, 1.0)
            optimizer.update(model, grads)
            mx.eval(model.parameters(), optimizer.state)
            seconds = time.time() - started
            cut = seconds >= p["most_seconds"] and step < total
            reply(request["id"], event="step", step=step, total=total, loss=round(loss, 4), seconds=round(seconds, 1),
                  peak_gb=round(mx.get_peak_memory() / 1e9, 1))
            if step % every == 0 or step == total or cut:
                score = valid_loss()
                reply(request["id"], event="valid", step=step, total=total, loss=None if score is None else round(score, 4))
                # Keep the best, not the last.
                if score is None or best is None or score < best:
                    best, best_step = score, step
                    save()
            if cut:
                break
    finally:
        restore()
        mx.set_cache_limit(was_cache)

    peak_gb = round(mx.get_peak_memory() / 1e9, 2)
    del model, optimizer
    mx.clear_cache()
    reply(request["id"], ok=True, adapter=str(out), valid_loss=best, best_step=best_step, steps=step, cut=cut,
          seconds=round(time.time() - started, 1), peak_gb=peak_gb)


def start_of(tokenizer, system, examples):
    """The tokens every prompt with these instructions and examples starts with, whatever is
    asked: what two that ask different things have in common."""
    one, other = (encode(tokenizer, system, text, examples) for text in ("a", "Z"))
    n = next((i for i, (a, b) in enumerate(zip(one, other)) if a != b), min(len(one), len(other)))
    return one[:n]


def started(name, adapter, system, examples):
    """The start of a prompt, and the model's cache after reading it, or None when it's too
    short to be worth keeping. The cache is the one kept: copy it before it's used."""
    base = loaded[name]
    starts = base["starts"]
    key = json.dumps([adapter, system, examples])
    if key in starts:
        # The last used last, as the first goes first.
        starts[key] = starts.pop(key)
        return starts[key]

    tokens = start_of(base["tokenizer"], system, examples)
    if len(tokens) < FEWEST:
        return None
    cache = make_prompt_cache(base["model"])
    # A piece at a time, as mlx_lm reads a prompt, so a long one doesn't need much more memory.
    for at in range(0, len(tokens), 2048):
        base["model"](mx.array([tokens[at : at + 2048]]), cache=cache)
        mx.eval([c.state for c in cache])
    size = lambda kept: sum(c.nbytes for c in kept[1])  # noqa: E731
    if size((tokens, cache)) > MOST_STARTS_BYTES:
        return tokens, cache
    starts[key] = (tokens, cache)
    while len(starts) > MOST_STARTS or sum(map(size, starts.values())) > MOST_STARTS_BYTES:
        starts.pop(next(iter(starts)))
    return tokens, cache


def generate(request):
    """Writes a reply to each input. Always takes the likeliest word, so runs repeat exactly."""
    model, tokenizer = get_model(request["model"], request.get("adapter"))
    inputs, texts, cut, began = request["inputs"], [], [], time.time()
    examples = request.get("examples", [])
    for text in inputs:
        prompt = encode(tokenizer, request["instructions"], text, examples)
        # Without examples there's little to save, and reading it in two parts can change a long answer's wording.
        start = started(request["model"], request.get("adapter"), request["instructions"], examples) if examples else None
        read = {}
        # Only when the prompt does start with it, and leaves something to read.
        if start and len(prompt) > len(start[0]) and prompt[: len(start[0])] == start[0]:
            prompt, read = prompt[len(start[0]) :], {"prompt_cache": copy.deepcopy(start[1])}
        said, part = "", None
        for part in stream_generate(model, tokenizer, prompt=prompt, max_tokens=request.get("most", 200), **read):
            said += part.text
        texts.append(said)
        # It stopped because that was the most it may write, not because it was done.
        cut.append(part is not None and part.finish_reason == "length")
        if len(texts) % 10 == 0:
            reply(request["id"], event="progress", done=len(texts), total=len(inputs))
    reply(request["id"], ok=True, texts=texts, cut=cut, seconds=round(time.time() - began, 1), peak_gb=round(mx.get_peak_memory() / 1e9, 2))


# Qwen3-Embedding's recipe: a query is told what it's for, a document is embedded as it is.
QUERY = "Instruct: Given a question, find the notes that answer it\nQuery:"
END = "<|endoftext|>"


def embed(request):
    """A vector for each input, for Whittle's memory, from an embedding model such as
    Qwen3-Embedding: the hidden state of the last token, the end token appended to each
    text, normalized. `kinds` says which inputs are a "query" and which a "document"
    (all documents if left out). Sent as little-endian 32-bit floats in base64, so a
    batch fits on one line."""
    model, tokenizer = get_model(request["model"])
    most = request.get("most", 512)
    texts = request["inputs"]
    kinds = request.get("kinds") or ["document"] * len(texts)
    end = tokenizer.convert_tokens_to_ids(END)
    rows = []
    for text, kind in zip(texts, kinds):
        ids = tokenizer.encode((QUERY if kind == "query" else "") + text, add_special_tokens=False)
        # The tokenizer's own template appends the end token; it's added here so it's there
        # whatever the tokenizer does, and kept when a long text is cut.
        rows.append(ids[: most - 1] + [end])

    # Right padding is safe: attention is causal, so no real token sees a pad after it,
    # and each row's vector is taken at its own last real token.
    vectors = [None] * len(rows)
    order = sorted(range(len(rows)), key=lambda i: len(rows[i]))
    for start in range(0, len(order), 8):
        chunk = order[start : start + 8]
        batch, last = pad([rows[i] for i in chunk])
        hidden = model.model(batch)[mx.arange(batch.shape[0]), last].astype(mx.float32)
        hidden = hidden / mx.maximum(mx.linalg.norm(hidden, axis=-1, keepdims=True), 1e-9)
        mx.eval(hidden)
        for i, vector in zip(chunk, np.asarray(hidden, dtype="<f4")):
            vectors[i] = base64.b64encode(vector.tobytes()).decode("ascii")
    reply(request["id"], ok=True, vectors=vectors)


OPS = {"embed": embed, "generate": generate, "predict": predict, "train": train, "tune": tune, "tune_chat": tune_chat, "ping": lambda request: reply(request["id"], ok=True)}


def answer(lines, ops):
    for line in lines:
        if not line.strip():
            continue
        request = json.loads(line)
        try:
            ops[request["op"]](request)
        except Exception as error:
            traceback.print_exc()
            reply(request.get("id"), ok=False, error=f"{type(error).__name__}: {error}")


def main():
    answer(sys.stdin, OPS)


class Replies:
    """Where replies go while one Whittle is connected: its socket."""

    def __init__(self, conn):
        self.conn = conn

    def write(self, text):
        self.conn.sendall(text.encode())


# What the kept worker does. Training stays in a worker of its own, which frees all it
# held when it's done, and never keeps others waiting behind it.
ASKING = ("embed", "generate", "predict", "ping")


class Quit(BaseException):
    """Not an Exception, so `answer` doesn't take it for a failed request."""


def keep(path):
    """Kept between runs, by `keep.sh`: answers one Whittle at a time at a Unix socket only
    you can open, in a folder only you can open. Each request is a line in its log, which
    is how keep.sh knows it's still used."""
    import socket

    os.umask(0o077)
    try:
        # Another started at the same time, and answers already.
        probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        probe.connect(path)
        probe.close()
        return
    except OSError:
        pass
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(path)
    listener.listen(16)

    def quit(request):
        reply(request["id"], ok=True)
        raise Quit()

    ops = {op: OPS[op] for op in ASKING} | {"quit": quit}

    def logged(lines):
        for line in lines:
            print(f"{time.strftime('%H:%M:%S')} {len(line)} bytes", file=sys.stderr, flush=True)
            yield line

    global REPLIES
    try:
        while True:
            conn, _ = listener.accept()
            with conn:
                REPLIES = Replies(conn)
                try:
                    answer(logged(conn.makefile("r", encoding="utf-8")), ops)
                except (BrokenPipeError, ConnectionResetError):
                    # Whoever asked has gone; the next one is waiting.
                    pass
    except Quit:
        pass
    finally:
        listener.close()
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--keep":
        keep(sys.argv[2])
    else:
        main()
