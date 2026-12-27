---
name: whittle-memory
description: When and how to use Whittle's shared memory (memory_search, memory_recent, memory_save, memory_forget in whittle mcp and whittle acp). Use when starting on an effort, after a decision, at a stopping point, or when something remembered turns out wrong.
---

# Using Whittle's memory

Every agent on this Mac shares one memory, through `whittle mcp` and the large model in `whittle acp`. It's how the next agent, or you later, knows what was decided and how far things got.

- When you start on an effort, search it first (memory_search, or memory_recent for the latest).
- Save, with memory_save: decisions with their reasons, progress when you stop, and facts others will need.
- Write each so it stands alone, as whoever reads it won't have this conversation.
- Never save secrets: keys, tokens, passwords, or part of one. If work needs one, say which by its name, such as GITHUB_TOKEN, and what it's for.
- Tag each with its effort, such as the project's name.
- When one is wrong or out of date, forget it with memory_forget, or save it again with its id.

## Examples

- decision, `[whittle]`: "Memory lives in SQLite with FTS5 trigrams, not a vector database, so it works with no model set up."
- progress, `[yaah]`: "Settings pane done and tested; next is the keyboard shortcuts, in lib/yaah/keys.ex."
- fact, `[whittle]`: "Tests need port 8093 free; a running `whittle orchestrator teach` holds it."

In `whittle acp`, forgetting asks the person first, and so does saving with auto mode off, and the effort is the one the app gave the session, or else its folder's name, unless you name one. Sub-agents only search.
