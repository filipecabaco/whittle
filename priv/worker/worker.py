"""Whittle's model worker: trains and runs small classifiers with MLX.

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


OPS = {"embed": embed, "generate": generate, "predict": predict, "train": train, "ping": lambda request: reply(request["id"], ok=True)}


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
