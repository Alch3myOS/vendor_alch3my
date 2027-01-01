#!/usr/bin/env python3
#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
# Downloads the repos a phone needs: its device tree, the shared trees it includes, its kernel and
# its vendor files. Run it as `getphone` after . build/envsetup.sh.
#
#   getphone                     asks which phone
#   getphone tokay               one phone, by codename or name: getphone pixel 9 pro
#   getphone tokay caiman        several
#   getphone check               is everything here, whole and the newest? Downloads nothing
#   getphone update              the newest of what your phones need, and what changed
#   getphone remove caiman       takes a phone out again; what another phone uses stays
#   getphone houji TheirName     looks in a maintainer's GitHub account first
#   getphone houji LINK          the same with a link: GitHub, GitLab, Gitea, any site, or a folder
#   getphone tokay -y            asks nothing
#
# The whole guide: https://github.com/Alch3myOS/vendor_alch3my/blob/17/build/getphone.md
#
# It lists what the phone needs first, and any repo can come from somewhere else: type its number.
# Then it asks for each repo whether to add it.
# To make a choice stick for every phone, write it in .repo/getphone.conf:
#   from TheirName
#   device/google/caimito-kernels LineageOS lineage-24.0
# It notes there which phones you got, which you said no to, what you said about clone-depth, and
# what came from the shared list:
#   phones tokay
#   without caiman komodo
#   depth yes
#
# To make it stick for everyone, write it in the shared list, vendor/alch3my/build/phone-repos.txt.
# When a place in there changes, getphone update follows it.
#
# What it downloads is kept in .repo/local_manifests/alch3my_phones.xml, so `repo sync` keeps it up to date.
import concurrent.futures
import difflib
import functools
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

OURS = "https://github.com/Alch3myOS-Devices"
LIST = ".repo/local_manifests/alch3my_phones.xml"
CONF = ".repo/getphone.conf"
SHARED = "vendor/alch3my/build/phone-repos.txt"
LISTED = "the shared list"
OLD = ".repo/getphone-old"
VARS = "vendor/alch3my/vars/"
KEYS = "vendor/alch3my-priv/keys/keys.mk"
FAMILIES = {
    "raviole": "oriole raven", "bluejay": "bluejay", "pantah": "panther cheetah", "lynx": "lynx",
    "shusky": "shiba husky", "akita": "akita", "caimito": "tokay caiman komodo", "comet": "comet",
    "tegu": "tegu", "muzel": "frankel blazer mustang", "rango": "rango",
}
BRANDS = "google xiaomi oneplus motorola samsung nothing asus sony oppo realme vivo fairphone poco redmi".split()
UNREACHABLE = re.compile(r"unable to access(?!.*returned error: 40[134])|could not resolve|connection (refused|reset|closed|timed out)|"
                         r"timed out|early EOF|unexpected disconnect|returned error: (429|5\d\d)|RPC failed", re.I | re.S)
LFS = b"version https://git-lfs.github.com/spec/v1"
KERNEL_VAR = re.compile(r"(TARGET_KERNEL_(DIR|PATH|SOURCE)|TARGET_PREBUILT_KERNEL|LOCAL_KERNEL)$")
C = {k: v if sys.stdout.isatty() and not os.environ.get("NO_COLOR") else "" for k, v in {
    "0": "\033[0m", "b": "\033[1m", "d": "\033[2m", "g": "\033[38;5;48m", "y": "\033[38;5;221m",
    "m": "\033[38;5;207m"}.items()}


class Stop(Exception):
    pass


def say(text, indent=1, color="", mark=""):
    """Prints a line, wrapped to the terminal so that it stays readable on a phone too."""
    width = max(30, min(100, shutil.get_terminal_size((80, 24)).columns) - 1)
    pad, first = " " * indent, " " * indent + (mark + " " if mark else "")
    lines = textwrap.wrap(text.encode("utf-8", "replace").decode(), width, initial_indent=first, subsequent_indent=pad + "  " * bool(mark),
                          break_long_words=False, break_on_hyphens=False) or [""]
    for line in lines:
        print(C[color] + line + C["0"] if color else line)
    sys.stdout.flush()


def good(text):
    say(text, 1, "g", "✔")


def bad(text):
    say(text, 1, "y", "✗")


def ask(question):
    try:
        return input(" " + question + " ").strip()
    except EOFError:
        print()
        raise Stop("nobody there to answer. getphone PHONE -y asks nothing") from None


def pick(options, default=1):
    """Asks for one of [(what, why)]; returns its place in the list."""
    for i, (what, why) in enumerate(options, 1):
        say("%d) %s" % (i, what), 3)
        if why:
            say(why, 6, "d")
    while True:
        a = ask("Which one? [%d]:" % default) or str(default)
        if a.lower() == "q":
            raise KeyboardInterrupt
        if a.isdigit() and 1 <= int(a) <= len(options):
            return int(a) - 1


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def names(items):
    items = list(items)
    return " and ".join([", ".join(items[:-1])] * (len(items) > 1) + items[-1:])


def count(n, what):
    return "%d %s%s" % (n, what, "s" * (n != 1))


def size(n):
    return "%.1f GB" % (n / 1e9) if n >= 1e9 else "%d MB" % max(1, round(n / 1e6))


def took(start):
    s = round(time.time() - start)
    return "%d h %d min" % (s // 3600, s % 3600 // 60) if s >= 3600 else "%d min %d s" % (s // 60, s % 60) if s >= 60 else "%d s" % s


class Tree:
    """The ROM's source: which repos its manifest has, which are on disk, and which are about to come."""

    def __init__(self, temp):
        if not os.path.isdir(".repo"):
            raise Stop("this isn't a repo checkout (no .repo here)")
        self.repo = shutil.which("repo") or os.path.abspath(".repo/repo/repo")
        if not os.path.isfile(self.repo):
            raise Stop("repo isn't installed: https://source.android.com/docs/setup/download")
        if not shutil.which("git-lfs"):
            raise Stop("Git LFS isn't installed, and vendor files need it. Ubuntu, Debian: sudo apt install git-lfs")
        self.temp, self.seen, self.coming, self.states, self.added = temp, {}, {}, {}, set()
        self.short, self.kernels, self.asks, self.depth = {}, {}, True, None
        self.load()

    def load(self):
        r = subprocess.run([self.repo, "manifest"], capture_output=True, text=True)
        if r.returncode != 0:
            raise Stop("repo can't read the manifest: %s" % (r.stderr.strip().splitlines() or ["?"])[-1])
        root = ET.fromstring(r.stdout)
        self.projects = {p.get("path") or p.get("name"): p for p in root.iter("project")}
        self.remotes = {x.get("name"): x for x in root.iter("remote")}
        self.phones = {p.get("path") for p in ET.parse(LIST).getroot().iter("project")} if os.path.isfile(LIST) else set()
        default = root.find("default")
        self.base = re.sub(r"^refs/heads/", "", (default.get("revision") if default is not None else "") or "")
        self.remote = (default.get("remote") if default is not None else "") or ""
        gh = self.remotes.get("gh")
        self.branch = re.sub(r"^refs/heads/", "", (gh.get("revision") if gh is not None else "") or "17")

    def project(self, path):
        """The repo that holds a path, or None."""
        while path:
            if path in self.projects or path in self.coming:
                return path
            path = os.path.dirname(path)
        return None

    def has(self, path):
        """Whether a path is here, all of it. Git lists a repo's files only once they are all written."""
        if not here(path) or path not in self.phones:
            return here(path)
        return os.path.exists(path + "/.git") and bool(git("-C", path, "ls-files", timeout=None).stdout)

    def file(self, path):
        """Where a file can be read: in the tree, or in the makefiles of a repo that isn't here yet."""
        for repo, folder in self.coming.items():
            if folder and (path == repo or path.startswith(repo + "/")):
                return folder + path[len(repo):]
        return path

    def look_into(self, source):
        """The folder with just the makefiles of a repo online."""
        if source not in self.seen:
            account, repo, branch = source
            to = "%s/%d" % (self.temp, len(self.seen))
            if online("clone", "-q", "--depth", "1", "--filter=blob:none", "--no-checkout", "-b", branch,
                      "%s/%s" % (account, repo), to) is None:
                return ""
            git("-C", to, "config", "core.sparseCheckout", "true")
            git("-C", to, "config", "core.sparseCheckoutCone", "false")
            os.makedirs(to + "/.git/info", exist_ok=True)
            with open(to + "/.git/info/sparse-checkout", "w", encoding="utf-8") as f:
                f.write("*.mk\n*.dependencies\n")
            if online("-C", to, "checkout", "-q", branch) is None:
                return ""
            self.seen[source] = to
        return self.seen[source]

    def source_of(self, path):
        """Where a repo of the manifest comes from: (account, repo, branch), or None when that isn't clear."""
        p = self.projects.get(path)
        x = self.remotes.get(p.get("remote") or self.remote) if p is not None else None
        fetch = ((x.get("fetch") or "") if x is not None else "").rstrip("/")
        if "://" not in fetch or "/" not in p.get("name", ""):
            return None
        who, repo = p.get("name").rsplit("/", 1)
        return "%s/%s" % (fetch, who), repo, re.sub(r"^refs/heads/", "", p.get("revision") or x.get("revision") or self.base)

    def remote_for(self, host):
        """The manifest's remote for https://host/, or None when it has none."""
        for name, x in self.remotes.items():
            if (x.get("fetch") or "").rstrip("/") == host:
                return name
        return None


# ---- What is online -----------------------------------------------------------------------------

HEADS, KNOWN, FOUND = {}, {}, {}


def git(*args, timeout=30, stdin=None):
    """Runs git without it ever asking for a name or password."""
    env = dict(os.environ, LC_ALL="C", GIT_TERMINAL_PROMPT="0", GIT_ASKPASS="", SSH_ASKPASS="", GIT_LFS_SKIP_SMUDGE="1",
               GIT_SSH_COMMAND="ssh -oBatchMode=yes -oConnectTimeout=20")
    return subprocess.run(["git"] + list(args), capture_output=True, text=True, errors="surrogateescape", env=env, timeout=timeout,
                          input=stdin)


def online(*args):
    """What git says about a repo online, or None when it isn't there (or isn't yours to see)."""
    for wait in (2, 0):
        try:
            r = git(*args, timeout=30 if args[0] == "ls-remote" else 120)
            if r.returncode == 0:
                return r.stdout
            if not UNREACHABLE.search(r.stderr):
                return None
            why = r.stderr.strip().splitlines()[-1]
        except subprocess.TimeoutExpired:
            why = "no answer"
        time.sleep(wait)
    raise Stop("can't look online (%s). Run getphone again when the internet is back" % why)


def heads(url):
    """{branch: commit} of a repo, or None when it isn't there."""
    if url not in HEADS:
        out = online("ls-remote", "--heads", url)
        HEADS[url] = None if out is None else {l.split("refs/heads/", 1)[1]: l.split()[0] for l in out.splitlines() if "refs/heads/" in l}
    return HEADS[url]


def branches(url):
    have = heads(url)
    return None if have is None else list(have)


def web(url):
    """(status, text) of a page; status 0 when it can't be reached."""
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Alch3myOS-getphone"}), timeout=20) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, ""
    except (urllib.error.URLError, OSError, ValueError):
        return 0, ""


def together(f, items):
    items = list(items)
    if not items:
        return []
    with concurrent.futures.ThreadPoolExecutor(min(8, len(items))) as ex:
        jobs = [ex.submit(f, i) for i in items]
        try:
            return [j.result() for j in jobs]
        except BaseException:
            for j in jobs:
                j.cancel()
            raise


def names_for(path):
    base = path.replace("/", "_")
    out = [base, "android_" + base]
    return out + ["proprietary_" + base] if path.startswith("vendor/") else out


def device_repos(account):
    """The device_* repos of a GitHub account, or [] when GitHub won't list them."""
    if not account.startswith("https://github.com/"):
        return []
    who, out = account.rsplit("/", 1)[1], []
    for page in range(1, 6):
        code, text = web("https://api.github.com/users/%s/repos?per_page=100&page=%d" % (who, page))
        try:
            found = [r["name"] for r in json.loads(text)] if code == 200 else []
        except (ValueError, KeyError, TypeError):
            found = []
        out += found
        if len(found) < 100:
            break
    return [n for n in out if re.match(r"(android_)?device_", n) and not n.endswith("-kernels")]


def has_phone(account, repo, branch, code):
    """Whether a device tree on GitHub is this phone's: it has alch3my_<code>.mk."""
    return web("%s/%s/%s/alch3my_%s.mk" % (account.replace("github.com", "raw.githubusercontent.com"), repo, branch, code))[0] == 200


def address(text):
    """(https://site/Name or a link to a repo, its branch or "") from a name, a link or a folder."""
    words = text.split()
    t, branch = words[0].lstrip("@"), words[1] if len(words) > 1 else ""
    if re.match(r"[~/.]", t):
        t = "file://" + os.path.abspath(os.path.expanduser(t))
    t = re.sub(r"[?#].*", "", t)
    t = re.sub(r"^(?:ssh://)?git@([^:/]+)[:/]", r"ssh://git@\1/", t)
    t = re.sub(r"^(https?://)?www\.|^http://", "https://", t)
    m = re.search(r"/(?:-/)?(?:tree|src/branch|src)/([^/]+)/?.*$", t)
    if m and "file://" not in t:
        t, branch = t[:m.start()], branch or m.group(1)
    t = re.sub(r"(\.git)?/*$", "", t)
    if "://" not in t:
        t = ("https://" if re.match(r"[\w-]+(\.[\w-]+)+/", t) else "https://github.com/") + t
    if not re.fullmatch(r"((https|ssh)://[^/\s]+|file://)(/[\w.~+-]+)+", t):
        raise Stop("%s isn't a GitHub name, a link or a folder" % text)
    return t, branch


def shown(account):
    return re.sub(r"^https://github\.com/|^\w+://(git@)?", "", account)


def path_of(repo):
    """device_google_caimito -> device/google/caimito"""
    return "/".join(re.sub(r"^android_", "", repo).split("_", 2))


def family_of(code):
    """The shared tree a Pixel is in, like caimito for caiman."""
    return next((f for f, codes in FAMILIES.items() if code in codes.split()), "")


@functools.lru_cache(None)
def places():
    """What the shared list says: ({codename or folder: (link, branch or "")}, {codename: name})."""
    where, called = {}, {}
    for n, line in enumerate(read(SHARED).splitlines() if os.path.isfile(SHARED) else [], 1):
        text, _, name = line.partition("#")
        if not text.strip():
            continue
        what, link = (text.split(None, 1) + [""])[:2]
        what = what.strip("/")
        try:
            if not re.fullmatch(r"[a-z0-9][a-z0-9_]*|\w[\w.+-]*(/\w[\w.+-]*)+", what):
                raise Stop("%s isn't a codename or a folder" % what)
            if not link.strip():
                raise Stop("it doesn't say where %s is" % what)
            url, branch = address(link)
            if url.startswith("file:"):
                raise Stop("a folder is only on your own computer")
            if branch and "/" not in what:
                raise Stop("a branch only goes with a folder, like device/xiaomi/houji")
        except Stop as e:
            bad("Line %d of %s is left out: %s" % (n, SHARED, e))
            continue
        where[what] = url, branch
        if "/" not in what and name.strip():
            called[what] = name.strip()
    return where, called


def owner(url):
    """(account, the device tree's repo or "") from a link to an account or to one of its repos."""
    account, repo = url.rsplit("/", 1)
    if not re.match(r"(android_|proprietary_)?(device|vendor|kernel|hardware)_", repo) or account.endswith(("/", ":")):
        return url, ""
    return account, repo if re.match(r"(android_)?device_[^_]+_", repo) else ""


def looks(accounts, codes):
    """The accounts to look in for some phones. LISTED stands for the ones the shared list has for them."""
    where = places()[0]
    theirs = [owner(where[what][0])[0] for c in codes for what in where if re.fullmatch(r"(device/[^/]+/)?" + c, what)]
    return list(dict.fromkeys(b for a in accounts for b in (theirs if a == LISTED else [a])))


def title(code):
    """Pixel 9 (tokay), or just the codename when the name isn't known."""
    name = known_phones().get(code)
    return "%s (%s)" % (name, code) if name else code


def known_phones():
    """{codename: name} of the phones that the ROM or the shared list has, or whose device tree is here; "" when the name isn't known."""
    if not KNOWN:
        for p in sorted(glob.glob(VARS + "*")):
            m = re.match(r"# (Pixel .+)", read(p)) if os.path.isfile(p) else None
            if m:
                KNOWN[os.path.basename(p)] = m.group(1).strip()
        KNOWN.update({c: places()[1].get(c, "") for c in places()[0] if "/" not in c and c not in KNOWN})
        for p in glob.glob("device/*/*/alch3my_*.mk"):
            KNOWN.setdefault(re.sub(r".*/alch3my_|\.mk$", "", p), "")
    return KNOWN


def squash(name):
    """Pixel 9 Pro -> 9pro"""
    return re.sub(r"^(google)?(pixel)?", "", re.sub(r"[^a-z0-9]", "", name.lower()))


def makers():
    """The first words of the phones' names: google, pixel, xiaomi ..."""
    return {"google", "pixel"} | {name.split()[0].lower() for name in known_phones().values() if name}


def take_name(words, alone=True):
    """Takes a phone's name like pixel 9 pro off the front of a list of words. Returns its codename, or ""."""
    known = {squash(name): code for code, name in known_phones().items() if name}
    first = words[0].lower()
    for n in range(min(6, len(words)) if first[:1].isdigit() or first.startswith(tuple(makers())) else 0, 0, -1):
        code = known.get(squash("".join(words[:n])))
        if code and (alone or n > 1 or not words[0].isdigit()):
            del words[:n]
            return code
    if re.match(r"(google|pixel)(\d.*)?$", first) or first in makers() and first not in known_phones():
        raise Stop("there's no %s on the list. Just getphone shows them all" % " ".join(words))
    return ""


def close_to(code, others):
    return next(iter(difflib.get_close_matches(code, others, 1, 0.75)), "")


def find_online(tree, code, accounts, given):
    """The phone's device tree: (path, (account, repo, branch)), or None after saying what was found.
    given: {account: the repo it's in, when that was named}."""
    family, mk, last = family_of(code), "alch3my_%s.mk" % code, None
    for account in accounts:
        likely = ["device_google_" + family] * bool(family) + ["device_%s_%s" % (b, code) for b in BRANDS]
        likely += ["android_" + n for n in likely]
        repos = list(dict.fromkeys(sorted(device_repos(account), key=lambda n: not n.endswith("_" + code)) + likely))
        mine = given.get(account)
        if mine:
            repos = [mine] + [n for n in repos if n != mine]
        if account.startswith("https://github.com/"):
            repo = next(filter(None, together(lambda n: n if has_phone(account, n, tree.branch, code) else None, repos)), None)
            if repo:
                return path_of(repo), (account, repo, tree.branch)
        named = [n for n in repos if n == mine or n.endswith("_" + code) or family and n.endswith("_" + family)]
        for repo, have in zip(named, together(lambda n: branches("%s/%s" % (account, n)), named)):
            have = have or []
            older = sorted((b for b in have if b.isdigit() and b != tree.branch), key=int, reverse=True)[:1]
            for b in [b for b in (tree.branch, tree.base) if b in have] + older:
                source = (account, repo, b)
                if os.path.isfile("%s/%s" % (tree.look_into(source), mk)):
                    if b not in older:
                        return path_of(repo), source
                    last = last or (path_of(repo), source)
            if have and not last:
                bad("%s/%s has no %s (%s)" % (shown(account), repo, mk, "branch " + tree.branch if tree.branch in have else
                                              "and no %s branch, only %s" % (tree.branch, names(older or have[:3]))))
        if account != accounts[-1] and not named:
            bad("nothing for %s in %s" % (code, shown(account)))
    return last


def find_at(tree, path, text):
    """One repo from a name, a link or a folder: (account, repo, branch), or None after saying why not."""
    url, wanted = address(text)
    if branches(url) is not None and url.count("/") > 3:
        account, repo = url.rsplit("/", 1)
    else:
        account = url
        repo = next((n for n in names_for(path) if branches("%s/%s" % (account, n)) is not None), None)
        if not repo:
            bad("no %s in %s" % (" or ".join(names_for(path)), shown(account)))
            return None
    have = branches("%s/%s" % (account, repo))
    if wanted and wanted not in have:
        bad("%s/%s has no %s branch, only %s" % (shown(account), repo, wanted, names(have[:8])))
        return None
    for b in (wanted, tree.branch, tree.base):
        if b and b in have:
            return account, repo, b
    if not have:
        bad("%s/%s is empty" % (shown(account), repo))
        return None
    if len(have) > 1:
        say("%s/%s has no %s branch. It has:" % (shown(account), repo, tree.branch))
    return account, repo, have[pick([(b, "") for b in have[:12]]) if len(have) > 1 else 0]


def listed(tree, path):
    """Where the shared list has one repo: [((account, repo, branch), why)], or [] when it isn't there."""
    if path not in places()[0]:
        return []
    if path not in FOUND:
        FOUND[path] = look_up(tree, path, *places()[0][path])
    return FOUND[path]


def look_up(tree, path, url, wanted):
    try:
        if url.count("/") > 3 and branches(url) is not None:
            found = url
        else:
            found = next((u for u in ("%s/%s" % (url, n) for n in names_for(path)) if branches(u)), None) or by_name(path, url)
        have = branches(found) if found else []
    except Stop:
        bad("%s doesn't answer, so %s isn't looked up there this time" % (shown(url), path))
        return []
    if not have:
        bad("The shared list has %s at %s, but there's nothing there" % (path, shown(url)))
        return []
    if wanted and wanted not in have:
        bad("The shared list wants branch %s of %s, but there's only %s" % (wanted, shown(found), names(have[:8])))
    old = sorted((b for b in have if b.isdigit() and b != tree.branch), key=int, reverse=True)
    good_ones = [b for b in dict.fromkeys((wanted, tree.branch, tree.base)) if b in have] or [b for b in have if not b.isdigit()]
    source = tuple(found.rsplit("/", 1))
    return [(source + (b,), "what the shared list says") for b in good_ones] or [(source + (b,), OLDER) for b in old[:1]]


def by_name(path, account):
    """A repo of an account on a Gitea site like Codeberg that's named a bit differently, or None."""
    host, who = account.rsplit("/", 1)
    words = path.rsplit("/", 1)[1].removesuffix("s").split("-")
    code, text = web("%s/api/v1/users/%s/repos?limit=50" % (host, who)) if host.count("/") == 2 else (0, "")
    try:
        every = [d["name"] for d in json.loads(text)] if code == 200 else []
    except (ValueError, KeyError, TypeError):
        every = []
    return next((u for n in every if all(w in n for w in words) for u in ["%s/%s" % (account, n)] if branches(u)), None)


def fits(source, path, codes):
    """Whether a repo comes from where the shared list has it."""
    url, wanted = places()[0].get(path, ("", ""))
    if url:
        return url.lower() in (source[0].lower(), "/".join(source[:2]).lower()) and wanted in ("", source[2])
    return source[0].lower() in [a.lower() for a in looks([LISTED], codes)]


def moved(tree, r):
    """The new place of a repo that came from the shared list, when that says something else now."""
    source = tree.source_of(r.path) if r.path in tree.phones else None
    if not source or came_from().get(r.path) != source or fits(source, r.path, r.codes):
        return None
    new, why = next(iter(listed(tree, r.path) if r.path in places()[0] else choices(tree, r.path, [LISTED, OURS], r.codes)), (None, ""))
    known = r.path in places()[0] or new and new[0] in looks([LISTED, OURS], r.codes)
    return new if known and why not in (OLDER, NO_KERNEL) and new != source else None


def came_from():
    """{path: (account, repo, branch)} of what came from the shared list, as .repo/getphone.conf has it."""
    lines = [l.split() for l in read(CONF).splitlines() if l.startswith("shared ")] if os.path.isfile(CONF) else []
    return {l[1]: tuple(l[2].rsplit("/", 1)) + (l[3],) for l in lines if len(l) == 4}


def note_shared(tree, plan):
    """Notes what came from the shared list, so that it can follow when a place in there changes."""
    before = came_from()
    now = {p: s for p, s in before.items() if tree.source_of(p) == s and p in tree.phones}
    for path, r in plan.items():
        source = tree.source_of(path) if path in tree.phones and here(path) else None
        if source and fits(source, path, r.codes):
            now[path] = source
    if now != before:
        set_conf("shared", *("%s %s/%s %s" % ((p,) + s) for p, s in now.items()))


def choices(tree, path, accounts, codes, hint=None):
    """Where a repo of some phones can come from: [((account, repo, branch), why)], the best one first."""
    typed = accounts[:accounts.index(LISTED)] if LISTED in accounts else accounts
    accounts, theirs = looks(accounts, codes), listed(tree, path) if LISTED in accounts else []
    site, name, wanted = hint or ("", "", "")
    who, _, name = name.rpartition("/")
    sites = [site] if site else ["https://github.com"] + [a.rsplit("/", 1)[0] for a in accounts]
    first = [("%s/%s" % (s, who), name) for s in dict.fromkeys(sites)] if who else [(a, name) for a in accounts] if name else []
    tries = list(dict.fromkeys(first + [(a, n) for a in accounts for n in names_for(path)]))
    others = [("https://github.com/LineageOS", name if name and not who else "android_" + path.replace("/", "_"))]
    if path.startswith("vendor/"):
        others.append(("https://github.com/TheMuppets", "proprietary_" + path.replace("/", "_")))
    others = [t for t in others if t not in tries]
    have = dict(zip(tries + others, together(lambda t: branches("%s/%s" % t) or [], tries + others)))
    sure = [x for x in theirs if x[1] != OLDER]
    now = [(t + (tree.branch,), "") for t in tries if tree.branch in have[t]]
    out = [] if typed else list(sure)
    out += [(t + (wanted,), "the branch its tree asks for") for t in first if wanted and wanted in have[t]]
    out += [x for x in now if x[0][0] in typed] + sure + now
    out += [(t + (tree.base,), "") for t in tries if tree.base in have[t]]
    out += [(t + (have[t][0],), "its only branch") for t in tries if len(have[t]) == 1 and have[t][0] not in (tree.branch, tree.base)
            and not have[t][0].isdigit()]
    out += [(t + (tree.base,), "") for t in others if tree.base in have[t]]
    for t in tries:
        old = max((b for b in have[t] if b.isdigit() and b != tree.branch), key=int, default=None)
        if old:
            out.append((t + (old,), OLDER))
    every = {}
    for source, why in out + [x for x in theirs if x not in sure]:
        every.setdefault(source, why)
    out = list(every.items())
    empty = [s for s, _ in out if s[0] != OURS and no_kernel(tree, path, s)]
    return [x for x in out if x[0] not in empty] + [(s, NO_KERNEL) for s in empty]


def no_kernel(tree, path, source):
    """Whether a repo is missing the ready-made kernel the phone's tree takes from it."""
    if path not in tree.kernels or not re.match(r"https://git(hub|lab)\.com/", source[0]):
        return False
    folder = tree.look_into(source)
    return bool(folder) and not git("-C", folder, "ls-tree", "HEAD", "--", tree.kernels[path]).stdout


def kernel_gone(tree, path):
    """Whether a repo that's here is missing the ready-made kernel the phone's tree takes from it."""
    kernel = tree.kernels.get(path)
    return bool(kernel and tree.has(path) and not os.path.exists("%s/%s" % (path, kernel))
                and not git("-C", path, "ls-tree", "HEAD", "--", kernel).stdout)


# ---- What a phone needs -------------------------------------------------------------------------

class Makefiles:
    """Follows a phone's makefiles from alch3my_<code>.mk, the way the build does, and notes the device
    repos it can't do without: device trees, their vendor files, kernels and hardware/<brand>."""

    def __init__(self, code, tree, top):
        self.code, self.tree, self.brand = code, tree, top.split("/")[1]
        self.vars, self.seen, self.needs, self.optional, self.why, self.now = {}, set(), [], [], {}, ""

    def phones(self, path):
        """Whether a path is the phone's own. Everything else in vendor/ belongs to the ROM."""
        parts = path.split("/")
        if parts[0] in ("device", "kernel"):
            return True
        trees = {self.code} | {p.split("/")[2] for p in self.needs if p.startswith("device/%s/" % self.brand)}
        return parts[:2] == ["vendor", self.brand] and len(parts) > 2 and any(re.match(re.escape(n) + r"(-|$)", parts[2]) for n in trees)

    def expand(self, text, here):
        text = text.replace("$(LOCAL_DIR)", here).replace("$(call my-dir)", here)
        text = text.replace("$(SRC_TARGET_DIR)", "build/make/target")
        for _ in range(8):
            new = re.sub(r"\$[({]([\w.-]+)[)}]", lambda m: self.vars.get(m.group(1), "\0"), text)
            if new == text:
                break
            text = new
        return text

    def repo_of(self, path):
        """The device repo a path is in, like device/google/caimito or hardware/xiaomi, or None."""
        parts = path.rstrip("/").split("/")
        if len(parts) < 2 or re.search(r"[^\w.+/-]", path) or not (parts[0] == "hardware" or self.phones(path)):
            return None
        known, two = self.tree.project(path), "/".join(parts[:2])
        if known:
            return known
        if parts[0] == "hardware" and not any(p.startswith(two + "/") for p in self.tree.projects):
            return two
        return "/".join(parts[:3]) if len(parts) > 2 and not parts[2].endswith(".mk") else None

    def need(self, path, always=True):
        repo, into = self.repo_of(path), self.needs if always else self.optional
        if repo and repo not in into:
            into.append(repo)
            self.why.setdefault(repo, self.now)

    def follow(self, path, always=True):
        for p in path.split():
            self.need(p, always)
            if p not in self.seen and "\0" not in p and os.path.isfile(self.tree.file(p)):
                self.seen.add(p)
                before, self.now = self.now, p
                self.file(p)
                self.now = before

    def file(self, path):
        here, mine = os.path.dirname(path), self.phones(path)
        for line in re.sub(r"\\\n", " ", read(self.tree.file(path))).splitlines():
            line = re.sub(r"(^|\s)#.*", "", line).strip()
            m = re.match(r"(?:override\s+|export\s+)?([\w.-]+)\s*(\+=|[:?]?:?=)\s*(.*)$", line)
            if m:
                name, how, value = m.group(1), m.group(2), self.expand(m.group(3), here)
                if how == "?=" and name in self.vars:
                    continue
                self.vars[name] = (self.vars.get(name, "") + " " + value).strip() if how == "+=" else value
                if mine and (KERNEL_VAR.match(name) or name == "PRODUCT_SOONG_NAMESPACES"):
                    for p in value.split():
                        self.need(p)
                continue
            for how, p in re.findall(r"\$\(call\s+(inherit-product(?:-if-exists)?)\s*,\s*((?:[^()]|\([^()]*\))+)\)", line):
                self.follow(self.expand(p, here), mine and how == "inherit-product")
            m = re.match(r"(-include|sinclude|include)\s+(.+)$", line)
            if m:
                self.follow(self.expand(m.group(2), here), mine and m.group(1) == "include")

    def look(self, tree_path):
        """Everything the phone needs, as far as the files that are here say."""
        self.follow("%s/alch3my_%s.mk" % (tree_path, self.code))
        board = self.vars.get("PRODUCT_DEVICE") or self.code
        for p in ("%s/%s/BoardConfig.mk" % (tree_path, board), "%s/BoardConfig.mk" % tree_path):
            if os.path.isfile(self.tree.file(p)):
                self.follow(p)
                break
        return self.needs


OLDER = "made for an older Android version"
NO_KERNEL = "it has no kernel in it, only lists"
LEAVE = "leave it out"


class Repo:
    """One line of the list: a repo, what it is, which phones need it and where it comes from."""

    def __init__(self, path, kind):
        self.path, self.kind, self.codes, self.here, self.source = path, kind, [], False, None
        self.options, self.note, self.why, self.state, self.big = [], "", "", ("", "", None), 0
        self.behind, self.gone = None, 0


def kind_of(path, top):
    if path == top:
        return "Device tree"
    if path.startswith("kernel/") or path.endswith("-kernels"):
        return "Kernel"
    return {"device": "Shared tree", "vendor": "Vendor files", "hardware": "Hardware"}.get(path.split("/")[0], "Extra")


def make_plan(tree, jobs, accounts, picks, look=True):
    """Everything the phones need: ({path: Repo}, {code: Makefiles}). look=False: only from what's here."""
    plan, made = {}, {}
    tree.coming = {}

    def comes(path, source):
        slow = path.startswith("vendor/") and not re.match(r"https://git(hub|lab)\.com/", source[0])
        tree.coming[path] = "" if kind_of(path, "") == "Kernel" or slow else tree.look_into(source)

    for path, source in picks.items():
        if source != LEAVE:
            comes(path, source)

    def add(path, kind, options):
        r = plan[path] = Repo(path, kind)
        r.here = tree.has(path)
        if path in picks:
            r.source = picks[path]
        elif not r.here:
            r.options = options
            best = options[0] if options else (None, "")
            r.source = best[0] if best[1] not in (OLDER, NO_KERNEL) else None
            known = looks(accounts, jobs)
            if r.source and r.source[0] not in known and path not in tree.projects and not fits(r.source, path, jobs):
                r.note = "there's none for %s in %s" % (tree.branch, names(map(shown, known)))
        if r.source and r.source != LEAVE and path not in tree.coming:
            comes(path, r.source)

    for code, (top, source) in jobs.items():
        done, todo, why = {}, {top: None}, {}
        while todo:
            lost = [p for p in todo if p not in plan and p not in picks and not tree.has(p)]
            known = {p: [(tree.source_of(p), "")] for p in lost if tree.source_of(p)} if look else dict.fromkeys(lost, [])
            if source and top in lost:
                known.setdefault(top, [(source, "")])
            lost = [p for p in lost if p not in known]
            known.update(zip(lost, together(lambda p: choices(tree, p, accounts, [code], todo[p]), lost)))
            for p in todo:
                done[p] = True
                if p not in plan:
                    add(p, kind_of(p, top), known.get(p, []))
                    plan[p].why = why.get(p, "")
                plan[p].codes.append(code)
            files, hints = Makefiles(code, tree, top), {}
            found = files.look(top)
            why.update(files.why)
            kernel = files.vars.get("TARGET_PREBUILT_KERNEL") or files.vars.get("LOCAL_KERNEL") or ""
            repo = files.repo_of(kernel)
            if repo and kernel.startswith(repo + "/"):
                tree.kernels[repo] = kernel[len(repo) + 1:]
            for p in done:
                for q, hint in dependencies(tree, p).items():
                    hints[q] = hint
                    why.setdefault(q, p + "'s .dependencies file")
            todo = {}
            for p in dict.fromkeys(list(hints) + found):
                theirs = "/%s/" % files.brand in p + "/" and not p.startswith("hardware/")
                if p not in done and (theirs or p in tree.phones or p in picks or not here(tree.project(p) or p)):
                    todo[p] = hints.get(p)
        made[code] = files
        if not os.path.isfile(tree.file("%s/alch3my_%s.mk" % (top, code))):
            plan[top].note = "it has no alch3my_%s.mk, so this ROM can't build %s with it" % (code, code)
    for p in [p for p in picks if p in tree.added and p not in plan]:
        add(p, kind_of(p, ""), [])
        plan[p].codes = list(jobs)
    if look:
        look_at(tree, plan)
    return plan, made


def look_at(tree, plan):
    """Fills in how the repos that are here are doing."""
    there = [r for r in plan.values() if r.here and not r.source]
    for r, state in zip(there, together(lambda r: state_of(tree, r.path), there)):
        r.state, r.big, r.behind, r.gone = state[:3], state[3], state[4], state[5]
        new = moved(tree, r)
        if new:
            stuck = own_work(r.path)
            r.state = state[0], "it moved to " + label(new, r.path) + (". It stays, because " + stuck) * bool(stuck), None if stuck else new
            r.behind = True


def where(tree, path):
    """(link, branch) a repo in the tree came from; ("", "") when that isn't known."""
    source = tree.source_of(path)
    if source:
        return "%s/%s" % source[:2], source[2]
    if not os.path.exists(path + "/.git"):
        return "", ""
    branch = git("-C", path, "symbolic-ref", "-q", "--short", "HEAD").stdout.strip()
    remote = remote_of(tree, path)
    return where_is(path, remote) if remote else "", branch


def remote_of(tree, path):
    """The git remote a repo's branch comes from."""
    remotes = git("-C", path, "remote").stdout.split()
    if path in tree.projects:
        remote = tree.projects[path].get("remote") or tree.remote
    else:
        branch = git("-C", path, "symbolic-ref", "-q", "--short", "HEAD").stdout.strip()
        remote = git("-C", path, "config", "branch.%s.remote" % branch).stdout.strip()
    return remote if remote in remotes else (remotes or [""])[0]


def state_of(tree, path):
    """(where a repo that's here came from, what is wrong with it, what would put it right, how many big files
    are missing, whether there's something newer online or None when that can't be told, how many files were deleted)."""
    if path not in tree.states:
        url, branch = where(tree, path)
        try:
            have = (heads(url) if url else None) or {}
        except Stop:
            have = {}
        text = label(tuple(url.rsplit("/", 1)) + (branch or "no branch",), path) if url else ""
        want = tree.branch if tree.branch in have and (branch not in have or branch.isdigit()) else branch
        note, fix, behind = "", None, False if want in have else None
        if want in have and git("-C", path, "merge-base", "--is-ancestor", have[want], "HEAD").returncode:
            old, behind = branch.isdigit() and branch != want, True
            note = "that's an older branch, there's a %s online" % want if old else "not the newest: branch %s has more online" % want
            stuck = fixed(tree, path) if old or path not in tree.projects else own_work(path)
            if stuck:
                note += ". It stays, because " + stuck
            else:
                fix = tuple(url.rsplit("/", 1)) + (want,)
        if kernel_gone(tree, path):
            note = "it has no kernel in it (%s). Its number gets another one" % tree.kernels[path]
        gone = git("-C", path, "ls-files", "-d", "-z", timeout=None).stdout.split("\0")[:-1] if os.path.exists(path + "/.git") else []
        if gone:
            note += ". " * bool(note) + "%s %s deleted here, like %s" % (count(len(gone), "file"), "were" if gone[1:] else "was", gone[0])
        tree.states[path] = text, note, fix, len(standins(path)), behind, len(gone)
    return tree.states[path]


def fixed(tree, path):
    """Why a repo that's here can't be swapped for another one, or ""."""
    if path in tree.projects and path not in tree.phones:
        files = [os.path.basename(p) for p in glob.glob(".repo/local_manifests/*.xml") if 'path="%s"' % path in read(p)]
        return "it's in your .repo/local_manifests/%s: change it there" % files[0] if files else "it comes with the ROM's manifest"
    return own_work(path)


def dependencies(tree, path):
    """{path: (site, repo name, branch)} from a tree's *.dependencies file."""
    out = {}
    for p in glob.glob(tree.file(path) + "/*.dependencies"):
        try:
            for d in json.loads(read(p)):
                if d.get("target_path") and d.get("repository"):
                    x = tree.remotes.get(d.get("remote") or "")
                    site = (x.get("fetch") if x is not None else "") or ""
                    out[d["target_path"].strip("/")] = (site.rstrip("/") if site.startswith("https://") else "",
                                                        d["repository"], re.sub(r"^refs/heads/", "", d.get("branch") or ""))
        except (ValueError, AttributeError, TypeError):
            bad("%s/%s isn't valid JSON; skipped" % (path, os.path.basename(p)))
    return out


def phones_in(tree, top):
    """The phones a device tree is for."""
    return sorted(m.group(1) for m in (re.match(r"alch3my_([a-z0-9_]+)\.mk$", os.path.basename(p))
                                       for p in glob.glob(tree.file(top) + "/alch3my_*.mk")) if m)


# ---- Getting them -------------------------------------------------------------------------------

def save_list(root):
    root.text = "\n  "
    for x in root:
        x.tail = "\n  "
    if len(root):
        root[-1].tail = "\n"
    with open(LIST + ".new", "wb") as f:
        ET.ElementTree(root).write(f, encoding="UTF-8", xml_declaration=True)
        f.write(b"\n")
    os.replace(LIST + ".new", LIST)


def set_list(tree, path, source):
    """Writes where a repo comes from to the list repo sync reads. Returns the entry it had."""
    os.makedirs(os.path.dirname(LIST), exist_ok=True)
    root = ET.parse(LIST).getroot() if os.path.isfile(LIST) else ET.Element("manifest")
    old = [p for p in root.iter("project") if p.get("path") == path]
    for p in old:
        root.remove(p)
    if isinstance(source, ET.Element):
        root.append(source)
    elif source:
        account, repo, branch = source
        host, who = account.rsplit("/", 1)
        remote = tree.remote_for(host)
        if not remote:
            remote = "phones-" + (re.sub(r"\W+", "-", host.split("//")[1]).strip("-") or "files")
            if not any(x.get("name") == remote for x in root.iter("remote")):
                root.insert(0, ET.Element("remote", {"name": remote, "fetch": host + "/"}))
        entry = {"path": path, "name": "%s/%s" % (who, repo), "remote": remote, "revision": "refs/heads/" + branch}
        big = path.startswith("vendor/") or path.endswith("-kernels")
        if tree.depth if tree.depth is not None else old[0].get("clone-depth") if old else big:
            entry["clone-depth"] = "1"
        root.append(ET.Element("project", entry))
    save_list(root)
    return old[0] if old else None


def clear_leftovers(tree, path):
    """Moves what's left of a repo out of the way when repo would stop at it: git can't read it, or it's another repo's."""
    p = ET.parse(LIST).getroot().find("project[@path='%s']" % path) if os.path.isfile(LIST) else None
    if p is None:
        return
    mine, shared = ".repo/projects/%s.git" % path, ".repo/project-objects/%s.git" % p.get("name")

    def broken(folder):
        return os.path.isdir(folder) and bool(git("--git-dir", folder, "rev-parse", "--git-dir").returncode)

    if os.path.isdir(mine) and not here(path) and os.path.realpath(mine + "/objects") != os.path.realpath(shared + "/objects"):
        old, why = [mine], "was left over from before"
    else:
        old, why = [mine] * broken(mine), "was damaged"
    if old or not os.path.isdir(mine):
        old += [shared] * broken(shared)
        if os.path.islink(path + "/.git") and not any(p.startswith(path + "/") and here(p) for p in tree.projects):
            old.append(path)
    for folder in old:
        to = "%s/%s-%s" % (OLD, re.sub(r"^\.repo/", "", folder).replace("/", "_"), time.strftime("%Y%m%d-%H%M%S"))
        os.makedirs(OLD, exist_ok=True)
        os.rename(folder, to)
        say("%s %s, so it's in %s now. Delete that when you don't need it" % (folder, why, to), 1, "y")


def sync(tree, path, other=False):
    """Downloads just this repo; the rest of the tree and the manifest stay as they are."""
    clear_leftovers(tree, path)
    args = ["-c", "--no-tags", "--no-clone-bundle", "--no-manifest-update", "--retry-fetches=2", "-j4"] + ["--force-sync"] * other
    done = subprocess.run([tree.repo, "sync"] + args + [path], env=dict(os.environ, REPO_SKIP_SELF_UPDATE="1"),
                          stdout=subprocess.PIPE, text=True, errors="replace")
    if done.returncode:
        print(done.stdout.strip())
        return False
    if not tree.has(path):
        lock = os.path.join(os.path.realpath(path + "/.git"), "index.lock")
        if os.path.exists(lock):
            os.remove(lock)
        git("-C", path, "reset", "-q", "--hard", "HEAD", timeout=None)
    return tree.has(path)


def own_work(path):
    """What would be lost if a repo was swapped for another one, or ""."""
    if not os.path.exists(path + "/.git"):
        return "it's a plain folder, not a git repo"
    raw = ["-c", "filter.lfs.clean=cat", "-c", "filter.lfs.smudge=cat", "-c", "filter.lfs.process=", "-c", "filter.lfs.required=false"]
    status = git("-C", path, "status", "--porcelain", timeout=None)
    if status.returncode:
        return "it's damaged: git can't read it, or say what you changed in it"
    changed = set(status.stdout.splitlines())
    if changed:
        changed &= set(git(*raw, "-C", path, "status", "--porcelain", timeout=None).stdout.splitlines())
        changed -= {" M " + name for name in cut_off(path, set())}
    if changed:
        return "it has %d changed file%s" % (len(changed), "s" * (len(changed) > 1))
    if git("-C", path, "rev-list", "-1", "HEAD", "--branches", "--not", "--remotes", timeout=None).stdout.strip():
        return "it has commits that aren't online"
    return "it has stashed changes" if git("-C", path, "stash", "list").stdout.strip() else ""


def swap(path, source):
    """Puts another branch or another repo into a folder that was cloned by hand."""
    url, branch = "%s/%s" % source[:2], source[2]
    remotes = git("-C", path, "remote").stdout.split()
    remote = next((n for n in remotes if where_is(path, n) == url), None)
    if not remote:
        remote = re.sub(r"\W+", "-", source[0].rsplit("/", 1)[1])
        remote += "-2" * (remote in remotes)
        git("-C", path, "remote", "add", remote, url)
    ref = "refs/remotes/%s/%s" % (remote, branch)
    depth = ["--depth", "1"] if git("-C", path, "rev-parse", "--is-shallow-repository").stdout.strip() == "true" else []
    if subprocess.run(["git", "-C", path, "fetch", "--no-tags"] + depth + [remote, "+refs/heads/%s:%s" % (branch, ref)]).returncode:
        return None
    done = git("-C", path, "checkout", "-q", "-B", branch, "--track", ref, timeout=None)
    if done.returncode:
        print(done.stderr.strip())
    return None if done.returncode else remote


def where_is(path, remote):
    try:
        url = address(git("-C", path, "remote", "get-url", remote).stdout.strip())[0]
    except (Stop, IndexError):
        return ""
    return re.sub(r"^ssh://git@(github|gitlab)\.com/", r"https://\1.com/", url)


def here(path):
    return os.path.isdir(path) and any(n != ".git" for n in os.listdir(path))


def readable(path):
    """Whether git can say which commit of a repo is here."""
    return os.path.exists(path + "/.git") and git("-C", path, "rev-parse", "-q", "--verify", "HEAD^{commit}").returncode == 0


def standins(path):
    """The files of a repo that are only Git LFS's few lines of text where a big file should be."""
    out = []
    for name in git("-C", path, "ls-files", "-z", timeout=None).stdout.split("\0") if os.path.exists(path + "/.git") else []:
        p = os.path.join(path, name)
        if name and os.path.isfile(p) and not os.path.islink(p) and os.path.getsize(p) < 1024:
            with open(p, "rb") as f:
                if f.read(len(LFS)) == LFS:
                    out.append(name)
    return out + cut_off(path, set(out))


def pointer(text):
    """(size, sha256) of the real file a Git LFS stand-in is for."""
    said = dict(line.split(" ", 1) for line in text.splitlines() if " " in line)
    return int(said.get("size", 0)), said.get("oid", "").replace("sha256:", "")


def lfs_file(path, oid):
    """Where Git LFS keeps its own copy of a big file."""
    return os.path.join(path, git("-C", path, "rev-parse", "--git-path", "lfs/objects").stdout.strip(), oid[:2], oid[2:4], oid)


def cut_off(path, known):
    """The big files of a repo that were only half written, because it was stopped in the middle."""
    if not os.path.exists(path + "/.git"):
        return []
    changed = [n for n in git("-C", path, "diff-files", "--name-only", "-z", timeout=None).stdout.split("\0")
               if n and "\n" not in n and n not in known and os.path.isfile(os.path.join(path, n))]
    sizes = git("-C", path, "cat-file", "--batch-check=%(objectsize)", timeout=None,
                stdin="".join(":%s\n" % n for n in changed)).stdout.splitlines() if changed else []
    out = []
    for name, size in zip(changed, sizes):
        text = git("-C", path, "cat-file", "blob", ":" + name).stdout if size.isdigit() and int(size) < 1024 else ""
        if text.startswith(LFS.decode()):
            size, oid = pointer(text)
            p, whole_one = os.path.join(path, name), lfs_file(path, oid)
            if os.path.getsize(p) < size and os.path.isfile(whole_one) and starts_with(whole_one, p):
                out.append(name)
    return out


def starts_with(whole_one, part):
    with open(whole_one, "rb") as a, open(part, "rb") as b:
        for some in iter(lambda: b.read(1 << 20), b""):
            if a.read(len(some)) != some:
                return False
    return True


def mark_lfs(path, files):
    """Has git treat stand-ins as Git LFS files where the repo's .gitattributes forgot them. Returns how to undo that."""
    said = git("-C", path, "check-attr", "-z", "--stdin", "filter", stdin="\0".join(files) + "\0").stdout.split("\0")
    plain = [name for name, value in zip(said[::3], said[2::3]) if value != "lfs"]
    attributes = os.path.join(path, git("-C", path, "rev-parse", "--git-path", "info/attributes").stdout.strip())
    before = read(attributes) if os.path.isfile(attributes) else ""
    if plain:
        os.makedirs(os.path.dirname(attributes), exist_ok=True)
        with open(attributes, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(before + "\n" * (before[-1:] not in ("", "\n")))
            for name in plain:
                name = re.sub(r"([\\*?\[\]])", r"\\\1", name)
                f.write('"/%s" filter=lfs diff=lfs merge=lfs -text\n' % re.sub(r'([\\"])', r"\\\1", name))
    return (lambda: open(attributes, "w", encoding="utf-8").write(before)) if plain else lambda: None


def big_files(tree, path):
    """Gets the files a repo keeps in Git LFS, when they were left out."""
    tree.short.pop(path, None)
    left = first = standins(path)
    if not left:
        return
    say("%s: its big files, from Git LFS (%d)" % (path, len(left)), 1, "m", "↓")
    undo = mark_lfs(path, left)
    half = cut_off(path, set())
    if half:
        git("-C", path, "checkout", "--pathspec-from-file=-", "--pathspec-file-nul", stdin="\0".join(half), timeout=None)
    git("-C", path, "lfs", "install", "--local", "--force", "--skip-repo")
    env = {k: v for k, v in os.environ.items() if k != "GIT_LFS_SKIP_SMUDGE"}
    remote, why = remote_of(tree, path), []
    url = where_is(path, remote)
    ours = [n for n in names_for(path) if url and url != OURS + "/" + n and branches(OURS + "/" + n)]
    for source, site in [([], url.rsplit("/", 1)[0])] + [(["-c", "lfs.url=%s/%s.git/info/lfs" % (OURS, n)], OURS) for n in ours]:
        pull = subprocess.run(["git", "-C", path] + source + ["lfs", "pull", "-I", "", "-X", ""] + [remote] * bool(remote), env=env,
                              stderr=subprocess.PIPE, text=True, errors="replace")
        print()
        left = standins(path)
        if not left:
            return
        why.append(lfs_reason(pull.stderr, shown(site) or "the place it came from"))
    say("%d big files of %s didn't come: %s." % (len(left), path, "; ".join(why)), 1, "y")
    say("They're real files like %s, and a build needs them." % left[0], 1)
    while left and tree.asks:
        folder = ask("If a folder on this computer has them, its path, or Enter to go on:")
        if not folder:
            break
        found = from_folder(path, left, os.path.abspath(os.path.expanduser(folder)))
        left = standins(path)
        say("%d of them found there" % found, 1, "g" if found else "y")
        if found and remote:
            say("To put them online for everyone: git -C %s lfs push --all %s" % (path, remote), 1)
    if left == first:
        undo()
    if left:
        tree.short[path] = len(left)


def from_folder(path, files, folder):
    """Fills stand-ins with the real files from a folder, whatever they are called there. Returns how many."""
    wanted = {pointer(read(os.path.join(path, name))) for name in files}
    sizes = {size for size, _ in wanted}
    for top, _, inside in os.walk(folder):
        for p in (os.path.join(top, n) for n in inside):
            digest = hashlib.sha256()
            try:
                if os.path.islink(p) or not os.path.isfile(p) or os.path.getsize(p) not in sizes:
                    continue
                with open(p, "rb") as f:
                    for part in iter(lambda: f.read(1 << 20), b""):
                        digest.update(part)
                one = os.path.getsize(p), digest.hexdigest()
            except OSError:
                continue
            if one in wanted:
                wanted.remove(one)
                to = lfs_file(path, one[1])
                try:
                    os.makedirs(os.path.dirname(to), exist_ok=True)
                    shutil.copyfile(p, to + ".new")
                    os.replace(to + ".new", to)
                except OSError as e:
                    raise Stop("%s couldn't be copied: %s" % (p, e.strerror))
        if not wanted:
            break
    git("-C", path, "lfs", "checkout", timeout=None)
    return len(files) - len(standins(path))


def whole(tree, path):
    big_files(tree, path)
    if path not in tree.short:
        good(path)


def lfs_reason(said, site):
    """What went wrong with a Git LFS download, in one line."""
    if re.search(r"missing|not found|does not exist|\b404\b|\b410\b", said, re.I):
        return "%s doesn't have the real ones" % site
    if re.search(r"budget|quota|bandwidth|rate limit|\b(402|429|509)\b", said, re.I):
        return "the Git LFS limit of %s is used up" % site
    if re.search(r"authentication|authoriz|credentials|\b40[13]\b", said, re.I):
        return "%s didn't let you in" % site
    lines = [x.strip() for x in said.splitlines() if x.strip()]
    return lines[-1] if lines else "%s has no real ones for them" % site


def get(tree, r, i=1, n=1):
    """Downloads one repo of the list, number i of n."""
    say(("%d of %d  " % (i, n)) * (n > 1) + r.path + ", the rest of it" * (here(r.path) and not r.here), 1, "m", "↓")
    failed = Stop("%s didn't download. The lines above say why" % r.path)
    tree.states.pop(r.path, None)
    if r.here and r.path not in tree.projects:
        if not swap(r.path, r.source):
            raise failed
        whole(tree, r.path)
        return
    new = r.path not in tree.projects or r.source != tree.source_of(r.path)
    old = tree.projects[r.path].get("name", "") if r.here else ""
    aside = set_aside(tree, r.path) if old and old != "%s/%s" % (r.source[0].rsplit("/", 1)[1], r.source[1]) else []
    before = set_list(tree, r.path, r.source) if new else None
    if new:
        tree.phones.add(r.path)
    done = False
    try:
        done = sync(tree, r.path, r.here and not aside)
    finally:
        if not done and aside:
            put_back(aside)
            set_list(tree, r.path, before)
            say("%s is what it was before" % r.path, 1, "y")
    if not done:
        if new and not aside and (before is not None or not here(r.path)):
            set_list(tree, r.path, before)
        raise failed
    tree.load()
    objects = ".repo/project-objects/%s.git" % old
    if aside and os.path.isdir(objects) and ".." not in old and old not in {p.get("name") for p in tree.projects.values()}:
        os.rename(objects, aside_of(r.path) + "/objects")
    throw_away(aside_of(r.path))
    whole(tree, r.path)


def aside_of(path):
    return "%s/replaced-%s" % (OLD, path.replace("/", "_"))


def throw_away(folder):
    if os.path.isdir(folder):
        shutil.rmtree(folder)
        if not os.listdir(OLD):
            os.rmdir(OLD)


def set_aside(tree, path):
    """Moves a repo out of the way when another one takes its place. Returns [(where it was, where it is)]."""
    inside = next((q for q in tree.projects if q.startswith(path + "/") and here(q)), None)
    if inside:
        raise Stop("%s stays, because %s is in it" % (path, inside))
    throw_away(aside_of(path))
    os.makedirs(aside_of(path))
    moves = [(f, "%s/%d" % (aside_of(path), i)) for i, f in enumerate([path, ".repo/projects/%s.git" % path]) if os.path.lexists(f)]
    for was, now in moves:
        os.rename(was, now)
    return moves


def put_back(moves):
    for was, now in moves:
        if os.path.isdir(was) and not os.path.islink(was):
            shutil.rmtree(was)
        os.makedirs(os.path.dirname(was), exist_ok=True)
        os.rename(now, was)
    throw_away(os.path.dirname(moves[0][1]))


# ---- Asking -------------------------------------------------------------------------------------

def label(source, path=""):
    account, repo, branch = source
    return "%s%s, branch %s" % (shown(account), "" if repo in names_for(path) else "/" + repo, branch)


def show_here(tree, r, indent, brief=False):
    """Prints how a repo that's here is doing."""
    text, note, fix = r.state
    say(r.path, indent, "y" if note or r.big else "g",
        "↑" if fix else "↓" if r.big else "✗" if r.gone or kernel_gone(tree, r.path) else "✔")
    if not brief:
        say("here already" + (", from " + text if text else ""), indent + 2, "d")
    if note:
        say(note, indent + 2, "y")
    if r.big:
        say("%d of its big files from Git LFS aren't here yet" % r.big, indent + 2, "y")


def show(tree, plan, jobs):
    """Prints the list, with what each repo is, who it's for and where it comes from."""
    print()
    say("What %s need%s" % (names(jobs), "s" * (len(jobs) == 1)), 1, "b")
    for i, r in enumerate(plan.values(), 1):
        only = "" if len(r.codes) == len(jobs) else ", only for " + names(r.codes)
        say("%d  %s%s" % (i, r.kind, only), 1)
        if r.source and r.source != LEAVE:
            say(r.path, 4, "m", "↓")
            say("%s %s" % ("change to" if r.here else "from", label(r.source, r.path)), 6)
            if r.why and r.kind in ("Shared tree", "Hardware", "Extra"):
                say("asked for by " + r.why, 6, "d")
        elif r.here:
            show_here(tree, r, 4)
        else:
            say(r.path, 4, "y", "✗")
            old, what = r.options[0] if r.options and r.source != LEAVE else (None, "")
            say("left out" + (": online there's only %s (%s)" % (label(old, r.path), what) if old else
                              "" if r.source == LEAVE else ": not found online"), 6, "y")
            if r.why:
                say("asked for by " + r.why, 6, "d")
        if r.note and r.source != LEAVE:
            say(r.note, 6, "d")
    print()


def change(tree, r, accounts, picks):
    """Asks where one repo should come from."""
    stuck = fixed(tree, r.path) if r.here else ""
    if stuck:
        bad("%s stays: %s" % (r.path, stuck))
        return
    print()
    say("Where should %s come from?" % r.path, 1, "b")
    options = r.options if r.options and r.path not in tree.projects else choices(tree, r.path, accounts, r.codes)
    url, branch = where(tree, r.path) if r.here else ("", "")
    now = picks.get(r.path) or (tuple(url.rsplit("/", 1)) + (branch,) if url else None)
    rows = [(label(s, r.path), "it's this one now" if s == now else why) for s, why in options]
    rows += [("Somewhere else", "a GitHub name, a link or a folder"), ("Keep what's here", "") if r.here else ("Leave it out", "")]
    n = pick(rows)
    if n < len(options):
        picks[r.path] = options[n][0]
    elif n == len(options):
        text = ask("Name, link or folder, and a branch if you like:")
        found = somewhere(tree, r.path, text)
        if found:
            picks[r.path] = found
    elif r.here:
        picks.pop(r.path, None)
    else:
        picks[r.path] = LEAVE


def somewhere(tree, path, text):
    try:
        return find_at(tree, path, text) if text else None
    except Stop as e:
        bad(str(e))
        return None


def add_one(tree, picks):
    """Asks for a repo that isn't on the list."""
    path = ask("Which folder does it go in, like hardware/xiaomi:").strip("/")
    if not re.fullmatch(r"(device|vendor|kernel|hardware)(/[\w.+-]+)+", path) or ".." in path:
        bad("that has to start with device/, vendor/, kernel/ or hardware/")
    elif tree.has(path) or tree.project(path):
        bad("%s is in the tree already" % path)
    else:
        source = somewhere(tree, path, ask("Where from? A GitHub name, a link or a folder:"))
        if source:
            picks[path] = source
            tree.added.add(path)


def phones_here(tree):
    """The phones that are here. A device tree can be for several: then it's the ones that were asked for or have vendor files."""
    out, got, no = [], noted("phones"), noted("without")
    for top in sorted({os.path.dirname(p) for p in glob.glob("device/*/*/alch3my_*.mk")}):
        codes = phones_in(tree, top)
        out += [c for c in codes if c in got or here(vendor_of(top, c))] or [c for c in codes if c not in no] or codes
    return out


def vendor_of(top, code):
    return "vendor/%s/%s" % (top.split("/")[1], code)


def which_phones(tree):
    """Asks for the phone when none was named."""
    known = re.findall(r"^\s+([a-z0-9]+)$", read(VARS + "pixels"), re.M) if os.path.isfile(VARS + "pixels") else []
    on_disk = phones_here(tree)
    every = list(dict.fromkeys(sorted(on_disk) + known + [c for c in places()[0] if "/" not in c]))
    say("Which phone?", 1, "b")
    for i, code in enumerate(every, 1):
        say("%2d) %s%s" % (i, title(code), "  here already" if code in on_disk else ""), 1)
    while True:
        words, out = re.split(r"[\s,]+", ask("Numbers, names or codenames, any phone:")), []
        try:
            while words and words[0]:
                code = take_name(words, alone=False)
                w = "" if code else words.pop(0).lower()
                if w in ("q", "quit"):
                    raise KeyboardInterrupt
                if w.isdigit() and 1 <= int(w) <= len(every):
                    code = every[int(w) - 1]
                elif re.fullmatch(r"[a-z][a-z0-9_]*", w):
                    code = did_you_mean(w)
                elif not code:
                    raise Stop("%s isn't on the list" % w)
                out.append(code)
        except Stop as e:
            bad(str(e))
            continue
        if out:
            return list(dict.fromkeys(out))


def did_you_mean(code):
    """The codename, or the one that was meant when it's a typo."""
    close = "" if code in known_phones() else close_to(code, known_phones())
    answer = ask("There's no %s on the list. Did you mean %s? [Y/n]:" % (code, title(close))).lower() if close else "n"
    if answer in ("q", "quit"):
        raise Stop("nothing was changed")
    return close if answer in ("", "y", "yes") else code


def find_phone(tree, code, accounts, typed, yes):
    """(device tree, its source or None when it's here) of a phone. typed: {account: its repo or ""} when one was named."""
    mine = sorted(glob.glob("device/*/*/alch3my_%s.mk" % code))
    if mine:
        return os.path.dirname(mine[0]), None
    wanted = "|".join(filter(None, [code, family_of(code)]))
    waiting = [p for p in tree.projects if re.match(r"device/[^/]+/(%s)$" % wanted, p) and not tree.has(p)]
    if waiting:
        return waiting[0], tree.source_of(waiting[0])
    say("Looking for %s online ..." % title(code), 1, "d")
    for path in places()[0] if not typed else []:
        source = next(iter(listed(tree, path)), (None,))[0] if re.match(r"device/[^/]+/(%s)$" % wanted, path) else None
        if source and os.path.isfile("%s/alch3my_%s.mk" % (tree.look_into(source), code)):
            return path, source
    given = {**dict([owner(places()[0][code][0])] if code in places()[0] else []), **typed}
    while True:
        found = find_online(tree, code, looks(accounts, [code]), given)
        if found and found[1][2] in (tree.branch, tree.base):
            return found
        if found:
            bad("%s has %s only for an older Android version: %s" % (shown(found[1][0]), code, found[1][2]))
            if not yes and ask("Get it anyway, to bring it up yourself? [y/N]:").lower() in ("y", "yes"):
                return found
        else:
            close = "" if code in known_phones() else close_to(code, known_phones())
            bad("no device tree for %s (one with alch3my_%s.mk) in %s%s" % (code, code, names(map(shown, looks(accounts, [code]))),
                                                                            ". Did you mean %s?" % close if yes and close else ""))
        text = "" if yes else ask("Where is it? A GitHub name, a link or a folder, Enter to stop:")
        if text.lower() in ("", "q", "n", "no"):
            raise Stop("nothing was changed")
        repo = look_first(accounts, text)
        given[accounts[0]] = repo


def look_first(accounts, text):
    """Puts an account at the front. Returns the repo's name when it was a link to a device tree."""
    account, repo = owner(address(text)[0])
    if account in accounts:
        accounts.remove(account)
    accounts.insert(0, account)
    return repo


def ask_shared(tree, jobs, accounts):
    """Asks for the other phones that use the same device tree. A no is remembered."""
    no, got = noted("without") - set(jobs), noted("phones")
    for top in dict.fromkeys(t for t, _ in jobs.values()):
        mine = [c for c in jobs if jobs[c][0] == top]
        others = [c for c in phones_in(tree, top) if c not in jobs and c not in no | got and not here(vendor_of(top, c))]
        if not others:
            continue
        print()
        say("The device tree of %s is for %s too:" % (names(map(title, mine)), "these" if len(others) > 1 else "this one"))
        have = {p for c in mine for p in Makefiles(c, tree, top).look(top)}
        for i, c in enumerate(others, 1):
            say("%d) %s" % (i, title(c)), 3)
            more = [p for p in Makefiles(c, tree, top).look(top) if p not in have and not tree.has(p)]
            if more:
                say("also downloads " + names(more), 6, "d")
        numbers = [str(i) for i in range(1, len(others) + 1)]
        question = "Enter = only %s. %s too:" % (names(mine), "%s or all = those" % ", ".join(numbers) if others[1:] else "1 = that one")
        while True:
            wanted, words = [], re.split(r"[\s,]+", ask(question).lower())
            for w in words:
                wanted += others if w in ("all", "y", "yes") else [others[int(w) - 1]] if w in numbers else [w] if w in others else []
            if "q" in words or "quit" in words:
                raise Stop("nothing was changed")
            wrong = [w for w in words if w not in numbers + others + ["", "all", "y", "yes", "n", "no", "and"]]
            if not wrong:
                break
            bad("%s isn't one of them" % names(wrong))
        for c in wanted:
            jobs[c] = (top, jobs[mine[0]][1])
        left = [c for c in others if c not in wanted]
        if left:
            no |= set(left)
            say("It won't ask about %s again. If you want one later: getphone %s" % (names(left), left[0]), 1, "d")
    if no != noted("without"):
        set_conf("without", " ".join(sorted(no)))


def ask_each(repos):
    """Asks for each repo whether to add it. Returns the ones that stay out."""
    out = []
    say("Enter or y adds it, n leaves it out, a adds all the rest")
    for r in repos:
        a = ""
        while a not in ("y", "yes", "n", "no", "a", "all"):
            a = ask("Add %s? [Y/n/a]:" % r.path).lower() or "y"
            if a in ("q", "quit"):
                raise Stop("nothing was changed")
        if a[0] == "a":
            break
        if a[0] == "n":
            out.append(r)
    return out


def settle(tree, jobs, accounts, picks, yes):
    """Shows the list until it's right. Returns it."""
    before, first = None, dict(picks)
    while True:
        try:
            plan, made = make_plan(tree, jobs, accounts, picks)
        except Stop as e:
            if not before:
                raise
            bad(str(e))
            picks.clear()
            picks.update(before[0])
            accounts[:] = before[1]
            continue
        show(tree, plan, jobs)
        free = shutil.disk_usage(".").free / 1e9
        if free < 15 and any(r.source and r.source != LEAVE for r in plan.values()):
            bad("only %d GB free here. Kernels and vendor files can need several" % free)
        if yes:
            return plan, made
        todo = [str(i) for i, r in enumerate(plan.values(), 1) if r.source and r.source != LEAVE]
        new = [r for r in plan.values() if r.source and r.source != LEAVE and picks.get(r.path) == first.get(r.path)]
        old = any(r.here and not r.source and r.state[2] for r in plan.values())
        big = [str(i) for i, r in enumerate(plan.values(), 1) if r.here and not r.source and r.big]
        enter = ["get %s%s" % (names(todo), ", y/n for each" * bool(new))] * bool(todo)
        enter += ["get the big files of %s" % names(big)] * bool(big)
        say("Enter  " + (", then ".join(enter) or "nothing to get, go on"), 1)
        if old:
            say("u      update the ones with ↑", 1)
        say("1-%d    get that one from somewhere else" % len(plan), 1)
        say("name   or a link: look there first, for all", 1)
        say("a      add another repo", 1)
        say("q      stop", 1)
        before = dict(picks), list(accounts)
        while (picks, accounts) == before:
            a = ask(">")
            if not a:
                for r in ask_each(new) if new else []:
                    r.source = picks[r.path] = LEAVE
                return plan, made
            answer(tree, plan, a, accounts, picks)


def answer(tree, plan, a, accounts, picks):
    """Does what was typed under the list."""
    if a.lower() in ("q", "quit", "n", "no"):
        raise Stop("nothing was changed")
    if a.lower() == "a":
        add_one(tree, picks)
    elif a.lower() == "u":
        picks.update({r.path: r.state[2] for r in plan.values() if r.here and not r.source and r.state[2]})
    elif a.isdigit() and 1 <= int(a) <= len(plan):
        change(tree, list(plan.values())[int(a) - 1], accounts, picks)
    elif a.isdigit() or len(a) == 1:
        bad("%s isn't one of the choices" % a)
    else:
        one = next((r for r in plan.values() if re.sub(r".*/|(\.git)?/*$", "", a.split()[0]) in names_for(r.path)), None)
        stuck = one and one.here and fixed(tree, one.path)
        if not one:
            look_there(accounts, a)
        elif stuck:
            bad("%s stays: %s" % (one.path, stuck))
        else:
            source = somewhere(tree, one.path, a)
            if source:
                picks[one.path] = source


def look_there(accounts, text):
    """Looks in an account first from now on, and in every later run too when that's wanted."""
    before = list(accounts)
    try:
        look_first(accounts, text)
        if branches(address(text)[0]) is None and accounts[0].startswith("https://github.com/") and web(accounts[0])[0] == 404:
            raise Stop("there's no %s on GitHub" % text)
    except Stop as e:
        accounts[:] = before
        bad(str(e))
        return
    if ask("Always look in %s first? [y/N]:" % shown(accounts[0])).lower() in ("y", "yes"):
        set_conf("from", accounts[0])


def set_conf(what, *values):
    """Puts lines in .repo/getphone.conf, instead of the ones it had."""
    values = [v for v in values if v]
    if not values and not os.path.isfile(CONF):
        return
    lines = [l for l in read(CONF).splitlines() if l.split(" ", 1)[0] != what] if os.path.isfile(CONF) else []
    with open(CONF + ".new", "w", encoding="utf-8") as f:
        f.write("".join(l + "\n" for l in ["%s %s" % (what, v) for v in values] + lines))
    os.replace(CONF + ".new", CONF)


def noted(what):
    """The codenames in a line of .repo/getphone.conf: phones (got them) or without (turned down)."""
    lines = read(CONF).splitlines() if os.path.isfile(CONF) else []
    return {c for l in lines if l.startswith(what + " ") for c in l.split("#", 1)[0].split()[1:]}


def settings(tree):
    """(accounts to look in first, {path: source}) from .repo/getphone.conf."""
    first, picks = [], {}
    for line in read(CONF).splitlines() if os.path.isfile(CONF) else []:
        what, _, where = line.split("#", 1)[0].strip().partition(" ")
        if what == "from" and where.strip():
            first.append(address(where)[0])
        elif "/" in what and where.strip() and not tree.has(what):
            source = find_at(tree, what, where)
            if source:
                picks[what] = source
    return first, picks


def ask_depth(tree):
    """Asks whether to get only the newest commit of every repo. The answer is what Enter means the next time."""
    if git("config", "-f", ".repo/manifests.git/config", "repo.depth").stdout.strip():
        say("Your source was set up with repo init --depth, so these come without their history too", 1, "d")
        return
    last = "n" if "no" in noted("depth") else "y"
    say("With clone-depth=1 you get only the newest commit of each repo: smaller and faster. Without it you get the whole "
        "history too.")
    answer = ""
    while answer not in ("y", "yes", "n", "no"):
        answer = ask("Use clone-depth=1? [%s]:" % ("Y/n" if last == "y" else "y/N")).lower() or last
        if answer in ("q", "quit"):
            raise Stop("nothing was changed")
    tree.depth = answer[0] == "y"
    set_conf("depth", "yes" if tree.depth else "no")


def ask_lunch(codes):
    """Asks whether to run lunch, and leaves the answer for the getphone in envsetup.sh to run."""
    answer = os.environ.get("GETPHONE_LUNCH")
    if not answer:
        say("This terminal still has the old getphone. Run . build/envsetup.sh once.", 1, "d")
        return 3
    print()
    code = codes[0]
    if len(codes) > 1:
        say("Lunch one of them now?")
        n = pick([(title(c), "") for c in codes] + [("No", "")], len(codes) + 1)
        if n == len(codes):
            return 0
        code = codes[n]
    elif ask("Lunch %s now? [y/N]:" % code).lower() not in ("y", "yes"):
        return 0
    kinds = [("user", "for a release"), ("userdebug", "for testing, with root for adb"), ("eng", "for debugging")]
    kind = kinds[pick(kinds)][0]
    with open(answer, "w", encoding="utf-8") as f:
        f.write("%s %s" % (code, kind))
    return 0


def usage():
    head = read(os.path.abspath(__file__)).split("SPDX-License-Identifier: Apache-2.0\n#\n", 1)[1]
    for line in head.split("\nimport ", 1)[0].splitlines():
        print(" " + line[2:])


def ours_too(tree, path):
    """Whether Alch3myOS-Devices has a repo as well, or can't be asked."""
    try:
        return any(tree.branch in (have or []) for have in together(lambda n: branches(OURS + "/" + n), names_for(path)))
    except Stop:
        return True


def for_everyone(tree, jobs, chosen):
    """Prints what to put in the shared list, when a phone came from a place that others can't know."""
    lines = []
    for code, (top, _) in jobs.items():
        source = tree.source_of(top)
        if not source or fits(source, top, [code]) or source[0].startswith("file:") or ours_too(tree, top):
            continue
        lines.append("%s  %s" % (code, shown(source[0]) if "https://github.com/" in source[0] else source[0]))
        for path, (account, repo, branch) in chosen.items():
            if account != source[0] and not account.startswith("file:"):
                line = "%s  %s/%s" % (path, account.replace("https://github.com/", ""), repo)
                lines.append(line + ("  " + branch) * (branch not in (tree.branch, tree.base)))
    if lines:
        say("So that others who build it get asked nothing, put this in %s:" % SHARED)
        print("".join("   %s\n" % l for l in dict.fromkeys(lines)))


def verdict(tree, plan, jobs, made, more=""):
    """Says what is still missing. Returns whether a build has the kernel and all the big files it needs."""
    left = [r.path for r in plan.values() if r.source == LEAVE or not r.here and not r.source]
    kernel = [p for p in left if p in tree.kernels]
    if kernel:
        it = "them" if len(kernel) > 1 else "it"
        bad("Missing: %s. A build needs %s, so get %s before you build" % (names(kernel), it, it))
    if len(left) > len(kernel):
        bad("Missing: %s. The build says if it's really needed" % names(p for p in left if p not in kernel))
    for path, n in tree.short.items():
        bad("%s isn't whole: %d of its big files are missing, and a build needs them" % (path, n))
    empty = [p for p in plan if p not in left and kernel_gone(tree, p)]
    for path in empty:
        bad("%s has no kernel in it (%s), and a build needs it" % (path, tree.kernels[path]))
    if not left and not tree.short and not empty:
        good("%s: everything is here%s" % (names(jobs), more))
    for code, files in made.items():
        if os.path.isfile(VARS + code) and any(p.endswith("-images") and not here(p) for p in files.optional):
            say("Before you build, get its stock images from Google: pixel-update %s --images-only" % code)
    if any(f.vars.get("ALCH3MY_BUILD_TYPE", "").upper() == "OFFICIAL" for f in made.values()) and not os.path.isfile(KEYS):
        say("It's marked OFFICIAL, so the build also wants signing keys in %s. Those are private, not a repo to download."
            % os.path.dirname(KEYS))
    return not (tree.short or empty or kernel)


# ---- check, update, remove ----------------------------------------------------------------------

def jobs_here(tree, codes):
    """{code: (its device tree, None)} of phones that are here, all of them when none was named."""
    out = {}
    for code in codes or phones_here(tree):
        mine = sorted(glob.glob("device/*/*/alch3my_%s.mk" % code))
        if not mine:
            close = close_to(code, phones_here(tree))
            raise Stop("%s isn't here. %s" % (code, "Did you mean %s?" % close if close else "getphone %s gets it" % code))
        out[code] = os.path.dirname(mine[0]), None
    if not out:
        raise Stop("no phone is here yet. getphone PHONE gets one")
    say("⚗  " + names(map(title, out)), 1, "m")
    print()
    return out


def check_list(tree, plan, jobs):
    """Says which other repos of the source's list aren't on disk, or can't be read by git."""
    rest = [p for p in tree.projects if p not in plan]
    gone = [p for p, ok in zip(rest, together(readable, rest)) if not ok]
    if len(gone) > 5:
        bad("%d other repos on your source's list aren't here or are damaged, like %s. To get them: repo sync"
            % (len(gone), names(gone[:2])))
        return
    others = {c: (os.path.dirname(glob.glob("device/*/*/alch3my_%s.mk" % c)[0]), None) for c in phones_here(tree) if c not in jobs}
    theirs = make_plan(tree, others, [OURS], {}, look=False)[0] if gone else {}
    for p in gone:
        codes = theirs[p].codes if p in theirs and p in tree.phones else []
        bad("%s %s%s" % (p, "is damaged: git can't read it" if here(p) else "is on your source's list, but it isn't here",
                         ". It isn't for %s" % names(jobs) if codes else ""))
        say("To get it%s: %s%s" % (" again" * here(p), "getphone " + codes[0] if codes else "repo sync -c " + p,
                                   ". To take it off the list: getphone remove " + " ".join(codes) if codes and not here(p) else ""), 3)


def check(tree, codes, yes):
    """Says whether everything the phones need is here, whole and the newest."""
    jobs = jobs_here(tree, codes)
    plan, made = make_plan(tree, jobs, [OURS], {}, look=False)
    look_at(tree, plan)
    for r in plan.values():
        if r.here:
            show_here(tree, r, 1, brief=True)
        else:
            say(r.path, 1, "y", "✗")
            say("not here" + (", asked for by " + r.why if r.why else ""), 3, "y")
        if r.big:
            tree.short[r.path] = r.big
    print()
    behind = [r.path for r in plan.values() if r.behind]
    newer = [r.path for r in plan.values() if r.state[2]]
    unsure = [r.path for r in plan.values() if r.here and r.behind is None]
    ready = verdict(tree, plan, jobs, made, "" if behind or unsure else ", and it's the newest")
    for r in plan.values():
        if r.gone:
            bad("%s: %s deleted. To see which: git -C %s status" % (r.path, count(r.gone, "file"), r.path))
    lost = [c for c in jobs if any(c in r.codes and (not r.here or r.big) for r in plan.values())]
    if lost:
        say("To get what's missing: getphone " + " ".join(lost))
    if newer:
        say("There's something newer for %s. To get it: getphone update" % names(newer))
    if unsure:
        say("It couldn't be seen online whether %s %s the newest." % (names(unsure), "are" if len(unsure) > 1 else "is"), 1, "d")
    check_list(tree, plan, jobs)
    return int(not ready or bool(lost) or any(r.gone for r in plan.values()))


def update(tree, codes, yes):
    """Gets the newest of what the phones need, and says what changed."""
    jobs, start, failed = jobs_here(tree, codes), time.time(), []
    plan, made = make_plan(tree, jobs, [OURS], {}, look=False)
    look_at(tree, plan)
    todo = [r for r in plan.values() if r.here and (r.state[2] or r.big)]
    for i, r in enumerate(todo, 1):
        before, r.source = git("-C", r.path, "rev-parse", "HEAD").stdout.strip(), r.state[2]
        try:
            if r.source:
                get(tree, r, i, len(todo))
                news(r.path, before)
            else:
                whole(tree, r.path)
        except Stop as e:
            bad(str(e))
            failed.append(r.path)
        r.source = None
    print()
    unsure = [r.path for r in plan.values() if r.here and r.behind is None]
    for r in plan.values():
        if r.behind and r not in todo:
            bad("%s: %s" % (r.path, r.state[1]))
    if unsure:
        bad("It couldn't be seen online whether there's something newer for %s" % names(unsure))
    done = len(todo) - len(failed)
    if done:
        same = sum(r.behind is False and r not in todo for r in plan.values())
        say("%d updated%s. It took %s" % (done, ", %d had nothing new" % same if same else "", took(start)), 1, "b")
    elif not failed and all(r.behind is False for r in plan.values() if r.here):
        good("Nothing new: %s" % names(jobs))
    if todo:
        plan, made = make_plan(tree, jobs, [OURS], {}, look=False)
    note_shared(tree, plan)
    left = [r for r in plan.values() if not r.here]
    if left:
        bad("Not here: %s. To get %s: getphone %s" % (names(r.path for r in left), "them" if left[1:] else "it",
                                                      " ".join(c for c in jobs if any(c in r.codes for r in left))))
    if failed:
        raise Stop("%s didn't download. What's here stays, so run getphone update again" % names(failed))
    return int(bool(tree.short or left or unsure))


def news(path, before):
    """Says what came in with an update."""
    if git("-C", path, "rev-parse", "--is-shallow-repository").stdout.strip() == "true":
        say("newest change: " + git("-C", path, "log", "-1", "--format=%s").stdout.strip(), 3, "d")
        return
    new = git("-C", path, "log", "--no-merges", "--format=%s", before + "..HEAD").stdout.splitlines()
    for line in new[:8]:
        say(line, 3, "d", "•")
    if new[8:]:
        say("and %d more" % len(new[8:]), 5, "d")


def remove(tree, codes, yes):
    """Takes phones out again, with the repos that no other phone here uses."""
    have = phones_here(tree)
    named = {p: c for p in tree.phones for c in codes if c in p.split("/")}
    for c in codes:
        if c not in have and c not in named.values():
            close = close_to(c, have)
            raise Stop("%s isn't here, so there's nothing to take out%s" % (c, ". Did you mean %s?" % close if close else ""))
    rest = [c for c in have if c not in codes]

    def uses(some):
        jobs = {c: (os.path.dirname(glob.glob("device/*/*/alch3my_%s.mk" % c)[0]), None) for c in some}
        plan, made = make_plan(tree, jobs, [OURS], {}, look=False)
        return list(plan) + [p for f in made.values() for p in f.optional]

    theirs, others = uses([c for c in codes if c in have]) + list(named), uses(rest)
    out = [p for p in dict.fromkeys(theirs if rest else theirs + sorted(tree.phones)) if p in tree.phones and p not in others]
    inside = {p: q for p in out for q in tree.projects if q not in out and here(q)
              and (q + "/").startswith(os.path.normpath(p) + "/") | (os.path.normpath(p) == ".")}
    out = [p for p in out if p not in inside]
    stay = [p for p in dict.fromkeys(theirs) if p in others and here(p)]
    own = [p for p in dict.fromkeys(theirs) if p not in tree.phones and p not in others and p not in tree.projects and here(p)]
    say("⚗  Taking out " + names(map(title, codes)), 1, "m")
    print()

    def note():
        trees = {c for c in codes if glob.glob("device/*/*/alch3my_%s.mk" % c)}
        set_conf("without", " ".join(sorted(noted("without") | trees)))
        set_conf("phones", " ".join(sorted(noted("phones") - set(codes))))

    for p, q in inside.items():
        bad("%s stays, because %s is in it" % (p, q))
    if not out:
        note()
        good("%s: taken out. There's nothing to delete%s" % (names(codes), ": %s use%s all of it" % (
            names(rest), "s" * (len(rest) == 1)) if stay else ""))
        return 0
    stuck = [(p, own_work(p)) for p in out if here(p)]
    for p, why in stuck:
        if why:
            bad("%s: %s" % (p, why))
    if any(why for _, why in stuck):
        if any(why and not readable(p) for p, why in stuck):
            say("getphone %s repairs what's damaged. After that it can be taken out" % " ".join(codes))
        raise Stop("nothing was deleted, because that work would be lost")

    used = {q.get("name") for p, q in tree.projects.items() if p not in out}
    folders, total = {}, 0
    for p in out:
        name = tree.projects[p].get("name") if p in tree.projects else ""
        hidden = [".repo/projects/%s.git" % p] + [".repo/project-objects/%s.git" % name] * bool(name and name not in used)
        folders[p] = [f for f in [p] + hidden if os.path.lexists(f)]
        n = sum(map(space, folders[p]))
        total += n
        say("%s, %s" % (p, size(n)), 1, "y", "✗")
    if stay:
        say("%s stay%s, because %s use%s %s" % (names(stay), "s" * (len(stay) == 1), names(rest), "s" * (len(rest) == 1),
                                                "it" if len(stay) == 1 else "them"), 1, "d")
    if own:
        say("%s stay%s too: getphone didn't download %s" % (names(own), "s" * (len(own) == 1), "it" if len(own) == 1 else "them"), 1, "d")
    if not yes and ask("Delete %s and free %s? [y/N]:" % (count(len(out), "repo"), size(total))).lower() not in ("y", "yes"):
        raise Stop("nothing was deleted")

    trash = "%s/removing-%s" % (OLD, time.strftime("%Y%m%d-%H%M%S"))
    os.makedirs(trash)
    for p in out:
        for i, folder in enumerate(folders[p]):
            os.rename(folder, "%s/%s-%d" % (trash, p.replace("/", "_"), i))
        set_list(tree, p, None)
        up = os.path.dirname(p)
        while "/" in up and os.path.isdir(up) and not os.listdir(up):
            os.rmdir(up)
            up = os.path.dirname(up)
    for old in glob.glob(OLD + "/removing-*"):
        shutil.rmtree(old)
    if not os.listdir(OLD):
        os.rmdir(OLD)
    tree.load()
    note()
    good("%s: taken out, %s free again" % (names(codes), size(total)))
    return 0


def space(folder):
    """How much a folder takes on the disk."""
    if os.path.islink(folder):
        return 0
    return sum(os.lstat(os.path.join(top, f)).st_blocks * 512 for top, _, files in os.walk(folder) for f in files)


COMMANDS = {"check": check, "update": update, "remove": remove}


def read_args(argv, ours):
    """([codenames], where to look) from what was typed. ours: only phones that are here will do."""
    words = [w for a in argv for w in (a.split() if a.split()[0].lower() in makers() else [a])]
    codes, where = [], ""
    while words:
        code = take_name(words)
        w = "" if code else words.pop(0)
        if code or ours or not codes or w == w.lower() and w in known_phones():
            codes.append(code or w.lower())
        elif where:
            raise Stop("%s and %s: only one of them can be where to look" % (where, w))
        else:
            where = w
    for code in codes:
        if not re.fullmatch(r"[a-z0-9][a-z0-9_]*", code):
            raise Stop("%s isn't a codename (like tokay)" % code)
    return list(dict.fromkeys(codes)), where


def main(argv):
    yes = any(a in ("-y", "--yes") for a in argv)
    argv = [a for a in argv if a not in ("-y", "--yes") and a.strip()]
    if argv and argv[0] in ("-h", "--help", "help"):
        usage()
        return 0
    command = argv.pop(0) if argv and argv[0] in COMMANDS else ""
    if not command and argv and argv[0] not in known_phones() and close_to(argv[0], COMMANDS):
        raise Stop("there's no getphone %s. Did you mean getphone %s?" % (argv[0], close_to(argv[0], COMMANDS)))
    codes, where = read_args(argv, bool(command))
    if not codes and (yes and not command or command == "remove"):
        raise Stop("%s needs the phone's codename" % (command or "-y"))

    with tempfile.TemporaryDirectory(prefix="getphone-") as temp:
        tree = Tree(temp)
        tree.asks = not yes
        if command:
            print()
            return COMMANDS[command](tree, codes, yes)
        first, picks = settings(tree)
        accounts = list(dict.fromkeys(first + [LISTED, OURS]))
        repo = look_first(accounts, where) if where else ""
        typed = {accounts[0]: repo} if where else {}
        print()
        codes = [c if yes else did_you_mean(c) for c in codes] or which_phones(tree)
        say("⚗  " + names(map(title, codes)), 1, "m")
        jobs = {code: find_phone(tree, code, accounts, typed, yes) for code in codes}
        if not yes:
            for top, source in jobs.values():
                if source:
                    tree.coming[top] = tree.look_into(source)
            ask_shared(tree, jobs, accounts)
        came, failed, spent, chosen = {}, [], 0, {}
        if yes and noted("depth"):
            tree.depth = "yes" in noted("depth")
        for _ in range(4):
            plan, made = settle(tree, jobs, accounts, picks, yes)
            start = time.time()
            todo = [r for r in plan.values() if r.source and r.source != LEAVE]
            if not yes and tree.depth is None and any(tree.source_of(r.path) != r.source and not (r.here and r.path not in tree.projects)
                                                      for r in todo):
                ask_depth(tree)
                start = time.time()
            for i, r in enumerate(todo, 1):
                try:
                    get(tree, r, i, len(todo))
                    came[r.path] = "updated" if r.here else "new"
                    if r.path in picks:
                        chosen[r.path] = r.source
                    picks.pop(r.path, None)
                except Stop as e:
                    bad(str(e))
                    failed.append(r.path)
            for r in plan.values():
                if r.here and not r.source and r.big:
                    whole(tree, r.path)
                    came.setdefault(r.path, "completed")
                    tree.states.pop(r.path, None)
            spent += time.time() - start
            if failed:
                break
            jobs = {c: (top, None) for c, (top, _) in jobs.items()}
            if not todo:
                break
            known = set(plan)
            plan, made = make_plan(tree, jobs, accounts, picks)
            if not any(r.source and r.source != LEAVE for p, r in plan.items() if p not in known):
                break
            say("What came in needs more.")

    print()
    if came:
        parts = [(list(came.values()).count(what), what) for what in ("new", "updated", "completed")]
        parts += [(sum(r.here and p not in came for p, r in plan.items()), "already here"),
                  (sum(r.source == LEAVE for r in plan.values()), "left out"),
                  (sum(not r.here and p not in came and r.source != LEAVE for p, r in plan.items()), "missing")]
        say("%s. It took %s" % (", ".join("%d %s" % x for x in parts if x[0]), took(time.time() - spent)), 1, "b")
    if failed:
        raise Stop("%s didn't download. What's here stays, so run getphone again" % names(failed))
    if git("-C", ".repo/repo", "diff", "--quiet", "HEAD").returncode == 1:
        say("Files of the repo tool itself were changed, so a normal repo sync stops when it wants to update. "
            "To put that right: git -C .repo/repo stash", 1, "y")
    for code, (top, _) in jobs.items():
        if not here(top):
            raise Stop("%s was left out, and %s can't be built without it. getphone %s asks again" % (top, code, code))
        if not os.path.isfile("%s/alch3my_%s.mk" % (top, code)):
            raise Stop("%s is here, but it has no alch3my_%s.mk: this ROM can't build it until it has one" % (top, code))
    set_conf("phones", " ".join(sorted(noted("phones") | set(jobs))))
    if noted("without") & set(jobs):
        set_conf("without", " ".join(sorted(noted("without") - set(jobs))))
    note_shared(tree, plan)
    ready = verdict(tree, plan, jobs, made)
    if came:
        for_everyone(tree, jobs, chosen)
    return int(not ready) if yes else ask_lunch(list(jobs))


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        print("\n Stopped. What's here stays, so run getphone again any time.")
        sys.exit(130)
    except Stop as e:
        say("STOPPED: %s" % e, 1, "y")
        sys.exit(1)
