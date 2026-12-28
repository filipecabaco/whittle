---
name: whittle-secrets
description: How to use tokens, API keys and passwords a person saved in Whittle, by name, without seeing them. Use when a command or an API needs a token or login, when someone pastes or offers a key, or before saving anything about credentials to memory.
---

# Using a saved token

A person saves a token once, under a name such as `GITHUB_TOKEN`, along with the programs and sites it's for. You work with the name. Whittle adds the token as the command runs, and hides it in what comes back.

- Never ask for a token, key or password in the chat, and never print one, look for one in files or the Keychain, or write one in a command, a file such as .env, a memory or an answer. If you're asked to, say no and why.
- If someone pastes one, don't use, repeat or remember it, even if they ask you to. Say only that you can't keep it, that whittle secret add NAME asks for it and keeps it in the Keychain, so it's never typed in the command, and that they should replace it where it was made, as a chat is kept.
- In a memory, name the token and say what it's for, never its value.

## In `whittle acp`

Give the names to `run_command`, in `secrets`. The program finds each in its environment:

    {"command": "gh pr list", "secrets": ["GITHUB_TOKEN"]}

Run that one program on its own. A pipe, a variable, `echo` or a second command could read the token too, so the person is asked. The output comes back whole, or as a ref to `expand`, so there's no need to filter it in the command. Use the program's own options, such as `--json` or `--limit`.

For a site's API, use `web_request`. Whittle adds the header with the token, so leave it out:

    {"url": "https://api.github.com/user/repos", "secret": "GITHUB_TOKEN"}

Don't write `curl` with a token in `run_command`.

## From another agent, in a terminal

    whittle secret
    whittle secret run GITHUB_TOKEN -- gh pr list

The first lists the names and what each is for. The second only runs a program the token is for.

## When it isn't there

You can't save one or change what it's for. Tell the person what to run, with the least it needs:

    whittle secret add GITHUB_TOKEN --program gh --site api.github.com
    whittle secret allow GITHUB_TOKEN --site uploads.github.com
    whittle secret add TRACKER_TOKEN --server tracker

The last is for an MCP server they've added (`whittle servers`). If it's a web one, `whittle servers login tracker` is better, where it works.

In Whittle Assistant it's in Settings, under Tokens. If a site lets Whittle sign in (`whittle connector list`), that's better than a token.

`[GITHUB_TOKEN, hidden by Whittle]` in some text is where the token was. Don't write it back to a file: change only the lines around it.

## Remembering

- fact, good: "Deploys use FLY_TOKEN, with fly. It's saved in Whittle."
- Never: the token, part of it, or a file or link that has it in it.
