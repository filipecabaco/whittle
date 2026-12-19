# Writing an eval suite for Whittle

An eval suite is a JSON file of cases, each asking a large model something and checking its reply with a program, never with a person or another model. `whittle eval LARGE --suite NAME` asks a large model every case and keeps how it did, so two models can be compared on the same cases.

You write the suite. Whittle's checks decide whether it's good enough, and the person decides whether to add it.

## How to hand one in

1. Write it to a file, `NAME.json`. NAME is lowercase letters, digits and dashes, and isn't one of Whittle's own suites: speed, tools, refs or json.
2. Check it with `whittle eval make --draft NAME.json --json`, or the MCP tool `eval_check`. Each problem says the case, the check and why. Put them right and check again, until `ok` is true.
3. Don't add it yourself. The person runs `whittle eval add NAME.json`, which shows it to them and asks.

<!-- format -->

## What the checks refuse, and why

- **format**: it loads as a suite does. It has `about` and `cases`, each case has an `id` no other has, its `about`, `messages` that end with the user's or a tool's, and `expect` with rules Whittle knows. A suite that doesn't load can't be run.
- **tools**: each call a case expects is to a tool that case offers, declared in the suite's `tools`, with arguments that tool's schema has, and every argument it requires. Otherwise a right reply could fail, or a wrong one pass.
- **leaks**: no `answer` a reply could pass by repeating what the user said: text of 4 characters or more, found as it is in the user's messages. A reply that copies the question would pass, so the case would test nothing. Numbers, shorter text and values a tool's schema lists in an `enum` are fine. A call's arguments and JSON values may come from the question, as a city does from "the weather in Lisbon".
- **secrets**: nothing in it looks like a key or token.
- **solvable**: the reference large model is asked each case once. A case it fails is one nothing here can pass, so it measures nothing, and it's dropped. This needs a large model, so `eval_check` runs it only when asked with `with_models`.
- **trivial**: the smallest other large model is asked too. A case it passes as well tells you little. That's said, not refused.

## `documents` and `{{ref NAME}}`

Whittle's own refs suite has `documents`: long texts Whittle makes itself, from recipes in its code (depots, build-log and inventory), each kept as a ref. Its cases say `{{ref NAME}}` where the ref's description goes, as an agent would get it, `{{id NAME}}` for its id and `{{fact NAME KEY}}` for something in it, and use the `expand` and `no_expand` rules and `loop`, which answers the model's calls to the real `expand` tool.

A suite you write can't use them. A document's text is made by Whittle's code, not carried in the file, so there's no way for another suite to bring its own. The checks refuse `documents`, `loop`, `expand` and `no_expand`. Put what the model must read in the messages, or in a tool's answer before the last message.

## An example

<!-- example -->
