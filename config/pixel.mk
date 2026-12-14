# Pixel APN list
$(call inherit-product-if-exists, vendor/google/CarrierSettings/telephony.mk)

# Google Face Unlock (inherited in alch3my.mk)
TARGET_FACE_UNLOCK_SUPPORTED ?= true
TARGET_SUPPORTS_GFU ?= true

# GoogleCamera
$(call inherit-product-if-exists, vendor/google/camera/config.mk)

# Pixel-specific overlay (takes precedence over overlay/common; skips non-Pixel
# Now Playing DeviceConfig overrides so native Pixel AoC DSP uses Google's flags)
PRODUCT_PACKAGE_OVERLAYS += \
    vendor/alch3my/overlay/pixel
