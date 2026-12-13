#!/usr/bin/env python3
"""Merge settings fragments into a Claude Code settings.json, or take this bundle out again.

Two keys are touched, "hooks" and "permissions". Every other setting is left exactly as it was.

hooks: a handler is this bundle's when its command runs a script that the fragment names, straight
out of the hooks directory being installed. Those handlers are replaced by what the fragment says
now, so a changed matcher or option reaches an existing install instead of being skipped or
doubled. Everything else stays: a handler of the user's that shares a group with ours, a hook
whose path only resembles ours, and the optional verify gate unless the fragment is the gate.

permissions: the fragment's deny and ask rules are appended where missing, in the fragment's
order. Rules that were already there stay where they are and stay the user's. What this script
added is recorded in anthropic-practices.manifest.json next to the settings file, keyed by
fragment file name, so a later run can take out a rule the fragment has dropped, and --remove
takes out exactly what was added.

--remove needs no fragment: it takes out every handler that runs a script out of the hooks
directory, the verify gate, and the permission rules in the manifest.

All the fragments of one run are checked first and then merged together: the settings file is
read once, backed up once and written once. It is written through a symlink, keeps its permission
bits, and is not written at all when it is not valid JSON or when nothing would change.

usage: merge-settings.py SETTINGS_JSON BACKUP_DIR FRAGMENT_JSON [FRAGMENT_JSON ...]
                         [--hooks-dir PATH] [--strip-on-failure] [--check]
       merge-settings.py SETTINGS_JSON BACKUP_DIR --remove [--hooks-dir PATH] [--check]
"""
import argparse
import copy
import json
import os
import shutil
import stat
import sys
import tempfile

DEFAULT_HOOKS_DIR = "$HOME/.claude/hooks/anthropic-practices"
GATE = "[anthropic-practices verify gate]"  # how the optional Stop gate's prompt starts
MANIFEST = "anthropic-practices.manifest.json"
RULE_LISTS = ("deny", "ask")  # never "allow": a fragment may restrict, it may not grant


def need(value, kind, what):
    """value, or exit when it is not the kind of JSON value this script can merge into."""
    if not isinstance(value, kind):
        sys.exit(f"  {what} is not in the shape Claude Code documents. Fix it first; nothing was changed.")
    return value


def load(path):
    """The JSON object in path; {} when the file is missing or blank."""
    if not os.path.exists(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            raw = f.read()
        data = json.loads(raw) if raw.strip() else {}
    except ValueError as e:  # not JSON, or not UTF-8
        sys.exit(f"  {path} is not valid JSON ({e}). Fix it first; nothing was changed.")
    return need(data, dict, path)


def handlers(hooks, what):
    """(event, matcher, handler) for every handler in a hooks object, checking its shape on the way."""
    out = []
    for event, groups in need(hooks, dict, what).items():
        for g in need(groups, list, what):
            for h in need(need(g, dict, what).get("hooks", []), list, what):
                out.append((event, g.get("matcher"), need(h, dict, what)))
    return out


def owner(handler, hooks_dir):
    """What marks a handler as the bundle's: the name of the script it runs straight out of
    hooks_dir, or GATE for the verify gate. None for anything else, including a path that merely
    has "anthropic-practices" somewhere in it."""
    command, prompt = handler.get("command"), handler.get("prompt")
    head = f'"{hooks_dir}/'
    if isinstance(command, str) and command.startswith(head):
        name = command[len(head):].split('"')[0]
        return name if name and "/" not in name else None
    if isinstance(prompt, str) and prompt.startswith(GATE):
        return GATE
    return None


def merge_hooks(settings, fragment, hooks_dir):
    """Take the fragment's handlers out of the settings, then put the fragment's groups in where
    the first of them was. With no fragment (None), take out every handler that runs a script out
    of hooks_dir, and the verify gate: uninstall deletes that directory next, and nothing may be
    left pointing into it. Returns the line to print."""
    remove, fragment = fragment is None, fragment or {}
    hooks = settings.get("hooks")
    hooks = {} if hooks is None else hooks
    new = handlers(fragment, "hooks in the fragment")
    names = {owner(h, hooks_dir) for _, _, h in new}
    if None in names:
        sys.exit(f"  A hook in the fragment does not run a script from {hooks_dir} and is not the verify gate,"
                 " so a later run could not find it again to update or remove it. Nothing was changed.")

    def ours(handler):
        name = owner(handler, hooks_dir)
        return name is not None if remove else name in names

    old = [x for x in handlers(hooks, "hooks in settings.json") if ours(x[2])]
    was_empty = not hooks

    # Every event, not only the fragment's: an earlier version may have registered a script elsewhere.
    for event in list(hooks) + [e for e in fragment if e not in hooks]:
        kept, at = [], None
        for g in hooks.get(event, []):
            rest = [h for h in g.get("hooks", []) if not ours(h)]
            if len(rest) == len(g.get("hooks", [])):
                kept.append(g)
                continue
            if at is None:
                at = len(kept)
            if rest:  # someone else's handler shares the group: it stays, under the same matcher
                kept.append(dict(g, hooks=rest))
        groups = fragment.get(event, [])
        if at is None and not groups:
            continue
        at = len(kept) if at is None else at
        kept[at:at] = groups
        if kept:
            hooks[event] = kept
        else:
            del hooks[event]
    if hooks:
        settings["hooks"] = hooks
    elif not was_empty:
        del settings["hooks"]

    if remove:
        return f"  hooks: {len(old)} removed"
    same = sum(1 for x in new if x in old)
    known = {owner(h, hooks_dir) for _, _, h in old}
    replaced = sum(1 for x in new if x not in old and owner(x[2], hooks_dir) in known)
    return f"  hooks: {len(new) - same - replaced} added, {replaced} replaced, {same} left alone"


def merge_rules(settings, manifest, name, wanted):
    """Append the wanted deny and ask rules that are missing, and take out the ones this fragment
    added on an earlier run and no longer wants. A rule that was already there is the user's: it
    is not moved, not recorded, and never removed. A list or a permissions object is removed when
    empty only if the manifest says this bundle created it.
    Returns (added, already there, removed)."""
    perms = settings.get("permissions")
    perms = need({} if perms is None else perms, dict, "permissions in settings.json")
    created = need(manifest.setdefault("created", []), list, MANIFEST)
    earlier = need(manifest.setdefault("rules", {}), dict, MANIFEST).get(name, {})
    record, added, already, removed = {}, 0, 0, 0
    for kind in RULE_LISTS:
        rules = need(perms.get(kind, []), list, f"permissions.{kind} in settings.json")
        mine = earlier.get(kind, [])
        for r in mine:
            if r not in wanted[kind] and r in rules:
                del rules[last(rules, r)]  # the last copy: an earlier one can be the user's (see below)
                removed += 1
        record[kind] = [r for r in mine if r in wanted[kind] and r in rules]
        # At the end and in the fragment's order: a "!" carve-out only works after the rule it narrows.
        # So a carve-out counts as there only when a copy of it follows the fragment's rules before
        # it; a user's copy that comes earlier does nothing, and the bundle adds its own after them.
        for j, r in enumerate(wanted[kind]):
            parents = [last(rules, p) for p in wanted[kind][:j] if not carve_out(p) and p in rules]
            if r in rules and (not carve_out(r) or last(rules, r) > max(parents, default=-1)):
                already += 1
            else:
                rules.append(r)
                if r not in record[kind]:
                    record[kind].append(r)
                added += 1
        key = "permissions." + kind
        if rules and kind not in perms:
            perms[kind] = rules
            created.append(key)
        elif not rules and kind in perms and key in created:
            del perms[kind]
            created.remove(key)
    if perms and settings.get("permissions") is None:
        settings["permissions"] = perms
        created.append("permissions")
    elif not perms and "permissions" in settings and "permissions" in created:
        del settings["permissions"]
        created.remove("permissions")
    manifest["created"] = sorted(set(created))  # a list the user deleted and we made again is flagged once
    manifest["rules"][name] = {k: v for k, v in record.items() if v}
    return added, already, removed


def carve_out(rule):
    """True for a rule such as Read(!.env.example), which narrows a rule before it."""
    return rule.partition("(")[2].startswith("!")


def last(rules, r):
    """Where the last copy of rule r is in the list."""
    return len(rules) - 1 - rules[::-1].index(r)


def read_fragment(path, hooks_dir, strip_on_failure):
    """(file name, hooks, deny and ask rules) of a fragment, ready to merge; exits when the
    fragment asks for anything else. Hook commands are pointed at hooks_dir."""
    name = os.path.basename(path)
    if not os.path.isfile(path):
        sys.exit(f"  {path} not found; nothing was changed.")
    fragment = load(path)
    perms = need(fragment.get("permissions", {}), dict, f"permissions in {name}")
    extra = sorted(set(fragment) - {"hooks", "permissions"})
    extra += sorted("permissions." + k for k in set(perms) - set(RULE_LISTS))
    if extra:
        sys.exit(f"  {name} sets {', '.join(extra)}. A fragment may only add hooks and permission"
                 " deny and ask rules; nothing was changed.")
    rules = {k: need(perms.get(k, []), list, f"permissions.{k} in {name}") for k in RULE_LISTS}
    for k in RULE_LISTS:
        for r in rules[k]:
            need(r, str, f"A permissions.{k} rule in {name}")
    hooks = fragment.get("hooks", {})
    for _, _, h in handlers(hooks, f"hooks in {name}"):
        if isinstance(h.get("command"), str):
            h["command"] = h["command"].replace(DEFAULT_HOOKS_DIR, hooks_dir)
        if strip_on_failure:
            h.pop("onFailure", None)
    return name, hooks, rules


def union(a, b):
    """Everything either manifest records: dicts joined key by key, lists joined without repeats."""
    if a is None or b is None:
        return b if a is None else a
    if isinstance(a, dict):
        return {k: union(a.get(k), b.get(k)) for k in list(a) + [k for k in b if k not in a]}
    return a + [x for x in b if x not in a]


def back_up(path, backup_dir):
    """Copy the settings file as it is now. A copy that is already in the folder is kept: folders
    are named to the second, and a second run inside it must not replace the older original."""
    copy_to = os.path.join(backup_dir, "settings.json")
    if os.path.exists(path) and not os.path.exists(copy_to):
        os.makedirs(backup_dir, exist_ok=True)
        shutil.copy2(path, copy_to)
        print("  backed up  settings.json")


def write_json(path, data):
    """Replace path with data. A symlink is written through, so it stays a symlink; the permission
    bits are kept; and the new file is read back and compared before it replaces the old one."""
    target = os.path.realpath(path)
    if os.path.exists(target):
        mode = stat.S_IMODE(os.stat(target).st_mode)
    else:
        umask = os.umask(0)
        os.umask(umask)
        mode = 0o666 & ~umask
    tmp = None
    try:
        # mkstemp makes the file private (0600): on the way, nothing is readable more widely than the original.
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target), prefix=os.path.basename(target) + ".", suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        with open(tmp, encoding="utf-8") as f:
            if json.load(f) != data:
                raise ValueError("the new file does not read back as what was meant to be written")
        os.chmod(tmp, mode)
        os.replace(tmp, target)
    except (OSError, ValueError) as e:
        sys.exit(f"  Could not write {path} ({e}). It is as it was.")
    finally:
        if tmp and os.path.exists(tmp):
            os.unlink(tmp)


def save_manifest(path, manifest):
    if manifest:
        write_json(path, manifest)
    elif os.path.exists(path):
        os.unlink(path)


def main():
    p = argparse.ArgumentParser(allow_abbrev=False, description=__doc__.split("\n")[0])
    p.add_argument("settings", metavar="SETTINGS_JSON")
    p.add_argument("backup_dir", metavar="BACKUP_DIR")
    p.add_argument("fragments", metavar="FRAGMENT_JSON", nargs="*")
    p.add_argument("--hooks-dir", metavar="PATH", default=DEFAULT_HOOKS_DIR,
                   help="where the hook scripts are installed, when it is not " + DEFAULT_HOOKS_DIR)
    p.add_argument("--strip-on-failure", action="store_true",
                   help='leave "onFailure" out of the hooks, for a Claude Code that does not know the field')
    p.add_argument("--check", action="store_true", help="say what would change and write nothing")
    p.add_argument("--remove", action="store_true",
                   help="take out every hook that runs a script from the hooks directory, the verify gate,"
                        " and every permission rule in the manifest; takes no fragment")
    args = p.parse_args()
    if bool(args.fragments) == args.remove:
        p.error("give at least one fragment to merge, or --remove and no fragment")
    hooks_dir = args.hooks_dir

    # The directory goes inside double quotes in each hook command. With one of these characters in
    # it the command would not run, and a guard that cannot run blocks every tool call it covers.
    if hooks_dir != DEFAULT_HOOKS_DIR and any(c in hooks_dir for c in '"$`'):
        sys.exit(f"  {hooks_dir} has a \", $ or ` in it and cannot be written safely into a hook command."
                 " Use a config folder without those characters; nothing was changed.")
    fragments = [read_fragment(path, hooks_dir, args.strip_on_failure) for path in args.fragments]
    manifest_path = os.path.join(os.path.dirname(args.settings), MANIFEST)
    settings, manifest = load(args.settings), load(manifest_path)
    before = copy.deepcopy((settings, manifest))

    if args.remove:
        print(merge_hooks(settings, None, hooks_dir))
        nothing = {k: [] for k in RULE_LISTS}
        gone = sum(merge_rules(settings, manifest, n, nothing)[2] for n in list(manifest.get("rules", {})))
        print(f"  permissions: {gone} removed")
    else:
        for name, hooks, rules in fragments:
            if hooks:
                print(merge_hooks(settings, hooks, hooks_dir) + f"  ({name})")
            if any(rules.values()) or name in manifest.get("rules", {}):
                counts = merge_rules(settings, manifest, name, rules)
                print("  permissions: %d added, %d already there, %d removed  (%s)" % (*counts, name))
    # Only what is worth remembering is kept: a manifest with nothing in it is no file at all.
    manifest["rules"] = {n: lists for n, lists in manifest.get("rules", {}).items() if lists}
    manifest = {k: v for k, v in manifest.items() if v}

    if args.check:
        return
    changed = settings != before[0]
    if changed:
        back_up(args.settings, args.backup_dir)
    # The manifest is written on both sides of the settings: first with everything the old and the
    # new one record, then as it should end up. A run that stops in between leaves a manifest that
    # claims too much, which the next run puts right, and never a rule in settings.json that
    # nobody remembers adding.
    claims = union(before[1], manifest)
    if claims != before[1]:
        save_manifest(manifest_path, claims)
    if changed:
        write_json(args.settings, settings)
        print("  wrote      settings.json")
    else:
        print("  unchanged  settings.json")
    if manifest != claims:
        save_manifest(manifest_path, manifest)


if __name__ == "__main__":
    main()
