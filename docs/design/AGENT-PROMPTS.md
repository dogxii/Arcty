# Send to Agent and Prompts

Two things agents can't do for themselves: take something from another pane, and start a task
the same way every time across agents and worktrees. Everything else (slash commands, skills,
queued messages, rewind) belongs to the agent; Arcty doesn't duplicate it.

## 1. Send to Agent

**Need.** A test fails or the dev server prints an error in a shell pane; today that's select,
copy, find the agent pane, paste.

**Sources.**
- Terminal selection: right-click › Send Selection to Agent, or ⇧⌘A.
- Files tab: the @ button and "Send to Agent" (exists).
- Changes tab: "Send to agent" / "Send @file" (exists).

**Target** (one rule, used by every source):
1. The focused pane, if an agent runs in it.
2. Else the agent pane in the active tab focused most recently.
3. Else the agent pane in the active space focused most recently.
4. Else nothing: Send Selection is disabled (it would paste back into the same shell). Files and
   Changes fall back to the focused pane, as before.

The menu items name the target: "Send Selection to Claude 2".

**What arrives.** Bracketed paste, never submitted. Focus moves to the agent so you can add your
question; that move is the confirmation, there is no toast. A terminal selection from another pane is fenced and labelled, so the agent knows what
it is looking at:

    From `npm test` in ~/app:
    ```
    …selection…
    ```

A selection inside the agent's own pane (quoting its answer back) is pasted as is.

## 2. Prompts

**Need.** The same task described again and again ("review my changes", "write tests for this",
"fix this error"), often after opening a worktree and picking an agent by hand.

**Where they live.** Markdown files, one prompt each:
- `<repo>/.arcty/prompts/*.md`: the project's, can be committed and shared.
- `~/.config/arcty/prompts/*.md`: yours, in every project.

A project prompt with the same file name hides the personal one.

    ---
    title: Review my changes      # optional, default: file name
    agent: claude                 # optional: always start this agent in a new tab
    worktree: true                # optional: new worktree first
    ---
    Review this diff for bugs and anything that doesn't match the surrounding code.

    {{diff}}

**Variables**, filled when the prompt is used:

| Variable | Value |
|---|---|
| `{{selection}}` | Terminal selection in the focused pane |
| `{{file}}` | File selected in the Files tab (path relative to the repo) |
| `{{diff}}` | `git diff HEAD` of the focused pane's repo, capped at 100 KB |
| `{{branch}}` | Current branch |
| `{{clipboard}}` | Clipboard text |
| `{{input}}` | Asked for in the Omnibar when the prompt is chosen |

**Using one.** Omnibar (⌘L), type `/` to list prompts (like `>` for commands); prompts also
match normal searches. ⌘P opens the Omnibar on `/`.
- Enter sends it to the target agent (same rule as above), not submitted: you see it, then Return.
  No agent open → new tab with the first agent in Settings › Agents.
- ⌘Enter, or a prompt with `agent:` / `worktree: true`, starts a new agent tab with it, submitted.
- A prompt with `{{input}}` turns the Omnibar into a one-line field first ("Describe the task");
  esc goes back to the list.
- `worktree: true` creates the worktree next to the repo on a branch named after the task
  ("Fix the login redirect" → `fix-the-login-redirect`, `-2` if taken), no extra question.

**Starting an agent with a prompt.** The prompt is written to a file and passed as an argument,
so the shell line stays short and quoting is safe: `claude "$(cat '…/prompt.md')"`.

| Agent | Initial prompt |
|---|---|
| claude, codex, cursor-agent | positional |
| gemini, agy | `-i` |
| opencode | `--prompt` |
| others | started, then the prompt is pasted once the agent is running |

**Managing.** Omnibar › "Edit Prompts…" opens the prompt folder (creating it with three starter
prompts: Review my changes, Explain the selection, Fix this error). No in-app editor; prompts
are plain files you edit wherever you edit text.

## Not now

Last command's output as a source (needs prompt marks from the C API), per-turn diffs, project
run/test commands, fan-out to several agents.
