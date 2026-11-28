#!/bin/bash
#
# Copyright (C) 2019-2025 crDroid Android Project
# Copyright (C) 2026 Alch3myOS
#
# Licensed under the Apache License, Version 2.0 (the "License");
#
# Run by `m bacon` once the ROM zip is built. Writes, next to the zip in $OUT:
#   <device>.json             the Updater entry for this build (= OTA builds/<variant>/<device>.json)
#   <device>-changelog.txt    the device's changelog with this build on top (= OTA changelogs/<device>.txt)
#   <device>-notes.txt        just this build's notes
#   <device>-git-changelog.txt  every commit since the last published build, by repo
#   <device>-ota.log          what publish.py did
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

rm -f "$PRODUCT_OUT/$DEVICE-ota.log" "$PRODUCT_OUT/$DEVICE.json" "$PRODUCT_OUT/$DEVICE-changelog.txt" \
      "$PRODUCT_OUT/$DEVICE-notes.txt" "$PRODUCT_OUT/$DEVICE-git-changelog.txt"

if [ -f "$PUBLISH" ] && command -v python3 >/dev/null 2>&1; then
    args=("$ZIP" --device "$DEVICE" --variant "$VARIANT" --out "$PRODUCT_OUT" --git-changelog .)
    [ -n "$DEVICE_DIR" ] && args+=(--target-dir "$DEVICE_DIR")
    [ -n "$ALCH3MY_CHANGELOG" ] && [ -f "$ALCH3MY_CHANGELOG" ] && args+=(--changelog "$ALCH3MY_CHANGELOG")
    LOG="$PRODUCT_OUT/$DEVICE-ota.log"
    if python3 "$PUBLISH" "${args[@]}" >"$LOG" 2>&1; then
        echo "OTA files written: $DEVICE.json, $DEVICE-changelog.txt ($LOG has the details)"
        exit 0
    fi
    tail -n 5 "$LOG"
    echo "WARNING: $PUBLISH failed (see $LOG); writing a basic JSON instead"
fi

# No vendor/OTA (or no python3): the same fields, without the changelog.
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
TIMESTAMP=$(grep -m1 "^ro.build.date.utc=" "$PRODUCT_OUT/system/build.prop" 2>/dev/null | cut -d'=' -f2)
[ -z "$TIMESTAMP" ] && TIMESTAMP=$(date +%s)
MD5=$(md5sum "$ZIP" | cut -d' ' -f1)
SHA256=$(sha256sum "$ZIP" | cut -d' ' -f1)
SIZE=$(stat -c "%s" "$ZIP")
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
      "gapps": "",
      "firmware": "",
      "modem": "",
      "bootloader": "",
      "recovery": "",
      "paypal": ""
    }
  ]
}
JSON
echo "JSON file generation completed"
exit 0
