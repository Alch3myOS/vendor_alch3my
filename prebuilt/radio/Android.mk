#
# Copyright (C) 2026 Alch3myOS
# SPDX-License-Identifier: Apache-2.0
#

$(foreach img,$(ALCH3MY_PREBUILT_RADIO_IMAGES),\
    $(if $(wildcard $(img)),,$(error ALCH3MY_PREBUILT_RADIO_IMAGES: $(img) not found))\
    $(eval LOCAL_PATH := $(patsubst %/,%,$(dir $(img))))\
    $(call add-radio-file,$(notdir $(img))))
