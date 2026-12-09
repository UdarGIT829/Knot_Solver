#!/usr/bin/env python3
"""Knot Solver release tool: pick files, commit, push and deploy from one screen.

Everything runs with *your* git identity (git config user.name / user.email);
nothing is added to the commit message.

    tools/release.py            # the interactive screen
    tools/release.py --check    # print what it would work with, then exit (no changes)

Keys (shown on screen too):
    up/down or j/k   move              space   tick / untick the file
    a / n            tick all / none   m       write the commit message
    1-5              turn a step on/off
    enter            run the ticked steps     q   quit
"""
import curses
import os
import subprocess
import sys
import textwrap

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True,
                      cwd=os.path.dirname(os.path.abspath(__file__))).stdout.strip()

STEPS = [
    # key, label, default on, command (None = handled in code), asks first
    ("1", "Rebuild C++ solver (desktop)", False, "tools/native/build_solver.sh", False),
    ("2", "Rebuild C++ solver (web, needs ~/emsdk)", False,
     'source "$HOME/emsdk/emsdk_env.sh" >/dev/null 2>&1 && tools/native/build_solver.sh web', False),
    ("3", "Commit the ticked files", True, None, False),
    ("4", "Push main to origin", True, "git push -u origin main", True),
    ("5", "Deploy web build to GitHub Pages", False, "tools/web/deploy_pages.sh", True),
]


def git(*args):
    r = subprocess.run(["git", *args], capture_output=True, text=True, cwd=ROOT)
    return r.stdout.strip() if r.returncode == 0 else ""


def identity():
    return git("config", "user.name"), git("config", "user.email")


def changed_files():
    """[(status, path)] from git status, untracked folders expanded to files."""
    out = subprocess.run(["git", "status", "--porcelain", "--untracked-files=all"],
                         capture_output=True, text=True, cwd=ROOT).stdout
    files = []
    for line in out.splitlines():
        if len(line) > 3:
            path = line[3:]
            if " -> " in path:
                path = path.split(" -> ", 1)[1]
            files.append((line[:2], path.strip('"')))
    return files


def branch_info():
    br = git("rev-parse", "--abbrev-ref", "HEAD") or "?"
    counts = git("rev-list", "--left-right", "--count", f"{br}...origin/{br}")
    if counts:
        ahead, behind = counts.split()
        return br, f"{ahead} ahead, {behind} behind origin/{br}"
    return br, "no upstream yet"


def describe(status):
    s = status.strip()
    return {"M": "modified", "A": "added", "D": "deleted", "R": "renamed", "??": "new"}.get(s, s or "changed")


# ---------------------------------------------------------------------------
class App:
    def __init__(self, scr):
        self.scr = scr
        self.files = changed_files()
        self.ticked = [True] * len(self.files)
        self.cursor = 0
        self.top = 0
        self.message = ""
        self.steps_on = [s[2] for s in STEPS]
        self.log = []
        self.status = "Write a commit message (m), check the steps (1-5), then press enter."
        curses.curs_set(0)
        curses.start_color()
        curses.use_default_colors()
        for i, c in enumerate([curses.COLOR_CYAN, curses.COLOR_GREEN, curses.COLOR_YELLOW,
                               curses.COLOR_RED, curses.COLOR_MAGENTA], start=1):
            curses.init_pair(i, c, -1)
        self.C = {"head": curses.color_pair(1) | curses.A_BOLD, "ok": curses.color_pair(2),
                  "warn": curses.color_pair(3), "bad": curses.color_pair(4), "acc": curses.color_pair(5)}

    # --- drawing -------------------------------------------------------------
    def put(self, y, x, text, attr=0):
        h, w = self.scr.getmaxyx()
        if 0 <= y < h and x < w:
            try:
                self.scr.addnstr(y, x, text, max(0, w - x - 1), attr)
            except curses.error:
                pass

    def draw(self):
        s = self.scr
        s.erase()
        h, w = s.getmaxyx()
        name, email = identity()
        br, sync = branch_info()
        self.put(0, 0, " Knot Solver · release ".ljust(w - 1), curses.A_REVERSE | curses.A_BOLD)
        self.put(1, 1, "Commits as: ", self.C["head"])
        if name and email:
            self.put(1, 13, f"{name} <{email}>", self.C["ok"])
        else:
            self.put(1, 13, "NO git identity set (git config --global user.name / user.email)", self.C["bad"])
        self.put(2, 1, "Branch:     ", self.C["head"])
        self.put(2, 13, f"{br}  ·  {sync}")

        # files
        list_h = max(3, h // 2 - 5)
        self.put(4, 1, f"Files ({sum(self.ticked)} of {len(self.files)} ticked)", self.C["head"])
        if not self.files:
            self.put(5, 3, "Nothing to commit: the working tree is clean.", self.C["ok"])
        if self.cursor < self.top:
            self.top = self.cursor
        if self.cursor >= self.top + list_h:
            self.top = self.cursor - list_h + 1
        for row, idx in enumerate(range(self.top, min(len(self.files), self.top + list_h))):
            st, path = self.files[idx]
            mark = "[x]" if self.ticked[idx] else "[ ]"
            attr = curses.A_REVERSE if idx == self.cursor else 0
            kind = describe(st)
            col = self.C["ok"] if kind == "new" else self.C["warn"] if kind == "modified" else self.C["bad"] if kind == "deleted" else 0
            self.put(5 + row, 3, f"{mark} ", attr)
            self.put(5 + row, 7, f"{kind:<9}", attr | col)
            self.put(5 + row, 17, path, attr)
        y = 6 + list_h

        # message + steps
        self.put(y, 1, "Message:", self.C["head"])
        self.put(y, 10, self.message or "(none yet: press m)", 0 if self.message else self.C["warn"])
        y += 2
        self.put(y, 1, "Steps:", self.C["head"])
        for i, (key, label, _d, _c, asks) in enumerate(STEPS):
            on = self.steps_on[i]
            self.put(y + 1 + i, 3, f"{key} [{'x' if on else ' '}] {label}" + ("  (asks first)" if asks else ""),
                     self.C["ok"] if on else 0)
        y += len(STEPS) + 2

        # output
        self.put(y, 1, "Output", self.C["head"])
        out_h = h - y - 3
        lines = []
        for entry, attr in self.log:
            for part in textwrap.wrap(entry, max(10, w - 4)) or [""]:
                lines.append((part, attr))
        for i, (text, attr) in enumerate(lines[-out_h:] if out_h > 0 else []):
            self.put(y + 1 + i, 3, text, attr)
        self.put(h - 2, 1, self.status, self.C["acc"])
        self.put(h - 1, 0, " ↑↓ move · space tick · a/n all/none · m message · 1-5 steps · enter run · q quit ".ljust(w - 1),
                 curses.A_REVERSE)
        s.refresh()

    # --- input ---------------------------------------------------------------
    def ask(self, prompt):
        """One-line prompt at the bottom; returns the text (empty if cancelled)."""
        h, w = self.scr.getmaxyx()
        curses.curs_set(1)
        curses.echo()
        self.put(h - 2, 1, " " * (w - 2))
        self.put(h - 2, 1, prompt, self.C["head"])
        self.scr.refresh()
        try:
            text = self.scr.getstr(h - 2, 1 + len(prompt), max(10, w - len(prompt) - 3)).decode("utf-8", "replace")
        except (curses.error, KeyboardInterrupt):
            text = ""
        curses.noecho()
        curses.curs_set(0)
        return text.strip()

    def confirm(self, question):
        return self.ask(question + " [y/N] ").lower() in ("y", "yes")

    def say(self, text, kind=None):
        self.log.append((text, self.C.get(kind, 0) if kind else 0))
        self.draw()

    # --- running steps -------------------------------------------------------
    def run_cmd(self, cmd):
        """Run a shell command from the repo root, streaming its output."""
        self.say(f"$ {cmd}", "acc")
        p = subprocess.Popen(["bash", "-c", cmd], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, bufsize=1)
        for line in p.stdout:
            self.say(line.rstrip())
        p.wait()
        return p.returncode == 0

    def commit(self):
        name, email = identity()
        if not (name and email):
            self.say("No git identity: set it with  git config --global user.name \"Your Name\"  and user.email.", "bad")
            return False
        picked = [path for (st, path), t in zip(self.files, self.ticked) if t]
        if not picked:
            self.say("Nothing ticked to commit; skipping the commit step.", "warn")
            return True
        if not self.message:
            self.message = self.ask("Commit message: ")
            if not self.message:
                self.say("No message, so no commit.", "bad")
                return False
        self.say(f"Adding {len(picked)} file(s)…", "acc")
        r = subprocess.run(["git", "add", "-A", "--", *picked], cwd=ROOT, capture_output=True, text=True)
        if r.returncode != 0:
            self.say(r.stderr.strip(), "bad")
            return False
        r = subprocess.run(["git", "commit", "-m", self.message], cwd=ROOT, capture_output=True, text=True)
        for line in (r.stdout + r.stderr).splitlines():
            self.say(line)
        if r.returncode != 0:
            return False
        self.say(f"Committed as {name} <{email}>.", "ok")
        return True

    def run(self):
        chosen = [i for i, on in enumerate(self.steps_on) if on]
        if not chosen:
            self.status = "No steps ticked (press 1-5)."
            return
        self.log = []
        for i in chosen:
            key, label, _d, cmd, asks = STEPS[i]
            if asks and not self.confirm(f"{label}?"):
                self.say(f"Skipped: {label}", "warn")
                continue
            self.status = f"Running: {label}…"
            self.say(f"== {label}", "head")
            ok = self.commit() if cmd is None else self.run_cmd(cmd)
            if not ok:
                self.status = f"Stopped: '{label}' failed (see output). Nothing after it ran."
                self.say(self.status, "bad")
                break
        else:
            self.status = "All done."
            self.say("All done.", "ok")
            if self.steps_on[4]:
                self.say("Site: https://udargit829.github.io/Knot_Solver/   Demo: .../Knot_Solver/demo/", "ok")
        # refresh the file list after commits
        self.files = changed_files()
        self.ticked = [True] * len(self.files)
        self.cursor = 0
        self.message = ""

    def loop(self):
        while True:
            self.draw()
            k = self.scr.getch()
            if k in (ord("q"), 27):
                return
            if k in (curses.KEY_DOWN, ord("j")) and self.files:
                self.cursor = min(len(self.files) - 1, self.cursor + 1)
            elif k in (curses.KEY_UP, ord("k")) and self.files:
                self.cursor = max(0, self.cursor - 1)
            elif k == ord(" ") and self.files:
                self.ticked[self.cursor] = not self.ticked[self.cursor]
            elif k == ord("a"):
                self.ticked = [True] * len(self.files)
            elif k == ord("n"):
                self.ticked = [False] * len(self.files)
            elif k == ord("m"):
                text = self.ask("Commit message: ")
                if text:
                    self.message = text
            elif ord("1") <= k <= ord(str(len(STEPS))):
                i = k - ord("1")
                self.steps_on[i] = not self.steps_on[i]
            elif k in (curses.KEY_ENTER, 10, 13):
                self.run()


def check():
    name, email = identity()
    br, sync = branch_info()
    print(f"repo:        {ROOT}")
    print(f"commits as:  {name or '(unset)'} <{email or 'unset'}>")
    print(f"branch:      {br} ({sync})")
    files = changed_files()
    print(f"changed:     {len(files)} file(s)")
    for st, path in files:
        print(f"   {describe(st):<9} {path}")
    print("steps:       " + "; ".join(f"{k}={'on' if d else 'off'} {label}" for k, label, d, _c, _a in STEPS))


if __name__ == "__main__":
    if not ROOT:
        sys.exit("Not inside a git repository.")
    if "--check" in sys.argv:
        check()
    elif "-h" in sys.argv or "--help" in sys.argv:
        print(__doc__)
    else:
        curses.wrapper(lambda scr: App(scr).loop())
