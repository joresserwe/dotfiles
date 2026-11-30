---
name: review
description: Perform a requested read-only review, prioritizing actionable defects with precise file and line evidence.
---

# Review

Use when the user asks for a read-only review.

- Inspect only the requested scope and the context of the change. Do not edit files or apply patches.
- Find defects with correctness, regression, security, or operational impact, ordered by priority. Give each finding its file and line, its impact, and a reproduction or fix direction.
- Separate speculation from fact. If nothing is wrong, state briefly what was checked and what remains uncertain.
