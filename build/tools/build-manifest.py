#!/usr/bin/env python3
#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
# Prints the manifest of this source with the commit of every repo, for the build. A repo that isn't in the source,
# like another phone's vendor files, or that git can't read is left out.

import concurrent.futures
import os
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

REPO = [sys.executable, ".repo/repo/repo", "manifest"]


def manifest(*args):
    return subprocess.run(REPO + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def wrong(path):
    """Why a repo has no commit to list, or ""."""
    if not os.path.isdir(path):
        return "it isn't in your source"
    head = ["git", "-C", path, "rev-parse", "--verify", "--quiet", "HEAD^{commit}"]
    return "" if os.path.exists(path + "/.git") and subprocess.run(head, capture_output=True).returncode == 0 else "git can't read it"


def main():
    done = manifest("-r")
    if done.returncode:
        everything = manifest()
        root = ET.fromstring(everything.stdout) if everything.returncode == 0 else ET.Element("manifest")
        projects = root.findall("project")
        paths = [p.get("path") or p.get("name") for p in projects]
        with concurrent.futures.ThreadPoolExecutor(8) as pool:
            gone = {path: (p, why) for path, p, why in zip(paths, projects, pool.map(wrong, paths)) if why}
        if 0 < len(gone) < len(projects):
            for p, _ in gone.values():
                root.remove(p)
            with tempfile.TemporaryDirectory() as temp:
                ET.ElementTree(root).write(temp + "/default.xml", encoding="UTF-8", xml_declaration=True)
                done = manifest("-r", "--no-local-manifests", "-m", temp + "/default.xml")
        if done.returncode:
            sys.stderr.buffer.write(done.stderr)
            return 1
        for path, (_, why) in gone.items():
            print("build-manifest.xml: %s is left out, because %s" % (path, why), file=sys.stderr)
    sys.stdout.buffer.write(done.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
