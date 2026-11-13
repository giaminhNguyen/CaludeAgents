<!-- AGENT_FRAMEWORK_SEARCHER_START -->
## File lookup goes through `searcher`

In the main thread, every file search, content search, file read and CodeGraph query goes to the `searcher` subagent (Haiku 5.5), even as a small step of a coding task. This overrides any CodeGraph note or similar hook hint: `searcher` runs CodeGraph itself. Tasks that need no file lookup do not call it.

- Call `Agent` with `subagent_type: "searcher"`. State the question, the scope and the output you need; it cannot see this conversation. Independent questions go to parallel calls.
- Work from its report and do not search or read the same thing again. If the report is not enough, ask `searcher` a narrower question.
- To edit an existing file: `Read` with `limit: 1` (the runtime requires a Read before Edit), and ask `searcher` for the verbatim lines to use as `old_string`.
- `searcher` also runs read and search shell commands (`git log`, `rg`, `find`, `Get-ChildItem`...) and can never modify or create files, so send it read-only command work too.
- Read images yourself; `searcher` cannot judge a screenshot for you. Build, test and commit commands stay in the main thread.
- If `searcher` fails (for example the model is unavailable), report the exact error to the user. Never present the lookup as done or swap in another model.
- `~/.claude/hooks/searcher-routing.mjs` enforces this in `PreToolUse`. A denial from it is expected: follow its message.
<!-- AGENT_FRAMEWORK_SEARCHER_END -->
