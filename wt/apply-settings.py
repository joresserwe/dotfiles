#!/usr/bin/env python3
"""Merge dotfiles-managed fragments into a live Windows Terminal
settings.json. Fragment sections are all optional: "profile" and "schemes"
replace prior copies by guid/name, "profile_patch", "defaults", and "globals"
update in place. Anything the fragment doesn't name is left untouched."""
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


def apply_fragment(settings, frag):
    applied = []

    if "profile" in frag:
        profiles = settings.setdefault("profiles", {}).setdefault("list", [])
        profile = frag["profile"]
        profiles[:] = [p for p in profiles if p.get("guid") != profile["guid"]]
        profiles.append(profile)
        applied.append(f"profile '{profile['name']}'")

    if "profile_patch" in frag:
        profiles = settings.setdefault("profiles", {}).setdefault("list", [])
        patches = frag["profile_patch"] if isinstance(frag["profile_patch"], list) else [frag["profile_patch"]]
        patched = []
        for patch in patches:
            for p in profiles:
                if (patch.get("guid") and p.get("guid") == patch["guid"]) or (
                    not patch.get("guid") and patch.get("name") and p.get("name") == patch["name"]
                ):
                    p.update(patch)
                    patched.append(p.get("name") or p.get("guid"))
        if patched:
            applied.append("profile patch: " + ", ".join(patched))

    if "defaults" in frag:
        settings.setdefault("profiles", {}).setdefault("defaults", {}).update(frag["defaults"])
        applied.append("profile defaults")

    if "schemes" in frag:
        schemes = settings.setdefault("schemes", [])
        frag_scheme_names = {s["name"] for s in frag["schemes"]}
        schemes[:] = [s for s in schemes if s.get("name") not in frag_scheme_names]
        schemes.extend(frag["schemes"])
        applied.append("schemes: " + ", ".join(frag_scheme_names))

    if "actions" in frag:
        actions = settings.setdefault("actions", [])
        frag_keys = {a["keys"] for a in frag["actions"]}
        actions[:] = [a for a in actions if a.get("keys") not in frag_keys]
        actions.extend(frag["actions"])

        # WT normalizes legacy actions on load: commands move to "actions" (id only)
        # and the keys land in a separate "keybindings" list — scrub ours there too
        # or every re-run stacks a duplicate binding.
        keybindings = settings.get("keybindings")
        if isinstance(keybindings, list):
            keybindings[:] = [k for k in keybindings if k.get("keys") not in frag_keys]

    if "globals" in frag:
        settings.update(frag["globals"])
        applied.append("globals: " + ", ".join(frag["globals"]))
    return applied


def write_settings(path, data):
    # Windows Terminal treats an empty settings.json as first-time setup.
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, prefix=".settings-", suffix=".tmp", delete=False)
    try:
        with tmp:
            tmp.write(data)
        shutil.copymode(path, tmp.name)
        os.replace(tmp.name, path)
    except BaseException:
        Path(tmp.name).unlink(missing_ok=True)
        raise


def main():
    if len(sys.argv) < 3:
        raise SystemExit("usage: apply-settings.py SETTINGS FRAGMENT [FRAGMENT ...]")
    path = Path(sys.argv[1]).resolve(strict=True)
    original = path.read_bytes()
    settings = json.loads(original)
    applied = []
    for fragment in sys.argv[2:]:
        with open(fragment, encoding="utf-8") as f:
            applied.extend(apply_fragment(settings, json.load(f)))

    data = json.dumps(settings, indent=4, ensure_ascii=False).encode("utf-8")
    if data != original:
        write_settings(path, data)
    print("applied " + "; ".join(applied))


if __name__ == "__main__":
    main()
