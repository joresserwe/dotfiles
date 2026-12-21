# Gotchas

## Shared rules and skills — sync to Codex and Antigravity

- When adding, changing, or removing a rule or skill that applies across Claude, Codex, and Antigravity, update all three in the same task. Do not leave synchronization as a follow-up.
- Keep shared skill sources in `skills/<name>/SKILL.md` in the dotfiles repository. `claude/skills/<name>`, `codex/skills/<name>`, and `antigravity/skills/<name>` must all be relative directory symlinks to `../../skills/<name>`; edit the shared source rather than creating separate copies.
- Mirror shared default-rule changes into `codex/AGENTS.md` and `antigravity/AGENTS.md`, preserving their meaning. Read the counterparts first and resolve conflicting shared instructions together. Keep Claude-specific tools, plugins, permissions, and model settings separate.
- Use the shared `shared-skills` skill for this work. Verify repository and global skill links across all three tools, and report any synchronization that could not be completed. Keep downloaded plugins and `skills/synced/` out of the shared sources.

## Mac ↔ Windows file transfer — OneDrive `이동용` folder

- "맥에서 보낸 거 받아와", "윈도우에서 보낸 거 받아와", "맥으로 보내" and similar refer to the `이동용` folder at the OneDrive root: `/mnt/d/OneDrive/이동용` in WSL, `D:\OneDrive\이동용` in Windows. On macOS, look under `~/Library/CloudStorage/OneDrive*/` or `~/OneDrive*/`.
- Read `01_README.txt` there first and follow it; it is the source of truth for file names, `00_INDEX.csv`, and the send/receive steps. Receive by copying out of the folder and extracting elsewhere, then fill in 받은시각. Never delete anything there without asking.
- If the folder or an expected file is missing on Windows, OneDrive may have stopped picking up cloud changes while its diagnostics still show no errors or pending work. Restart it (`OneDrive.exe /shutdown`, then `OneDrive.exe /background`), wait about 30 seconds, and look again.

## Comments — mechanical procedure, no judgment calls

Run this checklist on EVERY comment line you are about to add (or modify), one comment at a time, before finishing the edit. Rules are checked in order; the FIRST rule that matches decides. Do not weigh trade-offs, do not reason about whether this case is special — if a rule matches, apply it. This applies everywhere comments can appear: source files, configs, scripts, and code blocks inside plan/spec documents (those get copied verbatim later, so they must pass the same checklist when written).

**Rule 1 — change-story language → DELETE, move the sentence to the commit message.**
The comment matches if it contains any wording that only makes sense relative to the edit you are making, including (non-exhaustive, match the spirit mechanically): "added / removed / renamed / replaced / changed / moved / migrated", "now / no longer / anymore / instead of / previously / used to / before / new / old", "safe because / this is fine because / doesn't break", or any mention of why this edit was made, what it replaces, or what problem the edit fixes. The reader sees only the code after the change; the A→B story is commit-message content, always.

**Rule 2 — explaining your own edit → DELETE, move to the commit message.**
The comment matches if its content answers "why did I (Claude) do this edit" or "why is this edit correct/needed" — even without Rule 1's trigger words. Example from a real violation: on a line adding ShareX to an ignore list, writing "capture overlay is fullscreen borderless; WM management breaks the capture UX" — that is the rationale for the edit, not documentation of the code. Commit message.

**Rule 3 — echo → DELETE.**
Cover the comment and read only the code it sits on. If the comment's entire content can be reconstructed from the code itself (the names, values, and structure already say it), delete it. `window_process: ShareX` inside an ignore rule already documents "ShareX is excluded" — a comment saying so, or saying what the tool is for, adds nothing. Neighboring lines having comments does NOT change this rule's outcome; comment density of the file is never an input to any rule here.

**Rule 4 — non-obvious fact about the current code → WRITE / KEEP (write side is gated — see below).**
The comment matches if it states something a reader of the current code cannot recover from the code, and needs: the reason a workaround exists, an upstream bug or issue reference, an observed failure that forces this exact shape ("X hangs when Y, hence the timeout"), a required ordering, a non-obvious unit/format/encoding. These are wanted. Write them when they apply, subject to the write-side gate below; never skip one because of the rules above — Rules 1–3 target sentences ABOUT THE EDIT, Rule 4 targets sentences ABOUT THE CODE. The distinction is mechanical: rewrite the sentence assuming the code was always this way; if it survives unchanged and still informs, it is Rule 4.

**Rule 5 — nothing above matched → DELETE.**
The default is delete. "It might help someone" is not a rule.

**Existing comments (deletion side):** never delete a comment that passes Rule 4, and never replace deleted code with a tombstone comment ("we removed X / no longer do Y" about absent code) — absent code gets no comment at all; the removal story goes in the commit message.

**New comments (write side):** KEEP and WRITE are not symmetric — Rule 4 protects comments that already exist in the file; it is not authority to mint one on code you are adding. For a comment the user did not ask for, only Rule 4's closed list qualifies: an observed failure that forces this exact shape, an upstream bug/issue reference, a required ordering, a non-obvious unit/format/encoding. Never self-written, even though "unrecoverable from the code": what an identifier is or refers to, why this key/shape was chosen over an alternative, background on the tool — commit message. Example from a real violation: on a line adding AccordD64 to an ignore list, writing "its window title is LCSKVM\<session-id\>, whose numeric suffix changes per session, so match the process not the title" — an identifier mapping plus choice rationale, minted unasked; both are commit-message content. Tiebreak, and it dominates Rule 4: the moment you are weighing or arguing whether a new comment earns its place, it doesn't — a one-line config addition gets no new comment.
