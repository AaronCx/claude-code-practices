#!/usr/bin/env python3
"""Merge (or remove) the anthropic-practices hook groups in a Claude Code settings.json.

Only the "hooks" key is touched. Every other setting is left exactly as it was. The file
is backed up before any write, and nothing is written if it is not valid JSON.

usage: merge-settings.py SETTINGS_JSON FRAGMENT_JSON BACKUP_DIR [--hooks-dir PATH] [--remove]
"""
import json
import os
import shutil
import sys

MARK = "anthropic-practices"
DEFAULT_HOOKS_DIR = "$HOME/.claude/hooks/anthropic-practices"


def handler_key(h):
    return h.get("command") or h.get("prompt") or ""


def group_key(g):
    return (g.get("matcher", ""), tuple(handler_key(h) for h in g.get("hooks", [])))


def is_ours(g):
    return any(MARK in handler_key(h) for h in g.get("hooks", []))


def main():
    args = sys.argv[1:]
    remove = "--remove" in args
    args = [a for a in args if a != "--remove"]
    hooks_dir = None
    if "--hooks-dir" in args:
        i = args.index("--hooks-dir")
        hooks_dir = args[i + 1]
        del args[i:i + 2]
    settings_path, fragment_path, backup_dir = args[:3]

    settings = {}
    if os.path.exists(settings_path):
        with open(settings_path) as f:
            raw = f.read()
        if raw.strip():
            try:
                settings = json.loads(raw)
            except json.JSONDecodeError as e:
                sys.exit(f"  {settings_path} is not valid JSON ({e}). Fix it first; nothing was changed.")
        os.makedirs(backup_dir, exist_ok=True)
        shutil.copy2(settings_path, os.path.join(backup_dir, "settings.json"))
        print(f"  backed up  settings.json")

    hooks = settings.setdefault("hooks", {})

    if remove:
        removed = 0
        for event in list(hooks):
            kept = [g for g in hooks[event] if not is_ours(g)]
            removed += len(hooks[event]) - len(kept)
            if kept:
                hooks[event] = kept
            else:
                del hooks[event]
        if not hooks:
            settings.pop("hooks", None)
        print(f"  removed {removed} hook group(s)")
    else:
        with open(fragment_path) as f:
            text = f.read()
        if hooks_dir and hooks_dir != DEFAULT_HOOKS_DIR:
            text = text.replace(DEFAULT_HOOKS_DIR, hooks_dir)
        fragment = json.loads(text)["hooks"]
        added = skipped = 0
        for event, groups in fragment.items():
            existing = hooks.setdefault(event, [])
            present = {group_key(g) for g in existing}
            for g in groups:
                if group_key(g) in present:
                    skipped += 1
                else:
                    existing.append(g)
                    added += 1
        print(f"  hooks: {added} added, {skipped} already present")

    tmp = settings_path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(settings, f, indent=2)
        f.write("\n")
    os.replace(tmp, settings_path)
    print(f"  wrote      settings.json")


if __name__ == "__main__":
    main()
