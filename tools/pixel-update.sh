#!/usr/bin/env bash
#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#
# pixel-update.sh - fill vendor/google/<d>, device/google/<tree>/<d>,
# vendor/google/<d>-images (Pixel 11 prebuilt stock vendor mode), and
# device/google/<tree|d>-kernels/<ver> for any Pixel from the factory image in
# vendor/alch3my/vars/<d> (or an overridden --url):
#   - vendor/google/<d>: proprietary blobs, radio/*.img firmware, and vendor makefiles
#     (in prebuilt stock vendor mode, /vendor & /vendor_dlkm installs are stripped so
#      BOARD_PREBUILT_VENDORIMAGE never conflicts with Soong/Make)
#   - vendor/google/<d>-images (prebuilt stock vendor mode — auto-detected for Pixel 11
#     trees using BOARD_PREBUILT_VENDORIMAGE / BoardConfigImages.mk or --prebuilt-vendor):
#     untouched stock boot.img, dtbo.img, vendor.img, vendor_dlkm.img, system_dlkm.img,
#     vendor_kernel_boot.img, first-stage usb_phy_fw*.bin + fstab.malibu, recovery HALs,
#     generated BoardConfigImages.mk / <d>-images.mk / Android.mk / Android.bp / SHA256SUMS,
#     and a safety .gitignore (local-only, never added to push output)
#   - device/google/<tree>/<d>: updated proprietary-firmware.txt & extract-files outputs
#   - device/google/<tree|d>-kernels/<ver>:
#       * Pixel 11 split layout (system_dlkm/ + vendor_dlkm/ subdirs): Image.lz4, dtbo.img,
#         vendor_kernel_boot.img, system_dlkm/*.ko + modules.load, vendor_dlkm/*.ko +
#         modules.load/blocklist (skipped automatically in prebuilt stock vendor mode unless
#         --kernel-dir or --kernel-only is passed)
#       * Pixel 6-10 flat LineageOS layout (already populated like caimito-kernels/6.1 OR
#         a fresh skeleton like muzel-kernels/6.6): boot.img, dtbo.img, dtb.img + split
#         *.dtb, every *.ko in one folder, and every *.modules.load / *.modules.blocklist,
#         automatically un-ignoring prebuilt files in .gitignore so git tracks them
#
# The firmware list (proprietary-firmware.txt) is read from the factory image's own
# bootloader and radio packs, so every Tensor generation gets exactly what Google ships.
# The build fingerprint/description (alch3my_<d>.mk) and every literal BOOT_/VENDOR_
# SECURITY_PATCH date in the device and family BoardConfigs are set from the image's
# vendor build.prop and boot image.
#
# Full device/google/ auto-sync (enabled by default; reversible with --revert-auto):
#   - Proprietary blob lists (proprietary-files*.txt): comments out blobs dropped by stock
#     before extract-files.py runs and auto-adds newly required stock ELF DT_NEEDED libs
#   - Properties (product.prop, system_ext.prop, and vendor.prop/vendor_props.mk in legacy
#     mode): updates changed stock keys in-place and adds missing stock Bluetooth/Audio/HW
#     props under reversible markers (never touches build stamps or custom ROM props)
#   - VINTF manifests (vintf/*.xml): bumps changed HAL versions and appends new stock HALs
#     in legacy mode (skipped for vendor VINTF in prebuilt stock vendor mode)
#   - SELinux policy (sepolicy/): merges new stock file/property/service contexts (system_ext
#     + mac_permissions cert hashes in prebuilt-vendor mode; vendor contexts in legacy mode)
#   - RRO overlays (rro_overlays/ & overlay/): updates matching prebuilt overlay APKs and
#     syncs changed stock scalar resource values when aapt2 is available
#   - Structural BoardConfig.mk & device.mk edits (prebuilt stock vendor mode): comments out
#     conflicting vendor build flags and wires BoardConfigImages.mk + <d>-images.mk cleanly
#
#   pixel-update                 (after . build/envsetup.sh) asks which phone(s)
#   pixel-update grizzly         one phone (any codename in vendor/alch3my/vars/pixels)
#   pixel-update grizzly --prebuilt-vendor
#   pixel-update grizzly --images-only --url <factory_zip_url>
#   pixel-update grizzly --revert-auto
#   pixel-update caiman komodo   several
#   pixel-update all             every Pixel this tree has, one after the other
#   pixel-update blazer --url <factory_zip_url> --update-vars
#   bash vendor/alch3my/tools/pixel-update.sh [phones|all] [options]
#
# Options:
#   --tree DIR            the source tree (default: found from this script's place)
#   --url URL             override image_url with a custom factory image URL (single phone only)
#   --build-id ID         override build_id (auto-detected from factory zip filename if omitted)
#   --sha256 HASH         override image_sha256 (prompted if omitted with --url; blank skips check)
#   --update-vars         write the new build_id, image_url, and image_sha256 back to vars/<d>
#   --prebuilt-vendor     force prebuilt stock vendor mode (vendor/google/<d>-images + strip /vendor
#                         from vendor/google/<d> + structural BoardConfig/device.mk wiring)
#   --no-prebuilt-vendor  force legacy rebuilt-vendor mode even if <d>-images or prebuilt flags exist
#   --images-only         only refresh vendor/google/<d>-images from the factory image (no blobs,
#                         device/vendor commits, or *-kernels updates)
#   --no-auto-device      disable all extra device/google/ auto-edits (blobs, props, VINTF,
#                         sepolicy, RRO overlays, and structural BoardConfig/device.mk edits)
#   --no-sync-blobs       skip auto-syncing proprietary-files*.txt before extract-files.py
#   --no-sync-props       skip auto-syncing product.prop / system_ext.prop / vendor props
#   --no-sync-vintf       skip auto-syncing VINTF XML manifests
#   --no-sync-sepolicy    skip auto-syncing sepolicy contexts / mac_permissions.xml
#   --no-sync-rro         skip auto-syncing RRO overlays
#   --no-sync-board       skip structural BoardConfig.mk / device.mk prebuilt-vendor edits
#   --revert-auto         cleanly revert all marked in-place auto-edits for the phone(s)
#                         (prompts "Are you sure?" before modifying any repo)
#   --no-kernel           skip updating device/google/*-kernels
#   --kernel-only         only update device/google/*-kernels (no blobs, firmware or device
#                         files): for a phone whose kernel lags its vendor. Pass --url/--build-id
#                         of the build vendor/google/<d> was extracted from, so they match.
#   --kernel-dir DIR      the kernel repo or version directory to fill (single phone), e.g.
#                         device/google/muzel-kernels or device/google/muzel-kernels/6.6
#   --no-meta             don't update the fingerprint / build description and security patch
#                         (by default they're read from the image's vendor build.prop and
#                         boot image, and written to alch3my_<d>.mk and the BoardConfigs)
#   --review              also write .pixel-update-review/<d>-<build id>/: VINTF HALs, vendor
#                         props and vendor blobs diff report alongside any auto-edits
#   --no-commit           stage, don't commit
#   --keep                keep the downloaded factory image without asking
#   --delete              delete the downloaded factory image without asking (default: prompt y/N)
#   -h | --help

set -euo pipefail
BRANCH=17

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ✔\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  !\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m STOPPED:\033[0m %s\n' "$*" >&2; exit 1; }
ask()  { local p="$1" r; printf '%s' "$p" >&2; IFS= read -r r || die "no answer for: $p"; printf '%s' "$r"; }

PHONES=(); ALL=0; TREE=""; DO_COMMIT=1; KEEP_MODE="ask"; DO_KERNEL=1; KERNEL_ONLY=0; KDIR_OVERRIDE=""
DO_META=1; REVIEW=0
PREBUILT_VENDOR_MODE="auto"; IMAGES_ONLY=0; REVERT_AUTO=0
SYNC_BLOBS=1; SYNC_PROPS=1; SYNC_VINTF=1; SYNC_SEPOLICY=1; SYNC_RRO=1; SYNC_BOARD=1
OVERRIDE_URL=""; OVERRIDE_BID=""; OVERRIDE_SHA=""; UPDATE_VARS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --tree)               TREE="$2"; shift 2;;
    --url)                OVERRIDE_URL="$2"; shift 2;;
    --build-id)           OVERRIDE_BID="$2"; shift 2;;
    --sha256)             OVERRIDE_SHA="$2"; shift 2;;
    --update-vars)        UPDATE_VARS=1; shift;;
    --prebuilt-vendor)    PREBUILT_VENDOR_MODE="force"; shift;;
    --no-prebuilt-vendor) PREBUILT_VENDOR_MODE="off"; shift;;
    --images-only)        IMAGES_ONLY=1; shift;;
    --no-auto-device)     SYNC_BLOBS=0; SYNC_PROPS=0; SYNC_VINTF=0; SYNC_SEPOLICY=0; SYNC_RRO=0; SYNC_BOARD=0; shift;;
    --no-sync-blobs)      SYNC_BLOBS=0; shift;;
    --no-sync-props)      SYNC_PROPS=0; shift;;
    --no-sync-vintf)      SYNC_VINTF=0; shift;;
    --no-sync-sepolicy)   SYNC_SEPOLICY=0; shift;;
    --no-sync-rro)        SYNC_RRO=0; shift;;
    --no-sync-board)      SYNC_BOARD=0; shift;;
    --revert-auto)        REVERT_AUTO=1; shift;;
    --no-kernel)          DO_KERNEL=0; shift;;
    --kernel-only)        KERNEL_ONLY=1; shift;;
    --no-meta)            DO_META=0; shift;;
    --review)             REVIEW=1; shift;;
    --kernel-dir)         KDIR_OVERRIDE="$2"; shift 2;;
    --no-commit)          DO_COMMIT=0; shift;;
    --keep)               KEEP_MODE="keep"; shift;;
    --delete)             KEEP_MODE="delete"; shift;;
    -h|--help)            awk 'NR>1 && /^#/{print; next} NR>1{exit}' "$0"; exit 0;;
    all)                  ALL=1; shift;;
    -*)                   die "unknown option $1 (see --help)";;
    *)                    PHONES+=("$1"); shift;;
  esac
done

# ---- the tree ----------------------------------------------------------------

if [ -z "$TREE" ]; then
  TREE="$(cd "$(dirname "$0")/../../.." && pwd -P)"
  [ -f "$TREE/build/envsetup.sh" ] || TREE="${ANDROID_BUILD_TOP:-}"
fi
[ -n "$TREE" ] && [ -f "$TREE/build/envsetup.sh" ] || die "can't find the source tree; pass --tree"
TREE="$(cd "$TREE" && pwd -P)"

[ "$KERNEL_ONLY" -eq 1 ] && [ "$DO_KERNEL" -eq 0 ] && die "--kernel-only and --no-kernel together do nothing"
[ "$KERNEL_ONLY" -eq 1 ] && [ "$REVIEW" -eq 1 ] && die "--review needs a full update (it compares the vendor partition)"
[ "$IMAGES_ONLY" -eq 1 ] && [ "$KERNEL_ONLY" -eq 1 ] && die "--images-only and --kernel-only cannot be used together"
[ "$IMAGES_ONLY" -eq 1 ] && [ "$REVIEW" -eq 1 ] && die "--review needs a full update (it compares the vendor partition)"
[ "$IMAGES_ONLY" -eq 1 ] && [ "$PREBUILT_VENDOR_MODE" = "off" ] && die "--images-only conflicts with --no-prebuilt-vendor"
if [ -n "$KDIR_OVERRIDE" ]; then
  case "$KDIR_OVERRIDE" in /*) ;; *) KDIR_OVERRIDE="$TREE/$KDIR_OVERRIDE";; esac
  [ -d "$KDIR_OVERRIDE" ] || die "--kernel-dir $KDIR_OVERRIDE isn't a directory"
fi

VARS="$TREE/vendor/alch3my/vars"
WORKROOT="$TREE/.pixel-update"

# where a phone's extract-files.py lives: device/google/<tree>/<d>/ or device/google/<d>/
device_dir() {
  local m=() f
  for f in "$TREE"/device/google/*/"$1"/extract-files.py "$TREE"/device/google/"$1"/extract-files.py; do
    [ -f "$f" ] && m+=("${f%/extract-files.py}")
  done
  [ ${#m[@]} -eq 1 ] && { printf '%s' "${m[0]}"; return 0; }
  [ ${#m[@]} -gt 1 ] && warn "$1: more than one device tree has it: ${m[*]#$TREE/}"
  return 1
}

# True if <device> should use prebuilt stock vendor / vendor_dlkm / system_dlkm images
# in vendor/google/<d>-images (auto-detected via BoardConfig or existing <d>-images dir).
is_prebuilt_vendor() {  # <device> [dev_repo]
  local d="$1" dev_repo="${2:-}"
  if [ "$IMAGES_ONLY" -eq 1 ] || [ "$PREBUILT_VENDOR_MODE" = "force" ]; then
    return 0
  fi
  if [ "$PREBUILT_VENDOR_MODE" = "off" ]; then
    return 1
  fi
  case "$d" in
    grizzly|kodiak) return 0 ;;
  esac
  [ -d "$TREE/vendor/google/$d-images" ] && return 0
  if [ -n "$dev_repo" ] && [ -d "$dev_repo" ]; then
    if find "$dev_repo" -maxdepth 3 -type f -name 'BoardConfig*.mk' -not -path '*/.git/*' \
        -exec grep -qE '^[[:space:]]*[^#].*(BOARD_PREBUILT_VENDORIMAGE|BoardConfigImages\.mk)' {} + 2>/dev/null; then
      return 0
    fi
  fi
  return 1
}

# True if <dir> is a kernel version directory (split Pixel 11, populated flat, or
# unpopulated LineageOS skeleton with *.modules.load / init.insmod.*.cfg).
is_kernel_leaf() {  # <dir>
  local dir="$1"
  [ -d "$dir" ] || return 1
  [ -d "$dir/system_dlkm" ] && return 0
  [ -d "$dir/vendor_dlkm" ] && return 0
  if [ -f "$dir/Image.lz4" ] || [ -f "$dir/Image" ] || [ -f "$dir/boot.img" ] || [ -f "$dir/dtbo.img" ]; then
    return 0
  fi
  compgen -G "$dir/*.ko" >/dev/null && return 0
  compgen -G "$dir/*.modules.load" >/dev/null && return 0
  [ -f "$dir/modules.load" ] && return 0
  compgen -G "$dir/init.insmod.*.cfg" >/dev/null && return 0
  return 1
}

# Given either a kernel version dir (device/google/muzel-kernels/6.6) OR the repo root
# (device/google/muzel-kernels), resolve to the actual version dir.
resolve_kernel_dir() {  # <base_dir>
  local base="${1%/}"
  [ -d "$base" ] || return 1
  if is_kernel_leaf "$base"; then
    printf '%s' "$base"
    return 0
  fi
  local matches=() non16k=() sub
  while IFS= read -r sub; do
    if is_kernel_leaf "$sub"; then
      matches+=("$sub")
      case "$(basename "$sub")" in
        16k|16kb) ;;
        *) non16k+=("$sub") ;;
      esac
    fi
  done < <(find "$base" -mindepth 1 -maxdepth 2 -type d ! -path '*/.git*' | sort)

  if [ ${#non16k[@]} -eq 1 ]; then
    printf '%s' "${non16k[0]}"
    return 0
  elif [ ${#matches[@]} -eq 1 ]; then
    printf '%s' "${matches[0]}"
    return 0
  elif [ ${#non16k[@]} -gt 1 ]; then
    warn "multiple kernel version dirs under ${base#$TREE/}: ${non16k[*]#$TREE/} (using ${non16k[0]#$TREE/}; pass exact --kernel-dir to override)"
    printf '%s' "${non16k[0]}"
    return 0
  elif [ ${#matches[@]} -gt 1 ]; then
    warn "multiple kernel version dirs under ${base#$TREE/}: ${matches[*]#$TREE/} (using ${matches[0]#$TREE/}; pass exact --kernel-dir to override)"
    printf '%s' "${matches[0]}"
    return 0
  fi
  return 1
}

# The device repo plus every other device/google/<x> repo its makefiles include
# recursively (e.g. muzel -> laguna -> gs-common), kernel repos left out.
family_repos() {  # <device repo>
  local queue=("$1") seen=" $1 " cur r p
  while [ ${#queue[@]} -gt 0 ]; do
    cur="${queue[0]}"
    queue=("${queue[@]:1}")
    printf '%s\n' "$cur"
    while IFS= read -r p; do
      case "$p" in *-kernels) continue;; esac
      r="$TREE/$p"
      [ -d "$r" ] || continue
      r="$(git -C "$r" rev-parse --show-toplevel 2>/dev/null || true)"
      [ -n "$r" ] || continue
      case "$seen" in *" $r "*) continue;; esac
      seen="$seen$r "
      queue+=("$r")
    done < <(grep -rhoE 'device/google/[A-Za-z0-9_-]+' --include='*.mk' "$cur" 2>/dev/null | sort -u)
  done
  return 0
}

# where a phone's prebuilt kernel version directory lives:
#   - Pixel 11 per-device: device/google/grizzly-kernels/6.12
#   - LineageOS shared family: device/google/caimito-kernels/6.1, device/google/muzel-kernels/6.6
kernel_dir() {  # <device> <apv_dir>
  local d="$1" apv="$2" tree_name dev_repo kbase=""
  tree_name="$(basename "$(dirname "$apv")")"
  dev_repo="$(git -C "$apv" rev-parse --show-toplevel 2>/dev/null || dirname "$apv")"

  # 1. Explicit TARGET_KERNEL_DEVICE + TARGET_LINUX_KERNEL_VERSION in device makefiles
  local tkdev tkver
  tkdev="$(grep -rhoE 'TARGET_KERNEL_DEVICE\s*[:?]?=\s*[A-Za-z0-9_-]+' --include='*.mk' "$dev_repo" 2>/dev/null | head -1 | awk '{print $NF}' || true)"
  tkver="$(grep -rhoE 'TARGET_LINUX_KERNEL_VERSION\s*[:?]?=\s*[0-9.]+' --include='*.mk' "$dev_repo" 2>/dev/null | head -1 | awk '{print $NF}' || true)"
  if [ -n "$tkdev" ] && [ -n "$tkver" ] && [ -d "$TREE/device/google/$tkdev-kernels/$tkver" ]; then
    resolve_kernel_dir "$TREE/device/google/$tkdev-kernels/$tkver" && return 0
  fi

  # 2. Standard naming: device/google/<d>-kernels, device/google/<tree>-kernels, device/google/<tkdev>-kernels
  for kbase in \
    "$TREE/device/google/$d-kernels" \
    "$TREE/device/google/$tree_name-kernels" \
    ${tkdev:+"$TREE/device/google/$tkdev-kernels"}; do
    [ -d "$kbase" ] || continue
    resolve_kernel_dir "$kbase" && return 0
  done

  # 3. Literal device/google/<x>-kernels(/<ver>)? references across the device & family repos
  local repo rel_k
  while IFS= read -r repo; do
    while IFS= read -r rel_k; do
      [ -n "$rel_k" ] || continue
      if [ -d "$TREE/$rel_k" ]; then
        resolve_kernel_dir "$TREE/$rel_k" && return 0
      fi
      kbase="$TREE/${rel_k%%-kernels*}-kernels"
      if [ -d "$kbase" ]; then
        resolve_kernel_dir "$kbase" && return 0
      fi
    done < <(grep -rhoE 'device/google/[a-z0-9_-]+-kernels(/[0-9.]+)?' --include='*.mk' "$repo" 2>/dev/null | sort -u || true)
  done < <(family_repos "$dev_repo")

  return 1
}

# every Pixel vars knows about, in vars/pixels' order, then any other vars file with an image_url
KNOWN=()
if [ -f "$VARS/pixels" ]; then
  mapfile -t KNOWN < <(set +u; . "$VARS/pixels" >/dev/null 2>&1; printf '%s\n' "${devices[@]:-}")
fi
for f in "$VARS"/*; do
  [ -f "$f" ] || continue
  n="$(basename "$f")"
  case " ${KNOWN[*]:-} " in *" $n "*) continue;; esac
  grep -q '^readonly image_url=' "$f" 2>/dev/null && KNOWN+=("$n")
done

HAVE=(); MISSING=()
for d in "${KNOWN[@]:-}"; do
  [ -n "$d" ] || continue
  if device_dir "$d" >/dev/null && [ -e "$TREE/vendor/google/$d/.git" ]; then
    HAVE+=("$d")
  else
    MISSING+=("$d")
  fi
done
[ ${#HAVE[@]} -gt 0 ] || [ "$KERNEL_ONLY" -eq 1 ] || [ "$IMAGES_ONLY" -eq 1 ] || [ -n "$OVERRIDE_URL" ] \
  || die "this tree has none of the Pixels in vendor/alch3my/vars (device/google/*/<d>/extract-files.py + vendor/google/<d>)"

if [ "$ALL" -eq 1 ]; then
  PHONES=("${HAVE[@]}")
  [ ${#MISSING[@]} -gt 0 ] && echo " Not in this tree, skipped: ${MISSING[*]}"
elif [ ${#PHONES[@]} -eq 0 ]; then
  [ ${#HAVE[@]} -gt 0 ] || die "no Pixels found in this tree; pass a codename explicitly"
  echo " Which phone?"
  i=1; for d in "${HAVE[@]}"; do printf '   %2d) %s\n' "$i" "$d"; i=$((i+1)); done
  printf '   %2d) all of them\n' "$i"
  sel="$(ask " Choice [$i]: ")"; sel="${sel:-$i}"
  case "$sel" in *[!0-9]*|'') die "pick a number";; esac
  if [ "$sel" -eq "$i" ]; then
    PHONES=("${HAVE[@]}")
  elif [ "$sel" -ge 1 ] && [ "$sel" -lt "$i" ]; then
    PHONES=("${HAVE[$((sel-1))]}")
  else
    die "pick 1-$i"
  fi
fi

if [ -n "$OVERRIDE_URL" ] && [ ${#PHONES[@]} -gt 1 ]; then
  die "--url can only be used when updating a single phone (got: ${PHONES[*]})"
fi
if [ -n "$KDIR_OVERRIDE" ] && [ ${#PHONES[@]} -ne 1 ]; then
  die "--kernel-dir can only be used with a single phone"
fi

for d in "${PHONES[@]}"; do
  if [ "$REVERT_AUTO" -eq 1 ]; then
    device_dir "$d" >/dev/null || die "'$d': no device/google/*/$d/extract-files.py in this tree"
    continue
  fi
  if [ "$KERNEL_ONLY" -eq 1 ] || [ "$IMAGES_ONLY" -eq 1 ]; then
    [ -f "$VARS/$d" ] || [ -n "$OVERRIDE_URL" ] || die "'$d' has no vendor/alch3my/vars/$d (pass --url to override)"
    continue
  fi
  case " ${HAVE[*]:-} " in
    *" $d "*) ;;
    *)
      [ -f "$VARS/$d" ] || [ -n "$OVERRIDE_URL" ] || die "'$d' has no vendor/alch3my/vars/$d (pass --url to override)"
      device_dir "$d" >/dev/null || die "'$d': no device/google/*/$d/extract-files.py in this tree"
      [ -e "$TREE/vendor/google/$d/.git" ] || die "'$d': vendor/google/$d isn't in this tree (sync it first)"
      ;;
  esac
done

# ---- host tools ----------------------------------------------------------------

need() { command -v "$1" >/dev/null 2>&1; }
need unzip   || die "unzip isn't installed"
need curl    || die "curl isn't installed"
need python3 || die "python3 isn't installed"
[ "$KERNEL_ONLY" -eq 1 ] || [ "$IMAGES_ONLY" -eq 1 ] || [ "$REVERT_AUTO" -eq 1 ] || need python || die "extract-utils runs 'python', which isn't there. On Ubuntu/Debian: sudo apt install python-is-python3"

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

AAPT2=""
if [ -x "$TREE/out/host/linux-x86/bin/aapt2" ]; then
  AAPT2="$TREE/out/host/linux-x86/bin/aapt2"
elif [ -x "$TREE/prebuilts/sdk/tools/linux/bin/aapt2" ]; then
  AAPT2="$TREE/prebuilts/sdk/tools/linux/bin/aapt2"
elif need aapt2; then
  AAPT2="$(command -v aapt2)"
fi

if [ "$KERNEL_ONLY" -eq 0 ] && [ "$IMAGES_ONLY" -eq 0 ] && [ ! -f "$TREE/lineage/scripts/fbpacktool/fbpacktool.py" ]; then
  [ -f "$TREE/alch3my/scripts/fbpacktool/fbpacktool.py" ] || die "no fbpacktool: sync alch3my/scripts (Alch3myOS/lineage_scripts)"
  [ -e "$TREE/lineage/scripts" ] && die "lineage/scripts is there but has no fbpacktool; remove it or sync it"
  mkdir -p "$TREE/lineage"; ln -s ../alch3my/scripts "$TREE/lineage/scripts"
  ok "linked lineage/scripts -> alch3my/scripts (extract-utils looks there)"
fi

# ---- helpers -------------------------------------------------------------------

var() {
  [ -f "$VARS/$1" ] || return 0
  (set +u; . "$VARS/$1" >/dev/null 2>&1; eval "printf '%s' \"\${$2:-}\"")
}

lfs_firmware() {
  local a="$1/.gitattributes" rule='radio/*.img filter=lfs diff=lfs merge=lfs -text'
  grep -qxF "$rule" "$a" 2>/dev/null && return 0
  grep -qxF '*.img filter=lfs diff=lfs merge=lfs -text' "$a" 2>/dev/null && return 0
  [ -s "$a" ] && [ -n "$(tail -c1 "$a")" ] && echo >> "$a"
  echo "$rule" >> "$a"; ok "${1#$TREE/}: radio/*.img go in Git LFS (.gitattributes)"
}

update_vars_file() {  # <device> <build_id> <url> <sha256> [build number]
  local vf="$VARS/$1" bid="$2" url="${3%%\?*}" sha="$4" num="${5:-}"
  mkdir -p "$VARS"
  python3 - "$vf" "$bid" "$url" "$sha" "$num" <<'PY'
import os, re, sys
path, bid, url, sha, num = sys.argv[1:6]
text = open(path, "r", encoding="utf-8").read() if os.path.exists(path) else ""
def replace_var(src, key, val):
    pattern = rf'^(readonly\s+{key}=).*$'
    repl = rf'\g<1>"{val}"'
    new_src, count = re.subn(pattern, repl, src, flags=re.M)
    if count == 0:
        new_src = (src.rstrip("\n") + "\n" if src.strip() else "") + f'readonly {key}="{val}"\n'
    return new_src
text = replace_var(text, "build_id", bid)
text = replace_var(text, "image_url", url)
if sha:
    text = replace_var(text, "image_sha256", sha)
if num:
    text = replace_var(text, "build_number", num)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY
  ok "updated vendor/alch3my/vars/$1 ($bid)"
}

# Unpacks every cpio ramdisk (lz4-legacy, gzip or plain, one or more archives) into <root>.
unpack_ramdisks() {  # <root> <ramdisk files...>
  local root="$1"; shift
  python3 - "$root" "$@" <<'PY'
import gzip, os, subprocess, sys
root = os.path.realpath(sys.argv[1])
os.makedirs(root, exist_ok=True)
def data_of(path):
    raw = open(path, "rb").read()
    if raw[:4] == b"\x02\x21\x4c\x18":
        return subprocess.run(["lz4", "-dc", path], check=True, stdout=subprocess.PIPE).stdout
    if raw[:2] == b"\x1f\x8b":
        return gzip.decompress(raw)
    return raw
for path in sys.argv[2:]:
    buf = data_of(path); i = 0; n = len(buf)
    while i + 110 <= n:
        if buf[i:i + 6] not in (b"070701", b"070702"):
            j = buf.find(b"0707", i + 1)
            if j < 0: break
            i = j; continue
        f = [int(buf[i + 6 + k * 8:i + 14 + k * 8], 16) for k in range(13)]
        mode, size, namesize = f[1], f[6], f[11]
        name = buf[i + 110:i + 110 + namesize - 1].decode("utf-8", "replace")
        i = (i + 110 + namesize + 3) & ~3
        data = buf[i:i + size]
        i = (i + size + 3) & ~3
        if name == "TRAILER!!!": continue
        if (mode & 0o170000) != 0o100000: continue
        out = os.path.realpath(os.path.join(root, name.lstrip("/")))
        if not out.startswith(root + os.sep): continue
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "wb") as fh: fh.write(data)
PY
}

# ---- prebuilt stock vendor (Pixel 11) helpers ----------------------------------

# Strip /vendor and /vendor_dlkm partition installs from vendor/google/<d> so
# BOARD_PREBUILT_VENDORIMAGE never collides with Soong/Make after extract-files.py runs.
strip_vendor_installs() {  # <device> <vendor_dir>
  local d="$1" vdir="$2"
  local vmk="$vdir/${d}-vendor.mk"
  local vbp="$vdir/Android.bp"

  local summary
  summary="$(python3 - "$vmk" "$vbp" <<'PY'
import os, re, sys
vmk_path, vbp_path = sys.argv[1:3]

vendor_modules = set()
bp_removed = 0
if os.path.isfile(vbp_path):
    with open(vbp_path, "r", encoding="utf-8", errors="surrogateescape") as fh:
        bp_lines = fh.readlines()
    bp_out = []
    i, n = 0, len(bp_lines)
    while i < n:
        line = bp_lines[i]
        if re.match(r'^[A-Za-z0-9_]+\s*\{\s*$', line):
            block = [line]
            depth = line.count('{') - line.count('}')
            j = i + 1
            while j < n and depth > 0:
                block.append(bp_lines[j])
                depth += bp_lines[j].count('{') - bp_lines[j].count('}')
                j += 1
            joined = "".join(block)
            if re.search(r'\b(vendor|soc_specific)\s*:\s*true\b', joined):
                nm = re.search(r'\bname\s*:\s*"([^"]+)"', joined)
                if nm:
                    vendor_modules.add(nm.group(1))
                bp_removed += 1
            else:
                bp_out.extend(block)
            i = j
        else:
            bp_out.append(line)
            i += 1
    text = re.sub(r'\n{3,}', '\n\n', "".join(bp_out))
    with open(vbp_path, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write(text)

mk_removed = 0
if os.path.isfile(vmk_path):
    with open(vmk_path, "r", encoding="utf-8", errors="surrogateescape") as fh:
        lines = fh.readlines()
    out = []
    for line in lines:
        stripped = line.strip()
        is_vendor_copy = (
            "TARGET_COPY_OUT_VENDOR)" in line
            or "TARGET_COPY_OUT_VENDOR/" in line
            or "TARGET_COPY_OUT_VENDOR_DLKM" in line
            or "proprietary/vendor/" in line
        )
        token = stripped.rstrip("\\").strip()
        is_vendor_pkg = (token in vendor_modules)
        if is_vendor_copy or is_vendor_pkg:
            mk_removed += 1
            continue
        out.append(line)
    fixed = []
    for idx, line in enumerate(out):
        if not line.lstrip().startswith("#") and line.rstrip("\r\n").endswith("\\"):
            nxt = idx + 1
            has_more = False
            while nxt < len(out):
                s = out[nxt].strip()
                if s == "":
                    break
                if not s.startswith("#"):
                    has_more = True
                    break
                nxt += 1
            if not has_more:
                if re.match(r'^\s*(PRODUCT_COPY_FILES|PRODUCT_PACKAGES)\s*\+=\s*\\?\s*$', line):
                    continue
                line = re.sub(r'\s*\\\r?\n$', '\n', line)
        fixed.append(line)
    text = re.sub(r'\n{3,}', '\n\n', "".join(fixed))
    with open(vmk_path, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write(text)

print(f"{mk_removed} {bp_removed}")
PY
  )"
  local mk_c bp_c
  set -- $summary
  mk_c="${1:-0}"; bp_c="${2:-0}"
  ok "vendor/google/$d: stripped /vendor installs for prebuilt stock vendor ($mk_c mk lines, $bp_c bp modules)"
}

# Populate vendor/google/<d>-images from the verified factory image zip:
#   - images/{boot,dtbo,system_dlkm,vendor,vendor_dlkm}.img
#   - radio/vendor_kernel_boot.img (+ raw firmware packs only if vendor/google/<d> does not ship them)
#   - proprietary/: fstab.malibu, init.recovery.*.rc, usb_phy_fw*.bin, recovery boot/health HALs
#   - Android.mk, BoardConfigImages.mk, Android.bp, <d>-images.mk, .gitignore, SHA256SUMS, SOURCE
update_prebuilt_images_dir() {  # <device> <zip_path> <build_id> <work_dir> <vendor_handles_fw>
  local d="$1" zip="$2" bid="$3" work="$4" vendor_handles_fw="$5"
  local out="$TREE/vendor/google/${d}-images"
  local pwork="$work/prebuilt_images"
  [ -n "$UNPACK_BOOTIMG" ] || die "unpack_bootimg not found (build it with: m unpack_bootimg)"
  need readelf || die "readelf isn't installed (sudo apt install binutils)"

  rm -rf "$pwork"; mkdir -p "$pwork"
  local inner_zip
  inner_zip="$(unzip -Z1 "$zip" | grep -E "(^|/)image-${d}-.*\.zip$" | head -1 || true)"
  [ -n "$inner_zip" ] || die "no nested image-${d}-*.zip found inside $(basename "$zip")"

  say "populating vendor/google/${d}-images from $inner_zip ..."
  unzip -p "$zip" "$inner_zip" > "$pwork/images.zip"

  # Hard board check so grizzly and kodiak stock images can never be mixed
  local ainfo
  ainfo="$(unzip -p "$pwork/images.zip" android-info.txt 2>/dev/null || true)"
  if ! printf '%s\n' "$ainfo" | grep -qE "^require board=.*${d}"; then
    die "SAFETY STOP: $(basename "$zip") does not match board '${d}'"
  fi

  # Keep .git and .gitattributes (private GitLab LFS) if present; refresh generated contents cleanly
  mkdir -p "$out"
  find "$out" -mindepth 1 -maxdepth 1 ! -name .git ! -name .gitattributes -exec rm -rf {} +
  mkdir -p "$out/images" "$out/radio" "$out/proprietary"

  local available_imgs img
  available_imgs="$(unzip -Z1 "$pwork/images.zip")"
  for img in boot dtbo system_dlkm vendor vendor_dlkm; do
    printf '%s\n' "$available_imgs" | grep -qx "${img}.img" \
      || die "missing ${img}.img inside $inner_zip"
    unzip -q -p "$pwork/images.zip" "${img}.img" > "$out/images/${img}.img"
  done

  if printf '%s\n' "$available_imgs" | grep -qx "vendor_kernel_boot.img"; then
    unzip -q -p "$pwork/images.zip" vendor_kernel_boot.img > "$out/radio/vendor_kernel_boot.img"
  else
    warn "vendor_kernel_boot.img not found in $inner_zip"
  fi

  # Only extract raw radio/bootloader firmware into <d>-images/radio/ when
  # vendor/google/<d> isn't already shipping them via extract-files.py (avoids duplicate Make rules).
  local extracted_fw=()
  if [ "$vendor_handles_fw" -eq 0 ]; then
    local fw_list=() part
    local fromimg
    fromimg="$(image_firmware "$zip" "$pwork" || true)"
    if [ -n "$fromimg" ]; then
      while IFS= read -r part; do
        case "$part" in
          unslotted:*|'') ;;
          *) fw_list+=("$part") ;;
        esac
      done <<< "$fromimg"
    else
      case "$PIXEL11" in
        *" $d "*) fw_list=("${FIRMWARE_PIXEL11[@]}") ;;
        *)        fw_list=("${FIRMWARE[@]}") ;;
      esac
    fi

    # Try fbpacktool on bootloader-*.img + raw radio-*.img if partitions aren't loose inside image-*.zip
    local fbpack=""
    for cand in "$TREE/lineage/scripts/fbpacktool/fbpacktool.py" "$TREE/alch3my/scripts/fbpacktool/fbpacktool.py"; do
      [ -f "$cand" ] && { fbpack="$cand"; break; }
    done
    local fb_dir="$pwork/fb_unpacked"
    mkdir -p "$fb_dir"
    if [ -n "$fbpack" ]; then
      local bpack
      while IFS= read -r bpack; do
        [ -n "$bpack" ] || continue
        unzip -p "$zip" "$bpack" > "$pwork/$(basename "$bpack")"
        python3 "$fbpack" unpack -o "$fb_dir" "$pwork/$(basename "$bpack")" >/dev/null 2>&1 || true
      done < <(unzip -Z1 "$zip" | grep -E '(^|/)bootloader-[^/]*\.img$' || true)
    fi
    local rpack
    rpack="$(unzip -Z1 "$zip" | grep -E '(^|/)radio-[^/]*\.img$' | head -1 || true)"
    if [ -n "$rpack" ]; then
      unzip -p "$zip" "$rpack" > "$fb_dir/modem.img"
    fi

    for part in "${fw_list[@]}"; do
      if printf '%s\n' "$available_imgs" | grep -qx "${part}.img"; then
        unzip -q -p "$pwork/images.zip" "${part}.img" > "$out/radio/${part}.img"
        extracted_fw+=("$part")
      elif [ -s "$fb_dir/${part}.img" ]; then
        cp -f "$fb_dir/${part}.img" "$out/radio/${part}.img"
        extracted_fw+=("$part")
      fi
    done
  fi

  # Unpack vendor_boot.img for first-stage fstab, critical usb_phy_fw*.bin, and recovery HALs
  unzip -q -p "$pwork/images.zip" vendor_boot.img > "$pwork/vendor_boot.img"
  rm -f "$pwork/images.zip"
  $UNPACK_BOOTIMG --boot_img "$pwork/vendor_boot.img" --out "$pwork/vb" >/dev/null \
    || die "failed to unpack vendor_boot.img"
  local rds=()
  mapfile -t rds < <(find "$pwork/vb" -maxdepth 1 -type f -name 'vendor_ramdisk*' | sort)
  [ ${#rds[@]} -gt 0 ] || die "vendor_boot.img has no vendor_ramdisk*"
  unpack_ramdisks "$pwork/vb_root" "${rds[@]}" || die "failed to unpack vendor_boot ramdisks"

  local fstab_src
  fstab_src="$(find "$pwork/vb_root" -type f -name 'fstab.malibu' | head -1 || true)"
  if [ -n "$fstab_src" ]; then
    cp -f "$fstab_src" "$out/proprietary/fstab.malibu"
  fi

  local copied_rec_rc=() rc_name rc_src
  for rc_name in "init.recovery.malibu.rc" "init.recovery.${d}.rc"; do
    rc_src="$(find "$pwork/vb_root" -type f -name "$rc_name" | head -1 || true)"
    if [ -n "$rc_src" ]; then
      cp -f "$rc_src" "$out/proprietary/$rc_name"
      copied_rec_rc+=("$rc_name")
    fi
  done

  mkdir -p "$out/proprietary/vendor_ramdisk/lib/firmware"
  local fw
  while IFS= read -r fw; do
    [ -n "$fw" ] && cp -f "$fw" "$out/proprietary/vendor_ramdisk/lib/firmware/"
  done < <(find "$pwork/vb_root" -type f -name 'usb_phy_fw*.bin' 2>/dev/null || true)

  local recovery_hals=(
    "android.hardware.boot-service.default_recovery-pixel"
    "android.hardware.health-service.malibu_recovery"
  )
  local found_hals=() hal hal_bin hal_rc
  mkdir -p "$out/proprietary/recovery/system/bin/hw" \
           "$out/proprietary/recovery/system/etc/init" \
           "$out/proprietary/recovery/system/etc/vintf/manifest"
  for hal in "${recovery_hals[@]}"; do
    hal_bin="$(find "$pwork/vb_root" -path "*/bin/hw/$hal" -type f | head -1 || true)"
    hal_rc="$(find "$pwork/vb_root" -path "*/etc/init/${hal}.rc" -type f | head -1 || true)"
    if [ -n "$hal_bin" ]; then
      cp -f "$hal_bin" "$out/proprietary/recovery/system/bin/hw/$hal"
      [ -n "$hal_rc" ] && cp -f "$hal_rc" "$out/proprietary/recovery/system/etc/init/${hal}.rc"
      found_hals+=("$hal")
    fi
  done
  local xml
  while IFS= read -r xml; do
    [ -n "$xml" ] && cp -f "$xml" "$out/proprietary/recovery/system/etc/vintf/manifest/"
  done < <(find "$pwork/vb_root" -path '*/vintf/manifest/*' -type f \( -name '*boot-service*' -o -name '*health-service*' \) 2>/dev/null || true)

  # Generate Android.mk
  {
    echo '#'
    echo "# Automatically generated by pixel-update.sh from $bid. DO NOT MODIFY"
    echo '#'
    echo
    echo 'LOCAL_PATH := $(call my-dir)'
    echo
    echo "ifeq (\$(TARGET_DEVICE),${d})"
    echo
    for part in "${extracted_fw[@]}"; do
      echo "\$(call add-radio-file-sha1-checked,radio/${part}.img,$(sha1sum "$out/radio/${part}.img" | cut -d' ' -f1))"
    done
    if [ -f "$out/radio/vendor_kernel_boot.img" ]; then
      [ ${#extracted_fw[@]} -gt 0 ] && echo
      # The Espada kernel (tools/espada-kernel.sh) is a boot + vendor_kernel_boot pair:
      # when it's installed, its vendor_kernel_boot goes in place of the stock one.
      echo "ifneq (\$(wildcard vendor/google/espada-kernel/${d}/vendor_kernel_boot.img),)"
      echo "\$(PRODUCT_OUT)/vendor_kernel_boot.img: vendor/google/espada-kernel/${d}/vendor_kernel_boot.img"
      printf '\t$(transform-prebuilt-to-target)\n'
      echo 'INSTALLED_RADIOIMAGE_TARGET += $(PRODUCT_OUT)/vendor_kernel_boot.img'
      echo 'else'
      echo "\$(call add-radio-file-sha1-checked,radio/vendor_kernel_boot.img,$(sha1sum "$out/radio/vendor_kernel_boot.img" | cut -d' ' -f1))"
      echo 'endif'
    fi
    echo
    echo 'endif'
  } > "$out/Android.mk"

  # Generate BoardConfigImages.mk
  {
    echo '#'
    echo "# Automatically generated by pixel-update.sh from $bid. DO NOT MODIFY"
    echo '#'
    echo
    echo "IMAGES_PATH := vendor/google/${d}-images/images"
    echo
    echo 'BOARD_PREBUILT_VENDORIMAGE := $(IMAGES_PATH)/vendor.img'
    echo 'BOARD_PREBUILT_VENDOR_DLKMIMAGE := $(IMAGES_PATH)/vendor_dlkm.img'
    echo 'BOARD_PREBUILT_SYSTEM_DLKMIMAGE := $(IMAGES_PATH)/system_dlkm.img'
    echo 'BOARD_PREBUILT_DTBOIMAGE := $(IMAGES_PATH)/dtbo.img'
    echo 'BOARD_PREBUILT_BOOTIMAGE := $(IMAGES_PATH)/boot.img'
    if [ ${#extracted_fw[@]} -gt 0 ]; then
      echo
      echo 'AB_OTA_PARTITIONS += \'
      local idx=0 tot="${#extracted_fw[@]}"
      for part in "${extracted_fw[@]}"; do
        idx=$((idx + 1))
        if [ "$idx" -lt "$tot" ]; then
          echo "    ${part} \\"
        else
          echo "    ${part}"
        fi
      done
    fi
  } > "$out/BoardConfigImages.mk"

  # Generate Android.bp (recovery HALs + VINTF XML manifests)
  {
    echo '//'
    echo "// Automatically generated by pixel-update.sh from $bid. DO NOT MODIFY"
    echo '//'
    echo
    echo 'soong_namespace {'
    echo '}'
    for hal in "${found_hals[@]}"; do
      local bin="$out/proprietary/recovery/system/bin/hw/$hal"
      local libs lib
      libs="$(readelf -d "$bin" | sed -n 's/.*Shared library: \[\(.*\)\.so\]/\1/p')"
      echo
      echo 'cc_prebuilt_binary {'
      echo "    name: \"${hal}\","
      echo '    owner: "google",'
      echo '    target: {'
      echo '        android_arm64: {'
      echo "            srcs: [\"proprietary/recovery/system/bin/hw/${hal}\"],"
      echo '            shared_libs: ['
      while IFS= read -r lib; do
        [ -n "$lib" ] && echo "                \"${lib}\","
      done <<< "$libs"
      echo '            ],'
      echo '        },'
      echo '    },'
      echo '    compile_multilib: "64",'
      echo '    strip: {'
      echo '        none: true,'
      echo '    },'
      echo '    prefer: true,'
      echo '    relative_install_path: "hw",'
      echo '    recovery: true,'
      echo '}'
    done
    for xml in "$out"/proprietary/recovery/system/etc/vintf/manifest/*.xml; do
      [ -f "$xml" ] || continue
      local bxml; bxml="$(basename "$xml")"
      echo
      echo 'prebuilt_etc_xml {'
      echo "    name: \"${d}_recovery_${bxml}\","
      echo '    owner: "google",'
      echo "    src: \"proprietary/recovery/system/etc/vintf/manifest/${bxml}\","
      echo '    filename_from_src: true,'
      echo '    sub_dir: "vintf/manifest",'
      echo '    recovery: true,'
      echo '}'
    done
  } > "$out/Android.bp"

  # Generate <d>-images.mk
  {
    echo '#'
    echo "# Automatically generated by pixel-update.sh from $bid. DO NOT MODIFY"
    echo '# vendor, vendor_dlkm, and system_dlkm ship as untouched stock images.'
    echo '#'
    echo
    echo "PRODUCT_SOONG_NAMESPACES += vendor/google/${d}-images"
    echo
    local copy_entries=() bfw
    for fw in "$out"/proprietary/vendor_ramdisk/lib/firmware/*; do
      [ -f "$fw" ] || continue
      bfw="$(basename "$fw")"
      copy_entries+=("vendor/google/${d}-images/proprietary/vendor_ramdisk/lib/firmware/${bfw}:\$(TARGET_COPY_OUT_VENDOR_RAMDISK)/lib/firmware/${bfw}")
      copy_entries+=("vendor/google/${d}-images/proprietary/vendor_ramdisk/lib/firmware/${bfw}:\$(TARGET_COPY_OUT_VENDOR_RAMDISK)/first_stage_ramdisk/lib/firmware/${bfw}")
    done
    for rc_name in "${copied_rec_rc[@]}"; do
      copy_entries+=("vendor/google/${d}-images/proprietary/${rc_name}:\$(TARGET_COPY_OUT_RECOVERY)/root/${rc_name}")
    done
    for hal in "${found_hals[@]}"; do
      if [ -f "$out/proprietary/recovery/system/etc/init/${hal}.rc" ]; then
        copy_entries+=("vendor/google/${d}-images/proprietary/recovery/system/etc/init/${hal}.rc:\$(TARGET_COPY_OUT_RECOVERY)/root/system/etc/init/${hal}.rc")
      fi
    done
    if [ ${#copy_entries[@]} -gt 0 ]; then
      echo 'PRODUCT_COPY_FILES += \'
      local idx=0 tot="${#copy_entries[@]}" entry
      for entry in "${copy_entries[@]}"; do
        idx=$((idx + 1))
        if [ "$idx" -lt "$tot" ]; then
          echo "    ${entry} \\"
        else
          echo "    ${entry}"
        fi
      done
      echo
    fi
    local pkg_entries=() pkg
    for hal in "${found_hals[@]}"; do pkg_entries+=("$hal"); done
    for xml in "$out"/proprietary/recovery/system/etc/vintf/manifest/*.xml; do
      [ -f "$xml" ] && pkg_entries+=("${d}_recovery_$(basename "$xml")")
    done
    if [ ${#pkg_entries[@]} -gt 0 ]; then
      echo 'PRODUCT_PACKAGES += \'
      local pidx=0 ptot="${#pkg_entries[@]}"
      for pkg in "${pkg_entries[@]}"; do
        pidx=$((pidx + 1))
        if [ "$pidx" -lt "$ptot" ]; then
          echo "    ${pkg} \\"
        else
          echo "    ${pkg}"
        fi
      done
    fi
  } > "$out/${d}-images.mk"

  if [ -d "$out/.git" ] && grep -q "filter=lfs" "$out/.gitattributes" 2>/dev/null; then
    rm -f "$out/.gitignore"
  else
    cat > "$out/.gitignore" <<'EOF'
# Local-only stock Google partition images — never push to a public remote
images/
radio/
proprietary/
EOF
  fi

  (cd "$out" && find images radio proprietary -type f | sort | xargs -r sha256sum > SHA256SUMS)
  echo "$bid ($(basename "$zip"))" > "$out/SOURCE"
  (cd "$out" && sha256sum -c --quiet SHA256SUMS)
  rm -rf "$pwork"

  local fw_note="vendor_kernel_boot only (radio stays in vendor/google/$d)"
  [ ${#extracted_fw[@]} -gt 0 ] && fw_note="${#extracted_fw[@]} firmware + vendor_kernel_boot"
  if [ -d "$out/.git" ]; then
    ok "vendor/google/${d}-images: updated to $bid (5 stock images, $fw_note)"
    say "to update your private GitLab LFS repo: git -C ${out#$TREE/} add -A && git -C ${out#$TREE/} commit --amend -m \"${d}-images: Update stock prebuilt images to $bid\" && git -C ${out#$TREE/} push --force origin1 $BRANCH"
  else
    ok "vendor/google/${d}-images: updated to $bid (5 stock images, $fw_note, local-only)"
  fi
}

# basenames of a modules.load, one per line
load_basenames() { awk -F/ 'NF {print $NF}' "$1"; }

# Copies every .ko under <src> into <kdir>, warning when two images ship different files under
# one name (the later one would silently win otherwise). Prints how many it copied.
copy_modules_flat() {  # <src> <kdir> <label>
  local src="$1" kdir="$2" label="$3" ko b n=0
  while IFS= read -r ko; do
    b="$(basename "$ko")"
    if [ -f "$kdir/$b" ] && ! cmp -s "$ko" "$kdir/$b"; then
      warn "$b is in more than one image with different contents; keeping the $label one"
    fi
    cp -f "$ko" "$kdir/$b"; n=$((n+1))
  done < <(find "$src" -type f -name '*.ko')
  printf '%s' "$n"
}

# LineageOS kernel repos (e.g. muzel-kernels) ship a .gitignore that blocks *.ko, *.img,
# *.dtb, Image*, etc. When we populate prebuilts into that repo, strip only the patterns
# that would hide our prebuilt files so git add -A actually tracks them.
unignore_kernel_prebuilts() {  # <kernel_repo> <kdir>
  local repo="$1" kdir="$2" gi="$1/.gitignore"
  [ -f "$gi" ] || return 0
  local removed
  removed="$(python3 - "$repo" "$kdir" "$gi" <<'PY'
import os, subprocess, sys
repo, kdir, gi = sys.argv[1:4]
# Check which actual files inside kdir are currently ignored by git
rel_kdir = os.path.relpath(kdir, repo)
candidates = []
for root, dirs, files in os.walk(kdir):
    dirs[:] = [d for d in dirs if d != ".git"]
    for fn in files:
        if fn.endswith((".ko", ".img", ".dtb", ".dtbo", ".load", ".blocklist")) or fn in ("Image", "Image.lz4", "Image.gz"):
            candidates.append(os.path.relpath(os.path.join(root, fn), repo))
if not candidates:
    sys.exit(0)
p = subprocess.run(
    ["git", "-C", repo, "check-ignore", "-v", "--stdin"],
    input="\n".join(candidates) + "\n",
    text=True, capture_output=True
)
if not p.stdout.strip():
    sys.exit(0)
blocked_patterns = set()
for line in p.stdout.splitlines():
    # format: <source>:<linenum>:<pattern>\t<pathname>
    meta = line.split("\t", 1)[0]
    parts = meta.split(":", 2)
    if len(parts) == 3 and os.path.realpath(os.path.join(repo, parts[0])) == os.path.realpath(gi):
        blocked_patterns.add(parts[2].strip())
if not blocked_patterns:
    sys.exit(0)
lines = open(gi, "r", encoding="utf-8").read().splitlines()
kept, dropped = [], []
for line in lines:
    if line.strip() in blocked_patterns:
        dropped.append(line.strip())
    else:
        kept.append(line)
if dropped:
    with open(gi, "w", encoding="utf-8") as f:
        f.write("\n".join(kept) + ("\n" if kept else ""))
    print(" ".join(dropped))
PY
  )"
  if [ -n "$removed" ]; then
    ok "${repo#$TREE/}/.gitignore: un-ignored prebuilts ($removed)"
  fi
}

flat_kernel_modules() {  # <kwork> <kdir>
  local kwork="$1" kdir="$2"
  [ -f "$kwork/img/vendor_dlkm.img" ] || die "the factory image has no vendor_dlkm.img; can't refresh the modules as one set"
  [ -n "$UNPACK_BOOTIMG" ] || die "unpack_bootimg not found (build it with: m unpack_bootimg)"

  # The first-stage (ramdisk) modules: vendor_kernel_boot on Pixel 7 (6.1) and newer,
  # the vendor_boot ramdisk on older ones (Pixel 6). The dtb is in whichever has one.
  local rdimg="" bimg
  for bimg in vendor_kernel_boot.img vendor_boot.img; do
    if [ -f "$kwork/img/$bimg" ]; then rdimg="$bimg"; break; fi
  done
  [ -n "$rdimg" ] || die "the factory image has neither vendor_kernel_boot.img nor vendor_boot.img"

  local rd="$kwork/rd" rdroot="$kwork/rd_root" dtb=""
  $UNPACK_BOOTIMG --boot_img "$kwork/img/$rdimg" --out "$rd" >/dev/null || die "failed to unpack $rdimg"
  local rds=()
  mapfile -t rds < <(find "$rd" -maxdepth 1 -type f -name 'vendor_ramdisk*' | sort)
  [ ${#rds[@]} -gt 0 ] || die "$rdimg has no ramdisk"
  unpack_ramdisks "$rdroot" "${rds[@]}" || die "failed to unpack the $rdimg ramdisk"
  local rdload
  rdload="$(find "$rdroot" -type f -path '*lib/modules/*' -name 'modules.load' | head -1 || true)"
  [ -n "$rdload" ] || die "no modules.load in the $rdimg ramdisk"
  if [ -s "$rd/dtb" ]; then
    dtb="$rd/dtb"
  elif [ "$rdimg" != vendor_boot.img ] && [ -f "$kwork/img/vendor_boot.img" ]; then
    $UNPACK_BOOTIMG --boot_img "$kwork/img/vendor_boot.img" --out "$kwork/vb" >/dev/null \
      || die "failed to unpack vendor_boot.img"
    [ -s "$kwork/vb/dtb" ] && dtb="$kwork/vb/dtb"
  fi

  # vendor_dlkm always; system_dlkm only from GKI 5.15/6.1 on (Pixel 6 keeps the GKI
  # modules in vendor_dlkm). A tree that lists system_dlkm needs the image to have it.
  local have_sys=0
  [ -f "$kwork/img/system_dlkm.img" ] && have_sys=1
  if [ "$have_sys" -eq 0 ] && [ -f "$kdir/system_dlkm.modules.load" ]; then
    die "the tree has system_dlkm.modules.load but the factory image has no system_dlkm.img"
  fi

  "$EROFS" --extract="$kwork/vend_dlkm" "$kwork/img/vendor_dlkm.img" >/dev/null 2>&1 \
    || die "failed to extract vendor_dlkm.img with fsck.erofs"
  local vload sload="" vblock sblock=""
  vload="$(find "$kwork/vend_dlkm" -type f -name 'modules.load' | head -1 || true)"
  [ -n "$vload" ] || die "no modules.load in vendor_dlkm.img"
  vblock="$(find "$kwork/vend_dlkm" -type f -name 'modules.blocklist' | head -1 || true)"

  if [ "$have_sys" -eq 1 ]; then
    "$EROFS" --extract="$kwork/sys_dlkm" "$kwork/img/system_dlkm.img" >/dev/null 2>&1 \
      || die "failed to extract system_dlkm.img with fsck.erofs"
    sload="$(find "$kwork/sys_dlkm" -type f -name 'modules.load' | head -1 || true)"
    [ -n "$sload" ] || die "no modules.load in system_dlkm.img"
    sblock="$(find "$kwork/sys_dlkm" -type f -name 'modules.blocklist' | head -1 || true)"
  fi

  # the old build's modules go, so nothing stale is left for the build's *.ko wildcard
  rm -f "$kdir"/*.ko
  local ns=0 nv nk
  if [ "$have_sys" -eq 1 ]; then ns="$(copy_modules_flat "$kwork/sys_dlkm" "$kdir" system_dlkm)"; fi
  nv="$(copy_modules_flat "$kwork/vend_dlkm" "$kdir" vendor_dlkm)"
  nk="$(copy_modules_flat "$rdroot" "$kdir" "${rdimg%.img}")"

  # The ramdisk list goes under every name the tree reads it by: vendor_kernel_boot
  # .modules.load (Pixel 7+), vendor_boot.modules.load, or modules.load (Pixel 6 on 6.1:
  # "it lists modules for vendor ramdisk regardless of the partition name"). fips140.ko
  # is added ahead of it by the BoardConfig (it must load first), so it isn't listed.
  local rdlist="$kwork/rd.modules.load" lists=() n
  load_basenames "$rdload" | grep -vx 'fips140.ko' > "$rdlist" || true
  for n in vendor_kernel_boot.modules.load vendor_boot.modules.load modules.load; do
    if [ -f "$kdir/$n" ]; then cp -f "$rdlist" "$kdir/$n"; lists+=("${n%.load}"); fi
  done
  if [ ${#lists[@]} -eq 0 ]; then
    n="${rdimg%.img}.modules.load"; cp -f "$rdlist" "$kdir/$n"; lists+=("${n%.load}")
  fi

  load_basenames "$vload" > "$kdir/vendor_dlkm.modules.load"; lists+=(vendor_dlkm.modules)
  if [ -n "$vblock" ]; then cp -f "$vblock" "$kdir/vendor_dlkm.modules.blocklist"; fi
  if [ "$have_sys" -eq 1 ]; then
    load_basenames "$sload" > "$kdir/system_dlkm.modules.load"; lists+=(system_dlkm.modules)
    if [ -n "$sblock" ]; then cp -f "$sblock" "$kdir/system_dlkm.modules.blocklist"; fi
  fi

  # Populate BOTH dtb.img AND split *.dtb (BOARD_PREBUILT_DTBIMAGE_DIR concatenates *.dtb,
  # so fresh LineageOS skeleton repos like muzel-kernels/6.6 need stock-*.dtb to exist).
  if [ -n "$dtb" ]; then
    cp -f "$dtb" "$kdir/dtb.img"
    rm -f "$kdir"/*.dtb
    python3 - "$dtb" "$kdir" <<'PY' || die "couldn't split the stock dtb"
import os, struct, sys
blob = open(sys.argv[1], "rb").read(); out = sys.argv[2]; i = 0; n = 0
while i + 8 <= len(blob):
    if blob[i:i + 4] != b"\xd0\x0d\xfe\xed":
        raise SystemExit("not a device tree at offset %d" % i)
    size = struct.unpack(">I", blob[i + 4:i + 8])[0]
    with open(os.path.join(out, "stock-%02d.dtb" % n), "wb") as fh:
        fh.write(blob[i:i + size])
    i += size; n += 1
if n == 0:
    raise SystemExit("empty dtb")
PY
  elif compgen -G "$kdir/*.dtb" >/dev/null; then
    die "the factory image has no dtb to replace $(basename "$kdir")/*.dtb with"
  fi

  # every listed module has to be there, or the build (or the boot) fails later
  local list m missing=""
  for list in "${lists[@]}"; do
    while IFS= read -r m; do
      if [ -n "$m" ] && [ ! -f "$kdir/$m" ]; then missing="$missing $m"; fi
    done < "$kdir/$list.load"
  done
  [ -z "$missing" ] || die "listed but not shipped by the image:$missing"

  # the device tree can list more (e.g. shusky/muzel recovery/modules.load.vendor_kernel_boot)
  if [ -n "${CUR_APV:-}" ]; then
    local extra
    while IFS= read -r extra; do
      while IFS= read -r m; do
        m="${m##*/}"
        if [ -n "$m" ] && [ ! -f "$kdir/$m" ]; then
          warn "${extra#$TREE/} lists $m, which this kernel doesn't have"
        fi
      done < "$extra"
    done < <(find "$CUR_APV" "$(dirname "$CUR_APV")" -maxdepth 2 -type f -name 'modules.load*' 2>/dev/null | sort -u)
  fi

  local stale=() f
  for f in .config System.map vmlinux Module.symvers kernel_aarch64_Module.symvers vmlinux.symvers; do
    if [ -e "$kdir/$f" ]; then stale+=("$f"); fi
  done
  if [ ${#stale[@]} -gt 0 ]; then warn "left as they were (the build doesn't use them): ${stale[*]}"; fi

  local sysmsg=""
  [ "$have_sys" -eq 1 ] && sysmsg=", ${ns} system_dlkm"
  ok "kernel (${kdir#$TREE/}): stock boot.img + dtbo.img + dtb + ${nk} ${rdimg%.img}, ${nv} vendor_dlkm${sysmsg} modules"
}

update_kernel_repo() {  # <device> <zip_path> <kdir> <work_dir>
  local d="$1" zip="$2" kdir="$3" work="$4"
  local krel="${kdir#$TREE/}"
  local kwork="$work/kernel_extract"
  mkdir -p "$kwork/img" "$kwork/boot" "$kwork/sys_dlkm" "$kwork/vend_dlkm"

  # Detect kernel layout explicitly:
  #   split  = Pixel 11 style (system_dlkm/ and/or vendor_dlkm/ subdirs)
  #   flat   = Pixel 6-10 LineageOS style (already populated with *.ko/boot.img OR fresh
  #            skeleton with *.modules.load / init.insmod.*.cfg)
  #   images = kernel images only (Image.lz4 / Image / dtbo.img, no module layout)
  local layout="unknown"
  if [ -d "$kdir/system_dlkm" ] || [ -d "$kdir/vendor_dlkm" ]; then
    layout="split"
  elif compgen -G "$kdir/*.ko" >/dev/null \
    || [ -f "$kdir/boot.img" ] \
    || compgen -G "$kdir/*.modules.load" >/dev/null \
    || [ -f "$kdir/modules.load" ] \
    || compgen -G "$kdir/init.insmod.*.cfg" >/dev/null; then
    layout="flat"
  elif [ -f "$kdir/Image.lz4" ] || [ -f "$kdir/Image" ] || [ -f "$kdir/dtbo.img" ]; then
    layout="images"
  fi
  [ "$layout" != "unknown" ] \
    || die "$krel has no recognizable kernel layout (expected system_dlkm/vendor_dlkm, *.ko, *.modules.load, or boot.img/Image.lz4)"

  # Find nested image-<device>-*.zip inside the factory image zip
  local inner_zip
  inner_zip="$(unzip -Z1 "$zip" | grep -E 'image-.*\.zip$' | head -1 || true)"
  [ -n "$inner_zip" ] || die "no nested image-*.zip found inside $zip"

  say "extracting kernel images from $inner_zip -> $krel ($layout layout) ..."
  unzip -p "$zip" "$inner_zip" > "$kwork/images.zip"

  local available_imgs img
  available_imgs="$(unzip -Z1 "$kwork/images.zip")"
  for img in boot.img dtbo.img vendor_kernel_boot.img vendor_boot.img vendor_dlkm.img system_dlkm.img; do
    if printf '%s\n' "$available_imgs" | grep -qx "$img"; then
      unzip -qq "$kwork/images.zip" "$img" -d "$kwork/img"
    fi
  done
  rm -f "$kwork/images.zip"

  local flat=0
  if [ "$layout" = "flat" ]; then
    flat=1
    if ! compgen -G "$kdir/*.ko" >/dev/null; then
      say "$krel is a fresh LineageOS kernel skeleton: populating full flat prebuilt set from this image"
    else
      say "$krel uses the flat layout: refreshing boot.img, dtbo.img, dtb and every module from this image"
    fi
  fi

  # 0. boot.img: always write in flat mode (needed by BOARD_PREBUILT_BOOTIMAGE even on skeletons),
  #    or refresh if boot.img already exists in other layouts.
  if [ -f "$kwork/img/boot.img" ] && { [ "$flat" -eq 1 ] || [ -f "$kdir/boot.img" ]; }; then
    cp -f "$kwork/img/boot.img" "$kdir/boot.img"
  fi

  # 1. boot.img -> Image.lz4 / Image / Image.gz (when present, or when boot.img is absent)
  if [ -f "$kwork/img/boot.img" ] && { [ -f "$kdir/Image.lz4" ] || [ -f "$kdir/Image" ] || [ -f "$kdir/Image.gz" ]; }; then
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
    if [ -f "$kdir/Image.gz" ]; then
      local rawk="$kwork/boot/kernel.raw"
      if [ "$magic" = "02214c18" ]; then
        need lz4 || die "lz4 is required (sudo apt install lz4)"
        lz4 -d -f "$kwork/boot/kernel" "$rawk" >/dev/null
      else
        cp -f "$kwork/boot/kernel" "$rawk"
      fi
      gzip -9 -n -c "$rawk" > "$kdir/Image.gz"
      rm -f "$rawk"
    fi
  fi

  # 2. dtbo.img & vendor_kernel_boot.img: always write dtbo.img in flat mode (BOARD_PREBUILT_DTBOIMAGE)
  if [ -f "$kwork/img/dtbo.img" ] && { [ "$flat" -eq 1 ] || [ -f "$kdir/dtbo.img" ]; }; then
    cp -f "$kwork/img/dtbo.img" "$kdir/dtbo.img"
  fi
  if [ -f "$kwork/img/vendor_kernel_boot.img" ] && [ -f "$kdir/vendor_kernel_boot.img" ]; then
    cp -f "$kwork/img/vendor_kernel_boot.img" "$kdir/vendor_kernel_boot.img"
  fi

  # flat trees that already track raw partition images keep them in step
  if [ "$flat" -eq 1 ]; then
    local pimg
    for pimg in vendor_dlkm.img system_dlkm.img; do
      if [ -f "$kwork/img/$pimg" ] && [ -f "$kdir/$pimg" ]; then
        cp -f "$kwork/img/$pimg" "$kdir/$pimg"
      fi
    done
  fi

  # 3. split layout: system_dlkm.img -> system_dlkm/*.ko + system_dlkm.modules.load
  if [ -f "$kwork/img/system_dlkm.img" ] && [ -d "$kdir/system_dlkm" ]; then
    "$EROFS" --extract="$kwork/sys_dlkm" "$kwork/img/system_dlkm.img" >/dev/null 2>&1 \
      || die "failed to extract system_dlkm.img with fsck.erofs"
    rm -f "$kdir/system_dlkm"/*.ko
    find "$kwork/sys_dlkm" -type f -name '*.ko' -exec cp -f {} "$kdir/system_dlkm/" \;
    local sload
    sload="$(find "$kwork/sys_dlkm" -type f -name 'modules.load' | head -1 || true)"
    if [ -n "$sload" ] && [ -f "$kdir/system_dlkm.modules.load" ]; then
      if grep -q '/' "$kdir/system_dlkm.modules.load"; then
        cp -f "$sload" "$kdir/system_dlkm.modules.load"
      else
        awk -F/ '{print $NF}' "$sload" > "$kdir/system_dlkm.modules.load"
      fi
    fi
  fi

  # 4. split layout: vendor_dlkm.img -> vendor_dlkm/*.ko + vendor_dlkm.modules.load + blocklist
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

  # 5. flat layout: every module, dtb, and load list, from the same build as the kernel
  if [ "$flat" -eq 1 ]; then
    flat_kernel_modules "$kwork" "$kdir"
  fi

  rm -rf "$kwork"

  # Ensure LineageOS .gitignore doesn't hide newly populated prebuilts
  local krepo
  krepo="$(git -C "$kdir" rev-parse --show-toplevel 2>/dev/null || true)"
  [ -n "$krepo" ] && unignore_kernel_prebuilts "$krepo" "$kdir"

  if [ "$flat" -eq 1 ]; then
    return 0
  fi
  local sys_cnt=0 vend_cnt=0
  [ -d "$kdir/system_dlkm" ] && sys_cnt="$(find "$kdir/system_dlkm" -maxdepth 1 -name '*.ko' | wc -l)"
  [ -d "$kdir/vendor_dlkm" ] && vend_cnt="$(find "$kdir/vendor_dlkm" -maxdepth 1 -name '*.ko' | wc -l)"
  ok "kernel ($krel): updated (${sys_cnt} system_dlkm + ${vend_cnt} vendor_dlkm modules)"
}

commit_kernel_repo() {  # <device> <kernel repo> <build id>
  local d="$1" repo="$2" bid="$3" rel="${2#$TREE/}"
  git -C "$repo" add -A
  if git -C "$repo" diff --cached --quiet; then
    ok "$rel: already on $bid"
  elif [ "$DO_COMMIT" -eq 1 ]; then
    git -C "$repo" commit -q -m "$d: Update prebuilt kernel to $bid"
    ok "$rel: committed $(git -C "$repo" rev-parse --short HEAD) \"$d: Update prebuilt kernel to $bid\""
    echo "push $rel" >> "$RESULTS"
  else
    warn "$rel: staged, not committed (--no-commit)"
  fi
}

FIRMWARE=(abl bl1 bl2 bl31 gcf gsa gsa_bl1 ldfw modem pbl tzsw)
NEWER_ONLY=" gcf gsa_bl1 "
FIRMWARE_PIXEL11=(abl bl31 cap cpm dbc dbl dram_init_0 dram_init_1 dram_init_2 dram_init_3 dram_init_4 dram_init_5 dram_init_6 dram_init_7 dram_init_8 dram_init_9 dram_init_10 dram_init_11 dram_phy gc gdmc gsa_bl1 gsa_fw modem tzsw)
PIXEL11=" cubs grizzly kodiak yogi "

# The firmware partitions the factory image really ships: every data entry in its
# bootloader-*.img and radio-*.img packs (FBPK v1/v2 or BOOTLDR), in pack order. Prints one
# name per line; nothing when the packs can't be read.
image_firmware() {  # <zip> <work dir>
  local zip="$1" out="$2/fwpacks" m
  rm -rf "$out"; mkdir -p "$out"
  while IFS= read -r m; do
    unzip -p "$zip" "$m" > "$out/$(basename "$m")" 2>/dev/null || true
  done < <(unzip -Z1 "$zip" | grep -E '(^|/)(bootloader|radio)-[^/]*\.img$' || true)
  compgen -G "$out/bootloader-*.img" >/dev/null || { rm -rf "$out"; return 0; }
  python3 - "$TREE/lineage/scripts/fbpacktool" "$out" <<'PY' || true
import glob, os, struct, sys
names, unslotted = [], []
def add(n, slotted=True):
    if not n or n in names or n in unslotted: return
    (names if slotted else unslotted).append(n)
def cstr(b):
    return b.split(b"\0", 1)[0].decode("ascii", "replace").strip()
def read_pack(path):
    data = open(path, "rb").read()
    if len(data) < 8: return False
    m1, ver = struct.unpack_from("<II", data, 0)
    if m1 == 0x4b504246 and ver == 2:          # FBPK v2
        (_, _, hsz, esz, _plat, _pv, _st, _al, n, _tot) = struct.unpack_from("<IIII16s64sIIII", data, 0)
        for i in range(n):
            t, name, _prod, _off, _size, slotted, _crc = struct.unpack_from("<I36s40sQQII", data, hsz + i * esz)
            if t != 0: add(cstr(name), bool(slotted))
        return True
    if m1 == 0x4b504246 and ver == 1:          # FBPK v1: chained entries
        (_, _, _iv, n, _tot) = struct.unpack_from("<II68sII", data, 0)
        off = struct.calcsize("<II68sII")
        for _ in range(n):
            t, name, _sh, _s, nh, nl, _crc = struct.unpack_from("<I32sIIIII", data, off)
            if t != 0: add(cstr(name))
            off = (nh << 32) | nl
            if off == 0: break
        return True
    if m1 == 0x544f4f42 and ver == 0x2152444c:  # BOOTLDR!
        (_, _, n, _start, _tot) = struct.unpack_from("<IIIII", data, 0)
        off = struct.calcsize("<IIIII")
        for _ in range(n):
            name, _size = struct.unpack_from("<64sI", data, off)
            add(cstr(name)); off += struct.calcsize("<64sI")
        return True
    return False
d = sys.argv[2]
ok = all(read_pack(p) for p in sorted(glob.glob(os.path.join(d, "bootloader-*.img"))))
if not ok or not names: sys.exit(0)
for p in sorted(glob.glob(os.path.join(d, "radio-*.img"))):
    if not read_pack(p) and "modem" not in names:
        names.append("modem")    # a raw radio image is the modem partition
for n in unslotted: print("unslotted:" + n)
for n in names: print(n)
PY
  rm -rf "$out"
}

firmware_list() {  # <d> <device dir> [factory zip]: keep proprietary-firmware.txt to exact A/B firmware images
  local d="$1" apv="$2" pfw="$2/proprietary-firmware.txt" have want=() p line extra="" add=""
  local rel="${pfw#$TREE/}"
  have=" $({ grep -v '^#' "$pfw" || true; } | sed -n 's/^\([^;]*\)\.img;.*/\1/p' | tr '\n' ' ') "
  local full=0 set=("${FIRMWARE[@]}") fromimg="" f
  # What the factory image ships is the answer for every Pixel, new or old.
  if [ -n "${3:-}" ]; then fromimg="$(image_firmware "$3" "$WORK")"; fi
  if [ -n "$fromimg" ]; then
    set=(); full=1
    while IFS= read -r f; do
      case "$f" in
        unslotted:*) warn "${f#unslotted:} isn't A/B in the bootloader pack; leaving it out";;
        ?*)          set+=("$f");;
      esac
    done <<< "$fromimg"
    ok "firmware from the factory image: ${set[*]}"
  else
    [ -n "${3:-}" ] && warn "couldn't read the firmware list from the factory image; using the built-in one"
    case "$PIXEL11" in *" $d "*) set=("${FIRMWARE_PIXEL11[@]}"); full=1;; esac
    # Tensor G5 and newer (cap/cpm/dram_* ...): the built-in lists don't know their exact
    # set, so a list that already has it is kept as it is.
    case "$have" in
      *" gsa_fw "*|*" dram_phy "*)
        case "$PIXEL11" in *" $d "*) ;; *) ok "firmware list kept as it is (Tensor G5+)"; return 0;; esac;;
    esac
    case "$have" in *" gcf "*|*" gsa_bl1 "*) full=1;; esac
  fi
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
  [ -n "$add" ]   && warn "$rel: adding$add"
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
        except OSError: continue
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
    "$EROFS_TREE")
      echo "   That's with the tree's own fsck.erofs; inspect the extracted image." >&2;;
    *)
      echo "   The system's fsck.erofs ($(erofs_ver "$EROFS")) is likely too old for these images." >&2
      echo "   Build the tree's own once, then run pixel-update again (it uses it by itself):" >&2
      echo "     . build/envsetup.sh && lunch alch3my_$d-userdebug && m fsck.erofs" >&2;;
  esac
}

# ---- build metadata and review ---------------------------------------------------

# Unpacks a partition image (erofs, ext4, sparse or raw) into <out>.
unpack_partition() {  # <img> <out>
  local img="$1" out="$2" raw="$1"
  mkdir -p "$out"
  if [ "$(od -An -tx1 -N4 "$img" | tr -d ' ')" = "3aff26ed" ]; then
    local s2i=""
    if [ -x "$TREE/out/host/linux-x86/bin/simg2img" ]; then s2i="$TREE/out/host/linux-x86/bin/simg2img"
    elif need simg2img; then s2i="$(command -v simg2img)"; fi
    [ -n "$s2i" ] || { warn "$(basename "$img") is sparse and there's no simg2img (m simg2img)"; return 1; }
    raw="$img.raw"; "$s2i" "$img" "$raw" >/dev/null || return 1
  fi
  if [ "$(od -An -tx1 -j1024 -N4 "$raw" | tr -d ' ')" = "e2e1f5e0" ]; then
    "$EROFS" --extract="$out" "$raw" >/dev/null 2>&1 || return 1
  elif [ "$(od -An -tx1 -j1080 -N2 "$raw" | tr -d ' ')" = "53ef" ]; then
    need debugfs || { warn "$(basename "$img") is ext4 and there's no debugfs (sudo apt install e2fsprogs)"; return 1; }
    debugfs -R "rdump / $out" "$raw" >/dev/null 2>&1 || return 1
  else
    warn "$(basename "$img"): neither erofs nor ext4"; return 1
  fi
  [ "$raw" = "$img" ] || rm -f "$raw"
}

prop_of() { sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -1; }  # <build.prop> <key>


# ---- full device/google/ auto-sync helpers ------------------------------------
# Every in-place modification uses reversible markers and leaves zero .bak files.

# Unpacks vendor.img, product.img, system_ext.img, and boot.img from <zip> once into:
#   <work>/vendor_root, <work>/product_root, <work>/system_ext_root, <work>/meta/boot.img
# and populates META_FP, META_ANDVER, META_BID, META_NUM, META_VSPL, META_BSPL.
META_FP=""; META_ANDVER=""; META_BID=""; META_NUM=""; META_VSPL=""; META_BSPL=""
unpack_stock_partitions() {  # <zip> <work>
  local zip="$1" work="$2" inner img avail
  inner="$(unzip -Z1 "$zip" | grep -E 'image-.*\.zip$' | head -1 || true)"
  [ -n "$inner" ] || return 1
  rm -rf "$work/meta" "$work/vendor_root" "$work/product_root" "$work/system_ext_root"
  mkdir -p "$work/meta"
  unzip -p "$zip" "$inner" > "$work/meta/images.zip"
  avail="$(unzip -Z1 "$work/meta/images.zip")"
  for img in vendor.img product.img system_ext.img boot.img; do
    if printf '%s\n' "$avail" | grep -qx "$img"; then
      unzip -qq -o "$work/meta/images.zip" "$img" -d "$work/meta" 2>/dev/null || true
    fi
  done
  rm -f "$work/meta/images.zip"

  [ -f "$work/meta/vendor.img" ] || { warn "the factory image has no vendor.img"; return 1; }
  unpack_partition "$work/meta/vendor.img" "$work/vendor_root" || { warn "couldn't unpack vendor.img"; return 1; }
  rm -f "$work/meta/vendor.img"

  if [ -f "$work/meta/product.img" ]; then
    unpack_partition "$work/meta/product.img" "$work/product_root" || warn "couldn't unpack product.img (product prop/RRO sync skipped)"
    rm -f "$work/meta/product.img"
  fi
  if [ -f "$work/meta/system_ext.img" ]; then
    unpack_partition "$work/meta/system_ext.img" "$work/system_ext_root" || warn "couldn't unpack system_ext.img (system_ext sync skipped)"
    rm -f "$work/meta/system_ext.img"
  fi

  local bp
  bp="$(find "$work/vendor_root" -maxdepth 2 -name build.prop -path '*' | head -1 || true)"
  [ -n "$bp" ] || { warn "vendor.img has no build.prop"; return 1; }
  META_FP="$(prop_of "$bp" ro.vendor.build.fingerprint)"
  META_VSPL="$(prop_of "$bp" ro.vendor.build.security_patch)"
  if [[ "$META_FP" =~ ^[^/]+/[^/]+/[^:]+:([^/]+)/([^/]+)/([^:]+):[^/]+/.+$ ]]; then
    META_ANDVER="${BASH_REMATCH[1]}"; META_BID="${BASH_REMATCH[2]}"; META_NUM="${BASH_REMATCH[3]}"
  else
    warn "vendor fingerprint '$META_FP' isn't in the usual form"; return 1
  fi
  META_BSPL=""
  local avb="$TREE/external/avb/avbtool.py"
  if [ -f "$work/meta/boot.img" ] && [ -f "$avb" ]; then
    META_BSPL="$(python3 "$avb" info_image --image "$work/meta/boot.img" 2>/dev/null \
      | sed -n "s/.*com\.android\.build\.boot\.security_patch -> '\([0-9-]*\)'.*/\1/p" | head -1 || true)"
  fi
  [ -n "$META_BSPL" ] || META_BSPL="$META_VSPL"
  rm -f "$work/meta/boot.img"
  return 0
}

# 1) Auto-sync proprietary-files*.txt (except proprietary-firmware.txt) before extract-files.py:
#    - Comments out blobs that Google dropped from stock (prevents extract-files.py failures)
#    - Scans DT_NEEDED of listed stock ELFs via readelf and appends newly required stock shared
#      libraries under reversible markers (skips standard bionic/NDK libs; skips vendor/ in
#      prebuilt-vendor mode)
sync_device_blobs() {  # <device> <bid> <apv_dir> <dev_repo> <work> <prebuilt_vend>
  local d="$1" bid="$2" apv="$3" dev_repo="$4" work="$5" prebuilt_vend="$6"
  local summary
  summary="$(python3 - "$d" "$bid" "$apv" "$dev_repo" "$work" "$prebuilt_vend" <<'PY'
import os, re, shutil, subprocess, sys

dev, bid, apv, dev_repo, work, prebuilt_str = sys.argv[1:7]
prebuilt = (prebuilt_str == "1")
vroot = os.path.join(work, "vendor_root")
proot = os.path.join(work, "product_root")
seroot = os.path.join(work, "system_ext_root")

part_roots = {}
if os.path.isdir(vroot): part_roots["vendor"] = vroot
if os.path.isdir(proot): part_roots["product"] = proot
if os.path.isdir(seroot): part_roots["system_ext"] = seroot
if not part_roots:
    print("0 0")
    sys.exit(0)

# Collect proprietary-files*.txt inside apv and dev_repo (excluding firmware list)
prop_files = []
seen_pf = set()
for base in (apv, dev_repo):
    if not os.path.isdir(base):
        continue
    for fn in sorted(os.listdir(base)):
        if fn.startswith("proprietary-files") and fn.endswith(".txt") and "firmware" not in fn:
            full = os.path.realpath(os.path.join(base, fn))
            if full not in seen_pf and full.startswith(os.path.realpath(dev_repo)):
                seen_pf.add(full)
                prop_files.append(full)

if not prop_files:
    print("0 0")
    sys.exit(0)

def split_entry(raw_line):
    s = raw_line.strip()
    if not s or s.startswith("#"):
        return None
    s = s.lstrip("-")
    # format: src[:dst][;args][|sha1]
    s = s.split("|", 1)[0].split(";", 1)[0].strip()
    src = s.split(":", 1)[0].strip()
    return src

def stock_path_for(rel):
    for part, root in part_roots.items():
        pref = part + "/"
        if rel.startswith(pref):
            cand = os.path.join(root, rel[len(pref):])
            return part, cand
    return None, None

# Standard NDK/system/VNDK libs that should never be auto-added as proprietary blobs
STANDARD_LIBS = {
    "libc.so", "libm.so", "libdl.so", "liblog.so", "libz.so", "libc++.so",
    "libandroid.so", "libandroid_net.so", "libbinder.so", "libbinder_ndk.so",
    "libbase.so", "libutils.so", "libcutils.so", "libhidlbase.so", "libhidltransport.so",
    "libhwbinder.so", "libvndksupport.so", "libnativewindow.so", "libui.so", "libgui.so",
    "libsync.so", "libhardware.so", "libhardware_legacy.so", "libEGL.so", "libGLESv2.so",
    "libGLESv3.so", "libvulkan.so", "libmediandk.so", "libcamera2ndk.so", "libneuralnetworks.so",
    "libcrypto.so", "libssl.so", "libsqlite.so", "libicui18n.so", "libicuuc.so",
    "libprotobuf-cpp-lite.so", "libprotobuf-cpp-full.so", "libjsoncpp.so", "libtinyxml2.so",
    "libxml2.so", "libexpat.so", "libpng.so", "libjpeg.so", "libpcap.so",
}

dropped_total = 0
listed_all = set()
kept_stock_elfs = []
drop_prefix = f"# [ALCH3MY-AUTO-DROPPED-{bid}] "
mark_begin = "# [ALCH3MY-AUTO-BLOBS-BEGIN]"
mark_end = "# [ALCH3MY-AUTO-BLOBS-END]"

for pf in prop_files:
    with open(pf, "r", encoding="utf-8", errors="surrogateescape") as fh:
        lines = fh.readlines()

    # Strip previous auto-blobs block before recalculating
    cleaned = []
    skip = False
    for line in lines:
        s = line.strip()
        if s == mark_begin:
            skip = True
            continue
        if s == mark_end:
            skip = False
            continue
        if not skip:
            cleaned.append(line)

    out = []
    changed = (len(cleaned) != len(lines))
    for line in cleaned:
        src = split_entry(line)
        if not src:
            out.append(line)
            continue
        part, spath = stock_path_for(src)
        if part is not None:
            if not (os.path.exists(spath) or os.path.islink(spath)):
                out.append(drop_prefix + line)
                dropped_total += 1
                changed = True
                continue
            listed_all.add(src)
            if os.path.isfile(spath) and not os.path.islink(spath):
                try:
                    with open(spath, "rb") as ef:
                        if ef.read(4) == b"\x7fELF":
                            kept_stock_elfs.append((part, src, spath))
                except OSError:
                    pass
        else:
            listed_all.add(src)
        out.append(line)

    if changed:
        with open(pf, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.writelines(out)

# Index stock shared libraries by (part, arch_dir, basename)
stock_libs = {}
for part, root in part_roots.items():
    if prebuilt and part == "vendor":
        continue
    for arch in ("lib64", "lib"):
        ldir = os.path.join(root, arch)
        if not os.path.isdir(ldir):
            continue
        for fn in os.listdir(ldir):
            if fn.endswith(".so"):
                stock_libs[(part, arch, fn)] = f"{part}/{arch}/{fn}"

# Scan DT_NEEDED of listed stock ELFs for missing private stock shared libraries
added_libs = set()
readelf = shutil.which("readelf")
if readelf and stock_libs:
    queue = list(kept_stock_elfs)
    visited = set()
    while queue:
        part, src, spath = queue.pop(0)
        if prebuilt and part == "vendor":
            continue
        if spath in visited:
            continue
        visited.add(spath)
        arch = "lib64" if "/lib64/" in src or "/bin/" in src else "lib"
        try:
            res = subprocess.run([readelf, "-d", spath], capture_output=True, text=True)
        except OSError:
            continue
        for m in re.finditer(r'Shared library:\s*\[([^\]]+)\]', res.stdout):
            lib = m.group(1)
            if lib in STANDARD_LIBS:
                continue
            if lib.startswith(("android.hardware.", "android.frameworks.", "android.system.", "libhidl")):
                continue
            cand_rel = stock_libs.get((part, arch, lib))
            if not cand_rel:
                continue
            if cand_rel in listed_all or cand_rel in added_libs:
                continue
            cand_abs = os.path.join(part_roots[part], cand_rel[len(part) + 1:])
            if os.path.exists(cand_abs):
                added_libs.add(cand_rel)
                if os.path.isfile(cand_abs) and not os.path.islink(cand_abs):
                    queue.append((part, cand_rel, cand_abs))

added_total = 0
if added_libs:
    # Prefer proprietary-files.txt for system/product/system_ext libs, proprietary-files-vendor.txt for vendor libs
    def pick_target(part):
        if part == "vendor":
            for pf in prop_files:
                if "vendor" in os.path.basename(pf):
                    return pf
        for pf in prop_files:
            if os.path.basename(pf) == "proprietary-files.txt":
                return pf
        return prop_files[0]

    by_target = {}
    for rel in sorted(added_libs):
        part = rel.split("/", 1)[0]
        by_target.setdefault(pick_target(part), []).append(rel)

    for target_pf, rels in by_target.items():
        with open(target_pf, "r", encoding="utf-8", errors="surrogateescape") as fh:
            content = fh.read()
        if content and not content.endswith("\n"):
            content += "\n"
        block = f"\n{mark_begin}\n# Auto-added stock ELF DT_NEEDED libraries ({bid})\n"
        for rel in rels:
            block += f"{rel}\n"
            added_total += 1
        block += f"{mark_end}\n"
        with open(target_pf, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(content + block)

print(f"{dropped_total} {added_total}")
PY
  )"
  local dropped added
  set -- $summary
  dropped="${1:-0}"; added="${2:-0}"
  if [ "$dropped" -gt 0 ] || [ "$added" -gt 0 ]; then
    ok "device blobs (proprietary-files*.txt): commented $dropped dropped, added $added needed stock lib(s)"
  else
    ok "device blobs (proprietary-files*.txt): already aligned with $bid"
  fi
}

# 2) Auto-sync product.prop, system_ext.prop, and (in legacy mode) vendor.prop / vendor_props.mk:
#    - Updates changed values in-place for stock keys already present in the tree
#    - Appends missing stock Bluetooth / Audio / Camera / Hardware props under reversible markers
#    - Never alters build stamps or custom Alch3myOS props; skips vendor props in prebuilt mode
sync_device_props() {  # <device> <bid> <dev_repo> <apv_dir> <work> <prebuilt_vend> <fam_repos...>
  local d="$1" bid="$2" dev_repo="$3" apv="$4" work="$5" prebuilt_vend="$6"
  shift 6
  local summary
  summary="$(python3 - "$d" "$bid" "$dev_repo" "$apv" "$work" "$prebuilt_vend" "$@" <<'PY'
import os, re, sys

dev, bid, dev_repo, apv, work, prebuilt_str = sys.argv[1:7]
repos = [dev_repo] + [r for r in sys.argv[7:] if r and r != dev_repo]
prebuilt = (prebuilt_str == "1")

SKIP_RE = re.compile(
    r'^(ro\.(vendor|vendor_dlkm|odm|bootimage|product|system|system_ext)?\.?build\.|'
    r'ro\.build\.|ro\.product\.|ro\.lineage\.|ro\.alch3my\.|ro\.com\.google\.clientidbase|'
    r'ro\.boot\.|ro\.revision|ro\.hardware|ro\.board\.platform|ro\.vndk\.|ro\.treble\.)'
)
# Missing stock props safe & valuable to auto-add to product.prop / vendor props
ADD_PRODUCT_PREFIXES = (
    "bluetooth.",
    "persist.bluetooth.",
    "ro.bluetooth.",
    "persist.sys.bluetooth.",
)
ADD_VENDOR_PREFIXES = (
    "persist.vendor.bluetooth.",
    "ro.vendor.bluetooth.",
    "persist.vendor.audio.leaudio",
    "persist.bluetooth.a2dp_offload",
    "ro.bluetooth.a2dp_offload",
)
# Per-device ID keys shouldn't be pushed into a shared family product.prop
PER_DEVICE_KEYS = {
    "bluetooth.device_id.product_id",
}

MARK_BEGIN = "# [ALCH3MY-AUTO-PROPS-BEGIN]"
MARK_END = "# [ALCH3MY-AUTO-PROPS-END]"

def read_stock_props(root, candidates):
    out = {}
    if not os.path.isdir(root):
        return out
    for rel in candidates:
        p = os.path.join(root, rel)
        if not os.path.isfile(p):
            continue
        with open(p, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                s = line.strip()
                if not s or s.startswith("#") or "=" not in s or s.startswith("import "):
                    continue
                k, v = s.split("=", 1)
                k, v = k.strip(), v.strip()
                if k and not SKIP_RE.match(k):
                    out[k] = v
        if out:
            break
    return out

stock_prod = read_stock_props(os.path.join(work, "product_root"), ["etc/build.prop", "build.prop"])
stock_sext = read_stock_props(os.path.join(work, "system_ext_root"), ["etc/build.prop", "build.prop"])
stock_vend = {} if prebuilt else read_stock_props(os.path.join(work, "vendor_root"), ["build.prop", "etc/build.prop"])

def find_prop_files(filename):
    found = []
    seen = set()
    for r in repos:
        if not os.path.isdir(r):
            continue
        for root, dirs, files in os.walk(r):
            dirs[:] = [x for x in dirs if x != ".git"]
            rel_depth = os.path.relpath(root, r).count(os.sep)
            if rel_depth > 2:
                continue
            if filename in files:
                fp = os.path.realpath(os.path.join(root, filename))
                if fp not in seen:
                    seen.add(fp)
                    found.append((r, fp))
    return found

def strip_block(lines):
    out = []
    skip = False
    for line in lines:
        s = line.strip()
        if s == MARK_BEGIN:
            skip = True
            continue
        if s == MARK_END:
            skip = False
            continue
        if not skip:
            out.append(line)
    return out

updated_count = 0
added_count = 0

def sync_plain_prop_files(files, stock_map, add_prefixes):
    global updated_count, added_count
    if not files or not stock_map:
        return
    present_keys = set()
    for _repo, fp in files:
        with open(fp, "r", encoding="utf-8", errors="surrogateescape") as fh:
            orig_lines = fh.readlines()
        lines = strip_block(orig_lines)
        out = []
        changed = (len(lines) != len(orig_lines))
        for line in lines:
            m = re.match(r'^(\s*)([A-Za-z0-9._-]+)=(.*?)(\r?\n?)$', line)
            if m:
                indent, k, v, nl = m.groups()
                present_keys.add(k)
                if k in stock_map and v != stock_map[k]:
                    out.append(f"{indent}{k}={stock_map[k]}{nl or chr(10)}")
                    updated_count += 1
                    changed = True
                    continue
            out.append(line)
        if changed:
            with open(fp, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.writelines(out)

    # Pick target file for missing stock props: prefer device repo file if present, else family file
    if add_prefixes:
        target_repo, target_fp = files[0]
        is_family = (os.path.realpath(target_repo) != os.path.realpath(dev_repo))
        missing = []
        for k in sorted(stock_map):
            if k in present_keys:
                continue
            if is_family and k in PER_DEVICE_KEYS:
                continue
            if any(k.startswith(pref) for pref in add_prefixes):
                missing.append((k, stock_map[k]))
        if missing:
            with open(target_fp, "r", encoding="utf-8", errors="surrogateescape") as fh:
                text = fh.read()
            if text and not text.endswith("\n"):
                text += "\n"
            block = f"\n{MARK_BEGIN}\n# Auto-synced stock properties ({bid})\n"
            for k, v in missing:
                block += f"{k}={v}\n"
                added_count += 1
            block += f"{MARK_END}\n"
            with open(target_fp, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.write(text + block)

# Sync product.prop & system_ext.prop
sync_plain_prop_files(find_prop_files("product.prop"), stock_prod, ADD_PRODUCT_PREFIXES)
sync_plain_prop_files(find_prop_files("system_ext.prop"), stock_sext, ())

# Sync vendor.prop & vendor_props.mk in legacy mode only
if not prebuilt and stock_vend:
    sync_plain_prop_files(find_prop_files("vendor.prop"), stock_vend, ADD_VENDOR_PREFIXES)
    vpmk_files = find_prop_files("vendor_props.mk")
    if vpmk_files:
        present_vk = set()
        for _repo, fp in vpmk_files:
            with open(fp, "r", encoding="utf-8", errors="surrogateescape") as fh:
                orig_lines = fh.readlines()
            lines = strip_block(orig_lines)
            out = []
            changed = (len(lines) != len(orig_lines))
            for line in lines:
                m = re.match(r'^(\s+)([A-Za-z0-9._-]+)=(.*?)(\s*\\)?(\r?\n?)$', line)
                if m and not line.lstrip().startswith("#"):
                    indent, k, v, cont, nl = m.groups()
                    v_clean = v.strip()
                    present_vk.add(k)
                    if k in stock_vend and v_clean != stock_vend[k]:
                        cont_str = cont or ""
                        out.append(f"{indent}{k}={stock_vend[k]}{cont_str}{nl or chr(10)}")
                        updated_count += 1
                        changed = True
                        continue
                out.append(line)
            if changed:
                with open(fp, "w", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.writelines(out)

        _r, target_vpmk = vpmk_files[0]
        missing_v = []
        for k in sorted(stock_vend):
            if k in present_vk:
                continue
            if any(k.startswith(pref) for pref in ADD_VENDOR_PREFIXES):
                missing_v.append((k, stock_vend[k]))
        if missing_v:
            with open(target_vpmk, "r", encoding="utf-8", errors="surrogateescape") as fh:
                text = fh.read()
            if text and not text.endswith("\n"):
                text += "\n"
            block = f"\n{MARK_BEGIN}\n# Auto-synced stock vendor properties ({bid})\nPRODUCT_VENDOR_PROPERTIES += \\\n"
            for idx, (k, v) in enumerate(missing_v):
                suf = " \\" if idx < len(missing_v) - 1 else ""
                block += f"    {k}={v}{suf}\n"
                added_count += 1
            block += f"{MARK_END}\n"
            with open(target_vpmk, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.write(text + block)

print(f"{updated_count} {added_count}")
PY
  )"
  local upd add
  set -- $summary
  upd="${1:-0}"; add="${2:-0}"
  if [ "$upd" -gt 0 ] || [ "$add" -gt 0 ]; then
    ok "device props: updated $upd changed value(s), added $add missing stock prop(s)"
  else
    ok "device props: already aligned with $bid"
  fi
}

# 3) Auto-sync VINTF XML manifests in device/google/ (legacy rebuilt-vendor mode only;
#    in prebuilt stock vendor mode, stock vendor.img already ships vendor VINTF manifests)
sync_device_vintf() {  # <device> <bid> <dev_repo> <vend_repo> <work> <prebuilt_vend> <fam_repos...>
  local d="$1" bid="$2" dev_repo="$3" vend_repo="$4" work="$5" prebuilt_vend="$6"
  shift 6
  if [ "$prebuilt_vend" -eq 1 ]; then
    ok "device VINTF: skipped (prebuilt stock vendor.img already ships stock vendor manifests)"
    return 0
  fi
  local summary
  summary="$(python3 - "$d" "$bid" "$dev_repo" "$vend_repo" "$work" "$@" <<'PY'
import glob, os, re, sys
import xml.etree.ElementTree as ET

dev, bid, dev_repo, vend_repo, work = sys.argv[1:6]
repos = [dev_repo] + [r for r in sys.argv[6:] if r and r != dev_repo]
vroot = os.path.join(work, "vendor_root")

if not os.path.isdir(vroot):
    print("0 0")
    sys.exit(0)

def iter_xmls(roots, pats):
    seen = set()
    for r in roots:
        if not os.path.isdir(r):
            continue
        for p in pats:
            for f in sorted(glob.glob(os.path.join(r, p), recursive=True)):
                if "/.git/" not in f and os.path.isfile(f):
                    rf = os.path.realpath(f)
                    if rf not in seen:
                        seen.add(rf)
                        yield rf

stock_xmls = list(iter_xmls([vroot], ["etc/vintf/manifest.xml", "etc/vintf/manifest/**/*.xml", "etc/vintf/manifest_*.xml"]))
tree_xmls = list(iter_xmls(repos, ["**/vintf/**/*.xml", "**/manifest*.xml", "**/etc/vintf/**/*.xml"]))
vend_xmls = list(iter_xmls([vend_repo], ["**/vintf/**/*.xml", "**/manifest*.xml", "**/etc/vintf/**/*.xml"]))

def hal_key_and_ver(h):
    name = (h.findtext("name") or "").strip()
    if not name:
        return None, None
    fmt = h.get("format", "hidl")
    vers = sorted({(v.text or "").strip() for v in h.findall("version") if (v.text or "").strip()})
    if not vers:
        fq_vers = sorted({
            re.sub(r"::.*", "", (q.text or "").strip())[1:]
            for q in h.findall("fqname")
            if (q.text or "").strip().startswith("@")
        })
        vers = [v for v in fq_vers if v]
    return f"{fmt}:{name}", (vers[-1] if vers else "")

stock_hals = {}
for f in stock_xmls:
    try:
        root = ET.parse(f).getroot()
    except Exception:
        continue
    if root.tag != "manifest":
        continue
    for h in root.findall("hal"):
        k, v = hal_key_and_ver(h)
        if k:
            stock_hals[k] = (v, ET.tostring(h, encoding="unicode").strip())

declared_everywhere = set()
for f in tree_xmls + vend_xmls:
    try:
        root = ET.parse(f).getroot()
    except Exception:
        continue
    if root.tag != "manifest":
        continue
    for h in root.findall("hal"):
        k, _ = hal_key_and_ver(h)
        if k:
            declared_everywhere.add(k)

# 1) Bump changed <version> values in existing tree manifest XMLs
bumped = 0
for f in tree_xmls:
    try:
        tree = ET.parse(f)
        root = tree.getroot()
    except Exception:
        continue
    if root.tag != "manifest":
        continue
    with open(f, "r", encoding="utf-8", errors="surrogateescape") as fh:
        raw = fh.read()
    new_raw = raw
    for h in root.findall("hal"):
        k, tree_v = hal_key_and_ver(h)
        if not k or k not in stock_hals:
            continue
        stock_v, _ = stock_hals[k]
        if not stock_v or not tree_v or stock_v == tree_v:
            continue
        name = k.split(":", 1)[1]
        # Replace <version>tree_v</version> inside this specific <hal> block
        pat = re.compile(
            r'(<hal\b[^>]*>.*?<name>\s*' + re.escape(name) + r'\s*</name>.*?<version>)\s*'
            + re.escape(tree_v) + r'\s*(</version>)',
            re.DOTALL
        )
        replaced, cnt = pat.subn(r'\g<1>' + stock_v + r'\g<2>', new_raw, count=1)
        if cnt > 0:
            new_raw = replaced
            bumped += 1
    if new_raw != raw:
        with open(f, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(new_raw)

# 2) Append genuinely new stock HALs into device/family vintf/manifest.xml
new_keys = [k for k in sorted(stock_hals) if k not in declared_everywhere]
added = 0
target_manifest = None
for f in tree_xmls:
    if os.path.basename(f) == "manifest.xml" and "/vintf/" in f:
        target_manifest = f
        break
if not target_manifest and tree_xmls:
    target_manifest = tree_xmls[0]

if new_keys and target_manifest:
    mb = "<!-- [ALCH3MY-AUTO-VINTF-BEGIN] -->"
    me = "<!-- [ALCH3MY-AUTO-VINTF-END] -->"
    with open(target_manifest, "r", encoding="utf-8", errors="surrogateescape") as fh:
        raw = fh.read()
    raw = re.sub(r'\n?\s*' + re.escape(mb) + r'.*?' + re.escape(me) + r'\s*\n?', '\n', raw, flags=re.DOTALL)
    entries = []
    for k in new_keys:
        _, elem_xml = stock_hals[k]
        indented = "\n".join("    " + ln for ln in elem_xml.splitlines())
        entries.append(indented)
        added += 1
    block = f"\n    {mb}\n    <!-- Auto-synced stock HALs ({bid}) -->\n" + "\n".join(entries) + f"\n    {me}\n"
    if "</manifest>" in raw:
        raw = raw.replace("</manifest>", block + "</manifest>", 1)
        with open(target_manifest, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(raw)

print(f"{bumped} {added}")
PY
  )"
  local bumped added
  set -- $summary
  bumped="${1:-0}"; added="${2:-0}"
  if [ "$bumped" -gt 0 ] || [ "$added" -gt 0 ]; then
    ok "device VINTF: bumped $bumped HAL version(s), added $added new stock HAL(s)"
  else
    ok "device VINTF: already aligned with $bid"
  fi
}

# 4) Auto-sync SELinux context entries (and system_ext mac_permissions cert hashes):
#    - Legacy mode: merges new stock vendor_{file,property,service,hwservice}_contexts into sepolicy/vendor/
#    - Prebuilt stock vendor mode: keeps vendor sepolicy untouched (stock vendor.img owns it) and
#      syncs system_ext_{file,property,service}_contexts + mac_permissions.xml signer certs
sync_device_sepolicy() {  # <device> <bid> <dev_repo> <work> <prebuilt_vend> <fam_repos...>
  local d="$1" bid="$2" dev_repo="$3" work="$4" prebuilt_vend="$5"
  shift 5
  local summary
  summary="$(python3 - "$d" "$bid" "$dev_repo" "$work" "$prebuilt_vend" "$@" <<'PY'
import os, re, sys

dev, bid, dev_repo, work, prebuilt_str = sys.argv[1:6]
repos = [dev_repo] + [r for r in sys.argv[6:] if r and r != dev_repo]
prebuilt = (prebuilt_str == "1")

MARK_BEGIN = "# [ALCH3MY-AUTO-SEPOLICY-BEGIN]"
MARK_END = "# [ALCH3MY-AUTO-SEPOLICY-END]"

def collect_keys(paths):
    keys = set()
    for p in paths:
        if not os.path.isfile(p):
            continue
        with open(p, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                s = line.strip()
                if not s or s.startswith("#"):
                    continue
                keys.add(s.split()[0])
    return keys

def find_sepolicy_files(subdir, fname):
    found = []
    seen = set()
    for r in repos:
        cand = os.path.join(r, "sepolicy", subdir, fname)
        if os.path.isfile(cand):
            rc = os.path.realpath(cand)
            if rc not in seen:
                seen.add(rc)
                found.append(rc)
    return found

def merge_context_file(stock_path, tree_subdir, tree_fname):
    if not os.path.isfile(stock_path):
        return 0
    tree_files = find_sepolicy_files(tree_subdir, tree_fname)
    if not tree_files:
        return 0
    target = tree_files[0]

    # Strip old auto block before checking existing keys
    with open(target, "r", encoding="utf-8", errors="surrogateescape") as fh:
        orig_lines = fh.readlines()
    cleaned = []
    skip = False
    for line in orig_lines:
        s = line.strip()
        if s == MARK_BEGIN:
            skip = True
            continue
        if s == MARK_END:
            skip = False
            continue
        if not skip:
            cleaned.append(line)
    if len(cleaned) != len(orig_lines):
        with open(target, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.writelines(cleaned)

    existing = collect_keys(tree_files)
    # Also collect existing keys from private/public contexts to prevent duplicate label conflicts
    for extra_sub in ("private", "public", "vendor", "system_ext"):
        if extra_sub == tree_subdir:
            continue
        existing |= collect_keys(find_sepolicy_files(extra_sub, tree_fname))

    to_add = []
    seen_stock = set()
    with open(stock_path, "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            s = line.strip()
            if not s or s.startswith("#"):
                continue
            parts = s.split()
            if len(parts) < 2:
                continue
            k = parts[0]
            if k in existing or k in seen_stock:
                continue
            seen_stock.add(k)
            to_add.append(s)

    if not to_add:
        return 0

    with open(target, "r", encoding="utf-8", errors="surrogateescape") as fh:
        text = fh.read()
    if text and not text.endswith("\n"):
        text += "\n"
    block = f"\n{MARK_BEGIN}\n# Auto-synced stock {os.path.basename(stock_path)} ({bid})\n"
    block += "\n".join(to_add) + f"\n{MARK_END}\n"
    with open(target, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write(text + block)
    return len(to_add)

added_total = 0
mac_updated = 0

if not prebuilt:
    vsel = os.path.join(work, "vendor_root", "etc", "selinux")
    added_total += merge_context_file(os.path.join(vsel, "vendor_file_contexts"), "vendor", "file_contexts")
    added_total += merge_context_file(os.path.join(vsel, "vendor_property_contexts"), "vendor", "property_contexts")
    added_total += merge_context_file(os.path.join(vsel, "vendor_service_contexts"), "vendor", "service_contexts")
    added_total += merge_context_file(os.path.join(vsel, "vendor_hwservice_contexts"), "vendor", "hwservice_contexts")
else:
    sesel = os.path.join(work, "system_ext_root", "etc", "selinux")
    added_total += merge_context_file(os.path.join(sesel, "system_ext_file_contexts"), "system_ext", "file_contexts")
    added_total += merge_context_file(os.path.join(sesel, "system_ext_property_contexts"), "system_ext", "property_contexts")
    added_total += merge_context_file(os.path.join(sesel, "system_ext_service_contexts"), "system_ext", "service_contexts")

    # Sync mac_permissions.xml signer signatures if the device tree carries a system_ext mac_permissions.xml
    stock_mac = os.path.join(sesel, "system_ext_mac_permissions.xml")
    if os.path.isfile(stock_mac):
        stock_mac_text = open(stock_mac, "r", encoding="utf-8", errors="replace").read()
        stock_signers = {}
        for m in re.finditer(r'<signer\s+signature="([0-9a-fA-F]+)"[^>]*>(.*?)</signer>', stock_mac_text, re.DOTALL):
            sig, body = m.group(1), m.group(2)
            for sm in re.finditer(r'<seinfo\s+value="([^"]+)"\s*/>', body):
                stock_signers[sm.group(1)] = sig
        for tree_mac in find_sepolicy_files("system_ext", "mac_permissions.xml"):
            raw = open(tree_mac, "r", encoding="utf-8", errors="surrogateescape").read()
            new_raw = raw
            for seinfo_val, stock_sig in stock_signers.items():
                pat = re.compile(
                    r'(<signer\s+signature=")([0-9a-fA-F]+)("[^>]*>(?:(?!</signer>).)*?<seinfo\s+value="'
                    + re.escape(seinfo_val) + r'"\s*/>)',
                    re.DOTALL
                )
                def repl(mm):
                    global mac_updated
                    if mm.group(2).lower() != stock_sig.lower():
                        mac_updated += 1
                        return mm.group(1) + stock_sig + mm.group(3)
                    return mm.group(0)
                new_raw = pat.sub(repl, new_raw)
            if new_raw != raw:
                with open(tree_mac, "w", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.write(new_raw)

print(f"{added_total} {mac_updated}")
PY
  )"
  local added mac
  set -- $summary
  added="${1:-0}"; mac="${2:-0}"
  if [ "$added" -gt 0 ] || [ "$mac" -gt 0 ]; then
    ok "device sepolicy: synced $added new context entry(ies), $mac mac_permissions cert update(s)"
  else
    ok "device sepolicy: already aligned with $bid"
  fi
}

# 5) Auto-sync RRO overlays (rro_overlays/ & overlay/):
#    - Refreshes any prebuilt stock overlay APKs tracked in device/family repos
#    - When aapt2 is available, updates changed stock scalar resource values (bool/integer/string/dimen)
#      inside matching source RRO overlay packages without touching custom Alch3myOS overlays
sync_device_rro() {  # <device> <bid> <dev_repo> <work> <prebuilt_vend> <fam_repos...>
  local d="$1" bid="$2" dev_repo="$3" work="$4" prebuilt_vend="$5"
  shift 5
  local summary
  summary="$(python3 - "$d" "$bid" "$dev_repo" "$work" "$prebuilt_vend" "${AAPT2:-}" "$@" <<'PY'
import os, re, shutil, subprocess, sys
import xml.etree.ElementTree as ET

dev, bid, dev_repo, work, prebuilt_str, aapt2 = sys.argv[1:7]
repos = [dev_repo] + [r for r in sys.argv[7:] if r and r != dev_repo]
prebuilt = (prebuilt_str == "1")

# Collect stock overlay APKs from product, system_ext, and (legacy mode) vendor
stock_apks_by_name = {}
overlay_roots = [
    os.path.join(work, "product_root", "overlay"),
    os.path.join(work, "system_ext_root", "overlay"),
]
if not prebuilt:
    overlay_roots.append(os.path.join(work, "vendor_root", "overlay"))

for oroot in overlay_roots:
    if not os.path.isdir(oroot):
        continue
    for r, _dirs, files in os.walk(oroot):
        for fn in files:
            if fn.endswith(".apk"):
                stock_apks_by_name[fn] = os.path.join(r, fn)

apks_updated = 0
res_updated = 0

if not stock_apks_by_name:
    print("0 0 0")
    sys.exit(0)

# 1) Refresh any prebuilt stock overlay APKs directly tracked in device/family repos
for repo in repos:
    if not os.path.isdir(repo):
        continue
    for r, dirs, files in os.walk(repo):
        dirs[:] = [x for x in dirs if x != ".git"]
        for fn in files:
            if fn.endswith(".apk") and fn in stock_apks_by_name:
                dst = os.path.join(r, fn)
                src = stock_apks_by_name[fn]
                if open(src, "rb").read() != open(dst, "rb").read():
                    shutil.copy2(src, dst)
                    apks_updated += 1

# 2) Sync scalar XML values in source RRO overlay packages when aapt2 is available
if not aapt2 or not os.path.isfile(aapt2):
    print(f"{apks_updated} 0 1")
    sys.exit(0)

# Map AndroidManifest.xml package names for source RROs in device/family repos
tree_rro_pkgs = {}
for repo in repos:
    for r, dirs, files in os.walk(repo):
        dirs[:] = [x for x in dirs if x != ".git"]
        if "AndroidManifest.xml" in files and os.path.isdir(os.path.join(r, "res")):
            mf = os.path.join(r, "AndroidManifest.xml")
            try:
                root = ET.parse(mf).getroot()
                pkg = root.get("package", "").strip()
                if pkg and root.find("overlay") is not None:
                    tree_rro_pkgs[pkg] = r
            except Exception:
                continue

if not tree_rro_pkgs:
    print(f"{apks_updated} 0 0")
    sys.exit(0)

def dump_stock_apk_scalars(apk_path):
    pkg = ""
    try:
        p = subprocess.run([aapt2, "dump", "packagename", apk_path], capture_output=True, text=True)
        pkg = p.stdout.strip()
    except OSError:
        return "", {}
    if pkg not in tree_rro_pkgs:
        return pkg, {}
    try:
        r = subprocess.run([aapt2, "dump", "resources", apk_path], capture_output=True, text=True)
    except OSError:
        return pkg, {}
    vals = {}
    cur_type, cur_name = None, None
    for line in r.stdout.splitlines():
        m = re.match(r'\s*resource\s+0x[0-9a-fA-F]+\s+([^/\s]+)/([^\s]+)', line)
        if m:
            cur_type, cur_name = m.group(1), m.group(2)
            continue
        if cur_type in ("bool", "integer", "string", "dimen") and "()" in line:
            if cur_type == "bool":
                bm = re.search(r'\b(true|false)\b', line)
                if bm: vals[(cur_type, cur_name)] = bm.group(1)
            elif cur_type == "integer":
                im = re.search(r'=\s*(-?\d+)\b', line)
                if im: vals[(cur_type, cur_name)] = im.group(1)
            elif cur_type == "string":
                sm = re.search(r'="([^"]*)"', line)
                if sm: vals[(cur_type, cur_name)] = sm.group(1)
            elif cur_type == "dimen":
                dm = re.search(r'\)\s+([0-9.]+(?:dp|dip|sp|px|pt|in|mm))\b', line)
                if dm: vals[(cur_type, cur_name)] = dm.group(1)
    return pkg, vals

for _fn, apk_path in sorted(stock_apks_by_name.items()):
    pkg, stock_vals = dump_stock_apk_scalars(apk_path)
    if not pkg or not stock_vals:
        continue
    rro_dir = tree_rro_pkgs[pkg]
    vals_dir = os.path.join(rro_dir, "res", "values")
    if not os.path.isdir(vals_dir):
        continue
    for fn in sorted(os.listdir(vals_dir)):
        if not fn.endswith(".xml"):
            continue
        xml_path = os.path.join(vals_dir, fn)
        raw = open(xml_path, "r", encoding="utf-8", errors="surrogateescape").read()
        new_raw = raw
        for (rtype, rname), sval in stock_vals.items():
            pat = re.compile(
                r'(<' + re.escape(rtype) + r'\b[^>]*\bname="' + re.escape(rname) + r'"[^>]*>)([^<]*)(</' + re.escape(rtype) + r'>)'
            )
            def repl(mm):
                global res_updated
                if mm.group(2).strip() != sval:
                    res_updated += 1
                    return mm.group(1) + sval + mm.group(3)
                return mm.group(0)
            new_raw = pat.sub(repl, new_raw)
        if new_raw != raw:
            with open(xml_path, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.write(new_raw)

print(f"{apks_updated} {res_updated} 0")
PY
  )"
  local apks res no_aapt2
  set -- $summary
  apks="${1:-0}"; res="${2:-0}"; no_aapt2="${3:-0}"
  if [ "$apks" -gt 0 ] || [ "$res" -gt 0 ]; then
    ok "device RRO overlays: refreshed $apks prebuilt APK(s), synced $res scalar resource value(s)"
  elif [ "$no_aapt2" -eq 1 ]; then
    warn "device RRO overlays: aapt2 not found (build 'm aapt2' to enable XML resource value syncing)"
  else
    ok "device RRO overlays: already aligned with $bid"
  fi
}

# 6) Structural BoardConfig.mk & device.mk edits for Prebuilt Stock Vendor Mode:
#    - Comments out conflicting vendor build flags in BoardConfig*.mk (cleanly handling '\')
#    - Appends -include vendor/google/<d>-images/BoardConfigImages.mk in BoardConfig.mk
#    - Comments out vendor_props.mk inherits and wires vendor/google/<d>-images/<d>-images.mk
sync_prebuilt_board_config() {  # <device> <dev_repo> <apv_dir> <fam_repos...>
  local d="$1" dev_repo="$2" apv="$3"
  shift 3
  local summary
  summary="$(python3 - "$d" "$dev_repo" "$apv" "$@" <<'PY'
import os, re, sys

dev, dev_repo, apv = sys.argv[1:4]
repos = [dev_repo] + [r for r in sys.argv[4:] if r and r != dev_repo]

MARK_BEGIN = "# [ALCH3MY-PREBUILT-VENDOR-BEGIN]"
MARK_END = "# [ALCH3MY-PREBUILT-VENDOR-END]"
PREFIX = "# [ALCH3MY-PREBUILT-COMMENTED] "

BC_PATTERNS = [
    re.compile(r'^\s*BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE\b'),
    re.compile(r'^\s*BOARD_VENDOR_DLKMIMAGE_FILE_SYSTEM_TYPE\b'),
    re.compile(r'^\s*BOARD_SYSTEM_DLKMIMAGE_FILE_SYSTEM_TYPE\b'),
    re.compile(r'^\s*BOARD_VENDOR_SEPOLICY_DIRS\b'),
    re.compile(r'^\s*BOARD_VENDOR_KERNEL_MODULES\b'),
    re.compile(r'^\s*BOARD_VENDOR_KERNEL_MODULES_LOAD\b'),
    re.compile(r'^\s*BOARD_VENDOR_KERNEL_MODULES_BLOCKLIST_FILE\b'),
    re.compile(r'^\s*BOARD_VENDOR_RAMDISK_KERNEL_MODULES\b'),
    re.compile(r'^\s*DEVICE_MANIFEST_FILE\b'),
    re.compile(r'^\s*DEVICE_MATRIX_FILE\b'),
]
VP_PATTERN = re.compile(r'^\s*\$\(call\s+inherit-product.*vendor_props\.mk')

def strip_block(lines):
    out, skip = [], False
    for line in lines:
        s = line.strip()
        if s == MARK_BEGIN:
            skip = True
            continue
        if s == MARK_END:
            skip = False
            continue
        if not skip:
            out.append(line)
    return out

commented_files = 0
wired_files = 0

# 1) Comment out conflicting vendor directives across device + family BoardConfig*.mk
for r in repos:
    if not os.path.isdir(r):
        continue
    for root, dirs, files in os.walk(r):
        dirs[:] = [x for x in dirs if x != ".git"]
        if os.path.relpath(root, r).count(os.sep) > 2:
            continue
        for fn in sorted(files):
            if fn.startswith("BoardConfig") and fn.endswith(".mk"):
                fp = os.path.join(root, fn)
                lines = open(fp, "r", encoding="utf-8", errors="surrogateescape").readlines()
                out, in_cont, changed = [], False, False
                for line in lines:
                    if line.startswith(PREFIX):
                        out.append(line)
                        continue
                    if in_cont:
                        out.append(PREFIX + line)
                        changed = True
                        in_cont = line.rstrip("\r\n").endswith("\\")
                        continue
                    if any(rx.match(line) for rx in BC_PATTERNS):
                        out.append(PREFIX + line)
                        changed = True
                        in_cont = line.rstrip("\r\n").endswith("\\")
                    else:
                        out.append(line)
                if changed:
                    with open(fp, "w", encoding="utf-8", errors="surrogateescape") as fh:
                        fh.writelines(out)
                    commented_files += 1
            elif fn.endswith(".mk"):
                fp = os.path.join(root, fn)
                lines = open(fp, "r", encoding="utf-8", errors="surrogateescape").readlines()
                out, changed = [], False
                for line in lines:
                    if not line.startswith(PREFIX) and VP_PATTERN.search(line):
                        out.append(PREFIX + line)
                        changed = True
                    else:
                        out.append(line)
                if changed:
                    with open(fp, "w", encoding="utf-8", errors="surrogateescape") as fh:
                        fh.writelines(out)
                    commented_files += 1

# 2) Ensure BoardConfigImages.mk include exists in device BoardConfig.mk
main_bc = None
for cand in (os.path.join(dev_repo, "BoardConfig.mk"), os.path.join(apv, "BoardConfig.mk")):
    if os.path.isfile(cand):
        main_bc = cand
        break
if main_bc:
    raw = open(main_bc, "r", encoding="utf-8", errors="surrogateescape").read()
    inc_line = f"-include vendor/google/{dev}-images/BoardConfigImages.mk"
    if inc_line not in raw:
        lines = strip_block(raw.splitlines(True))
        text = "".join(lines)
        if text and not text.endswith("\n"):
            text += "\n"
        text += f"\n{MARK_BEGIN}\n# Prebuilt stock vendor, vendor_dlkm, system_dlkm, dtbo, and boot images\n{inc_line}\n{MARK_END}\n"
        with open(main_bc, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(text)
        wired_files += 1

# 3) Ensure <dev>-images.mk inherit exists in device.mk
dev_mk = None
for cand in (
    os.path.join(dev_repo, "device.mk"),
    os.path.join(dev_repo, f"device-{dev}.mk"),
    os.path.join(apv, "device.mk"),
    os.path.join(apv, f"device-{dev}.mk"),
):
    if os.path.isfile(cand):
        dev_mk = cand
        break
if dev_mk:
    raw = open(dev_mk, "r", encoding="utf-8", errors="surrogateescape").read()
    inh_line = f"$(call inherit-product-if-exists, vendor/google/{dev}-images/{dev}-images.mk)"
    if f"vendor/google/{dev}-images/{dev}-images.mk" not in raw:
        lines = strip_block(raw.splitlines(True))
        text = "".join(lines)
        if text and not text.endswith("\n"):
            text += "\n"
        text += f"\n{MARK_BEGIN}\n# Inherit prebuilt stock vendor_ramdisk USB PHY firmware & recovery HALs\n{inh_line}\n{MARK_END}\n"
        with open(dev_mk, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(text)
        wired_files += 1

print(f"{commented_files} {wired_files}")
PY
  )"
  local cfiles wfiles
  set -- $summary
  cfiles="${1:-0}"; wfiles="${2:-0}"
  if [ "$cfiles" -gt 0 ] || [ "$wfiles" -gt 0 ]; then
    ok "structural BoardConfig/device.mk: updated $cfiles conflicting file(s), wired $wfiles prebuilt-vendor include(s)"
  else
    ok "structural BoardConfig/device.mk: already wired for prebuilt stock vendor"
  fi
}

# Cleanly revert all marked in-place auto-edits across device, family, and vendor repos
revert_auto_edits() {  # <device>
  local d="$1" apv dev_repo vend="$TREE/vendor/google/$1"
  apv="$(device_dir "$d" || true)"
  [ -n "$apv" ] || die "$d: no device/google/*/$d/extract-files.py in this tree"
  dev_repo="$(git -C "$apv" rev-parse --show-toplevel)"
  local repos=("$dev_repo") r
  while IFS= read -r r; do
    [ "$r" != "$dev_repo" ] && repos+=("$r")
  done < <(family_repos "$dev_repo")
  [ -d "$vend" ] && repos+=("$vend")

  echo; say "━━ revert auto-edits: $d ━━"
  echo "   Repos to scan: ${repos[*]#$TREE/}"
  local ans
  ans="$(ask " Are you sure? [y/N]: ")"
  case "$ans" in
    [yY]|[yY][eE][sS]) ;;
    *) warn "cancelled for $d"; return 0;;
  esac

  local count
  count="$(python3 - "${repos[@]}" <<'PY'
import os, re, sys

BLOCK_PAIRS = [
    ("# [ALCH3MY-PREBUILT-VENDOR-BEGIN]", "# [ALCH3MY-PREBUILT-VENDOR-END]"),
    ("# [ALCH3MY-AUTO-BLOBS-BEGIN]", "# [ALCH3MY-AUTO-BLOBS-END]"),
    ("# [ALCH3MY-AUTO-PROPS-BEGIN]", "# [ALCH3MY-AUTO-PROPS-END]"),
    ("# [ALCH3MY-AUTO-SEPOLICY-BEGIN]", "# [ALCH3MY-AUTO-SEPOLICY-END]"),
    ("<!-- [ALCH3MY-AUTO-VINTF-BEGIN] -->", "<!-- [ALCH3MY-AUTO-VINTF-END] -->"),
]
COMMENT_PREFIX_RE = re.compile(r'^(?:# \[ALCH3MY-PREBUILT-COMMENTED\] |// \[ALCH3MY-PREBUILT-COMMENTED\] |# \[ALCH3MY-AUTO-DROPPED-[^\]]+\] )')

reverted = 0
for repo in sys.argv[1:]:
    if not os.path.isdir(repo):
        continue
    for root, dirs, files in os.walk(repo):
        dirs[:] = [x for x in dirs if x != ".git"]
        for fn in files:
            fp = os.path.join(root, fn)
            try:
                raw = open(fp, "r", encoding="utf-8", errors="surrogateescape").read()
            except OSError:
                continue
            if "ALCH3MY-PREBUILT-" not in raw and "ALCH3MY-AUTO-" not in raw:
                continue
            new_raw = raw
            for b, e in BLOCK_PAIRS:
                new_raw = re.sub(r'\n?[ \t]*' + re.escape(b) + r'.*?' + re.escape(e) + r'[ \t]*\n?', '\n', new_raw, flags=re.DOTALL)
            out_lines = []
            for line in new_raw.splitlines(True):
                out_lines.append(COMMENT_PREFIX_RE.sub("", line, count=1))
            final_raw = "".join(out_lines)
            if final_raw != raw:
                with open(fp, "w", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.write(final_raw)
                reverted += 1
print(reverted)
PY
  )"
  ok "$d: reverted marked auto-edits in $count file(s) (no .bak files created)"
}

# Reads what this factory image is: META_FP (vendor fingerprint), META_ANDVER, META_BID,
# META_NUM, META_VSPL (vendor security patch), META_BSPL (boot security patch). The vendor
# partition stays unpacked in <work>/vendor_root for --review. Returns 1 if it can't tell.
META_FP=""; META_ANDVER=""; META_BID=""; META_NUM=""; META_VSPL=""; META_BSPL=""
image_meta() {  # <zip> <work>
  local zip="$1" work="$2" inner img
  inner="$(unzip -Z1 "$zip" | grep -E 'image-.*\.zip$' | head -1 || true)"
  [ -n "$inner" ] || return 1
  mkdir -p "$work/meta"
  unzip -p "$zip" "$inner" > "$work/meta/images.zip"
  for img in vendor.img boot.img; do
    unzip -qq -o "$work/meta/images.zip" "$img" -d "$work/meta" 2>/dev/null || true
  done
  rm -f "$work/meta/images.zip"
  [ -f "$work/meta/vendor.img" ] || { warn "the factory image has no vendor.img"; return 1; }
  rm -rf "$work/vendor_root"
  unpack_partition "$work/meta/vendor.img" "$work/vendor_root" || { warn "couldn't unpack vendor.img"; return 1; }
  rm -f "$work/meta/vendor.img"
  local bp
  bp="$(find "$work/vendor_root" -maxdepth 2 -name build.prop -path '*' | head -1 || true)"
  [ -n "$bp" ] || { warn "vendor.img has no build.prop"; return 1; }
  META_FP="$(prop_of "$bp" ro.vendor.build.fingerprint)"
  META_VSPL="$(prop_of "$bp" ro.vendor.build.security_patch)"
  # google/<d>/<d>:<android>/<build id>/<build number>:user/release-keys
  if [[ "$META_FP" =~ ^[^/]+/[^/]+/[^:]+:([^/]+)/([^/]+)/([^:]+):[^/]+/.+$ ]]; then
    META_ANDVER="${BASH_REMATCH[1]}"; META_BID="${BASH_REMATCH[2]}"; META_NUM="${BASH_REMATCH[3]}"
  else
    warn "vendor fingerprint '$META_FP' isn't in the usual form"; return 1
  fi
  META_BSPL=""
  local avb="$TREE/external/avb/avbtool.py"
  if [ -f "$work/meta/boot.img" ] && [ -f "$avb" ]; then
    META_BSPL="$(python3 "$avb" info_image --image "$work/meta/boot.img" 2>/dev/null \
      | sed -n "s/.*com\.android\.build\.boot\.security_patch -> '\([0-9-]*\)'.*/\1/p" | head -1 || true)"
  fi
  [ -n "$META_BSPL" ] || META_BSPL="$META_VSPL"
  rm -f "$work/meta/boot.img"
  return 0
}

write_review_readme() {  # <review dir> <d>
  cat > "$1/README.txt" <<EOF
pixel-update review for $2 - nothing here is applied to the tree; merge what you need.

vintf.txt   HALs the stock vendor manifests declare that the tree doesn't (and the other
            way round), and HALs at another version. A HAL stock adds usually comes with
            a blob: check blobs.txt for it.
props.txt   vendor props the tree sets to something else than stock, and stock-only props.
blobs.txt   vendor files stock has that no proprietary-files*.txt lists (many are built
            from source on our side), and listed files stock dropped.

Not covered here (LineageOS doesn't automate these either; their tools write a folder for
you to compare, like this one):
  sepolicy   lineage/scripts/pixel/dump-sepolicy.sh $2   (decompiles the stock policy)
  overlays   lineage/scripts/pixel/dump-rro.sh $2        (stock RROs as source)
EOF
}

# Fingerprint/description overrides in {alch3my,lineage}_<d>.mk, and every literal
# BOOT_/VENDOR_SECURITY_PATCH date in the family's BoardConfigs. Prints the repos changed.
apply_meta() {  # <d> <device repo> [apv_dir]
  local d="$1" dev="$2" apv="${3:-$2}" mk repo seen_mk=" "
  local desc="$d-user $META_ANDVER $META_BID $META_NUM release-keys"
  local sdesc="generic_system_google-user $META_ANDVER $META_BID $META_NUM release-keys"
  local sfp="google/generic_system_google/generic:$META_ANDVER/$META_BID/$META_NUM:user/release-keys"
  for mk in "$dev/alch3my_$d.mk" "$dev/lineage_$d.mk" "$apv/alch3my_$d.mk" "$apv/lineage_$d.mk"; do
    [ -f "$mk" ] || continue
    case "$seen_mk" in *" $mk "*) continue;; esac
    seen_mk="$seen_mk$mk "
    python3 - "$mk" "$desc" "$META_FP" "$sdesc" "$sfp" <<'PY'
import re, sys
path, desc, fp, sdesc, sfp = sys.argv[1:6]
vals = {"BuildDesc": desc, "BuildFingerprint": fp, "BuildSystemDesc": sdesc, "BuildSystemFingerprint": sfp}
out = []
for line in open(path).read().split("\n"):
    m = re.match(r'^(\s*)(BuildDesc|BuildSystemDesc|BuildFingerprint|BuildSystemFingerprint)=(\S.*?)(\s*\\)?\s*$', line)
    if m:
        v = vals[m.group(2)]
        q = '"' if m.group(3).startswith('"') or " " in v else ""
        line = "%s%s=%s%s%s%s" % (m.group(1), m.group(2), q, v, q, m.group(4) or "")
    out.append(line)
open(path, "w").write("\n".join(out))
PY
  done
  while IFS= read -r repo; do
    local f
    if [ "$repo" != "$dev" ] && [ -n "$(git -C "$repo" status --porcelain)" ]; then
      warn "${repo#$TREE/} has uncommitted changes; not touching its security patch"
      continue
    fi
    while IFS= read -r f; do
      python3 - "$f" "$META_BSPL" "$META_VSPL" <<'PY'
import re, sys
path, boot, vendor = sys.argv[1:4]
s = open(path).read()
def fix(m):
    v = boot if m.group(2) == "BOOT" else vendor
    return "%s%s_SECURITY_PATCH%s%s%s%s" % (m.group(1), m.group(2), m.group(3), m.group(4), m.group(5), v)
n = re.sub(r'(?m)^(\s*)(BOOT|VENDOR)_SECURITY_PATCH(\s*)([:?]=)(\s*)\d{4}-\d{2}-\d{2}[ \t]*$', fix, s)
if n != s:
    open(path, "w").write(n)
PY
    done < <(find "$repo" -maxdepth 3 -name 'BoardConfig*.mk' -not -path '*/.git/*' 2>/dev/null)
    if [ -n "$(git -C "$repo" status --porcelain)" ]; then printf '%s\n' "$repo"; fi
  done < <(family_repos "$dev")
  return 0
}

# --review: what changed between this image and the tree that the script won't apply by
# itself (VINTF HALs, vendor props, vendor blobs), written to .pixel-update-review/.
write_review() {  # <d> <bid> <apv> <device repo> <vendor repo> <vendor root>
  local d="$1" bid="$2" apv="$3" dev="$4" vend="$5" vroot="$6"
  local rdir="$TREE/.pixel-update-review/$d-$bid"
  rm -rf "$rdir"; mkdir -p "$rdir"
  local repos=()
  mapfile -t repos < <(family_repos "$dev")
  python3 - "$rdir" "$vroot" "$apv" "$vend" "${repos[@]}" <<'PY'
import glob, os, re, sys
import xml.etree.ElementTree as ET

rdir, vroot, apv, vend = sys.argv[1:5]; repos = sys.argv[5:]

def files(roots, pats):
    for r in roots:
        for p in pats:
            for f in glob.glob(os.path.join(r, p), recursive=True):
                if "/.git/" not in f and os.path.isfile(f): yield f

def hals(paths):
    out = {}
    for f in paths:
        try: root = ET.parse(f).getroot()
        except Exception: continue
        if root.tag != "manifest": continue
        for h in root.iter("hal"):
            name = (h.findtext("name") or "").strip()
            if not name: continue
            key = "%s:%s" % (h.get("format", "hidl"), name)
            vers = {(v.text or "").strip() for v in h.findall("version")}
            vers |= {re.sub(r"::.*", "", (q.text or "").strip())[1:] for q in h.findall("fqname") if (q.text or "").strip().startswith("@")}
            vers = sorted(vers - {""})
            out.setdefault(key, set()).update(vers)
    return out

stock = hals(files([vroot], ["etc/vintf/manifest.xml", "etc/vintf/manifest/**/*.xml", "etc/vintf/manifest_*.xml"]))
tree  = hals(files(repos + [vend], ["**/vintf/**/*.xml", "**/manifest*.xml", "**/etc/vintf/**/*.xml"]))
with open(os.path.join(rdir, "vintf.txt"), "w") as o:
    o.write("VINTF HALs: stock vendor manifests vs the tree (device + family + vendor repo)\n\n")
    a = sorted(set(stock) - set(tree)); b = sorted(set(tree) - set(stock))
    o.write("In stock, not declared by the tree (%d):\n" % len(a)); o.writelines("  %s %s\n" % (k, ",".join(sorted(stock[k]))) for k in a)
    o.write("\nDeclared by the tree, not in stock (%d):\n" % len(b)); o.writelines("  %s %s\n" % (k, ",".join(sorted(tree[k]))) for k in b)
    c = [k for k in sorted(set(stock) & set(tree)) if stock[k] and tree[k] and stock[k] != tree[k]]
    o.write("\nDifferent versions (%d):\n" % len(c)); o.writelines("  %s stock=%s tree=%s\n" % (k, ",".join(sorted(stock[k])), ",".join(sorted(tree[k]))) for k in c)
vintf_counts = (len(a), len(b), len(c))

def props(paths):
    out = {}
    for f in paths:
        for line in open(f, errors="replace"):
            line = line.strip()
            if line and not line.startswith("#") and "=" in line and not line.startswith("import "):
                k, v = line.split("=", 1); out[k.strip()] = v.strip()
    return out

bp = next(iter(files([vroot], ["build.prop", "etc/build.prop"])), None)
sp = props([bp]) if bp else {}
skip = re.compile(r"^(ro\.(vendor|vendor_dlkm|odm|bootimage|product|system|system_ext)?\.?build\.|ro\.build\.|ro\.product\.)")
tp = props(files(repos, ["*.prop", "*/*.prop"]))
with open(os.path.join(rdir, "props.txt"), "w") as o:
    o.write("Vendor props: stock vendor/build.prop vs the tree's *.prop files (build stamps left out)\n\n")
    d1 = [k for k in sorted(set(sp) & set(tp)) if sp[k] != tp[k] and not skip.match(k)]
    o.write("Set to something else in the tree (%d):\n" % len(d1)); o.writelines("  %s\n      stock: %s\n      tree:  %s\n" % (k, sp[k], tp[k]) for k in d1)
    d2 = [k for k in sorted(set(sp) - set(tp)) if not skip.match(k)]
    o.write("\nIn stock only (%d; most come from Google's makefiles and may already be set elsewhere):\n" % len(d2)); o.writelines("  %s=%s\n" % (k, sp[k]) for k in d2)

listed = set()
for f in files([apv, os.path.dirname(apv)], ["proprietary-files*.txt"]):
    for line in open(f, errors="replace"):
        line = line.strip().lstrip("-")
        if not line or line.startswith("#"): continue
        p = re.split(r"[:;|]", line)[0].strip()
        listed.add(p)
have = set()
for r, _, fs in os.walk(vroot):
    for n in fs: have.add("vendor/" + os.path.relpath(os.path.join(r, n), vroot))
new  = sorted(p for p in have if p not in listed and not p.startswith(("vendor/build.prop", "vendor/etc/build.prop")))
gone = sorted(p for p in listed if p.startswith("vendor/") and p not in have)
with open(os.path.join(rdir, "blobs.txt"), "w") as o:
    o.write("Vendor files: stock vendor partition vs proprietary-files*.txt\n\n")
    o.write("Listed but no longer in stock (%d):\n" % len(gone)); o.writelines("  %s\n" % p for p in gone)
    o.write("\nIn stock, not listed (%d). Many are built from source on our side; look for new HALs,\n" % len(new))
    o.write("firmware and libraries a listed blob needs:\n"); o.writelines("  %s\n" % p for p in new)

print("%d %d %d %d %d %d" % (vintf_counts + (len(d1), len(gone), len(new))))
PY
}

cleanup_download() {  # <work_dir> <zip_name>
  local work="$1" name="$2"
  local zip="$work/$name"
  local do_delete=0 ans=""

  # Always remove unpacked temporary directories first
  find "${work:?}" -mindepth 1 -maxdepth 1 ! -name "$name" -exec rm -rf {} +

  case "$KEEP_MODE" in
    keep)   do_delete=0 ;;
    delete) do_delete=1 ;;
    ask)
      if [ -r /dev/tty ] && [ -w /dev/tty ]; then
        printf ' Delete downloaded factory image %s? [y/N]: ' "$name" >/dev/tty
        IFS= read -r ans </dev/tty || ans=""
      elif [ -t 0 ]; then
        printf ' Delete downloaded factory image %s? [y/N]: ' "$name" >&2
        IFS= read -r ans || ans=""
      fi
      case "$ans" in
        [yY]|[yY][eE][sS]) do_delete=1 ;;
      esac
      ;;
  esac

  if [ "$do_delete" -eq 1 ]; then
    rm -rf "${work:?}"
    ok "deleted the download and everything unpacked"
  else
    ok "kept the download: ${zip#$TREE/}"
  fi
}

WORK="" FAM_TOUCHED=() DIRTY_FAM_REPOS=() VEND_TOUCHED="" DEV_TOUCHED="" KERN_TOUCHED=""
# Family repos with your own uncommitted changes: a snapshot taken before auto-sync touches them
# (repo -> "<stash commit or ->|<file listing its untracked files>"), so a stop puts back exactly
# your changes and takes out only what auto-sync added.
declare -A DIRTY_SNAP=()
snapshot_dirty() {  # <repo>
  local sha list
  sha="$(git -C "$1" stash create 2>/dev/null || true)"
  list="$(mktemp)"
  git -C "$1" ls-files --others --exclude-standard > "$list" 2>/dev/null || true
  DIRTY_SNAP["$1"]="${sha:--}|$list"
}
restore_dirty() {  # <repo>: back to the snapshot
  local repo="$1" sha list f
  sha="${DIRTY_SNAP[$repo]%%|*}" list="${DIRTY_SNAP[$repo]#*|}"
  git -C "$repo" reset -q --hard 2>/dev/null || return 1
  if [ "$sha" != "-" ]; then
    git -C "$repo" stash apply -q --index "$sha" 2>/dev/null || git -C "$repo" stash apply -q "$sha" 2>/dev/null || return 1
  fi
  git -C "$repo" ls-files --others --exclude-standard 2>/dev/null | while IFS= read -r f; do
    grep -qxF -- "$f" "$list" || rm -f -- "${repo:?}/${f:?}"
  done
}
forget_dirty() {
  local r
  for r in "${!DIRTY_SNAP[@]}"; do rm -f "${DIRTY_SNAP[$r]#*|}"; done
  DIRTY_SNAP=()
}
phone_cleanup() {
  for repo in "$VEND_TOUCHED" "$DEV_TOUCHED" "$KERN_TOUCHED" "${FAM_TOUCHED[@]:-}"; do
    if [ -n "$repo" ]; then
      git -C "$repo" reset -q --hard 2>/dev/null && git -C "$repo" clean -qfd 2>/dev/null \
        && echo "   ${repo#$TREE/} is back to: $(git -C "$repo" log --format=%s -1)" >&2
    fi
  done
  local dr
  for dr in "${!DIRTY_SNAP[@]}"; do
    if restore_dirty "$dr"; then
      echo "   ${dr#$TREE/} is back to your own uncommitted changes" >&2
    else
      echo "   ${dr#$TREE/}: couldn't put it back by itself; your changes are in: git -C $dr stash list (or $(cut -d'|' -f1 <<< "${DIRTY_SNAP[$dr]}"))" >&2
    fi
  done
  forget_dirty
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
  local VEND="$TREE/vendor/google/$d" APV REL DEV_REPO="" KDIR="" KERN_REPO="" PREBUILT_VEND=0
  APV="$(device_dir "$d" || true)"; REL="${APV#$TREE/}"; CUR_APV="$APV"
  if [ -n "$APV" ]; then
    DEV_REPO="$(git -C "$APV" rev-parse --show-toplevel)"
  elif [ "$KERNEL_ONLY" -eq 0 ] && [ "$IMAGES_ONLY" -eq 0 ]; then
    die "$d: no device/google/*/$d/extract-files.py in this tree"
  fi

  if is_prebuilt_vendor "$d" "$DEV_REPO"; then
    PREBUILT_VEND=1
  fi

  if [ -n "$KDIR_OVERRIDE" ]; then
    KDIR="$(resolve_kernel_dir "$KDIR_OVERRIDE" || true)"
    [ -n "$KDIR" ] || die "--kernel-dir ${KDIR_OVERRIDE#$TREE/} has no recognizable kernel version directory"
  elif [ "$DO_KERNEL" -eq 1 ] && [ -n "$APV" ] && [ "$PREBUILT_VEND" -eq 0 ]; then
    KDIR="$(kernel_dir "$d" "$APV" || true)"
  elif [ "$KERNEL_ONLY" -eq 1 ] && [ -n "$APV" ]; then
    KDIR="$(kernel_dir "$d" "$APV" || true)"
  fi
  if [ -n "$KDIR" ]; then
    KERN_REPO="$(git -C "$KDIR" rev-parse --show-toplevel 2>/dev/null || true)"
  fi
  if [ "$KERNEL_ONLY" -eq 1 ] && { [ -z "$KDIR" ] || [ -z "$KERN_REPO" ]; }; then
    die "$d: can't find its kernel directory; pass --kernel-dir device/google/<x>-kernels/<ver>"
  fi

  echo; say "━━ $d ━━"
  if [ "$PREBUILT_VEND" -eq 1 ] && [ "$KERNEL_ONLY" -eq 0 ]; then
    ok "mode: prebuilt stock vendor (vendor/google/$d-images)"
  fi

  # -- what vars or CLI flags say this phone is based on
  local BID="" URL="" SHA=""
  if [ -f "$VARS/$d" ]; then
    BID="$(var "$d" build_id)"; URL="$(var "$d" image_url)"; SHA="$(var "$d" image_sha256)"
  elif [ -z "$OVERRIDE_URL" ]; then
    die "no vendor/alch3my/vars/$d (pass --url to override)"
  fi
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

  # -- check whether vendor/google/<d> extracts firmware via extract-files.py
  local PFW="${APV:+$APV/proprietary-firmware.txt}"
  local VENDOR_HANDLES_FW=0
  if [ -n "$PFW" ] && [ -f "$PFW" ] && grep -q "add_firmware_proprietary_file=True" "$APV/extract-files.py" 2>/dev/null; then
    VENDOR_HANDLES_FW=1
  fi

  # -- check clean state on device, vendor, and kernel repos
  if [ "$KERNEL_ONLY" -eq 0 ] && [ "$IMAGES_ONLY" -eq 0 ]; then
    if [ "$PREBUILT_VEND" -eq 0 ] && [ "$VENDOR_HANDLES_FW" -eq 0 ]; then
      die "$REL/extract-files.py doesn't extract the firmware (no proprietary-firmware.txt / add_firmware_proprietary_file)"
    fi
    git -C "$DEV_REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "${DEV_REPO#$TREE/} is not a git repo"
    [ -z "$(git -C "$DEV_REPO" status --porcelain)" ] \
      || die "${DEV_REPO#$TREE/} has uncommitted changes or new files; commit or stash them first"
    git -C "$VEND" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "vendor/google/$d is missing (sync it first)"
    [ -z "$(git -C "$VEND" status --porcelain)" ] \
      || die "vendor/google/$d has uncommitted changes or new files; commit or stash them first"
  fi
  if [ -n "$KERN_REPO" ] && [ "$IMAGES_ONLY" -eq 0 ]; then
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

  if [ "$KERNEL_ONLY" -eq 1 ]; then
    KERN_TOUCHED="$KERN_REPO"
    update_kernel_repo "$d" "$ZIP" "$KDIR" "$WORK"
    commit_kernel_repo "$d" "$KERN_REPO" "$BID"
    KERN_TOUCHED=""
    echo "ok $d $BID -" >> "$RESULTS"
    cleanup_download "$WORK" "$name"
    WORK=""
    return 0
  fi

  if [ "$IMAGES_ONLY" -eq 1 ]; then
    update_prebuilt_images_dir "$d" "$ZIP" "$BID" "$WORK" "$VENDOR_HANDLES_FW"
    if [ "$UPDATE_VARS" -eq 1 ] && [ -n "$OVERRIDE_URL" ]; then
      update_vars_file "$d" "$BID" "$URL" "$SHA" ""
    fi
    echo "ok $d $BID -" >> "$RESULTS"
    cleanup_download "$WORK" "$name"
    WORK=""
    return 0
  fi

  # -- track clean vs. pre-dirty family repos upfront so rollback covers clean repos safely
  local r
  FAM_TOUCHED=()
  DIRTY_FAM_REPOS=()
  while IFS= read -r r; do
    if [ "$r" != "$DEV_REPO" ]; then
      if [ -z "$(git -C "$r" status --porcelain)" ]; then
        FAM_TOUCHED+=("$r")
      else
        DIRTY_FAM_REPOS+=("$r")
        snapshot_dirty "$r"
      fi
    fi
  done < <(family_repos "$DEV_REPO")

  # -- unpack stock vendor, product, system_ext, and boot once for auto-sync, meta, and --review
  local HAVE_STOCK=0
  META_NUM=""
  if [ "$DO_META" -eq 1 ] || [ "$REVIEW" -eq 1 ] || [ "$SYNC_BLOBS" -eq 1 ] || [ "$SYNC_PROPS" -eq 1 ] || [ "$SYNC_VINTF" -eq 1 ] || [ "$SYNC_SEPOLICY" -eq 1 ] || [ "$SYNC_RRO" -eq 1 ]; then
    say "unpacking stock partitions (vendor, product, system_ext) & reading metadata ..."
    if unpack_stock_partitions "$ZIP" "$WORK"; then
      HAVE_STOCK=1
      [ "$META_BID" = "$BID" ] || warn "the image's vendor says $META_BID, not $BID"
      ok "fingerprint: $META_FP"
      ok "security patch: boot $META_BSPL, vendor $META_VSPL"
    else
      warn "couldn't unpack stock partitions; skipping stock-driven metadata & auto-sync"
    fi
  fi

  # -- device + vendor blobs & firmware
  local fw_label=""
  [ "$VENDOR_HANDLES_FW" -eq 1 ] && fw_label=" + radio"
  say "regenerating $REL and vendor/google/$d (blobs${fw_label}) ..."
  mkdir -p "$WORK/tmp" "$EROFS_BIN"; ln -sfn "$EROFS" "$EROFS_BIN/fsck.erofs"
  VEND_TOUCHED="$VEND"
  DEV_TOUCHED="$DEV_REPO"
  if [ "$VENDOR_HANDLES_FW" -eq 1 ]; then
    firmware_list "$d" "$APV" "$ZIP"
  fi

  # -- auto-sync proprietary-files*.txt before extract-files.py runs
  if [ "$HAVE_STOCK" -eq 1 ] && [ "$SYNC_BLOBS" -eq 1 ]; then
    sync_device_blobs "$d" "$BID" "$APV" "$DEV_REPO" "$WORK" "$PREBUILT_VEND"
  fi

  local rc=0
  ( cd "$APV" && PATH="$EROFS_BIN:$PATH" TMPDIR="$WORK/tmp" PYTHONUNBUFFERED=1 ./extract-files.py "$ZIP" ) 2>&1 \
    | tee "$WORK/extract.log" || rc=$?
  if [ "$rc" -ne 0 ] || grep -q "failed to process" "$WORK/extract.log"; then
    short_elfs "$VEND"
    die "extract-files.py failed (see above)"
  fi

  if [ "$VENDOR_HANDLES_FW" -eq 1 ]; then
    local parts missing="" p parts_line
    parts="$(grep -v '^#' "$PFW" | sed -n 's/^\([^;]*\)\.img;.*/\1/p')"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      [ -f "$VEND/radio/$p.img" ] || missing="$missing $p"
    done <<< "$parts"
    [ -z "$missing" ] || die "firmware missing from vendor/google/$d/radio:$missing"
    grep -q "AB_OTA_PARTITIONS" "$VEND/BoardConfigVendor.mk" 2>/dev/null \
      || die "vendor/google/$d/BoardConfigVendor.mk doesn't add the firmware to the OTA"
    parts_line="$(printf '%s\n' "$parts" | paste -sd ' ' -)"
    ok "radio: $parts_line"
  fi

  # -- prebuilt stock vendor mode: strip /vendor installs, wire BoardConfig/device.mk & refresh <d>-images
  if [ "$PREBUILT_VEND" -eq 1 ]; then
    strip_vendor_installs "$d" "$VEND"
    update_prebuilt_images_dir "$d" "$ZIP" "$BID" "$WORK" "$VENDOR_HANDLES_FW"
    if [ "$SYNC_BOARD" -eq 1 ]; then
      sync_prebuilt_board_config "$d" "$DEV_REPO" "$APV" "${FAM_TOUCHED[@]:-}" "${DIRTY_FAM_REPOS[@]:-}"
    fi
  fi

  # -- full device/google/ auto-sync (metadata, props, VINTF, sepolicy, RRO overlays, and optional --review)
  if [ "$HAVE_STOCK" -eq 1 ]; then
    if [ "$DO_META" -eq 1 ]; then
      apply_meta "$d" "$DEV_REPO" "$APV" >/dev/null
    fi
    if [ "$SYNC_PROPS" -eq 1 ]; then
      sync_device_props "$d" "$BID" "$DEV_REPO" "$APV" "$WORK" "$PREBUILT_VEND" "${FAM_TOUCHED[@]:-}" "${DIRTY_FAM_REPOS[@]:-}"
    fi
    if [ "$SYNC_VINTF" -eq 1 ]; then
      sync_device_vintf "$d" "$BID" "$DEV_REPO" "$VEND" "$WORK" "$PREBUILT_VEND" "${FAM_TOUCHED[@]:-}" "${DIRTY_FAM_REPOS[@]:-}"
    fi
    if [ "$SYNC_SEPOLICY" -eq 1 ]; then
      sync_device_sepolicy "$d" "$BID" "$DEV_REPO" "$WORK" "$PREBUILT_VEND" "${FAM_TOUCHED[@]:-}" "${DIRTY_FAM_REPOS[@]:-}"
    fi
    if [ "$SYNC_RRO" -eq 1 ]; then
      sync_device_rro "$d" "$BID" "$DEV_REPO" "$WORK" "$PREBUILT_VEND" "${FAM_TOUCHED[@]:-}" "${DIRTY_FAM_REPOS[@]:-}"
    fi
    if [ "$REVIEW" -eq 1 ]; then
      local counts rdir="$TREE/.pixel-update-review/$d-$BID"
      counts="$(write_review "$d" "$BID" "$APV" "$DEV_REPO" "$VEND" "$WORK/vendor_root")"
      write_review_readme "$rdir" "$d"
      set -- $counts
      ok "review in ${rdir#$TREE/}/: VINTF $1 new / $2 gone / $3 changed, props $4 differ, blobs $5 gone / $6 unlisted"
    fi
    rm -rf "$WORK/vendor_root" "$WORK/product_root" "$WORK/system_ext_root" "$WORK/meta"
  fi

  # -- kernel prebuilts (device/google/<tree|d>-kernels/<ver>)
  if [ -n "$KDIR" ] && [ -n "$KERN_REPO" ]; then
    KERN_TOUCHED="$KERN_REPO"
    update_kernel_repo "$d" "$ZIP" "$KDIR" "$WORK"
  elif [ "$PREBUILT_VEND" -eq 1 ]; then
    ok "$d: prebuilt-vendor mode ships boot/dtbo/dlkm/vendor_kernel_boot via vendor/google/$d-images (skipping *-kernels)"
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
    commit_kernel_repo "$d" "$KERN_REPO" "$BID"
    KERN_TOUCHED=""
  fi

  # -- commit any clean family repos modified by metadata or device auto-sync (laguna, malibu ...)
  local fr
  for fr in "${FAM_TOUCHED[@]:-}"; do
    [ -n "$fr" ] && [ "$fr" != "$DEV_REPO" ] || continue
    git -C "$fr" add -A
    if git -C "$fr" diff --cached --quiet; then
      continue
    elif [ "$DO_COMMIT" -eq 1 ]; then
      git -C "$fr" commit -q -m "$d: Update family tree for $BID"
      ok "${fr#$TREE/}: committed $(git -C "$fr" rev-parse --short HEAD) \"$d: Update family tree for $BID\""
      echo "push ${fr#$TREE/}" >> "$RESULTS"
    else
      warn "${fr#$TREE/}: staged, not committed (--no-commit)"
    fi
  done
  FAM_TOUCHED=()

  # -- notify about any pre-dirty family repos that received edits (left uncommitted for safety)
  for fr in "${DIRTY_FAM_REPOS[@]:-}"; do
    [ -n "$fr" ] && [ "$fr" != "$DEV_REPO" ] || continue
    if ! git -C "$fr" diff --quiet || ! git -C "$fr" diff --cached --quiet; then
      warn "${fr#$TREE/} had pre-existing changes; left auto-sync edits uncommitted for manual review"
    fi
  done
  DIRTY_FAM_REPOS=()
  forget_dirty

  # -- commit vendor repo (vendor/google/<d>-images is local-only and never pushed)
  if [ "$VENDOR_HANDLES_FW" -eq 1 ]; then
    lfs_firmware "$VEND"
  fi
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
    update_vars_file "$d" "$BID" "$URL" "$SHA" "$META_NUM"
  fi

  echo "ok $d $BID $push" >> "$RESULTS"

  # -- clean up this phone (prompts [y/N] by default; --keep / --delete skips prompt)
  cleanup_download "$WORK" "$name"
  WORK=""
}

if [ "$REVERT_AUTO" -eq 1 ]; then
  for d in "${PHONES[@]}"; do
    revert_auto_edits "$d"
  done
  exit 0
fi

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
    ok)   DONE+=("$d:$bid"); [ "$push" = "-" ] || PUSH+=("$push");;
    push) case " ${PUSH[*]:-} " in *" $d "*) ;; *) PUSH+=("$d");; esac;;
  esac
done < "$RESULTS"

[ ${#DONE[@]} -gt 0 ] && say "DONE: ${DONE[*]}"
if [ ${#PUSH[@]} -gt 0 ]; then
  echo "   Review, then push:"
  for r in "${PUSH[@]}"; do
    rem="origin"
    if git -C "$TREE/$r" remote 2>/dev/null | grep -qx "origin1"; then rem="origin1"; fi
    echo "     git -C $TREE/$r push $rem HEAD:$BRANCH"
  done
fi
if [ ${#FAILED[@]} -gt 0 ]; then
  printf '\033[1;31m STOPPED for:\033[0m %s (see above; their device, kernel & vendor repos are as they were)\n' "${FAILED[*]}" >&2
  exit 1
fi
