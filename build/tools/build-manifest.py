#!/usr/bin/env python3
#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
# Prints the manifest of this source with the commit of every repo, for the build. A repo that's on the list but
# not in the source, like another phone's vendor files, is left out.

import os
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

REPO = [sys.executable, ".repo/repo/repo", "manifest"]


def manifest(*args):
    return subprocess.run(REPO + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def main():
    done = manifest("-r")
    if done.returncode:
        everything = manifest()
        root = ET.fromstring(everything.stdout) if everything.returncode == 0 else ET.Element("manifest")
        gone = [p for p in root.findall("project") if not os.path.exists((p.get("path") or p.get("name")) + "/.git")]
        if gone:
            for p in gone:
                root.remove(p)
            with tempfile.TemporaryDirectory() as temp:
                ET.ElementTree(root).write(temp + "/default.xml", encoding="UTF-8", xml_declaration=True)
                done = manifest("-r", "--no-local-manifests", "-m", temp + "/default.xml")
        if done.returncode:
            sys.stderr.buffer.write(done.stderr)
            return 1
        for p in gone:
            print("build-manifest.xml: %s is left out, because it isn't in your source" % (p.get("path") or p.get("name")),
                  file=sys.stderr)
    sys.stdout.buffer.write(done.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
