#!/usr/bin/env python3
#
# SPDX-FileCopyrightText: 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
"""Checks an Espada kernel against a Pixel 11's stock files and makes the boot pair.

Run by espada-kernel.sh, which says what to pass:

  espada-kernel.py find  <zip or folder> <device> <work dir>
  espada-kernel.py build <kernel file> <espada vendor_kernel_boot.img> <stock boot.img>
                         <stock vendor_kernel_boot.img> <stock vendor_dlkm .ko folder or "">
                         <stock system_dlkm .ko folder or ""> <boot partition size> <out dir>

"find" picks Espada's boot image (or bare kernel) and vendor_kernel_boot for one phone out of a
release zip (zips inside it too) or a folder, and copies them into the work dir.

"build" refuses anything that wouldn't boot or would leave modules unloadable, by the
kernel's own module loading rules:
  - every module in Espada's vendor_kernel_boot and every stock vendor_dlkm module has the
    kernel's module magic (the part of vermagic after the release, which is what a kernel
    with modversions compares);
  - every symbol those modules import is exported by Espada's modules, the stock
    system_dlkm modules or the kernel itself, and where a module exports it, at the same
    version (CRC) the importer was built against;
  - both images must fit their partitions.
Then it writes boot.img: the stock boot image's header (OS version, security patch level,
command line) around Espada's kernel, so nothing about the phone's patch level changes, and
copies Espada's vendor_kernel_boot.img beside it.
"""

import gzip
import io
import os
import re
import shutil
import struct
import subprocess
import sys
import zipfile

PAGE = 4096
LZ4_LEGACY = b"\x02\x21\x4c\x18"
GZIP = b"\x1f\x8b"


def die(msg, code=1):
    print("  STOPPED: " + msg)
    sys.exit(code)


def align(n, a=PAGE):
    return (n + a - 1) // a * a


def lz4_decompress(data):
    try:
        return subprocess.run(["lz4", "-dc"], input=data, capture_output=True,
                              check=True).stdout
    except FileNotFoundError:
        die("the lz4 command is missing (sudo apt install lz4)")
    except subprocess.CalledProcessError as e:
        die("lz4 couldn't unpack a kernel or ramdisk: " + e.stderr.decode(errors="ignore"))


def unpack(data):
    """A kernel or ramdisk as stored in an image, uncompressed."""
    if data.startswith(LZ4_LEGACY) or data[:4] == b"\x04\x22\x4d\x18":
        return lz4_decompress(data)
    if data.startswith(GZIP):
        return gzip.decompress(data)
    return data


# ---- boot / vendor_boot images ----

def read_boot(data):
    """Boot image v3/v4: (header bytes, kernel, ramdisk, signature)."""
    if data[:8] != b"ANDROID!":
        die("not an Android boot image")
    kernel_size, ramdisk_size, _os, header_size = struct.unpack_from("<IIII", data, 8)
    version = struct.unpack_from("<I", data, 40)[0]
    if version < 3:
        die("boot image header v%d: the Pixel 11 uses v4" % version)
    sig_size = struct.unpack_from("<I", data, 1580)[0] if version >= 4 else 0
    off = align(header_size)
    kernel = data[off:off + kernel_size]
    off += align(kernel_size)
    ramdisk = data[off:off + ramdisk_size]
    off += align(ramdisk_size)
    sig = data[off:off + sig_size]
    return data[:header_size], kernel, ramdisk, sig, version


def write_boot(stock_header, kernel, ramdisk):
    """A v4 boot image on the stock header, with a new kernel and no GKI signature."""
    hdr = bytearray(stock_header)
    struct.pack_into("<II", hdr, 8, len(kernel), len(ramdisk))
    if struct.unpack_from("<I", hdr, 40)[0] >= 4:
        struct.pack_into("<I", hdr, 1580, 0)   # the stock signature was for Google's kernel
    out = io.BytesIO()
    out.write(bytes(hdr).ljust(align(len(hdr)), b"\0"))
    out.write(kernel.ljust(align(len(kernel)), b"\0"))
    if ramdisk:
        out.write(ramdisk.ljust(align(len(ramdisk)), b"\0"))
    return out.getvalue()


def vendor_ramdisks(data):
    """The ramdisk fragments of a vendor_boot / vendor_kernel_boot v4 image, uncompressed."""
    if data[:8] != b"VNDRBOOT":
        die("not a vendor_kernel_boot image")
    version, page = struct.unpack_from("<II", data, 8)
    rd_size = struct.unpack_from("<I", data, 24)[0]
    header_size, dtb_size = struct.unpack_from("<II", data, 2096)
    if version < 4:
        die("vendor_kernel_boot header v%d: the Pixel 11 uses v4" % version)
    tbl_size, tbl_num, tbl_entry = struct.unpack_from("<III", data, 2112)
    rd_off = align(header_size, page)
    tbl_off = rd_off + align(rd_size, page) + align(dtb_size, page)
    frags = []
    for i in range(tbl_num):
        size, offset = struct.unpack_from("<II", data, tbl_off + i * tbl_entry)
        frags.append(unpack(data[rd_off + offset:rd_off + offset + size]))
    if not frags and rd_size:
        frags.append(unpack(data[rd_off:rd_off + rd_size]))
    return frags


def cpio_files(blob):
    """name -> bytes for every regular file in one or more concatenated newc archives."""
    files, off = {}, 0
    while off + 110 <= len(blob):
        if blob[off:off + 6] not in (b"070701", b"070702"):
            nxt = blob.find(b"0707", off + 1)
            if nxt < 0:
                break
            off = nxt
            continue
        f = [int(blob[off + 6 + 8 * i:off + 14 + 8 * i], 16) for i in range(13)]
        mode, size, namesize = f[1], f[6], f[11]
        name = blob[off + 110:off + 110 + namesize - 1].decode(errors="ignore")
        data_off = align(off + 110 + namesize, 4)
        if name != "TRAILER!!!" and (mode & 0o170000) == 0o100000:
            files[name] = blob[data_off:data_off + size]
        off = align(data_off + size, 4)
    return files


def modules_in(image_bytes):
    mods = {}
    for frag in vendor_ramdisks(image_bytes):
        for name, data in cpio_files(frag).items():
            if name.endswith(".ko"):
                mods[os.path.basename(name)] = data
    return mods


# ---- kernel modules (ELF64) ----

class Module:
    def __init__(self, name, data):
        self.name = name
        if data[:4] != b"\x7fELF" or data[4] != 2:
            raise ValueError("not a 64-bit ELF module")
        shoff = struct.unpack_from("<Q", data, 0x28)[0]
        shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3a)
        secs = []
        for i in range(shnum):
            name_off, typ, _flags, _addr, off, size, link = struct.unpack_from(
                "<IIQQQQI", data, shoff + i * shentsize)
            secs.append((name_off, typ, off, size, link))
        shstr = secs[shstrndx]

        def sname(s):
            start = shstr[2] + s[0]
            return data[start:data.index(b"\0", start)].decode()

        self.vermagic = ""
        self.imports = {}   # symbol -> crc this module was built against
        self.exports = {}   # symbol -> crc of the version it provides
        by_name = {sname(s): s for s in secs}
        info = by_name.get(".modinfo")
        if info:
            for item in data[info[2]:info[2] + info[3]].split(b"\0"):
                if item.startswith(b"vermagic="):
                    self.vermagic = item[9:].decode(errors="ignore")
        ver = by_name.get("__versions")
        if ver:
            for o in range(ver[2], ver[2] + ver[3], 64):
                crc = struct.unpack_from("<Q", data, o)[0] & 0xffffffff
                sym = data[o + 8:o + 64].split(b"\0", 1)[0].decode(errors="ignore")
                if sym:
                    self.imports[sym] = crc
        for s in secs:
            if s[1] != 2:   # SHT_SYMTAB
                continue
            strtab = secs[s[4]]
            for o in range(s[2], s[2] + s[3], 24):
                st_name, _info, _other, shndx, value, _size = struct.unpack_from(
                    "<IBBHQQ", data, o)
                start = strtab[2] + st_name
                sym = data[start:data.index(b"\0", start)].decode(errors="ignore")
                if not sym.startswith("__crc_"):
                    continue
                if shndx == 0xfff1:          # absolute: the value is the CRC
                    crc = value & 0xffffffff
                elif 0 < shndx < len(secs):
                    crc = struct.unpack_from("<I", data, secs[shndx][2] + value)[0]
                else:
                    continue
                self.exports[sym[6:]] = crc


UNREADABLE = []


def load_modules(mapping):
    """Parses modules; any that don't parse are remembered in UNREADABLE, never just skipped."""
    out = {}
    for name, data in mapping.items():
        try:
            out[name] = Module(name, data)
        except (ValueError, struct.error, IndexError):
            UNREADABLE.append(name)
    return out


def damaged(path):
    """Why a .ko file isn't a whole module, or None: empty, not ELF, or cut short."""
    try:
        data = open(path, "rb").read()
    except OSError as e:
        return str(e)
    if len(data) < 64 or data[:4] != b"\x7fELF":
        return "not a module (%d bytes)" % len(data)
    shoff = struct.unpack_from("<Q", data, 0x28)[0]
    shentsize, shnum = struct.unpack_from("<HH", data, 0x3a)
    if shoff + shentsize * shnum > len(data):
        return "cut short"
    try:
        Module(os.path.basename(path), data)
    except (ValueError, struct.error, IndexError):
        return "doesn't parse"
    return None


def kernel_release(raw):
    i = raw.find(b"Linux version ")
    if i < 0:
        die("no 'Linux version' string in the kernel: is this really a kernel image?")
    return raw[i + 14:raw.index(b" ", i + 14)].decode(errors="ignore")


def kernel_magic(raw, release):
    """The kernel's VERMAGIC_STRING tail (after the release), as its module loader compares."""
    key = release.encode() + b" "
    i = raw.find(key)
    while i >= 0:
        end = raw.find(b"\0", i)
        text = raw[i:end].decode(errors="ignore")
        if "mod_unload" in text:
            return text.split(" ", 1)[1].strip()
        i = raw.find(key, i + 1)
    return None


def magic_tail(vermagic):
    return vermagic.split(" ", 1)[1].strip() if " " in vermagic else ""


# ---- find ----

def find(src, device, work):
    """Copies Espada's kernel (boot.img or Image*) and vendor_kernel_boot.img for one phone."""
    entries = []   # (path inside, opener)

    def walk_zip(zf, prefix):
        for n in zf.namelist():
            if n.endswith("/"):
                continue
            if n.lower().endswith(".zip"):
                try:
                    inner = zipfile.ZipFile(io.BytesIO(zf.read(n)))
                except zipfile.BadZipFile:
                    continue
                walk_zip(inner, prefix + n + "/")
            else:
                entries.append((prefix + n, (lambda z=zf, m=n: z.read(m))))

    if os.path.isdir(src):
        for root, _dirs, files in os.walk(src):
            for f in files:
                p = os.path.join(root, f)
                if f.lower().endswith(".zip"):
                    walk_zip(zipfile.ZipFile(p), os.path.relpath(p, src) + "/")
                else:
                    entries.append((os.path.relpath(p, src),
                                    (lambda q=p: open(q, "rb").read())))
    elif zipfile.is_zipfile(src):
        walk_zip(zipfile.ZipFile(src), "")
    else:
        die("%s is neither a zip nor a folder" % src)

    # AnyKernel3 zips say which phones they're for (device.name1=...) and what they flash.
    ak = [e for e in entries if os.path.basename(e[0]) == "anykernel.sh"]
    if ak:
        text = ak[0][1]().decode(errors="ignore")
        names = [n.strip().lower() for n in re.findall(r"^device\.name\d+=(.*)$", text, re.M)
                 if n.strip()]
        if names and device not in names and not any(device in n for n in names):
            die("this zip is for %s, not %s (its anykernel.sh device list)"
                % (", ".join(names), device))
        acts = [l.strip() for l in text.splitlines()
                if re.search(r"\b(flash_generic|flash_boot|write_boot|dd |block=|BLOCK=|"
                             r"vendor_kernel_boot|vendor_dlkm|system_dlkm|init_boot)", l)
                and not l.strip().startswith("#")]
        if acts:
            print("  the zip's own installer (anykernel.sh) works on:")
            for l in acts[:12]:
                print("    " + l[:110])

    # Images by what's in them: a boot image (ANDROID! header, with a kernel) and a
    # vendor_kernel_boot (VNDRBOOT header). Names only break ties.
    def head(e):
        try:
            return e[1]()[:16]
        except Exception:
            return b""

    imgs = [e for e in entries if e[0].lower().endswith(".img")]
    boots, vkbs = [], []
    for e in imgs:
        h = head(e)
        base = os.path.basename(e[0]).lower()
        if h[:8] == b"ANDROID!" and "init_boot" not in base:
            if struct.unpack_from("<I", h, 8)[0] > 0:    # init_boot has no kernel
                boots.append(e)
        elif h[:8] == b"VNDRBOOT" and "vendor_boot" not in base:
            vkbs.append(e)
    raw_kernels = [e for e in entries
                   if re.match(r"^(image(\.(lz4|gz))?(-dtb)?|kernel)$", os.path.basename(e[0]).lower())]

    def one(cands, what):
        if len(cands) > 1:
            mine = [e for e in cands if device in e[0].lower()]
            if mine:
                cands = mine
        if len(cands) > 1:
            die("more than one %s for %s in the download:\n    %s\n  Give the one zip (or "
                "folder) for %s." % (what, device, "\n    ".join(e[0] for e in cands), device))
        return cands[0] if cands else None

    kern = one(boots, "boot image") or one(raw_kernels, "kernel")
    vkb = one(vkbs, "vendor_kernel_boot image")
    listing = "\n    ".join(e[0] for e in entries[:30])
    if not kern:
        die("no boot image or kernel in the download for %s. It holds:\n    %s" % (device, listing))
    if not vkb:
        die("no vendor_kernel_boot image in the download for %s: Espada's kernel and its "
            "vendor_kernel_boot are one pair, and the kernel can't go on without it. It holds:"
            "\n    %s" % (device, listing))
    os.makedirs(work, exist_ok=True)
    data = kern[1]()
    kname = "boot.img" if data[:8] == b"ANDROID!" else "kernel"
    with open(os.path.join(work, kname), "wb") as fh:
        fh.write(data)
    with open(os.path.join(work, "vendor_kernel_boot.img"), "wb") as fh:
        fh.write(vkb[1]())
    print("  found %s (boot) and %s (vendor_kernel_boot)" % (kern[0], vkb[0]))
    print(os.path.join(work, kname))


# ---- build ----

def build(kfile, espada_vkb, stock_boot, stock_vkb, stock_dlkm, stock_sdlkm, boot_part, out):
    kdata = open(kfile, "rb").read()
    ramdisk = b""
    if kdata[:8] == b"ANDROID!":
        _h, kernel, ramdisk, _s, _v = read_boot(kdata)
    else:
        kernel = kdata
    sboot = open(stock_boot, "rb").read()
    s_header, s_kernel, s_ramdisk, _sig, _ver = read_boot(sboot)
    if not ramdisk:
        ramdisk = s_ramdisk

    raw = unpack(kernel)
    release = kernel_release(raw)
    print("  kernel %s (stock: %s)" % (release, kernel_release(unpack(s_kernel))))
    kmagic = kernel_magic(raw, release)

    evkb = open(espada_vkb, "rb").read()
    svkb = open(stock_vkb, "rb").read()
    e_mods = load_modules(modules_in(evkb))
    s_mods = load_modules(modules_in(svkb))
    if not e_mods:
        die("Espada's vendor_kernel_boot has no kernel modules in it")

    def folder(path):
        if not path or not os.path.isdir(path):
            return {}
        return load_modules({f: open(os.path.join(path, f), "rb").read()
                             for f in os.listdir(path) if f.endswith(".ko")})

    dlkm = folder(stock_dlkm)
    sdlkm = folder(stock_sdlkm)
    if UNREADABLE:
        die("%d stock modules couldn't be read (%s): the copy made of them here is damaged, so "
            "nothing they provide could be checked." % (len(UNREADABLE), ", ".join(sorted(UNREADABLE)[:10])))
    if not dlkm:
        die("couldn't read the stock vendor_dlkm modules (from vendor/google/<phone>-images/"
            "images/vendor_dlkm.img or device/google/<phone>-kernels), so Espada can't be checked "
            "against them. Build the tree's own reader once (from the top of the tree: source "
            "build/envsetup.sh && lunch <your target> && m fsck.erofs) and run this again.")

    def names(path, f):
        try:
            with open(os.path.join(path, f)) as fh:
                return {os.path.basename(l.split()[-1]) for l in fh
                        if l.strip() and not l.startswith("#")}
        except (OSError, IndexError):
            return None

    # Only what the phone loads: vendor_dlkm's load list, without its blocklist (stock keeps
    # test modules there, which never load). Everything still counts as an exporter.
    load = names(stock_dlkm, "modules.load") if stock_dlkm else None
    block = (names(stock_dlkm, "modules.blocklist") or set()) if stock_dlkm else set()
    checked = {n: m for n, m in dlkm.items()
               if (load is None or n in load) and n not in block}
    print("  stock vendor_dlkm: %d modules, %d of them loaded at boot (%s)" % (
        len(dlkm), len(checked), "load list and blocklist" if load is not None
        else "no load list here: checking all"))

    # 1. Module magic, as the kernel compares it.
    if kmagic is None:
        print("  WARNING: couldn't find the kernel's module magic in it; skipping that check")
    else:
        wrong = sorted("%s (%s)" % (m.name, magic_tail(m.vermagic))
                       for m in list(e_mods.values()) + list(checked.values())
                       if magic_tail(m.vermagic) != kmagic)
        if wrong:
            die("%d modules don't have this kernel's module magic \"%s\", so it would refuse "
                "them: %s" % (len(wrong), kmagic, ", ".join(wrong[:6])), 2)

    # 2. Every import resolved, at the same version where a module exports it.
    exp = {}
    for m in list(sdlkm.values()) + list(dlkm.values()) + list(e_mods.values()):
        exp.update(m.exports)
    s_exp = {}
    for m in s_mods.values():
        s_exp.update(m.exports)
    # The kernel's exported symbol names are NUL-separated strings in the image.
    kstrings = set(raw.split(b"\0"))
    bad, missing = [], []
    for m in sorted(list(e_mods.values()) + list(checked.values()), key=lambda x: x.name):
        for sym, crc in m.imports.items():
            if sym in exp:
                if exp[sym] != crc:
                    bad.append((m.name, sym))
            elif sym.encode() not in kstrings and sym != "module_layout":
                missing.append((m.name, sym))
    if bad or missing:
        mods = sorted({b[0] for b in bad + missing})
        stock_kstrings = set(unpack(s_kernel).split(b"\0"))

        def stock_source(sym):
            for n, m in s_mods.items():
                if sym in m.exports:
                    return "stock has it in %s (vendor_kernel_boot); Espada's doesn't" % n
            if sym.encode() in stock_kstrings:
                return "Google's kernel exports it; Espada's kernel doesn't"
            return "not in the stock modules read here, Google's kernel or its vendor_kernel_boot"

        lines = ["%s needs %s (%s)" % (n, s, "a different version" if (n, s) in bad
                                       else "nothing exports it; " + stock_source(s))
                 for n, s in (bad + missing)[:14]]
        die("%d modules wouldn't load with this Espada build (%s ...):\n    %s\n  Its "
            "kernel or its vendor_kernel_boot doesn't provide what your stock modules need, so "
            "those drivers would fail to load. Use an Espada build made for your firmware, or "
            "update vendor/google/<phone>-images to the firmware this build is for."
            % (len(mods), ", ".join(mods[:6]), "\n    ".join(lines)), 3)
    print("  modules: %d in Espada's vendor_kernel_boot%s, every import resolved at the same "
          "version" % (len(e_mods), " and %d stock vendor_dlkm" % len(checked) if dlkm else ""))

    # 3. Sizes, then the pair.
    boot = write_boot(s_header, kernel, ramdisk)
    room = boot_part - 64 * 1024     # the AVB hash footer the build adds
    if len(boot) > room:
        die("boot.img would be %d bytes, more than the %d the boot partition leaves "
            "after its AVB footer" % (len(boot), room))
    if len(evkb) > max(len(svkb), 64 * 1024 * 1024):
        die("Espada's vendor_kernel_boot.img (%d bytes) is bigger than the partition (%d)"
            % (len(evkb), max(len(svkb), 64 * 1024 * 1024)))
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "boot.img"), "wb") as fh:
        fh.write(boot)
    shutil.copyfile(espada_vkb, os.path.join(out, "vendor_kernel_boot.img"))
    print("  boot.img: Espada's kernel on the stock header (same OS version and patch level)")
    print("RELEASE=" + release)


def main(argv):
    if len(argv) == 2 and argv[0] == "verify":
        # Prints each .ko in the folder that isn't a whole module.
        for f in sorted(os.listdir(argv[1])):
            if f.endswith(".ko"):
                why = damaged(os.path.join(argv[1], f))
                if why:
                    print("%s (%s)" % (f, why))
    elif len(argv) >= 4 and argv[0] == "find":
        find(argv[1], argv[2].lower(), argv[3])
    elif len(argv) == 9 and argv[0] == "build":
        build(argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], int(argv[7]), argv[8])
    else:
        print(__doc__)
        sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1:])
