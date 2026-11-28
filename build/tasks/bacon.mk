# Copyright (C) 2017 Unlegacy-Android
# Copyright (C) 2017,2020 The LineageOS Project
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# -----------------------------------------------------------------
# Alch3myOS OTA update package

ALCH3MY_TARGET_PACKAGE := $(PRODUCT_OUT)/$(ALCH3MY_FULL_VERSION).zip

SHA256 := prebuilts/build-tools/path/$(HOST_PREBUILT_TAG)/sha256sum

$(ALCH3MY_TARGET_PACKAGE): $(INTERNAL_OTA_PACKAGE_TARGET)
	$(hide) ln -f $(INTERNAL_OTA_PACKAGE_TARGET) $(ALCH3MY_TARGET_PACKAGE)
	$(hide) $(SHA256) $(ALCH3MY_TARGET_PACKAGE) | sed "s|$(PRODUCT_OUT)/||" > $(ALCH3MY_TARGET_PACKAGE).sha256sum
	$(hide) ALCH3MY_VERSION=$(ALCH3MY_VERSION) ALCH3MY_BUILD_TYPE=$(ALCH3MY_BUILD_TYPE) ./vendor/alch3my/build/tools/createjson.sh $(TARGET_DEVICE) $(PRODUCT_OUT) $(ALCH3MY_FULL_VERSION).zip $(TARGET_DEVICE_DIR) $(if $(filter GMS,$(ALCH3MY_BUILD_VARIANT)),gapps,vanilla)
	$(hide) rm -rf $(call intermediates-dir-for,PACKAGING,target_files)
	$(hide) python3 ./vendor/alch3my/build/tools/alch3my_banner.py --zip "$(ALCH3MY_TARGET_PACKAGE)" \
		--device "$(TARGET_DEVICE)" --model "$(PRODUCT_MODEL)" --version "$(ALCH3MY_VERSION)" \
		--buildtype "$(ALCH3MY_BUILD_TYPE)" --gms "$(ALCH3MY_BUILD_VARIANT)" --android "$(PLATFORM_VERSION)" \
		--build-id "$(BUILD_ID)" --spl "$(PLATFORM_SECURITY_PATCH)" --variant "$(TARGET_BUILD_VARIANT)"

.PHONY: bacon
bacon: $(ALCH3MY_TARGET_PACKAGE) $(DEFAULT_GOAL) 
