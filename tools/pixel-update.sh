#!/usr/bin/env bash
#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
# pixel-update.sh - fill vendor/google/<d>, device/google/<tree>/<d>, and
# device/google/<d>-kernels/<ver> for any Pixel from the factory image in
# vendor/alch3my/vars/<d> (or an overridden --url):
#   - vendor/google/<d>: proprietary blobs, radio/*.img firmware, and vendor makefiles
#   - device/google/<tree>/<d>: updated proprietary-firmware.txt & extract-files outputs
#   - device/google/<d>-kernels/<ver>: Image.lz4, dtbo.img, vendor_kernel_boot.img,
#     system_dlkm/*.ko + modules.load, and vendor_dlkm/*.ko + modules.load/blocklist
#
#   pixel-update                 (after . build/envsetup.sh) asks which phone(s)
#   pixel-update grizzly         one phone (any codename in vendor/alch3my/vars/pixels)
#   pixel-update caiman komodo   several
#   pixel-update all             every Pixel this tree has, one after the other
#   pixel-update grizzly --url <factory_zip_url> --update-vars
#   bash vendor/alch3my/tools/pixel-update.sh [phones|all] [options]
#
# Options:
#   --tree DIR        the source tree (default: found from this script's place)
#   --url URL         override image_url with a custom factory image URL (single phone only)
#   --build-id ID     override build_id (auto-detected from factory zip filename if omitted)
#   --sha256 HASH     override image_sha256 (prompted if omitted with --url; blank skips check)
#   --update-vars     write the new build_id, image_url, and image_sha256 back to vars/<d>
#   --no-kernel       skip updating device/google/<d>-kernels
#   --no-commit       stage, don't commit
#   --keep            keep the downloaded factory image (in .pixel-update/<d>/)
#   -h | --help
set -euo pipefail

BRANCH=17

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ✔\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  !\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m STOPPED:\033[0m %s\n' "$*" >&2; exit 1; }
ask()  { local p="$1" r; printf '%s' "$p" >&2; IFS= read -r r || die "no answer for: $p"; printf '%s' "$r"; }

PHONES=(); ALL=0; TREE=""; DO_COMMIT=1; KEEP=0; DO_KERNEL=1
OVERRIDE_URL=""; OVERRIDE_BID=""; OVERRIDE_SHA=""; UPDATE_VARS=0

while [ $# -gt 0 ]; do
    case "$1" in
        --tree) TREE="$2"; shift 2;;
        --url) OVERRIDE_URL="$2"; shift 2;;
        --build-id) OVERRIDE_BID="$2"; shift 2;;
        --sha256) OVERRIDE_SHA="$2"; shift 2;;
        --update-vars) UPDATE_VARS=1; shift;;
        --no-kernel) DO_KERNEL=0; shift;;
        --no-commit) DO_COMMIT=0; shift;;
        --keep) KEEP=1; shift;;
        -h|--help) sed -n '2,32p' "$0"; exit 0;;
        all) ALL=1; shift;;
        -*) die "unknown option $1 (see --help)";;
        *) PHONES+=("$1"); shift;;
    esac
done

# ---- the tree ----------------------------------------------------------------
if [ -z "$TREE" ]; then
    TREE="$(cd "$(dirname "$0")/../../.." && pwd -P)"
    [ -f "$TREE/build/envsetup.sh" ] || TREE="${ANDROID_BUILD_TOP:-}"
fi
[ -n "$TREE" ] && [ -f "$TREE/build/envsetup.sh" ] || die "can't find the source tree; pass --tree"
TREE="$(cd "$TREE" && pwd -P)"
VARS="$TREE/vendor/alch3my/vars"
WORKROOT="$TREE/.pixel-update"

# where a phone's extract-files.py lives: device/google/<tree>/<d>/ (caimito/caiman, grizzly/grizzly ...)
device_dir() {
    local m=() f
    for f in "$TREE"/device/google/*/"$1"/extract-files.py; do [ -f "$f" ] && m+=("${f%/extract-files.py}"); done
    [ ${#m[@]} -eq 1 ] && { printf '%s' "${m[0]}"; return 0; }
    [ ${#m[@]} -gt 1 ] && warn "$1: more than one device tree has it: ${m[*]#$TREE/}"
    return 1
}

# where a phone's prebuilt kernel version directory lives:
# e.g. device/google/grizzly-kernels/6.12 or shared device/google/caimito-kernels/6.1
kernel_dir() {
    local d="$1" apv="$2" kbase="" vdir
    if [ -d "$TREE/device/google/$d-kernels" ]; then
        kbase="$TREE/device/google/$d-kernels"
    else
        # Check BoardConfig*.mk in the device dir (and parent family dir) for TARGET_KERNEL_DIR / *-kernels/
        local rel_k
        rel_k="$(grep -rhoE 'device/google/[a-z0-9_-]+-kernels(/[0-9.]+)?' "$apv" "$(dirname "$apv")" 2>/dev/null | head -1 || true)"
        if [ -n "$rel_k" ]; then
            if [ -f "$TREE/$rel_k/Image.lz4" ] || [ -f "$TREE/$rel_k/Image" ]; then
                printf '%s' "$TREE/$rel_k"
                return 0
            fi
            kbase="$TREE/${rel_k%%-kernels*}-kernels"
        fi
    fi
    [ -n "$kbase" ] && [ -d "$kbase" ] || return 1
    for vdir in "$kbase"/*; do
        [ -d "$vdir" ] || continue
        if [ -f "$vdir/Image.lz4" ] || [ -f "$vdir/Image" ] || [ -f "$vdir/dtbo.img" ]; then
            printf '%s' "$vdir"
            return 0
        fi
    done
    return 1
}

# every Pixel vars knows about, in vars/pixels' order, then any other vars file with an image_url
KNOWN=()
if [ -f "$VARS/pixels" ]; then
    mapfile -t KNOWN < <(set +u; . "$VARS/pixels" >/dev/null 2>&1; printf '%s\n' "${devices[@]:-}")
fi
for f in "$VARS"/*; do
    n="$(basename "$f")"
    case " ${KNOWN[*]} " in *" $n "*) continue;; esac
    grep -q '^readonly image_url=' "$f" 2>/dev/null && KNOWN+=("$n")
done
HAVE=(); MISSING=()
for d in "${KNOWN[@]}"; do
    [ -n "$d" ] || continue
    if device_dir "$d" >/dev/null && [ -e "$TREE/vendor/google/$d/.git" ]; then HAVE+=("$d"); else MISSING+=("$d"); fi
done
[ ${#HAVE[@]} -gt 0 ] || die "this tree has none of the Pixels in vendor/alch3my/vars (device/google/*/<d>/extract-files.py + vendor/google/<d>)"

if [ "$ALL" -eq 1 ]; then
    PHONES=("${HAVE[@]}")
    [ ${#MISSING[@]} -gt 0 ] && echo " Not in this tree, skipped: ${MISSING[*]}"
elif [ ${#PHONES[@]} -eq 0 ]; then
    echo " Which phone?"
    i=1; for d in "${HAVE[@]}"; do printf '   %2d) %s\n' "$i" "$d"; i=$((i+1)); done
    printf '   %2d) all of them\n' "$i"
    sel="$(ask " Choice [$i]: ")"; sel="${sel:-$i}"
    case "$sel" in *[!0-9]*|'') die "pick a number";; esac
    if [ "$sel" -eq "$i" ]; then PHONES=("${HAVE[@]}")
    elif [ "$sel" -ge 1 ] && [ "$sel" -lt "$i" ]; then PHONES=("${HAVE[$((sel-1))]}")
    else die "pick 1-$i"; fi
fi

if [ -n "$OVERRIDE_URL" ] && [ ${#PHONES[@]} -gt 1 ]; then
    die "--url can only be used when updating a single phone (got: ${PHONES[*]})"
fi

for d in "${PHONES[@]}"; do
    case " ${HAVE[*]} " in *" $d "*) ;; *)
        [ -f "$VARS/$d" ] || die "'$d' has no vendor/alch3my/vars/$d"
        device_dir "$d" >/dev/null || die "'$d': no device/google/*/$d/extract-files.py in this tree"
        die "'$d': vendor/google/$d isn't in this tree (sync it first)";;
    esac
done

# ---- host tools ----------------------------------------------------------------
need() { command -v "$1" >/dev/null 2>&1; }
need unzip || die "unzip isn't installed"
need curl || die "curl isn't installed"
need python3 || die "python3 isn't installed"
need python || die "extract-utils runs 'python', which isn't there. On Ubuntu/Debian: sudo apt install python-is-python3"
git lfs version >/dev/null 2>&1 || die "need Git LFS for the firmware images: sudo apt install git-lfs && git lfs install"
[ -n "$(git config --get filter.lfs.clean 2>/dev/null)" ] || die "Git LFS is installed but not set up: run git lfs install"

EROFS_TREE="$TREE/out/host/linux-x86/bin/fsck.erofs"
erofs_ver() { local v; v="$("$1" -V 2>/dev/null | head -1)"; printf '%s' "${v:-version unknown}"; }
if [ -x "$EROFS_TREE" ]; then
    EROFS="$EROFS_TREE"
elif need fsck.erofs; then
    EROFS="$(command -v fsck.erofs)"
    warn "using the system's fsck.erofs ($(erofs_ver "$EROFS")). If extract-files.py stops on a"
    warn "file that's cut short, build the tree's own once: lunch alch3my_<device>-userdebug && m fsck.erofs"
else
    die "no fsck.erofs: build the tree's own (lunch alch3my_<device>-userdebug && m fsck.erofs) or: sudo apt install erofs-utils"
fi
ok "fsck.erofs: ${EROFS#$TREE/} ($(erofs_ver "$EROFS"))"
EROFS_BIN="$WORKROOT/.bin"

UNPACK_BOOTIMG=""
if [ -x "$TREE/out/host/linux-x86/bin/unpack_bootimg" ]; then
    UNPACK_BOOTIMG="$TREE/out/host/linux-x86/bin/unpack_bootimg"
elif [ -f "$TREE/system/tools/mkbootimg/unpack_bootimg.py" ]; then
    UNPACK_BOOTIMG="python3 $TREE/system/tools/mkbootimg/unpack_bootimg.py"
elif need unpack_bootimg; then
    UNPACK_BOOTIMG="$(command -v unpack_bootimg)"
fi

if [ ! -f "$TREE/lineage/scripts/fbpacktool/fbpacktool.py" ]; then
    [ -f "$TREE/alch3my/scripts/fbpacktool/fbpacktool.py" ] || die "no fbpacktool: sync alch3my/scripts (Alch3myOS/lineage_scripts)"
    [ -e "$TREE/lineage/scripts" ] && die "lineage/scripts is there but has no fbpacktool; remove it or sync it"
    mkdir -p "$TREE/lineage"; ln -s ../alch3my/scripts "$TREE/lineage/scripts"
    ok "linked lineage/scripts -> alch3my/scripts (extract-utils looks there)"
fi

# ---- helpers -------------------------------------------------------------------
var() { (set +u; . "$VARS/$1" >/dev/null 2>&1; eval "printf '%s' \"\${$2:-}\""); }
lfs_firmware() {
    local a="$1/.gitattributes" rule='radio/*.img filter=lfs diff=lfs merge=lfs -text'
    grep -qxF "$rule" "$a" 2>/dev/null && return 0
    grep -qxF '*.img filter=lfs diff=lfs merge=lfs -text' "$a" 2>/dev/null && return 0
    [ -s "$a" ] && [ -n "$(tail -c1 "$a")" ] && echo >> "$a"
    echo "$rule" >> "$a"; ok "${1#$TREE/}: radio/*.img go in Git LFS (.gitattributes)"
}

update_vars_file() {  # <device> <build_id> <url> <sha256>
    local vf="$VARS/$1" bid="$2" url="${3%%\?*}" sha="$4"
    python3 - "$vf" "$bid" "$url" "$sha" <<'PY'
import re, sys
path, bid, url, sha = sys.argv[1:5]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

def replace_var(src, key, val):
    pattern = rf'^(readonly\s+{key}=).*$'
    repl = rf'\g<1>"{val}"'
    new_src, count = re.subn(pattern, repl, src, flags=re.M)
    if count == 0:
        new_src = src.rstrip("\n") + f'\nreadonly {key}="{val}"\n'
    return new_src

text = replace_var(text, "build_id", bid)
text = replace_var(text, "image_url", url)
if sha:
    text = replace_var(text, "image_sha256", sha)

with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY
    ok "updated vendor/alch3my/vars/$1 ($bid)"
}

update_kernel_repo() {  # <device> <zip_path> <kdir> <work_dir>
    local d="$1" zip="$2" kdir="$3" work="$4"
    local krel="${kdir#$TREE/}"
    local kwork="$work/kernel_extract"
    mkdir -p "$kwork/img" "$kwork/boot" "$kwork/sys_dlkm" "$kwork/vend_dlkm"

    # Find nested image-<device>-*.zip inside the factory image zip
    local inner_zip
    inner_zip="$(unzip -Z1 "$zip" | grep -E 'image-.*\.zip$' | head -1 || true)"
    [ -n "$inner_zip" ] || die "no nested image-*.zip found inside $zip"

    say "extracting kernel images from $inner_zip -> $krel ..."
    unzip -p "$zip" "$inner_zip" > "$kwork/images.zip"

    local available_imgs
    available_imgs="$(unzip -Z1 "$kwork/images.zip")"
    for img in boot.img dtbo.img vendor_kernel_boot.img vendor_dlkm.img system_dlkm.img; do
        if printf '%s\n' "$available_imgs" | grep -qx "$img"; then
            unzip -qq "$kwork/images.zip" "$img" -d "$kwork/img"
        fi
    done
    rm -f "$kwork/images.zip"

    # 1. boot.img -> Image.lz4 (or Image)
    if [ -f "$kwork/img/boot.img" ] && { [ -f "$kdir/Image.lz4" ] || [ -f "$kdir/Image" ]; }; then
        [ -n "$UNPACK_BOOTIMG" ] || die "unpack_bootimg not found (build it with: m unpack_bootimg)"
        $UNPACK_BOOTIMG --boot_img "$kwork/img/boot.img" --out "$kwork/boot" >/dev/null
        [ -f "$kwork/boot/kernel" ] || die "failed to unpack kernel from boot.img"
        local magic
        magic="$(od -An -tx1 -N4 "$kwork/boot/kernel" | tr -d ' ')"
        if [ -f "$kdir/Image.lz4" ]; then
            if [ "$magic" = "02214c18" ]; then
                cp -f "$kwork/boot/kernel" "$kdir/Image.lz4"
            else
                need lz4 || die "lz4 is required to compress Image -> Image.lz4 (sudo apt install lz4)"
                lz4 -f -l -12 "$kwork/boot/kernel" "$kdir/Image.lz4" >/dev/null
            fi
        fi
        if [ -f "$kdir/Image" ]; then
            if [ "$magic" = "02214c18" ]; then
                need lz4 || die "lz4 is required to decompress Image.lz4 -> Image (sudo apt install lz4)"
                lz4 -d -f "$kwork/boot/kernel" "$kdir/Image" >/dev/null
            else
                cp -f "$kwork/boot/kernel" "$kdir/Image"
            fi
        fi
    fi

    # 2. dtbo.img & vendor_kernel_boot.img
    [ -f "$kwork/img/dtbo.img" ] && [ -f "$kdir/dtbo.img" ] && cp -f "$kwork/img/dtbo.img" "$kdir/dtbo.img"
    [ -f "$kwork/img/vendor_kernel_boot.img" ] && [ -f "$kdir/vendor_kernel_boot.img" ] \
        && cp -f "$kwork/img/vendor_kernel_boot.img" "$kdir/vendor_kernel_boot.img"

    # 3. system_dlkm.img -> system_dlkm/*.ko + system_dlkm.modules.load
    if [ -f "$kwork/img/system_dlkm.img" ] && [ -d "$kdir/system_dlkm" ]; then
        "$EROFS" --extract="$kwork/sys_dlkm" "$kwork/img/system_dlkm.img" >/dev/null 2>&1 \
            || die "failed to extract system_dlkm.img with fsck.erofs"
        rm -f "$kdir/system_dlkm"/*.ko
        find "$kwork/sys_dlkm" -type f -name '*.ko' -exec cp -f {} "$kdir/system_dlkm/" \;
        local sload
        sload="$(find "$kwork/sys_dlkm" -type f -name 'modules.load' | head -1 || true)"
        if [ -n "$sload" ] && [ -f "$kdir/system_dlkm.modules.load" ]; then
            # Keep basename format if existing file uses basenames without paths
            if grep -q '/' "$kdir/system_dlkm.modules.load"; then
                cp -f "$sload" "$kdir/system_dlkm.modules.load"
            else
                awk -F/ '{print $NF}' "$sload" > "$kdir/system_dlkm.modules.load"
            fi
        fi
    fi

    # 4. vendor_dlkm.img -> vendor_dlkm/*.ko + vendor_dlkm.modules.load + vendor_dlkm.modules.blocklist
    if [ -f "$kwork/img/vendor_dlkm.img" ] && [ -d "$kdir/vendor_dlkm" ]; then
        "$EROFS" --extract="$kwork/vend_dlkm" "$kwork/img/vendor_dlkm.img" >/dev/null 2>&1 \
            || die "failed to extract vendor_dlkm.img with fsck.erofs"
        rm -f "$kdir/vendor_dlkm"/*.ko
        find "$kwork/vend_dlkm" -type f -name '*.ko' -exec cp -f {} "$kdir/vendor_dlkm/" \;
        local vload vblock
        vload="$(find "$kwork/vend_dlkm" -type f -name 'modules.load' | head -1 || true)"
        if [ -n "$vload" ] && [ -f "$kdir/vendor_dlkm.modules.load" ]; then
            if grep -q '/' "$kdir/vendor_dlkm.modules.load"; then
                cp -f "$vload" "$kdir/vendor_dlkm.modules.load"
            else
                awk -F/ '{print $NF}' "$vload" > "$kdir/vendor_dlkm.modules.load"
            fi
        fi
        vblock="$(find "$kwork/vend_dlkm" -type f -name 'modules.blocklist' | head -1 || true)"
        if [ -n "$vblock" ] && [ -f "$kdir/vendor_dlkm.modules.blocklist" ]; then
            cp -f "$vblock" "$kdir/vendor_dlkm.modules.blocklist"
        fi
    fi

    rm -rf "$kwork"
    local sys_cnt=0 vend_cnt=0
    [ -d "$kdir/system_dlkm" ] && sys_cnt="$(find "$kdir/system_dlkm" -maxdepth 1 -name '*.ko' | wc -l)"
    [ -d "$kdir/vendor_dlkm" ] && vend_cnt="$(find "$kdir/vendor_dlkm" -maxdepth 1 -name '*.ko' | wc -l)"
    ok "kernel ($krel): updated (${sys_cnt} system_dlkm + ${vend_cnt} vendor_dlkm modules)"
}

FIRMWARE=(abl bl1 bl2 bl31 gcf gsa gsa_bl1 ldfw modem pbl tzsw)
NEWER_ONLY=" gcf gsa_bl1 "
FIRMWARE_PIXEL11=(abl bl31 cap cpm dbc dbl dram_init_0 dram_init_1 dram_init_2 dram_init_3
    dram_init_4 dram_init_5 dram_init_6 dram_init_7 dram_init_8 dram_init_9 dram_init_10
    dram_init_11 dram_phy gc gdmc gsa_bl1 gsa_fw modem tzsw)
PIXEL11=" cubs grizzly kodiak "

firmware_list() {  # <d> <device dir>: keep proprietary-firmware.txt to exact A/B firmware images
    local d="$1" apv="$2" pfw="$2/proprietary-firmware.txt" have want=() p line extra="" add=""
    local rel="${pfw#$TREE/}"
    have=" $(grep -v '^#' "$pfw" | sed -n 's/^\([^;]*\)\.img;.*/\1/p' | tr '\n' ' ') "
    local full=0 set=("${FIRMWARE[@]}")
    case "$PIXEL11" in *" $d "*) set=("${FIRMWARE_PIXEL11[@]}"); full=1;; esac
    case "$have" in *" gcf "*|*" gsa_bl1 "*) full=1;; esac
    for p in "${set[@]}"; do
        [ "$full" -eq 0 ] && case "$NEWER_ONLY" in *" $p "*) continue;; esac
        want+=("$p")
        case "$have" in *" $p "*) ;; *) add="$add $p";; esac
    done
    local seen=" "
    while IFS= read -r line; do
        case "$line" in '#'*|'') continue;; esac
        p="${line%%;*}"; p="${p%.img}"
        case "$seen" in *" $p "*) extra="$extra ${line%%;*}(again)"; continue;; esac
        seen="$seen$p "
        case " ${want[*]} " in *" $p "*) [ "$line" = "$p.img;AB" ] && continue;; esac
        extra="$extra ${line%%;*}"
    done < "$pfw"
    if [ -z "$add" ] && [ -z "$extra" ]; then
        ok "firmware list (${#want[@]}): ${want[*]}"; return 0
    fi
    [ -n "$extra" ] && warn "$rel: taking out$extra (not firmware this phone ships)"
    [ -n "$add" ] && warn "$rel: adding$add"
    { grep '^#' "$pfw" | grep -v -e 'pixel-update.sh rewrites this list' -e "(it reads the partitions in Google's" || true
      echo; for p in "${want[@]}"; do echo "$p.img;AB"; done; } > "$pfw.new"
    mv "$pfw.new" "$pfw"
}

short_elfs() {
    local out
    out="$(python3 - "$1" <<'PY'
import os, struct, subprocess, sys
repo = sys.argv[1]
for root, dirs, files in os.walk(repo):
    dirs[:] = [d for d in dirs if d != ".git"]
    for n in files:
        p = os.path.join(root, n)
        try:
            if os.path.islink(p): continue
            with open(p, "rb") as f: h = f.read(64)
            size = os.path.getsize(p)
        except OSError:
            continue
        if len(h) < 52 or h[:4] != b"\x7fELF": continue
        e = "<" if h[5] == 1 else ">"
        if h[4] == 2:
            if len(h) < 64: continue
            shoff, = struct.unpack_from(e + "Q", h, 0x28); shentsize, shnum = struct.unpack_from(e + "HH", h, 0x3A)
        else:
            shoff, = struct.unpack_from(e + "I", h, 0x20); shentsize, shnum = struct.unpack_from(e + "HH", h, 0x2E)
        need = shoff + shentsize * shnum
        if shnum and need > size:
            rel = os.path.relpath(p, repo)
            r = subprocess.run(["git", "-C", repo, "cat-file", "-s", "HEAD:" + rel], capture_output=True, text=True)
            before = (" (%s bytes in the last commit)" % r.stdout.strip()) if r.returncode == 0 else ""
            print("     %s: %d bytes, its header needs %d%s" % (rel, size, need, before))
PY
)" || true
    [ -n "$out" ] || return 0
    echo "   These came out of the factory image cut short:" >&2
    echo "$out" >&2
    case "$EROFS" in
        "$EROFS_TREE") echo "   That's with the tree's own fsck.erofs; paste this to Claude." >&2;;
        *) echo "   The system's fsck.erofs ($(erofs_ver "$EROFS")) is likely too old for these images." >&2
           echo "   Build the tree's own once, then run pixel-update again (it uses it by itself):" >&2
           echo "     . build/envsetup.sh && lunch alch3my_$d-userdebug && m fsck.erofs" >&2;;
    esac
}

WORK=""
VEND_TOUCHED=""
DEV_TOUCHED=""
KERN_TOUCHED=""
phone_cleanup() {
    for repo in "$VEND_TOUCHED" "$DEV_TOUCHED" "$KERN_TOUCHED"; do
        if [ -n "$repo" ]; then
            git -C "$repo" reset -q --hard 2>/dev/null && git -C "$repo" clean -qfd 2>/dev/null \
                && echo "   ${repo#$TREE/} is back to: $(git -C "$repo" log --format=%s -1)" >&2
        fi
    done
    if [ -n "$WORK" ] && [ -d "$WORK" ]; then
        find "${WORK:?}" -mindepth 1 -maxdepth 1 ! -name '*-factory-*.zip' -exec rm -rf {} + 2>/dev/null || true
        if [ -n "$(ls "$WORK" 2>/dev/null)" ]; then
            echo "   The download stays in ${WORK#$TREE/}/ so a re-run doesn't fetch it again." >&2
            echo "   To free the space instead: rm -rf ${WORK:?}" >&2
        fi
    fi
}
RESULTS="$(mktemp)"
final_cleanup() {
    rm -f "${RESULTS:?}"
    rm -rf "${WORKROOT:?}/.bin"
    rmdir "${WORKROOT:?}"/* "${WORKROOT:?}" 2>/dev/null || true
}
trap final_cleanup EXIT

update_phone() {
    local d="$1"
    local VEND="$TREE/vendor/google/$d" APV REL DEV_REPO KDIR="" KERN_REPO=""
    APV="$(device_dir "$d")"; REL="${APV#$TREE/}"
    DEV_REPO="$(git -C "$APV" rev-parse --show-toplevel)"
    if [ "$DO_KERNEL" -eq 1 ] && KDIR="$(kernel_dir "$d" "$APV")"; then
        KERN_REPO="$(git -C "$KDIR" rev-parse --show-toplevel 2>/dev/null || true)"
    fi
    echo; say "━━ $d ━━"

    # -- what vars or CLI flags say this phone is based on
    [ -f "$VARS/$d" ] || die "no vendor/alch3my/vars/$d"
    local BID URL SHA
    BID="$(var "$d" build_id)"; URL="$(var "$d" image_url)"; SHA="$(var "$d" image_sha256)"

    if [ -n "$OVERRIDE_URL" ]; then
        URL="$OVERRIDE_URL"
        local zip_name; zip_name="$(basename "${URL%%\?*}")"
        if [ -n "$OVERRIDE_BID" ]; then
            BID="$OVERRIDE_BID"
        elif [[ "$zip_name" =~ ^${d}-([a-z0-9.]+)-factory- ]]; then
            BID="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')"
        else
            BID="$(ask " Build ID for $zip_name (e.g. CD1A.261005.003): ")"
        fi
        if [ -n "$OVERRIDE_SHA" ]; then
            SHA="$OVERRIDE_SHA"
        else
            SHA="$(ask " SHA-256 for $zip_name (leave blank to skip check): ")"
        fi
        say "override: $BID"
    else
        [ -n "$OVERRIDE_BID" ] && BID="$OVERRIDE_BID"
        [ -n "$OVERRIDE_SHA" ] && SHA="$OVERRIDE_SHA"
        [ -n "$BID" ] || die "vars/$d has no build_id"
        [ -n "$URL" ] || die "vars/$d has no image_url"
        say "vars: $BID"
    fi

    local name; name="$(basename "${URL%%\?*}")"
    local bid_lc; bid_lc="$(printf '%s' "$BID" | tr '[:upper:]' '[:lower:]')"
    case "$name" in
        "$d-$bid_lc-factory-"*.zip) ;;
        *) die "image_url ($name) isn't the $d factory image for build_id $BID";;
    esac

    # -- check clean state on device, vendor, and kernel repos
    local PFW="$APV/proprietary-firmware.txt"
    [ -f "$PFW" ] && grep -q "add_firmware_proprietary_file=True" "$APV/extract-files.py" \
        || die "$REL/extract-files.py doesn't extract the firmware (no proprietary-firmware.txt / add_firmware_proprietary_file)"
    git -C "$DEV_REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "${DEV_REPO#$TREE/} is not a git repo"
    [ -z "$(git -C "$DEV_REPO" status --porcelain)" ] \
        || die "${DEV_REPO#$TREE/} has uncommitted changes or new files; commit or stash them first"
    git -C "$VEND" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "vendor/google/$d is missing (sync it first)"
    [ -z "$(git -C "$VEND" status --porcelain)" ] \
        || die "vendor/google/$d has uncommitted changes or new files; commit or stash them first"
    if [ -n "$KERN_REPO" ]; then
        [ -z "$(git -C "$KERN_REPO" status --porcelain)" ] \
            || die "${KERN_REPO#$TREE/} has uncommitted changes or new files; commit or stash them first"
    fi

    # -- download (resumable) and check
    WORK="$WORKROOT/$d"; mkdir -p "$WORK"
    find "${WORK:?}" -mindepth 1 -maxdepth 1 ! -name "$name" -exec rm -rf {} +
    local ZIP="$WORK/$name"
    if [ -f "$ZIP" ] && { if [ -n "$SHA" ]; then [ "$(sha256sum "$ZIP" | cut -d' ' -f1)" = "$SHA" ]; \
                          else unzip -tqq "$ZIP" >/dev/null 2>&1; fi; }; then
        ok "already downloaded: $name"
    else
        say "downloading $name (resumes if it was cut off) ..."
        curl -fL --retry 4 --retry-delay 3 -C - -o "$ZIP" "${URL%%\?*}" || die "download failed; run again to resume"
    fi
    say "checking it ..."
    local GOT; GOT="$(sha256sum "$ZIP" | cut -d' ' -f1)"
    if [ -n "$SHA" ]; then
        [ "$GOT" = "$SHA" ] || { rm -f "$ZIP"; die "$name doesn't match sha256; deleted it, run again to download it fresh"; }
        ok "sha256 verified"
    else
        warn "no sha256 provided; calculated sha256 is: $GOT"
        SHA="$GOT"
    fi
    unzip -tqq "$ZIP" >/dev/null 2>&1 || { rm -f "$ZIP"; die "$name is damaged; deleted it, run again to download it fresh"; }

    # -- device + vendor blobs & firmware
    say "regenerating $REL and vendor/google/$d (blobs + radio) ..."
    mkdir -p "$WORK/tmp" "$EROFS_BIN"; ln -sfn "$EROFS" "$EROFS_BIN/fsck.erofs"
    VEND_TOUCHED="$VEND"
    DEV_TOUCHED="$DEV_REPO"
    firmware_list "$d" "$APV"

    local rc=0
    ( cd "$APV" && PATH="$EROFS_BIN:$PATH" TMPDIR="$WORK/tmp" PYTHONUNBUFFERED=1 ./extract-files.py "$ZIP" ) 2>&1 \
        | tee "$WORK/extract.log" || rc=$?
    if [ "$rc" -ne 0 ] || grep -q "failed to process" "$WORK/extract.log"; then
        short_elfs "$VEND"
        die "extract-files.py failed (see above)"
    fi
    local parts missing="" p
    parts="$(grep -v '^#' "$PFW" | sed -n 's/^\([^;]*\)\.img;.*/\1/p')"
    for p in $parts; do [ -f "$VEND/radio/$p.img" ] || missing="$missing $p"; done
    [ -z "$missing" ] || die "firmware missing from vendor/google/$d/radio:$missing"
    grep -q "AB_OTA_PARTITIONS" "$VEND/BoardConfigVendor.mk" 2>/dev/null \
        || die "vendor/google/$d/BoardConfigVendor.mk doesn't add the firmware to the OTA"
    ok "radio: $(echo $parts)"

    # -- kernel prebuilts (device/google/<d>-kernels/<ver>)
    if [ -n "$KDIR" ] && [ -n "$KERN_REPO" ]; then
        KERN_TOUCHED="$KERN_REPO"
        update_kernel_repo "$d" "$ZIP" "$KDIR" "$WORK"
    elif [ "$DO_KERNEL" -eq 1 ]; then
        warn "$d: no device/google/*-kernels repo found in this tree, skipping kernel"
    fi

    # -- commit device repo
    local dev_rel="${DEV_REPO#$TREE/}"
    git -C "$DEV_REPO" add -A
    if git -C "$DEV_REPO" diff --cached --quiet; then
        ok "$dev_rel: already up to date for $BID"
    elif [ "$DO_COMMIT" -eq 1 ]; then
        git -C "$DEV_REPO" commit -q -m "$d: Update to $BID"
        ok "$dev_rel: committed $(git -C "$DEV_REPO" rev-parse --short HEAD) \"$d: Update to $BID\""
        echo "push $dev_rel" >> "$RESULTS"
    else
        warn "$dev_rel: staged, not committed (--no-commit)"
    fi
    DEV_TOUCHED=""

    # -- commit kernel repo
    if [ -n "$KERN_REPO" ]; then
        local kern_rel="${KERN_REPO#$TREE/}"
        git -C "$KERN_REPO" add -A
        if git -C "$KERN_REPO" diff --cached --quiet; then
            ok "$kern_rel: already on $BID"
        elif [ "$DO_COMMIT" -eq 1 ]; then
            git -C "$KERN_REPO" commit -q -m "$d: Update prebuilt kernel to $BID"
            ok "$kern_rel: committed $(git -C "$KERN_REPO" rev-parse --short HEAD) \"$d: Update prebuilt kernel to $BID\""
            echo "push $kern_rel" >> "$RESULTS"
        else
            warn "$kern_rel: staged, not committed (--no-commit)"
        fi
        KERN_TOUCHED=""
    fi

    # -- commit vendor repo
    lfs_firmware "$VEND"
    git -C "$VEND" add -A
    local push="-"
    if git -C "$VEND" diff --cached --quiet; then
        ok "vendor/google/$d: already on $BID"
    elif [ "$DO_COMMIT" -eq 1 ]; then
        git -C "$VEND" commit -q -m "$d: Update to $BID"
        ok "vendor/google/$d: committed $(git -C "$VEND" rev-parse --short HEAD) \"$d: Update to $BID\""
        push="vendor/google/$d"
    else
        warn "vendor/google/$d: staged, not committed (--no-commit)"
    fi
    VEND_TOUCHED=""

    # -- optionally update vars/<d>
    if [ "$UPDATE_VARS" -eq 1 ] && [ -n "$OVERRIDE_URL" ]; then
        update_vars_file "$d" "$BID" "$URL" "$SHA"
    fi

    echo "ok $d $BID $push" >> "$RESULTS"

    # -- clean up this phone
    if [ "$KEEP" -eq 1 ]; then
        find "${WORK:?}" -mindepth 1 -maxdepth 1 ! -name "$name" -exec rm -rf {} +
        ok "kept the download: ${ZIP#$TREE/}"
    else
        rm -rf "${WORK:?}"; ok "deleted the download and everything unpacked"
    fi
    WORK=""
}

FAILED=()
for d in "${PHONES[@]}"; do
    set +e
    ( set -e; trap phone_cleanup EXIT; update_phone "$d" )
    rc=$?
    set -e
    [ "$rc" -eq 0 ] && continue
    FAILED+=("$d")
    [ "$rc" -ge 128 ] && { echo; die "interrupted"; }
done

echo
DONE=(); PUSH=()
while read -r st d bid push; do
    case "$st" in
        ok) DONE+=("$d:$bid"); [ "$push" = "-" ] || PUSH+=("$push");;
        push) case " ${PUSH[*]:-} " in *" $d "*) ;; *) PUSH+=("$d");; esac;;
    esac
done < "$RESULTS"
[ ${#DONE[@]} -gt 0 ] && say "DONE: ${DONE[*]}"
if [ ${#PUSH[@]} -gt 0 ]; then
    echo "   Review, then push:"
    for r in "${PUSH[@]}"; do echo "     git -C $TREE/$r push origin HEAD:$BRANCH"; done
fi
if [ ${#FAILED[@]} -gt 0 ]; then
    printf '\033[1;31m STOPPED for:\033[0m %s (see above; their device, kernel & vendor repos are as they were)\n' "${FAILED[*]}" >&2
    exit 1
fi