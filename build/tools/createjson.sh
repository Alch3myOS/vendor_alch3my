#!/bin/bash
#
# Copyright (C) 2019-2025 crDroid Android Project
# Copyright (C) 2026 Alch3myOS
#
# Licensed under the Apache License, Version 2.0 (the "License");
#
# Run by `m bacon` once the ROM zip is built. Writes, next to the zip in $OUT:
#   <device>.json               the Updater entry for this build (= OTA builds/<variant>/<device>.json)
#   <device>-changelog.txt      the device's changelog with this build on top (= OTA changelogs/<device>.txt)
#   <device>-notes.txt          just this build's notes
#   <device>-git-changelog.txt  every commit since the last published build, by repo
#   <device>-instructions.md    local preview of website flashing instructions (never uploaded to SF)
#   <device>-ota.log            what publish.py did
# Nothing is uploaded or pushed. vendor/OTA/tools/publish.py does that when you release.
#
# $1 = TARGET_DEVICE  $2 = PRODUCT_OUT  $3 = FILE_NAME  $4 = TARGET_DEVICE_DIR (optional)
# $5 = gapps | vanilla (optional, default gapps)
# Env: ALCH3MY_VERSION, ALCH3MY_BUILD_TYPE, and optionally ALCH3MY_CHANGELOG=<file> to use your
# own notes instead of the commit list.

DEVICE="$1"
PRODUCT_OUT="$2"
FILENAME="$3"
DEVICE_DIR="$4"
VARIANT="${5:-gapps}"
ZIP="$PRODUCT_OUT/$FILENAME"
PUBLISH="./vendor/OTA/tools/publish.py"
OTA_BASE_CHANGELOG="./vendor/OTA/changelogs/$DEVICE.txt"

if [ ! -f "$ZIP" ]; then
    echo "ERROR: ROM zip not found at $ZIP" >&2
    exit 1
fi

# Preserve prior local changelog history if vendor/OTA/changelogs/<device>.txt does not exist yet
CHANGELOG_BACKUP=""
if [ ! -f "$OTA_BASE_CHANGELOG" ] && [ -f "$PRODUCT_OUT/$DEVICE-changelog.txt" ]; then
    CHANGELOG_BACKUP=$(mktemp "/tmp/alch3my_${DEVICE}_changelog.XXXXXX")
    cp -f "$PRODUCT_OUT/$DEVICE-changelog.txt" "$CHANGELOG_BACKUP"
fi

rm -f "$PRODUCT_OUT/$DEVICE-ota.log" "$PRODUCT_OUT/$DEVICE.json" "$PRODUCT_OUT/$DEVICE-changelog.txt" \
      "$PRODUCT_OUT/$DEVICE-notes.txt" "$PRODUCT_OUT/$DEVICE-git-changelog.txt" \
      "$PRODUCT_OUT/$DEVICE-instructions.md"

if [ -f "$OTA_BASE_CHANGELOG" ]; then
    cp -f "$OTA_BASE_CHANGELOG" "$PRODUCT_OUT/$DEVICE-changelog.txt"
elif [ -n "$CHANGELOG_BACKUP" ] && [ -f "$CHANGELOG_BACKUP" ]; then
    cp -f "$CHANGELOG_BACKUP" "$PRODUCT_OUT/$DEVICE-changelog.txt"
fi
[ -n "$CHANGELOG_BACKUP" ] && rm -f "$CHANGELOG_BACKUP"

# Resolve version & build type from environment or build.prop fallback
BUILD_PROP="$PRODUCT_OUT/system/build.prop"
[ -z "$ALCH3MY_VERSION" ] && [ -f "$BUILD_PROP" ] && \
    ALCH3MY_VERSION=$(grep -m1 "^ro.alch3my.version=" "$BUILD_PROP" 2>/dev/null | cut -d'=' -f2)
[ -z "$ALCH3MY_BUILD_TYPE" ] && [ -f "$BUILD_PROP" ] && \
    ALCH3MY_BUILD_TYPE=$(grep -m1 "^ro.alch3my.buildtype=" "$BUILD_PROP" 2>/dev/null | cut -d'=' -f2)
[ -z "$ALCH3MY_BUILD_TYPE" ] && ALCH3MY_BUILD_TYPE="OFFICIAL"

# Detect this build's image archive (*-img*.zip) in PRODUCT_OUT. Only one made after the ROM zip
# counts: upload leaves <device>-imgs.zip from the last release here, and that one belongs to
# another build.
IMGS_ZIP=""
for cand in "$PRODUCT_OUT"/*-img*.zip; do
    if [ -f "$cand" ] && [ "$cand" -nt "$ZIP" ]; then
        IMGS_ZIP="$cand"
        break
    fi
done

# Generate a local preview of the website flashing instructions (<device>-instructions.md)
# Flashing instructions are never uploaded to SourceForge; they go strictly to the website
# based on what is uploaded in OTA.
{
    echo "# Flashing Instructions — $DEVICE (${ALCH3MY_VERSION:-17})"
    echo ""
    echo "## Clean Flash (First-Time Installation)"
    if [ -n "$IMGS_ZIP" ]; then
        echo "- Image archive detected: \`$(basename "$IMGS_ZIP")\` (flash extracted partition \`.img\` files via \`fastboot\` or update via recovery)."
    else
        IMGS_LIST=""
        for img in boot init_boot vendor_boot dtbo vendor_kernel_boot; do
            [ -f "$PRODUCT_OUT/$img.img" ] && IMGS_LIST="${IMGS_LIST:+$IMGS_LIST, }\`$img.img\`"
        done
        echo "- Flash partition images (${IMGS_LIST:-\`boot.img\`, \`init_boot.img\`, \`vendor_boot.img\`, \`dtbo.img\`}) via \`fastboot\`, then reboot to recovery and sideload \`$FILENAME\`."
        [ -f "$PRODUCT_OUT/vendor_kernel_boot.img" ] && \
            echo "- Flash \`vendor_kernel_boot.img\` with \`boot.img\`: they must match, or Wi-Fi and other drivers won't load."
    fi
    echo "- Format data / factory reset in recovery, then reboot system."
    echo ""
    echo "## Dirty Flash / OTA Update"
    echo "- Sideload \`$FILENAME\` in recovery or install directly via the built-in Alch3myOS Updater."
} > "$PRODUCT_OUT/$DEVICE-instructions.md"

if [ -f "$PUBLISH" ] && command -v python3 >/dev/null 2>&1; then
    PUBLISH_HELP=$(python3 "$PUBLISH" --help 2>&1 || true)
    args=("$ZIP" --device "$DEVICE" --variant "$VARIANT" --out "$PRODUCT_OUT" --git-changelog .)
    [ -n "$DEVICE_DIR" ] && args+=(--target-dir "$DEVICE_DIR")
    [ -n "$ALCH3MY_CHANGELOG" ] && [ -f "$ALCH3MY_CHANGELOG" ] && args+=(--changelog "$ALCH3MY_CHANGELOG")
    if [ -n "$IMGS_ZIP" ] && printf '%s' "$PUBLISH_HELP" | grep -q -- "--imgs"; then
        args+=(--imgs "$IMGS_ZIP")
    fi
    if printf '%s' "$PUBLISH_HELP" | grep -q -- "--no-upload"; then
        args+=(--no-upload)
    fi

    LOG="$PRODUCT_OUT/$DEVICE-ota.log"
    if ALCH3MY_NONINTERACTIVE=1 python3 "$PUBLISH" "${args[@]}" >"$LOG" 2>&1; then
        echo "OTA files written: $DEVICE.json, $DEVICE-changelog.txt, $DEVICE-instructions.md ($LOG has the details)"
        exit 0
    fi
    tail -n 5 "$LOG"
    echo "WARNING: $PUBLISH failed (see $LOG); writing a basic JSON instead"
fi

# Fallback JSON generation (no vendor/OTA or publish.py failed)
TIMESTAMP=$(grep -m1 "^ro.build.date.utc=" "$BUILD_PROP" 2>/dev/null | cut -d'=' -f2)
[ -z "$TIMESTAMP" ] && TIMESTAMP=$(date +%s)
MD5=$(md5sum "$ZIP" | cut -d' ' -f1)
SHA256=$(sha256sum "$ZIP" | cut -d' ' -f1)
SIZE=$(stat -c "%s" "$ZIP")

IMGS_FILENAME=""
IMGS_SHA256=""
IMGS_SIZE=0
if [ -n "$IMGS_ZIP" ] && [ -f "$IMGS_ZIP" ]; then
    IMGS_FILENAME=$(basename "$IMGS_ZIP")
    IMGS_SHA256=$(sha256sum "$IMGS_ZIP" | cut -d' ' -f1)
    IMGS_SIZE=$(stat -c "%s" "$IMGS_ZIP")
fi

if command -v python3 >/dev/null 2>&1; then
    export DEVICE FILENAME ALCH3MY_VERSION ALCH3MY_BUILD_TYPE TIMESTAMP MD5 SHA256 SIZE
    export ALCH3MY_MAINTAINER IMGS_FILENAME IMGS_SHA256 IMGS_SIZE
    python3 - <<'PY' >"$PRODUCT_OUT/$DEVICE.json"
import json
import os

device = os.environ["DEVICE"]
filename = os.environ["FILENAME"]
version = os.environ.get("ALCH3MY_VERSION", "")
buildtype = os.environ.get("ALCH3MY_BUILD_TYPE", "OFFICIAL")
maintainer = os.environ.get("ALCH3MY_MAINTAINER") or "Alch3myOS"

entry = {
    "maintainer": maintainer,
    "device": device,
    "filename": filename,
    "download": f"https://sourceforge.net/projects/alch3myos/files/{device}/{version}/{filename}/download",
    "timestamp": int(os.environ["TIMESTAMP"]),
    "md5": os.environ["MD5"],
    "sha256": os.environ["SHA256"],
    "size": int(os.environ["SIZE"]),
    "version": version,
    "buildtype": buildtype,
    "forum": "",
    "telegram": "https://t.me/Alch3myDiscussion",
    "recovery": "",
    "paypal": "",
}

imgs_fn = os.environ.get("IMGS_FILENAME", "")
if imgs_fn:
    entry["imgs_filename"] = imgs_fn
    entry["imgs_sha256"] = os.environ.get("IMGS_SHA256", "")
    entry["imgs_size"] = int(os.environ.get("IMGS_SIZE", "0"))

print(json.dumps({"response": [entry]}, indent=2))
PY
else
    json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
    cat <<JSON >"$PRODUCT_OUT/$DEVICE.json"
{
  "response": [
    {
      "maintainer": "$(json_escape "${ALCH3MY_MAINTAINER:-Alch3myOS}")",
      "device": "$DEVICE",
      "filename": "$FILENAME",
      "download": "https://sourceforge.net/projects/alch3myos/files/$DEVICE/$ALCH3MY_VERSION/$FILENAME/download",
      "timestamp": $TIMESTAMP,
      "md5": "$MD5",
      "sha256": "$SHA256",
      "size": $SIZE,
      "version": "$ALCH3MY_VERSION",
      "buildtype": "$ALCH3MY_BUILD_TYPE",
      "forum": "",
      "telegram": "https://t.me/Alch3myDiscussion",
      "recovery": "",
      "paypal": ""
    }
  ]
}
JSON
fi

echo "JSON file generation completed"
exit 0
