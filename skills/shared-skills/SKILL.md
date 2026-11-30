---
name: shared-skills
description: Maintain dotfiles-owned rules and skills shared by Claude Code, Codex, and Antigravity, including multi-way synchronization and safe, verifiable symlinks.
---

# Shared skills

Use when adding, changing, removing, or linking a dotfiles-owned personal skill, or a default rule shared by Claude, Codex, and Antigravity.

- Keep shared skill sources in the repository's `skills/<name>/`. `claude/skills/<name>`, `codex/skills/<name>`, and `antigravity/skills/<name>` are all relative directory symlinks to `../../skills/<name>`. A `SKILL.md` holds a short frontmatter and only the instructions it needs.
- A shared change started from one agent's config is applied to the other two in the same task. Source edits propagate through the shared links; additions, removals, and renames update the links on all three sides and every related reference.
- For default rules, read `claude/CLAUDE.md`, `codex/AGENTS.md`, and `antigravity/AGENTS.md` together and keep the meaning of a changed shared rule aligned across all three. Do not copy product-specific settings such as model routing, tools, permissions, or plugins. Do not repeat default rules inside skill bodies.
- Check the global paths `${CLAUDE_CONFIG_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/claude}`, `${CODEX_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/codex}`, and `${ANTIGRAVITY_CONFIG_DIR:-$HOME/.gemini/config}`. In this repository's default install, Claude's `skills` points to `claude/skills`, each Codex `skills/<name>` to `codex/skills/<name>`, and each Antigravity `skills/<name>` to `antigravity/skills/<name>`. Where a global `skills` is a real directory, link each managed skill individually.
- Keep the existing install paths. `install.sh` (macOS) and `install.linux.sh` (WinOS) link the Claude skills directory and call `codex/install.sh` and `install_antigravity` (`lib/common.sh`). The Codex and Antigravity installers iterate `codex/skills/*` and `antigravity/skills/*`, so adding a shared skill's relative link on all three sides includes it in both OS installs. If a full config sync is not needed, update only the skill links.
- Before linking, confirm the target is absent or already the correct link. Never overwrite an existing regular file, real directory, or unrelated link. Before deleting a link, confirm the repository owns it. Preserve `.system`, `synced`, plugin caches, and user skills.
- After a batch of edits, validate only the changed skills once with `quick_validate.py` when available. Without a validator, check the frontmatter `name` and `description` and every reference by hand, and report the limitation. Confirm that `SKILL.md` resolves to the same source from all three repository paths and the global paths. If the install method changed, verify install and re-run in a temporary home.
