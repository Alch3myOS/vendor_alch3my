#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#

# Prebuilt partition images that a device's BoardConfig lists in
# ALCH3MY_PREBUILT_RADIO_IMAGES (full paths from the top of the tree) become radio
# images: copied to $(PRODUCT_OUT), packed into RADIO/ in target-files, and written
# by the A/B OTA for each partition the BoardConfig also puts in AB_OTA_PARTITIONS.
# They are copied byte-for-byte, never rebuilt. This lives here and not in the device
# tree because soong refuses Android.mk files under device/google/.

$(foreach img,$(ALCH3MY_PREBUILT_RADIO_IMAGES),\
    $(if $(wildcard $(img)),,$(error ALCH3MY_PREBUILT_RADIO_IMAGES: $(img) not found))\
    $(eval LOCAL_PATH := $(patsubst %/,%,$(dir $(img))))\
    $(call add-radio-file,$(notdir $(img))))
