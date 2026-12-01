---
name: codex
description: Delegate work to OpenAI Codex as a background subagent through the `codex-task` CLI — independent read-only investigation, research, or a second-opinion review not anchored on Claude's reasoning (default model sol), and complex, well-specified implementation in an isolated git worktree (astra). Use it the way the Agent tool is used, whenever a task benefits from another model working in parallel or from an independent read; follow up with resume, review the diff, then apply.
---

# Codex as a subagent

`codex-task` runs `codex exec` non-interactively with no approvals and no nested Codex subagents, keeps the Codex thread for follow-ups, and prints only a compact report: run id, activity counts, Codex's final message, and for write runs the diff stat.

## Choosing the worker

| Need | Use |
|---|---|
| Independent read-only question, codebase investigation, second-opinion review | `codex-task run` (sol, default) |
| Hard reasoning, cross-cutting analysis, or complex implementation | `codex-task run -m astra` |
| Cheap mechanical edits, simple lookups | Agent tool with `model: "sonnet"` — never Codex luna |
| Needs this conversation's context | Do it yourself or fork |

Every Codex model request resends a ~20k-token base context, so even a tiny turn reports ~40k input tokens; nearly all of it is prompt-cached (the report shows the cached share per turn). Prefer `resume` for follow-ups that build on what Codex already read, and keep trivial one-liners local, where the startup latency is not worth it.

## Running

Always start with Bash `run_in_background: true`; the completion notification carries the report. Run several in parallel when the tasks are independent.

```sh
codex-task run [-m astra] [-w] [-C DIR] [-e EFFORT] [--schema FILE] <<'EOF'
<self-contained brief>
EOF
```

- Without `-w` the run is sandboxed read-only.
- `-w` creates a detached worktree of the current tracked state (uncommitted tracked changes included, untracked files excluded — the run prints a note when any exist) under `$XDG_STATE_HOME/codex-task/worktrees/<run>`. The origin tree is untouched, so Claude can keep editing in parallel.
- `-w --inplace` edits the working directory directly; use it only when nothing else is editing that tree.
- The write sandbox has no network access; tasks needing installs or downloads must be done outside Codex.
- `--schema FILE` forces the final message to match a JSON Schema (e.g. structured review findings).

## Briefing

Codex sees none of this conversation. Write the brief like an Agent prompt: the goal, relevant paths, what is already ruled out, constraints, and the exact shape of the answer wanted (e.g. "list findings as file:line — defect — evidence"). For a second opinion, hand over the code or diff location, not Claude's conclusion.

## Following up and integrating

- `codex-task resume RUN <<'EOF' ... EOF` continues the same thread (same model, sandbox, and worktree); use it like SendMessage instead of starting over.
- `codex-task log RUN [-v]` shows what Codex actually ran and edited — check it before trusting claims such as "tests pass".
- `codex-task diff RUN` prints the full patch; read it before applying.
- `codex-task apply RUN` applies the patch to the origin working tree (no commit, no staging). If it does not apply cleanly, integrate the diff by hand.
- `codex-task clean RUN` removes the worktree and state once the result is integrated or discarded; `codex-task list` shows runs and their status.

Treat Codex's report as claims to verify, the same as any subagent result: confirm key facts in the code and run the relevant checks yourself after applying.
