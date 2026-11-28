#!/usr/bin/env python3
#
# Copyright (C) 2026 Alch3myOS
#
# Licensed under the Apache License, Version 2.0 (the "License");
#
# The "build completed" banner `m bacon` shows at the end.
#
# In a terminal it plays on /dev/tty (the build system holds on to a command's normal output
# until it finishes, so that's the only way to animate): the logo sweeps in with the Alch3myOS
# gradient and shimmers, a transmutation bar fills, and the build card types in.
# Everything on the card comes from the build itself (make variables and the files in $OUT),
# so it fits whichever phone was built.
# Anywhere else (CI, Jenkins, a log file) it prints a narrow, plain version: no colour codes,
# no animation, nothing that wraps badly in a phone's browser.
#
#   ALCH3MY_BANNER=fancy|plain|off   force a style (default: fancy in a terminal, else plain)
#   ALCH3MY_BANNER_ANIM=0            fancy, but without the animation
#   NO_COLOR=1                       plain
import argparse
import datetime
import os
import sys
import time
import unicodedata

GRADIENT = [(43, 255, 154), (53, 227, 255), (255, 79, 216)]  # the website's green, cyan, magenta
GOLD = (255, 226, 122)
WHITE = (240, 255, 250)
DIM = (120, 140, 150)

BIG_LOGO = [
    " █████╗  ██╗       ██████╗  ██╗  ██╗ ██████╗  ███╗   ███╗ ██╗   ██╗  ██████╗   ██████╗ ",
    "██╔══██╗ ██║      ██╔════╝  ██║  ██║ ╚════██╗ ████╗ ████║ ╚██╗ ██╔╝ ██╔═══██╗ ██╔════╝ ",
    "███████║ ██║      ██║       ███████║  █████╔╝ ██╔████╔██║  ╚████╔╝  ██║   ██║ ╚█████╗  ",
    "██╔══██║ ██║      ██║       ██╔══██║  ╚═══██╗ ██║╚██╔╝██║   ╚██╔╝   ██║   ██║  ╚═══██╗ ",
    "██║  ██║ ███████╗ ╚██████╗  ██║  ██║ ██████╔╝ ██║ ╚═╝ ██║    ██║    ╚██████╔╝ ██████╔╝ ",
    "╚═╝  ╚═╝ ╚══════╝  ╚═════╝  ╚═╝  ╚═╝ ╚═════╝  ╚═╝     ╚═╝    ╚═╝     ╚═════╝  ╚═════╝  ",
]
SMALL_LOGO = [
    "▄▀█ █   █▀▀ █ █ ▀▀█ █▀▄▀█ █▄█ █▀█ █▀",
    "█▀█ █▄▄ █▄▄ █▀█ ▄██ █ ▀ █  █  █▄█ ▄█",
]
SHADOW = set("╗║╝═╔╚")
CI_VARS = ("CI", "JENKINS_URL", "BUILD_URL", "GITHUB_ACTIONS", "GITLAB_CI", "BUILDKITE",
           "TEAMCITY_VERSION", "DRONE", "TF_BUILD")


# ---------------------------------------------------------------- facts about the build
def human_size(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1000 or unit == "GB":
            return "%d %s" % (n, unit) if unit == "B" else "%.*f %s" % (2 if unit == "GB" else 1, n, unit)
        n /= 1000.0


def human_time(s):
    s = int(s)
    h, m, sec = s // 3600, s % 3600 // 60, s % 60
    return "%dh %02dm" % (h, m) if h else ("%dm %02ds" % (m, sec) if m else "%ds" % sec)


def prop(path, key):
    try:
        for line in open(path, encoding="utf-8", errors="replace"):
            if line.startswith(key + "="):
                return line.split("=", 1)[1].strip()
    except OSError:
        pass
    return ""


def gather(a):
    out = os.path.dirname(a.zip) or "."
    name = os.path.basename(a.zip)
    dev = a.device
    f = {"name": name, "out": out + "/", "device": dev}
    f["model"] = "%s (%s)" % (a.model, dev) if a.model and a.model != dev else dev
    f["size"] = human_size(os.path.getsize(a.zip)) if os.path.isfile(a.zip) else "?"
    sha = ""
    try:
        sha = open(a.zip + ".sha256sum", encoding="utf-8").read().split()[0]
    except (OSError, IndexError):
        pass
    f["sha"] = sha
    gms = (a.gms or "").upper() == "GMS"
    f["version"] = " · ".join(x for x in (a.version, a.buildtype, "GMS" if gms else "Vanilla") if x)
    f["android"] = " · ".join(x for x in (a.android, a.build_id) if x)
    f["spl"] = a.spl
    f["variant"] = a.variant
    start = prop(os.path.join(out, "system", "build.prop"), "ro.build.date.utc")
    took = time.time() - int(start) if start.isdigit() else -1
    f["took"] = human_time(took) if 0 < took < 3 * 86400 else ""
    now = datetime.datetime.now().astimezone()
    f["finished"] = now.strftime("%Y-%m-%d %H:%M %Z").strip()
    notes = os.path.join(out, dev + "-notes.txt")
    count = 0
    if os.path.isfile(notes):
        count = sum(1 for l in open(notes, encoding="utf-8", errors="replace") if l.lstrip().startswith(("•", "-", "*")))
    f["json"] = dev + ".json" if os.path.isfile(os.path.join(out, dev + ".json")) else ""
    cl = dev + "-changelog.txt"
    f["changelog"] = (cl + ("  (%d change%s)" % (count, "" if count == 1 else "s") if count else "")
                      if os.path.isfile(os.path.join(out, cl)) else "")
    f["release"] = ["upload %s" % dev, "  a menu asks what to upload, then does the rest"] if f["json"] else []
    return f


def card_rows(f):
    """[(kind, label, value)]: kind is 'kv', 'head', 'line' (indented value) or 'rule'."""
    rows = [("kv", "Device", f["model"]), ("kv", "Package", f["name"])]
    if f["android"]:
        rows.append(("kv", "Android", f["android"]))
    if f["spl"]:
        rows.append(("kv", "Security", f["spl"]))
    if f["variant"]:
        rows.append(("kv", "Variant", f["variant"]))
    rows += [("kv", "Size", f["size"]), ("kv", "Finished", f["finished"])]
    rows.append(("rule", "", ""))
    if f["sha"]:
        rows += [("head", "SHA-256", ""), ("line", "", f["sha"])]
    rows += [("head", "Folder", ""), ("line", "", f["out"])]
    if f["json"]:
        rows += [("rule", "", ""), ("head", "OTA files (same folder)", ""), ("line", "", f["json"])]
        if f["changelog"]:
            rows.append(("line", "", f["changelog"]))
        rows.append(("head", "Release it", ""))
        rows += [("line", "", l) for l in f["release"]]
    return rows


# ---------------------------------------------------------------- plain (CI / logs)
def plain(f):
    w = 40
    o = ["=" * w]
    o += [" " + l for l in SMALL_LOGO]
    o.append("=" * w)
    o.append(" BUILD COMPLETE" + ("  -  " + f["took"] if f["took"] else ""))
    o.append("-" * w)
    for kind, label, value in card_rows(f):
        if kind == "kv":
            o.append(" %-9s %s" % (label, value))
        elif kind == "head":
            o.append(" " + label)
        elif kind == "line":
            o.append("   " + value)
        else:
            o.append("-" * w)
    o += ["=" * w, " The magic has only just started.", " Ready to flash?", ""]
    sys.stdout.write("\n".join(o) + "\n")
    sys.stdout.flush()


# ---------------------------------------------------------------- fancy (a terminal)
def wcw(s):
    return sum(0 if unicodedata.combining(c) else (2 if unicodedata.east_asian_width(c) in "WF" else 1)
               for c in s)


def mix(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def grad(p):
    p = min(max(p, 0.0), 1.0) * (len(GRADIENT) - 1)
    i = min(int(p), len(GRADIENT) - 2)
    return mix(GRADIENT[i], GRADIENT[i + 1], p - i)


class Term:
    def __init__(self, fd, truecolor):
        self.fd, self.truecolor, self.buf = fd, truecolor, []

    def fg(self, rgb):
        if self.truecolor:
            return "\033[38;2;%d;%d;%dm" % rgb
        r, g, b = (int(round(c / 255 * 5)) for c in rgb)
        return "\033[38;5;%dm" % (16 + 36 * r + 6 * g + b)

    def w(self, s):
        self.buf.append(s)

    def flush(self):
        data = "".join(self.buf).encode("utf-8")
        self.buf = []
        while data:
            n = os.write(self.fd, data)
            data = data[n:]


def paint_logo(t, logo, reveal, shine):
    """One frame of the logo. reveal: columns shown; shine: x of the light band (None: none)."""
    h, wd = len(logo), max(len(l) for l in logo)
    for y, line in enumerate(logo):
        t.w("\r  ")
        last = None
        for x, ch in enumerate(line):
            if x >= reveal or ch == " ":
                t.w(" ")
                continue
            c = grad((x + y * 3) / float(wd + h * 3))
            if ch in SHADOW:
                c = mix(c, (10, 20, 30), 0.55)
            if shine is not None:
                d = abs((x + y * 2) - shine)
                if d < 7:
                    c = mix(c, WHITE, (1 - d / 7.0) * 0.9)
            if c != last:
                t.w(t.fg(c))
                last = c
            t.w(ch)
        t.w("\033[0m\033[K\n")


def fancy(f, fd, cols, animate):
    t = Term(fd, os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit")
             or "kitty" in os.environ.get("TERM", "") or os.environ.get("TERM_PROGRAM") in
             ("iTerm.app", "WezTerm", "vscode", "ghostty"))
    nap = (lambda s: (t.flush(), time.sleep(s))) if animate else (lambda s: None)
    B, R = "\033[1m", "\033[0m"
    logo = BIG_LOGO if cols >= 92 else SMALL_LOGO
    lw = max(len(l) for l in logo)
    t.w("\033[?25l\r\033[K\n")  # hide the cursor while drawing
    try:
        # 1. the logo sweeps in, then a light passes over it
        if animate:
            steps = 14
            for i in range(1, steps + 1):
                paint_logo(t, logo, int(lw * i / steps), None)
                nap(0.03)
                t.w("\033[%dA" % len(logo))
            for s in range(-10, lw + len(logo) * 2 + 10, 4):
                paint_logo(t, logo, lw, s)
                nap(0.025)
                t.w("\033[%dA" % len(logo))
        paint_logo(t, logo, lw, None)
        t.w("\n")
        # 2. the transmutation bar
        bar = 28
        label = "  ⚗  Transmuting "
        if animate:
            for i in range(bar + 1):
                t.w("\r" + B + t.fg(GOLD) + label + R)
                for j in range(bar):
                    t.w(t.fg(grad(j / float(bar))) + "█" if j < i else t.fg(DIM) + "░")
                t.w(R + t.fg(DIM) + " %3d%%" % (i * 100 // bar) + R + "\033[K")
                nap(0.018)
        t.w("\r\033[K  " + B + t.fg(GRADIENT[0]) + "✔ BUILD COMPLETE" + R)
        if f["took"]:
            t.w(t.fg(DIM) + "  ·  " + R + B + f["took"] + R)
        t.w("\n\n")
        # 3. the card
        rows = card_rows(f)
        inner = max(40, min(cols - 6, max(
            (wcw(v) + 11 if k == "kv" else wcw(v) + 2 if k == "line" else wcw(l)) for k, l, v in rows) + 2))
        bc = t.fg(mix(GRADIENT[1], (20, 30, 40), 0.35))

        def border(left, right, fill="─", title=""):
            t.w("  " + bc + left)
            if title:
                t.w(fill + " " + R + B + t.fg(GRADIENT[2]) + title + R + bc + " ")
                t.w(fill * (inner - wcw(title) - 3))
            else:
                t.w(fill * inner)
            t.w(right + R + "\n")

        def boxed(text_parts, width):
            t.w("  " + bc + "│" + R + " ")
            for s in text_parts:
                t.w(s)
            t.w(" " * max(0, inner - 2 - width) + " " + bc + "│" + R + "\n")

        def wrapped(prefix_w, s):
            room = inner - 2 - prefix_w
            out, cur = [], ""
            for ch in s:
                if wcw(cur + ch) > room:
                    out.append(cur)
                    cur = ""
                cur += ch
            return out + [cur]

        border("╭", "╮", title="Alch3myOS " + (f["version"].split(" · ")[0] or ""))
        nap(0.03)
        for i, (kind, label, value) in enumerate(rows):
            if kind == "rule":
                border("├", "┤")
            elif kind == "kv":
                for n, part in enumerate(wrapped(11, value)):
                    lab = ("%-9s" % label) if n == 0 else " " * 9
                    boxed([t.fg(DIM) + lab + R + "  " + B + part + R], 11 + wcw(part))
            elif kind == "head":
                boxed([B + t.fg(grad(0.15 + 0.7 * i / float(len(rows)))) + label + R], wcw(label))
            else:
                lead = " " * (2 + len(value) - len(value.lstrip(" ")))
                for part in wrapped(len(lead), value.lstrip(" ")):
                    boxed([lead + part], len(lead) + wcw(part))
            nap(0.022)
        border("╰", "╯")
        # 4. sign-off, with a little twinkle
        msg = " The magic has only just started. Ready to flash? "
        for k in range(7 if animate else 1):
            star = "✦" if k % 2 == 0 else "✧"
            t.w("\r  " + t.fg(GOLD) + star + R + B + msg + R + t.fg(GOLD) + star + R + "\033[K")
            nap(0.12)
        t.w("\n\n")
    finally:
        t.w(R + "\033[?25h")
        t.flush()


def open_tty():
    """A file descriptor for the terminal, or None if there isn't one we may draw on."""
    try:
        fd = os.open("/dev/tty", os.O_WRONLY | os.O_NOCTTY)
    except OSError:
        return None, 0
    try:
        import termios
        # with tostop set, a background job that writes to the terminal gets stopped: don't hang
        if termios.tcgetattr(fd)[3] & termios.TOSTOP:
            os.close(fd)
            return None, 0
    except Exception:
        pass
    try:
        cols = os.get_terminal_size(fd).columns
    except OSError:
        cols = 80
    return fd, cols


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zip", required=True)
    ap.add_argument("--device", required=True)
    for k in ("model", "version", "buildtype", "gms", "android", "build-id", "spl", "variant"):
        ap.add_argument("--" + k, default="")
    a = ap.parse_args()
    f = gather(a)
    mode = os.environ.get("ALCH3MY_BANNER", "auto").lower()
    if mode == "off":
        print("Alch3myOS build complete: %s" % a.zip)
        return 0
    fd, cols = None, 0
    if mode != "plain" and not os.environ.get("NO_COLOR") and os.environ.get("TERM", "dumb") != "dumb" \
            and (mode == "fancy" or not any(os.environ.get(v) for v in CI_VARS)):
        fd, cols = open_tty()
    if fd is None:
        plain(f)
        return 0
    try:
        fancy(f, fd, cols, os.environ.get("ALCH3MY_BANNER_ANIM", "1") != "0")
    except (OSError, KeyboardInterrupt):
        plain(f)
    finally:
        os.close(fd)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # the banner must never fail a finished build
        print("Alch3myOS build complete: (banner skipped: %s)" % e)
        sys.exit(0)
