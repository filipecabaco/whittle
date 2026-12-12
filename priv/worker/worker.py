"""Whittle's model worker: runs small models with MLX, and trains them: classifiers, and
adapters that teach a tiny model to read requests into JSON (`tune`).

Speaks JSON lines: one request per line on stdin, one or more replies on stdout,
each carrying the request's "id". Started and supervised by Whittle.Worker, and
exits when stdin closes.

Each label is given a letter, and the model is only ever asked for that letter.
The answer is read straight from the scores of those letters, so it is always a
valid label and comes with a confidence.
"""

import base64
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
from mlx.utils import tree_flatten  # noqa: E402
from mlx_lm import generate as mlx_generate, load  # noqa: E402
from mlx_lm.tuner.trainer import grad_checkpoint  # noqa: E402
from mlx_lm.tuner.utils import linear_to_lora_layers  # noqa: E402

LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
LORA = {"rank": 16, "scale": 10.0, "dropout": 0.0}
PAD_TO = 32

loaded = {"key": None, "model": None, "tokenizer": None}


def reply(id, **fields):
    REPLIES.write(json.dumps({"id": id, **fields}) + "\n")


def get_model(name, adapter=None):
    """The model with its adapter, kept loaded between requests."""
    key = (name, adapter)
    if loaded["key"] != key:
        loaded.update(key=None, model=None, tokenizer=None)
        mx.clear_cache()
        model, tokenizer = load(name)
        if adapter:
            config = json.loads((Path(adapter) / "adapter_config.json").read_text())
            model.freeze()
            linear_to_lora_layers(model, config["num_layers"], config["lora_parameters"])
            model.load_weights(str(Path(adapter) / "adapters.safetensors"), strict=False)
        model.eval()
        mx.eval(model.parameters())
        loaded.update(key=key, model=model, tokenizer=tokenizer)
    return loaded["model"], loaded["tokenizer"]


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
    loaded.update(key=None, model=None, tokenizer=None)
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
    loaded.update(key=None, model=None, tokenizer=None)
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
    if not getattr(type(model.layers[0]), "_checkpointed", False):
        grad_checkpoint(model.layers[0])
        type(model.layers[0])._checkpointed = True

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

    peak_gb = round(mx.get_peak_memory() / 1e9, 2)
    del model, optimizer
    mx.clear_cache()
    reply(request["id"], ok=True, adapter=str(out), valid_loss=best, best_step=best_step, seconds=round(time.time() - started, 1), peak_gb=peak_gb)


def generate(request):
    """Writes a reply to each input. Always takes the likeliest word, so runs repeat exactly."""
    model, tokenizer = get_model(request["model"], request.get("adapter"))
    inputs, texts, started = request["inputs"], [], time.time()
    for text in inputs:
        prompt = encode(tokenizer, request["instructions"], text, request.get("examples", []))
        texts.append(mlx_generate(model, tokenizer, prompt=prompt, max_tokens=request.get("most", 200)))
        if len(texts) % 10 == 0:
            reply(request["id"], event="progress", done=len(texts), total=len(inputs))
    reply(request["id"], ok=True, texts=texts, seconds=round(time.time() - started, 1), peak_gb=round(mx.get_peak_memory() / 1e9, 2))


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


OPS = {"embed": embed, "generate": generate, "predict": predict, "train": train, "tune": tune, "ping": lambda request: reply(request["id"], ok=True)}


def main():
    for line in sys.stdin:
        if not line.strip():
            continue
        request = json.loads(line)
        try:
            OPS[request["op"]](request)
        except Exception as error:
            traceback.print_exc()
            reply(request.get("id"), ok=False, error=f"{type(error).__name__}: {error}")


if __name__ == "__main__":
    main()
