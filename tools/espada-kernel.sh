#!/bin/bash
#
# SPDX-FileCopyrightText: 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
# The Espada kernel (Kevtrejo37: CASS scheduler, Simple LMK, 6.12 LTS) on a Pixel 11 build.
#
#   vendor/alch3my/tools/espada-kernel.sh install <Espada zip or folder> [phone...]
#   vendor/alch3my/tools/espada-kernel.sh remove [phone...]
#   vendor/alch3my/tools/espada-kernel.sh status [phone...]
#
# The whole how-to (what the tree needs, install, flash, updates, errors): espada-kernel.md.
#
# Phones: grizzly (11 Pro), kodiak (11 Pro XL), cubs; by default every one in the tree.
#
# Espada is flashed as a pair, its boot (kernel) and its vendor_kernel_boot (first-stage
# modules), and the two must always match. install checks the pair against the phone's stock
# files before anything changes:
#   - the kernel and every module in its vendor_kernel_boot are one build;
#   - every stock vendor_dlkm module still finds the symbols it needs, at the same versions,
#     so nothing fails to load after flashing;
#   - both fit their partitions.
# Then it puts the pair in vendor/google/espada-kernel/<phone>: boot.img is the stock boot
# header (OS version, security patch level, command line) around Espada's kernel, so the
# phone's patch level doesn't move, and going back to stock later isn't a downgrade.
# The device tree builds with the pair when that folder holds both images, and with the
# stock pair when it's gone. remove takes it away.

set -euo pipefail

say() { echo " $*"; }
die() { echo "  STOPPED: $*"; exit 1; }

# A tree's top has build/envsetup.sh AND build/make; vendor/alch3my has a build/envsetup.sh
# of its own, so that alone would stop inside it.
is_top() { [ -f "$1/build/envsetup.sh" ] && [ -d "$1/build/make" ]; }
find_top() {
    local d="$1"
    while [ "$d" != "/" ]; do
        is_top "$d" && { echo "$d"; return; }
        d="$(dirname "$d")"
    done
}
# The tree this script is in (<tree>/vendor/alch3my/tools), else the one you're standing in;
# ANDROID_BUILD_TOP last, since it can be left over from lunch in another tree.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOP="$(find_top "$HERE")"
[ -n "$TOP" ] || TOP="$(find_top "$PWD")"
[ -n "$TOP" ] || TOP="${ANDROID_BUILD_TOP:-}"
[ -n "$TOP" ] && is_top "$TOP" || die "run this inside your source tree"
PY="$HERE/espada-kernel.py"
ESPADA_ROOT="$TOP/vendor/google/espada-kernel"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

cmd="${1:-}"; shift || true
src=""
if [ "$cmd" = install ]; then
    src="${1:-}"; shift || true
    [ -n "$src" ] && [ -e "$src" ] || die "give the Espada zip (or the folder it unzipped to): install <zip> [phone...]"
    src="$(cd "$(dirname "$src")" && pwd)/$(basename "$src")"
fi
case "$cmd" in install|remove|status) ;; *) sed -n '7,24p' "$0" | sed 's/^# \{0,1\}//'; exit 1;; esac

# A phone's device tree: device/google/<phone> as usual, else wherever under device/ a folder of
# that name holds a BoardConfig.mk.
phone_dir() {
    local f
    if [ -d "$TOP/device/google/$1" ]; then echo "$TOP/device/google/$1"; return; fi
    f=$(find "$TOP/device" -maxdepth 4 -path "*/$1/BoardConfig*.mk" -not -path "*-kernels/*" \
        2>/dev/null | head -1)
    [ -n "$f" ] || return 0
    f="$(dirname "$f")"
    # <tree>/<phone>/BoardConfig.mk: the device tree is the folder above.
    [ "$(basename "$(dirname "$f")")" = "$1" ] && f="$(dirname "$f")"
    echo "$f"
}
declare -A PHONE_DIR=()
phones=("$@")
if [ ${#phones[@]} -eq 0 ]; then
    for p in cubs grizzly kodiak; do
        [ -n "$(phone_dir "$p")" ] && phones+=("$p")
    done
fi
[ ${#phones[@]} -gt 0 ] || die "no Pixel 11 device tree (grizzly, kodiak or cubs) under $TOP/device"
for p in "${phones[@]}"; do
    PHONE_DIR[$p]="$(phone_dir "$p")"
    [ "$cmd" != install ] || [ -n "${PHONE_DIR[$p]}" ] || die "no device tree for $p under $TOP/device"
done

boot_partition_size() {
    local v
    v=$(grep -hs '^BOARD_BOOTIMAGE_PARTITION_SIZE' "$TOP"/device/google/malibu/BoardConfig*.mk \
        "${PHONE_DIR[$1]}"/*/BoardConfig.mk "${PHONE_DIR[$1]}"/BoardConfig*.mk 2>/dev/null \
        | tail -1 | sed 's/.*:= *//')
    echo "${v:-67108864}"
}

# The generated vendor/google/<phone>-images/Android.mk installs the stock vendor_kernel_boot;
# it has to take Espada's when the pair is there. Images extracted with an older script lack
# that switch: add it (the file is generated and local, so nothing tracked changes).
wire_images_mk() {
    local mk="$TOP/vendor/google/$1-images/Android.mk"
    [ -f "$mk" ] || die "no $mk: extract the stock images first (pixel-update.sh or extract-images.sh)"
    grep -q "espada-kernel" "$mk" && return 0
    python3 - "$mk" "$1" <<'EOF'
import re, sys
p, d = sys.argv[1], sys.argv[2]
s = open(p).read()
m = re.search(r'^\$\(call add-radio-file-sha1-checked,radio/vendor_kernel_boot\.img,[0-9a-f]+\)$', s, re.M)
if not m:
    sys.exit("no stock vendor_kernel_boot line in " + p)
block = ("ifneq ($(wildcard vendor/google/espada-kernel/%s/vendor_kernel_boot.img),)\n"
         "$(PRODUCT_OUT)/vendor_kernel_boot.img: vendor/google/espada-kernel/%s/vendor_kernel_boot.img\n"
         "\t$(transform-prebuilt-to-target)\n"
         "INSTALLED_RADIOIMAGE_TARGET += $(PRODUCT_OUT)/vendor_kernel_boot.img\n"
         "else\n%s\nendif" % (d, d, m.group(0)))
open(p, "w").write(s[:m.start()] + block + s[m.end():])
EOF
    say "  vendor/google/$1-images/Android.mk now takes Espada's vendor_kernel_boot when it's there"
}

tree_hook() {
    # The device tree's own folder, and its parent: a family tree can hold the phone's config.
    grep -rqs "espada-kernel" --include='BoardConfig*.mk' "${PHONE_DIR[$1]}" "$(dirname "${PHONE_DIR[$1]}")/$1" \
        || die "${PHONE_DIR[$1]#$TOP/} has no Espada switch in its BoardConfig.mk: apply the device tree part of the kit first"
}

# Stock modules of one dlkm partition (vendor_dlkm or system_dlkm), with its modules.load,
# modules.blocklist and modules.dep. First the stock copy in device/google/<phone>-kernels
# (Google's 4K module set, as pixel-update.sh takes it from the factory image); else the
# prebuilt image, from its main lib/modules folder only: 16 KB page devices also carry a
# 16k-mode set with lists of its own, which isn't what the phone loads. A set is used only
# when every module its modules.load and modules.dep name is there.
# vendor_dlkm's modules.dep also names the GKI modules it uses from system_dlkm
# (/system_dlkm/lib/modules/...): those count as there when the system_dlkm set has them.
missing_modules() {   # <dir> [<other set dir>]: the modules its lists name that neither has
    local m b
    { cat "$1/modules.load" 2>/dev/null || true
      [ ! -f "$1/modules.dep" ] || tr ' :' '\n\n' < "$1/modules.dep"; } \
        | { grep '\.ko$' || true; } | while read -r m; do
            b=$(basename "$m")
            [ -f "$1/$b" ] || { [ -n "${2:-}" ] && [ -f "$2/$b" ]; } || echo "$b"
        done | sort -u
}
# Extracted modules can be there but damaged: an older fsck.erofs writes files whose
# compression it can't undo as empty or partial ones. Those count as missing.
damaged_modules() { python3 "$PY" verify "$1"; }
complete() {   # <dir> [<other set dir>]
    [ -f "$1/modules.load" ] && [ -z "$(missing_modules "$1" "${2:-}")" ] \
        && [ -z "$(damaged_modules "$1")" ]
}
# fsck.erofs: the tree's own (built with the tree, current) first, then the system's.
erofs_tools() {
    local t
    for t in "$TOP/out/host/linux-x86/bin/fsck.erofs" "$TOP/out/soong/host/linux-x86/bin/fsck.erofs" \
             "$(command -v fsck.erofs 2>/dev/null || true)"; do
        [ -n "$t" ] && [ -x "$t" ] && echo "$t"
    done
}
stock_modules() {   # <phone> <partition> <work dir> [<system_dlkm set, for vendor_dlkm>]
    local d="$1" part="$2" work="$3" other="${4:-}" img="$TOP/vendor/google/$1-images/images/$2.img"
    local out="$work/$part" from="" fs dir ko tried=""
    for ko in "$TOP/device/google/$d-kernels"/*/"$part" "${PHONE_DIR[$d]}-kernels"/*/"$part"; do
        [ -d "$ko" ] || continue
        rm -rf "${out:?}"; mkdir -p "$out"
        cp -t "$out" "$ko"/*.ko 2>/dev/null || continue
        [ -f "$ko.modules.load" ] && cp "$ko.modules.load" "$out/modules.load"
        [ -f "$ko.modules.blocklist" ] && cp "$ko.modules.blocklist" "$out/modules.blocklist"
        [ -f "$ko.modules.dep" ] && cp "$ko.modules.dep" "$out/modules.dep"
        if complete "$out" "$other"; then from="${ko#$TOP/}"; break; fi
        tried="${ko#$TOP/} lacks $(missing_modules "$out" "$other" | wc -l) of its listed modules ($(missing_modules "$out" "$other" | head -6 | tr '\n' ' '))"
    done
    [ -n "$from" ] || echo "  stock copy: ${tried:-no device/google/$d-kernels/*/$part here}" >&2
    if [ -z "$from" ] && [ -f "$img" ]; then
        local tool why=""
        while read -r tool; do
            [ -n "$tool" ] || continue
            rm -rf "${out:?}" "${work:?}/${part}_fs"; mkdir -p "$out"
            fs="$work/${part}_fs"
            if [ "$tool" = debugfs ]; then
                mkdir -p "$fs"; debugfs -R "rdump / $fs" "$img" >/dev/null 2>&1 || continue
            else
                "$tool" --extract="$fs" "$img" >/dev/null 2>&1 || true
            fi
            # The main set: the shallowest modules.load outside any 16k folder.
            dir=$(find "$fs" -name modules.load -not -path '*16k*' 2>/dev/null \
                  | awk '{ print length($0) " " $0 }' | sort -n | head -1 | cut -d' ' -f2-)
            [ -n "$dir" ] || continue
            dir=$(dirname "$dir")
            cp -t "$out" "$dir"/*.ko 2>/dev/null || true
            for f in modules.load modules.blocklist modules.dep; do
                [ -f "$dir/$f" ] && cp "$dir/$f" "$out/$f"
            done
            if complete "$out" "$other"; then
                from="images/$part.img (${dir#$fs/}, read with ${tool#$TOP/})"; break
            fi
            why="${tool#$TOP/}: $(missing_modules "$out" "$other" | wc -l) missing, $(damaged_modules "$out" | wc -l) damaged ($( { missing_modules "$out" "$other"; damaged_modules "$out"; } | head -6 | tr '\n' ' '))"
            echo "  $part.img with $why" >&2
        done < <(erofs_tools; command -v debugfs >/dev/null && echo debugfs)
        if [ -z "$from" ] && [ "$part" = vendor_dlkm ]; then
            echo "  $part.img couldn't be read whole: build the tree once (m fsck.erofs gives" >&2
            echo "  out/host/linux-x86/bin/fsck.erofs, which reads Google's images), or install a newer erofs-utils" >&2
        fi
    fi
    [ -n "$from" ] || rm -rf "${out:?}"
    mkdir -p "$out"
    echo "  stock $part modules: $(ls "$out"/*.ko 2>/dev/null | wc -l) from ${from:-nowhere}" >&2
    echo "$out"
}

install_one() {
    local d="$1" images="$TOP/vendor/google/$1-images" work out kfile release dlkm sdlkm
    say "---- $d (${PHONE_DIR[$d]#$TOP/}, tree $TOP) ----"
    [ -f "$images/images/boot.img" ] || die "no $images/images/boot.img (the stock boot image)"
    [ -f "$images/radio/vendor_kernel_boot.img" ] || die "no $images/radio/vendor_kernel_boot.img"
    tree_hook "$d"
    work="$WORK/$d"; mkdir -p "$work"
    if ! python3 "$PY" find "$src" "$d" "$work/espada" > "$work/find.log"; then
        cat "$work/find.log"; exit 1
    fi
    grep -v "^/" "$work/find.log" || true
    kfile=$(tail -1 "$work/find.log")
    [ -f "$kfile" ] || die "couldn't take $d's kernel out of $src"
    sdlkm=$(stock_modules "$d" system_dlkm "$work")
    dlkm=$(stock_modules "$d" vendor_dlkm "$work" "$sdlkm")
    out="$work/pair"
    if ! python3 "$PY" build "$kfile" "$work/espada/vendor_kernel_boot.img" \
        "$images/images/boot.img" "$images/radio/vendor_kernel_boot.img" "$dlkm" "$sdlkm" \
        "$(boot_partition_size "$d")" "$out" > "$work/build.log"; then
        grep -v "^RELEASE=" "$work/build.log"
        say "  Nothing changed for $d."; exit 1
    fi
    grep -v "^RELEASE=" "$work/build.log"
    release=$(sed -n 's/^RELEASE=//p' "$work/build.log")
    [ -n "$release" ] && [ -f "$out/boot.img" ] || die "the checks didn't pass, so nothing changed for $d"
    wire_images_mk "$d"
    mkdir -p "$ESPADA_ROOT/$d"
    cp "$out/boot.img" "$out/vendor_kernel_boot.img" "$ESPADA_ROOT/$d/"
    {
        echo "Espada kernel $release"
        echo "from: $(basename "$src") (sha256 $(sha256sum "$src" 2>/dev/null | cut -c1-64 || echo folder))"
        echo "installed: $(date -u +%Y-%m-%dT%H:%MZ) by vendor/alch3my/tools/espada-kernel.sh"
        echo "stock pair: $(sha1sum "$images/images/boot.img" | cut -c1-12) / $(sha1sum "$images/radio/vendor_kernel_boot.img" | cut -c1-12)"
    } > "$ESPADA_ROOT/$d/ESPADA.txt"
    say "  $d builds with Espada $release now (vendor/google/espada-kernel/$d)"
}

case "$cmd" in
install)
    command -v python3 >/dev/null || die "needs python3"
    command -v lz4 >/dev/null || die "needs lz4 (sudo apt install lz4)"
    for d in "${phones[@]}"; do install_one "$d"; done
    # Simple LMK: lmkd uses the kernel's killer, and must then not start its own pressure
    # monitors when system_server asks it to after boot.
    if ! grep -qs "use_inkernel_interface || monitors_initialized" "$TOP/system/memory/lmkd/lmkd.cpp"; then
        say "WARNING: system/memory/lmkd doesn't have the Simple LMK fix (\"lmkd: skip LMK_START_MONITORING"
        say "  when using in-kernel interface\"); without it lmkd can crash after boot on Espada."
        say "  Apply it again (a repo sync to a new AOSP tag takes it out)."
    fi
    say "Done. Build and flash as usual (no clean needed). After the first boot, check:"
    say "  adb shell uname -r                       (the Espada release above)"
    say "  adb shell 'dmesg | grep -iE \"disagrees about|Unknown symbol|module verification\"'   (nothing)"
    say "  adb shell getprop init.svc.lmkd          (running)"
    say "Back to Google's kernel: vendor/alch3my/tools/espada-kernel.sh remove"
    ;;
remove)
    # Only the pair and its note: vendor/google/espada-kernel can be a synced repo (README, .git).
    for d in "${phones[@]}"; do
        if [ -f "$ESPADA_ROOT/$d/boot.img" ] || [ -f "$ESPADA_ROOT/$d/vendor_kernel_boot.img" ]; then
            rm -f "${ESPADA_ROOT:?}/${d:?}/boot.img" "${ESPADA_ROOT:?}/${d:?}/vendor_kernel_boot.img" \
                "${ESPADA_ROOT:?}/${d:?}/ESPADA.txt"
            rmdir "$ESPADA_ROOT/$d" 2>/dev/null || true
            say "$d: back to the stock kernel pair on the next build"
        else
            say "$d: already on the stock kernel"
        fi
    done
    rmdir "$ESPADA_ROOT" 2>/dev/null || true
    if git -C "$ESPADA_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        say "vendor/google/espada-kernel is a git checkout: commit the removal there, or a later"
        say "  pull puts Espada back."
    fi
    ;;
status)
    for d in "${phones[@]}"; do
        note="$ESPADA_ROOT/$d/ESPADA.txt"
        if [ ! -f "$note" ]; then
            say "$d: stock kernel"
            continue
        fi
        say "$d: $(head -1 "$note")"
        # The pair was checked against one stock firmware; boot.img also carries its patch level.
        images="$TOP/vendor/google/$d-images"
        want=$(sed -n 's/^stock pair: //p' "$note")
        if [ -f "$images/images/boot.img" ] && [ -f "$images/radio/vendor_kernel_boot.img" ]; then
            have="$(sha1sum "$images/images/boot.img" | cut -c1-12) / $(sha1sum "$images/radio/vendor_kernel_boot.img" | cut -c1-12)"
            if [ -n "$want" ] && [ "$want" != "$have" ]; then
                say "  WARNING: checked against other stock firmware than vendor/google/$d-images has now."
                say "  Run install again with the same Espada zip, so its modules are checked against this"
                say "  firmware and boot.img takes its patch level."
            fi
        fi
    done
    ;;
esac
