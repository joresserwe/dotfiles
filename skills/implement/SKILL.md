---
name: implement
description: Apply an explicitly requested code, configuration, script, or test change with scoped inspection and targeted validation.
---

# Implement

Use when the user explicitly asks to implement, modify, or create something.

- Pin down the request and its scope first. Use `rg` and focused reads of the files involved to confirm current behavior and the rules that apply.
- Make the smallest coherent change and preserve unrelated existing changes. Do not add unrequested refactors or external writes.
- Do not re-validate after every file or patch. After a meaningful batch of edits, or at the end, run the needed tests, lints, and commands once at the narrowest scope; fix the collected failures, then re-validate only what failed or was affected. Narrow intermediate checks are fine when the user asks for them or when one is needed to diagnose an error blocking the next step. Keep every check required before completion.
- In the final report, list only the changed files, the behavior that changed, the validation run, and remaining limitations.
