#!/usr/bin/env python3
"""PreToolUse hook for Bash, user scope.

Blocks the short list of commands that destroy uncommitted work, rewrite shared
history, or put secrets into the transcript. Everything else passes through to the
normal permission flow (exit 0 = no opinion). Exit 2 = blocked; the reason on stderr
is shown to Claude so it can adjust.

The command is first split the way a shell splits it: newlines, ; & | and brackets
separate commands; text in single quotes, in a comment, or in a heredoc with a quoted
delimiter is inert; $(...) and backticks run even inside double quotes. Each command
is then judged on its own words, so `git -C dir reset --hard` and `FOO=1 /bin/rm -rf ~`
are seen for what they are, and a commit message that only mentions them is not. The
strings given to bash -c, sh -c, zsh -c and eval are read the same way.

Best-effort by design: it reads the command text and runs nothing. A script file, an
interpreter one-liner (python -c, node -e), text piped into a shell, xargs or find -exec,
an alias, or a variable used as the command name can still do what these rules forbid;
Claude Code's permission rules are the other layer. When the guard cannot read
its input, or trips over a bug of its own, it blocks instead of letting the command
through. Set CLAUDE_HOOKS_NO_GUARD=1 before starting Claude Code to turn it off.
"""
import fnmatch
import functools
import json
import os
import re
import sys

OVERRIDE = "If the guard itself is at fault, the user can start Claude Code with CLAUDE_HOOKS_NO_GUARD=1 to switch it off."
HOME = os.environ.get("HOME") or os.path.expanduser("~")  # $HOME first: it is what ~ means to the shell, also in Git Bash
CWD = ""   # the session's working directory, from the hook input
HERE = ""  # where the command being judged will run: CWD, then wherever a plain `cd dir` leads, "" once unknown
# Two rules can only decide once the whole command has been read, so the per-command checks take notes:
SEEN = set()   # the name of every word of every command, for the SQL rule
MOVES = set()  # commands that change the directory or the branch (cd, git checkout, git switch)
UNNAMED = []   # the directory of each force push that names no branch


def deny(why):
    sys.stderr.write(f"Blocked by guard-bash.py: {why}\n")
    sys.exit(2)


# ---- Splitting: shell text in, simple commands out -------------------------------------------

PLAIN = re.compile(r"[^\s\\'\"`$#;&|()<>]+")         # a run of characters with no special meaning
QUOTED_PLAIN = re.compile(r"[^\\\"`$]+")              # the same, between double quotes
ANSI_C = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.S)   # $'...', the one quote where \' does not end it
ANSI_ESCAPE = re.compile(r"\\(x[0-9A-Fa-f]{1,2}|u[0-9A-Fa-f]{1,4}|U[0-9A-Fa-f]{1,8}|[0-7]{1,3}|c.|.)", re.S)
ANSI_SIMPLE = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n", "r": "\r", "t": "\t", "v": "\v",
               "\\": "\\", "'": "'", '"': '"', "?": "?"}
REDIRECT = re.compile(r"<<<|<<-?|<>|<&|<|>>|>&|>\||>|&>>?")


def ansi_c(text):
    """The text of a $'...' as the shell sees it: $'\\x2f' is /, so rm -rf $'\\x2f' is rm -rf /."""
    def one(m):
        e = m.group(1)
        if e[0] in "xuU":
            return chr(min(int(e[1:], 16), 0x10FFFF))
        if e[0] in "01234567":
            return chr(int(e, 8) & 0xFF)
        if e[0] == "c":
            return chr(ord(e[1]) & 0x1F)
        return ANSI_SIMPLE.get(e, "\\" + e)  # an unknown escape keeps its backslash
    return ANSI_ESCAPE.sub(one, text)


class Command:
    """One simple command: its words with the quoting removed, the files it reads with <,
    and any heredoc or here-string text on its standard input."""

    def __init__(self):
        self.words, self.reads, self.stdin = [], [], []


def substitution(raw):
    """What a $(...) or `...` leaves behind in its word: $PWD for $(pwd), else its own text."""
    return "$PWD" if re.fullmatch(r"pwd(?:\s+-[LP]+)*", raw.strip("$()` \t\n")) else raw


class Splitter:
    def __init__(self, text):
        self.s = text
        self.found = []     # every Command, at any depth of $(...) and backticks
        self.heredocs = []  # heredocs opened on the current line: (end marker, quoted, strip tabs, Command)

    def commands(self, i, closer=None):
        """Read commands from position i up to `closer` (a ")" or a backtick that ends a
        substitution), or to the end of the text. Returns the position just after it."""
        s, n = self.s, len(self.s)
        cmd, word, quoted, redirect, depth = Command(), None, False, None, 0
        glob_flag = -1  # where zsh reads a glob flag, as in *(#qN) or (#i)readme, and not a comment

        def end_word():
            nonlocal word, quoted, redirect
            if word is None:
                return
            if redirect is None:
                cmd.words.append(word)
            elif redirect == "<":
                cmd.reads.append(word)
            elif redirect == "<<<":
                cmd.stdin.append(word)
            elif redirect.startswith("<<"):
                self.heredocs.append((word, quoted, redirect == "<<-", cmd))
            word, quoted, redirect = None, False, None

        def end_command():
            nonlocal cmd, redirect
            end_word()
            redirect = None
            self.found.append(cmd)
            cmd = Command()

        while i < n:
            m = PLAIN.match(s, i)
            if m:
                word, i = (word or "") + m.group(), m.end()
                continue
            c, nxt = s[i], s[i + 1:i + 2]
            if c == "\\":
                if nxt != "\n":  # a backslash-newline joins two lines and leaves nothing behind
                    word, quoted = (word or "") + nxt, True
                i += 2
            elif c in " \t\r":
                end_word()
                i += 1
            elif c == "\n":
                end_command()
                i = self.heredoc_bodies(i + 1)
            elif c == "#" and word is None and i != glob_flag:  # a comment, but only where a word would start
                i = s.find("\n", i)
                if i < 0:
                    i = n
            elif c == "'":
                j = s.find("'", i + 1)
                if j < 0:  # never closed: read on as if it were an ordinary character
                    word, i = (word or "") + c, i + 1
                else:
                    word, quoted, i = (word or "") + s[i + 1:j], True, j + 1
            elif c == '"':
                text, i = self.quoted(i + 1)
                word, quoted = (word or "") + text, True
            elif c == "$" and nxt == "'":
                m = ANSI_C.match(s, i)
                if m:
                    word, quoted, i = (word or "") + ansi_c(m.group(1)), True, m.end()
                else:  # never closed: the $ is an ordinary character, and the quote is read next
                    word, i = (word or "") + c, i + 1
            elif c == "$" and nxt == "(":
                j = self.commands(i + 2, ")")
                word, i = (word or "") + substitution(s[i:j]), j
            elif c == "`":
                if closer == "`":
                    end_command()
                    return i + 1
                j = self.commands(i + 1, "`")
                word, i = (word or "") + substitution(s[i:j]), j
            elif c in "<>" or (c == "&" and nxt == ">"):
                if word is not None and word.isdigit() and not quoted:
                    word = None  # a file descriptor number, as in 2>file
                end_word()
                op = REDIRECT.match(s, i).group()
                i += len(op)
                if not (op in ("<", ">") and s[i:i + 1] == "("):  # <(...) is a command list, not a file
                    redirect = op
            elif c in ";&|()":
                if c == ")" and closer == ")" and depth == 0:
                    end_command()
                    return i + 1
                depth += (c == "(") - (c == ")" and depth > 0)
                if c == "(" and (word is not None or cmd.words or redirect):  # not where a command starts
                    glob_flag = i + 1
                end_command()
                i += 1
            else:  # a $ or a # in the middle of a word
                word, i = (word or "") + c, i + 1
        end_command()
        return n

    def quoted(self, i, closing='"'):
        """Read double-quoted text from just after its opening quote. The text is inert, except
        that $(...) and backticks in it still run. With closing=None the rest of the text is read
        that way, which is what the body of an unquoted heredoc is.
        Returns (text, position after the closing quote)."""
        s, n, out = self.s, len(self.s), []
        while i < n:
            m = QUOTED_PLAIN.match(s, i)
            if m:
                out.append(m.group())
                i = m.end()
                continue
            c, nxt = s[i], s[i + 1:i + 2]
            if c == '"' and closing:
                return "".join(out), i + 1
            if c == "\\":
                if nxt != "\n":
                    out.append(nxt if nxt in '\\"$`' else c + nxt)
                i += 2
            elif c == "$" and nxt == "(":
                j = self.commands(i + 2, ")")
                out.append(substitution(s[i:j]))
                i = j
            elif c == "`":
                j = self.commands(i + 1, "`")
                out.append(substitution(s[i:j]))
                i = j
            else:
                out.append(c)
                i += 1
        return "".join(out), n

    def heredoc_bodies(self, i):
        """Called at the start of a line: step over the bodies of the heredocs opened on the line
        before. A body is text for its command, not commands. With an unquoted end marker the
        shell still runs the $(...) and backticks in it, so those are read; with a quoted marker
        nothing in it runs. Returns the position after the last body."""
        for marker, quoted, tabs, cmd in self.heredocs:
            # The marker stands alone on its line; bash also takes it with the ) that closes a $(...).
            end = re.compile(("^\t*" if tabs else "^") + re.escape(marker) + r"(?=\)|$)", re.M).search(self.s, i)
            if not end:
                continue  # the end marker never comes: not a heredoc after all, so the lines are read as commands
            body = self.s[i:end.start()]
            cmd.stdin.append(body)
            if not quoted:
                inner = Splitter(body)
                inner.quoted(0, closing=None)
                self.found += inner.found
            i = end.end() + (self.s[end.end():end.end() + 1] == "\n")
        self.heredocs = []
        return i


# ---- Rules: one simple command at a time -----------------------------------------------------

ASSIGNMENT = re.compile(r"[A-Za-z_]\w*(?:\[[^\]]*\])?\+?=")
VARIABLE = re.compile(r"\$\w+|\$\{[^}]*\}")
KEYWORDS = {"if", "then", "elif", "else", "while", "until", "do", "{", "}", "!"}
# Commands that run the command that follows them, with the letters of their options that take a value.
WRAPPERS = {"sudo": "ugpChDRTUrt", "doas": "uC", "env": "uCSP", "command": "", "builtin": "", "exec": "a",
            "nohup": "", "time": "", "nice": "n", "timeout": "sk", "stdbuf": "ioe", "caffeinate": "tw",
            "noglob": "", "nocorrect": "", "-": ""}  # the last three are zsh's precommand modifiers
LONG_VALUE_OPTIONS = {"--user", "--group", "--host", "--prompt", "--chdir", "--chroot", "--signal", "--kill-after", "--unset"}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "csh", "tcsh", "su"}  # each runs the string after -c
READERS = {"cat", "less", "more", "head", "tail", "bat"}
DB_CLIENTS = {"psql", "mysql", "mariadb", "sqlite3", "sqlcmd", "mongosh", "clickhouse-client", "duckdb"}
DROP = re.compile(r"\bdrop\s+(?:table|database|schema)\b", re.IGNORECASE)
PROTECTED = ("main", "master")
GIT_VALUE_OPTIONS = ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--attr-source", "--super-prefix")
PUSH_VALUE_OPTIONS = ("-o", "--push-option", "--repo", "--receive-pack", "--exec")
TOP_OF_TREE = {":/", ":(top)"}  # git's own spellings of "from the top of the working tree"
HOME_PREFIX = re.compile(r"^(?:~|\$HOME\b|\$\{HOME(?:[:?+=-][^}]*)?\})(?=/|$)")
PWD_PREFIX = re.compile(r"^(?:~\+|\$PWD\b|\$\{PWD(?:[:?+=-][^}]*)?\})(?=/|$)")  # ~+ is $PWD to bash and zsh
ENV_TEMPLATE = re.compile(r"\.env\.(?:example|sample|template)\b.*|\.env\..*\.(?:example|sample|template)")

DISCARD = "this discards every uncommitted change in the working tree. Restore specific files, or ask the user."
FORCE_PUSH = "force-pushing to main/master, or deleting it on the remote, rewrites shared history. If it is really needed, ask the user to run it."
UNNAMED_PUSH = ("this force push does not spell out its branch, and the branch it would push is main/master or could "
                "not be worked out. Name the remote and the branch (git push --force-with-lease origin <branch>); a "
                "force push to main/master is for the user to run.")


def unwrap(words):
    """Drop what can stand in front of a command: VAR=value words, shell keywords, and wrappers
    such as sudo, env or command together with their options."""
    i, n = 0, len(words)
    while i < n:
        name = command_name(words[i])
        if ASSIGNMENT.match(words[i]) or words[i] in KEYWORDS or VARIABLE.fullmatch(words[i]):
            i += 1  # a bare $SUDO or ${DRY_RUN:+echo} may well be empty, and then the next word runs
        elif words[i] == "function":
            i += 2  # function name { ... }
        elif name in WRAPPERS:
            i += 1
            while i < n and (words[i].startswith("-") or (name == "env" and "=" in words[i])):
                i += 2 if takes_value(words[i], WRAPPERS[name]) else 1
            if name == "timeout":
                i += 1  # its duration
        else:
            break
    return words[i:]


def command_name(word):
    """The name a command word runs: /bin/rm is rm, and so is zsh's =rm (the path of rm)."""
    return os.path.basename(word[1:] if word.startswith("=") and len(word) > 1 else word)


def takes_value(option, letters):
    """True if a wrapper's option has its value in the next word: -u root, -iu root, --user root.
    Not -uroot or --user=root, which carry it, and not -n, which has none."""
    if option in LONG_VALUE_OPTIONS:
        return True
    first = re.match("-[^-" + letters + "]*[" + letters + "]", option) if letters else None
    return bool(first) and first.end() == len(option)


def has(flags, letter):
    """True if a short option group such as -f or -fd contains `letter`."""
    return any(re.fullmatch("-[A-Za-z0-9]*" + letter + "[A-Za-z0-9]*", f) for f in flags)  # -4f is -4 -f


def expand(path):
    """Put the directory in place of a leading ~, $HOME or $PWD ($PWD is "." wherever that is)."""
    return PWD_PREFIX.sub(".", HOME_PREFIX.sub(lambda m: HOME, path))


def follow_cd(args):
    """Keep HERE in step with a `cd dir`, so that a relative path after it is read from the right
    place: after `cd ..`, the name of the directory just left is that directory. Anything less
    plain (cd -, cd "$DIR", popd) leaves HERE unknown."""
    global HERE
    while args and re.fullmatch(r"-[LPe@]+", args[0]):  # cd -P .. goes to the same place as cd ..
        args = args[1:]
    args = args[1:] if args[:1] == ["--"] else args
    target = expand(args[0]) if len(args) == 1 else ""
    known = target and target != "-" and not re.search(r"[$*?`]", target) and (HERE or os.path.isabs(target))
    HERE = os.path.join(HERE, target) if known else ""


def inside(parent, child):
    try:
        return os.path.commonpath([parent, child]) == parent
    except ValueError:  # different drives on Windows
        return False


def is_broad(target):
    """True when a recursive rm of `target` would take out /, the home directory, the working
    directory, or a directory above one of them."""
    path = expand(target)
    while os.path.basename(path.rstrip("/")) in ("*", ".*", "**"):  # dir/* is everything in dir
        path = os.path.dirname(path.rstrip("/")) or "."
    if not path or re.search(r"[$*?`]", path):
        return False  # an unknown variable or a narrower glob: no way to tell from here
    if not path.strip("/"):
        return True
    if not os.path.isabs(path):
        if all(part in (".", "..") for part in os.path.normpath(path).split(os.sep)):
            return True  # the directory the command runs in, or one above it, wherever that is
        if not HERE:
            return False
        path = os.path.join(HERE, path)
    # Lower case because the usual macOS and Windows volumes ignore it: /users/AC is the same directory.
    path = os.path.realpath(path).lower()
    return any(inside(path, os.path.realpath(d).lower()) for d in (HOME, CWD) if d)


def is_secret_file(arg):
    """True for a .env file (but not a template such as .env.example), for a glob or brace list
    that can reach one, and for this repo's own pushover.env."""
    path = arg.replace("\\", "/").lower()
    name = path.rpartition("/")[2]
    # Joined to HERE, so that the bare name after a cd into its folder counts too, and tidied, so that
    # a//b and a/./b count. A glob or brace list in that folder counts when it can reach the file.
    folder, _, base = os.path.normpath(os.path.join(HERE, arg)).replace("\\", "/").lower().rpartition("/")
    if (folder.endswith("claude-code-practices") and folder[-22:-21] in ("", "/")
            and (fnmatch.fnmatchcase("pushover.env", base) or "{" in base)):
        return True
    stem = re.split(r"[*?\[{]", name)[0]  # the fixed text before any glob: .env* and .env.p* reach a .env file
    if stem != name and stem.startswith(".") and ".env".startswith(stem):
        return True  # .e* and .* could reach one too
    return (stem == ".env" or stem.startswith(".env.")) and not ENV_TEMPLATE.fullmatch(stem)


@functools.lru_cache(maxsize=None)
def current_branch(directory):
    """The branch checked out in `directory`, or None when git cannot say."""
    if not directory:
        return None
    import subprocess  # here, not at the top: only this rare path needs it, and every Bash call pays for imports
    try:
        git = subprocess.run(["git", "-C", directory, "symbolic-ref", "--short", "-q", "HEAD"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5)
    except Exception:
        return None
    if git.returncode != 0:
        return None
    return git.stdout.decode("utf-8", "replace").strip() or None


def protected(ref):
    """True if a refspec such as main, +HEAD:main, :refs/heads/main or refs/heads/* writes to main
    or master on the remote. Case is ignored, as it was before; on a Mac, MAIN finds the local main."""
    branch = re.sub(r"^(?:refs/)?heads/", "", ref.lstrip("+").rpartition(":")[2].lower())
    return branch in PROTECTED or branch == "*"


def check_push(rest, directory):
    flags, names, skip = [], [], False
    for arg in rest:
        if skip:
            skip = False
        elif arg in PUSH_VALUE_OPTIONS:
            skip = True
        elif arg.startswith("-"):
            flags.append(arg)
        else:
            names.append(arg)
    refs = names[1:]  # names[0] is the remote
    force = (has(flags, "f") or "--mirror" in flags
             or any(f.split("=")[0] in ("--force", "--force-with-lease") for f in flags))
    delete = has(flags, "d") or "--delete" in flags
    leased = [f.split("=", 1)[1].split(":")[0] for f in flags if f.startswith("--force-with-lease=")]
    if any(protected(ref) for ref in leased):
        deny(FORCE_PUSH)
    if any(protected(ref) and (force or delete or ref[:1] in ("+", ":")) for ref in refs):
        deny(FORCE_PUSH)
    if force and {"--all", "--mirror", "--branches"}.intersection(flags):
        deny(FORCE_PUSH)
    # No branch named, or only HEAD: git pushes the branch that is checked out. Which one that is
    # gets looked up at the end, in the directory given with -C, else the session's. A name that is
    # not there to read ($BRANCH, $(git branch --show-current)) could be any branch: nowhere to look.
    head = [ref for ref in refs if ref.lstrip("+") in ("HEAD", "@")]
    hidden = [ref for ref in refs if "$" in ref or "`" in ref]
    if force or any(ref.startswith("+") for ref in head + hidden):
        if hidden:
            UNNAMED.append("")
        elif head or not refs:
            UNNAMED.append(directory)


def check_git(args):
    directory, elsewhere, i = CWD, False, 0
    while i < len(args) and args[i].startswith("-"):  # git's own options come before the subcommand
        if args[i] == "-C" and i + 1 < len(args):
            directory = os.path.join(directory, expand(args[i + 1]))
        elsewhere |= args[i].split("=")[0] in ("--git-dir", "--work-tree")
        i += 2 if args[i] in GIT_VALUE_OPTIONS else 1
    if i >= len(args):
        return
    if elsewhere:
        directory = ""  # another repository, whose branch is not looked up: an unnamed force push blocks
    sub, rest = args[i], args[i + 1:]
    flags = [a for a in rest if a.startswith("-")]
    if sub == "reset" and "--hard" in flags:
        deny("git reset --hard discards uncommitted work. Use /rewind, git stash, or ask the user.")
    if sub == "clean" and (has(flags, "f") or "--force" in flags) and not (has(flags, "n") or "--dry-run" in flags):
        deny("git clean -f deletes untracked files. Preview with git clean -n and ask the user.")
    if sub in ("checkout", "switch") or (sub == "branch" and (has(flags, "[mM]") or "--move" in flags)):
        MOVES.add(sub)
    if sub in ("checkout", "switch") and (has(flags, "f") or "--force" in flags or "--discard-changes" in flags):
        deny(DISCARD)
    # A pathspec that takes in the whole directory (., ./, *, "$PWD", ..) is judged like an rm target.
    if sub in ("checkout", "restore") and any(p in TOP_OF_TREE or is_broad(p) for p in rest if not p.startswith("-")):
        index_only = (sub == "restore" and (has(flags, "S") or "--staged" in flags)
                      and not (has(flags, "W") or "--worktree" in flags))
        if not index_only:
            deny(DISCARD)
    if sub == "stash" and rest[:1] in (["drop"], ["clear"]):
        deny("dropping stashes loses work. Ask the user.")
    if sub == "push":
        check_push(rest, directory)


def check_command(cmd, depth):
    words = unwrap(cmd.words)
    if not words:
        return
    # Lower case because macOS finds /bin/rm under the name RM too.
    name, args = command_name(words[0]).lower(), words[1:]
    # For the SQL rule: the command, and every bare word, which is how a client shows up behind
    # docker or kubectl exec. A path that merely ends in a client's name (docs/mysql) is neither.
    SEEN.add(name)
    SEEN.update(word.lower() for word in cmd.words)
    # GIT_DIR or GIT_WORK_TREE (as a prefix, or exported) send git to another repository, as --git-dir does.
    if any(re.match(r"GIT_(?:DIR|WORK_TREE)=", word) for word in cmd.words):
        MOVES.add("GIT_DIR")
    if name == "rm":
        end = args.index("--") if "--" in args else len(args)
        flags = [a for a in args[:end] if a.startswith("-") and len(a) > 1]
        targets = [a for a in args[:end] if a not in flags] + args[end + 1:]
        if has(flags, "[rR]") or "--recursive" in flags:
            for target in targets:
                if is_broad(target):
                    deny(f"recursive rm of {target}: that is /, the home directory, the working directory, or a "
                         "directory above one of them. Target the specific path you mean.")
    elif name == "git":
        check_git(args)
    elif name in READERS:
        for path in [a for a in args if not a.startswith("-")] + cmd.reads:
            if is_secret_file(path):
                deny(f"printing {path} puts secrets into the transcript. Read .env.example for the variable "
                     "names, or ask the user which value matters.")
    elif name in SHELLS:
        if any(has([arg], "c") for arg in args):  # -c, -lc, -ec
            # The script is the first word that is not an option. Which one that is depends on
            # the options before it (-o pipefail -c '...'), so every candidate is read.
            for arg in args:
                if not arg.startswith("-"):
                    check(arg, depth + 1)
        for script in cmd.stdin:  # bash <<'EOF' ... EOF and bash <<< "..."
            check(script, depth + 1)
    elif name == "eval":
        check(" ".join(args), depth + 1)
    elif name == "trap":  # trap 'string' EXIT runs the string later, as eval would now
        args = args[1:] if args[:1] == ["--"] else args
        if args and not args[0].startswith("-"):
            check(args[0], depth + 1)
    elif name in ("cd", "pushd", "popd"):
        MOVES.add(name)
        follow_cd(args if name != "popd" else [])


def check(text, depth=0):
    if depth > 3:
        deny("this command is wrapped in too many layers of bash -c or eval to check. Run the inner command directly.")
    splitter = Splitter(text)
    splitter.commands(0)
    for cmd in splitter.found:
        check_command(cmd, depth)


def main():
    global CWD, HERE
    if os.environ.get("CLAUDE_HOOKS_NO_GUARD"):
        sys.exit(0)
    try:
        # Bytes, not sys.stdin: the input is UTF-8 whatever the console's code page says.
        data = json.loads(sys.stdin.buffer.read().decode("utf-8-sig", "replace"))
        command = (data.get("tool_input") or {}).get("command") or ""
        cwd = data.get("cwd")
        if not isinstance(command, str):
            raise TypeError("command is not a string")
    except Exception:
        deny("the hook input could not be read, so the command was not checked. " + OVERRIDE)
    if not command.strip():
        sys.exit(0)
    CWD = HERE = cwd if isinstance(cwd, str) else ""
    try:
        check(command)
        # SQL can reach a client as an argument, on a pipe, or in a heredoc, so this one rule reads
        # the whole text, but only when a database client is somewhere in the command.
        if SEEN & DB_CLIENTS and DROP.search(command):
            deny("dropping tables or databases. Ask the user to do this themselves.")
        # A force push with no branch named pushes whatever is checked out when it runs. git can say
        # what that is now (one call per directory), unless the command changes directory or branch
        # first; the hook's cwd is the session's, not the one after `cd x &&`. Not knowing blocks.
        for directory in UNNAMED:
            branch = None if MOVES else current_branch(directory)
            if branch is None or branch.lower() in PROTECTED:
                deny(UNNAMED_PUSH)
    except Exception as error:  # a bug in the guard must not turn into "allowed"
        deny(f"the guard failed while checking this command ({type(error).__name__}), so it was not let through. " + OVERRIDE)
    sys.exit(0)


main()
