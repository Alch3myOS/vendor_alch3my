# Building Alch3myOS with the Espada kernel (Pixel 11)

The **Espada kernel** is by **Kevtrejo37** (CASS scheduler, Simple LMK, 6.12 LTS).
Alch3myOS ships it with the author's permission.

- Source: https://github.com/atrejokm301/espada-kernel
- Releases and support: the Espada kernel thread on XDA Forums
  (https://xdaforums.com/t/kernel-pixel-11-11-pro-11-pro-xl-espada-kernel-cass-scheduler-simple-lmk-6-12-lts.4799975/)

Phones: `grizzly` (Pixel 11 Pro), `kodiak` (Pixel 11 Pro XL), `cubs`.

## How it works

Espada comes as two images that always go together:

- `boot.img`: the kernel;
- `vendor_kernel_boot.img`: the modules the phone loads first.

`tools/espada-kernel.sh install` checks both against your phone's stock firmware, then puts
the pair in `vendor/google/espada-kernel/<phone>/`. While that folder holds both images, the
phone's device tree builds with Espada. Without them, it builds with Google's kernel.

The checks, before anything changes:

- the kernel and all of Espada's modules are one build;
- every stock `vendor_dlkm` and `system_dlkm` module still finds every symbol it needs, at the
  same version, so no driver fails to load after flashing;
- both images fit their partitions.

The `boot.img` it writes is Espada's kernel inside the stock boot header (OS version, security
patch level, command line). The phone's patch level doesn't change, and going back to
Google's kernel later isn't a downgrade.

## What you need

1. **A Pixel 11 build tree** with the stock images extracted by
   `vendor/alch3my/tools/pixel-update.sh`. They live in `vendor/google/<phone>-images/`, with
   `images/boot.img` and `radio/vendor_kernel_boot.img`.
2. **The Espada switch in the device tree.** Add this to `device/google/<phone>/BoardConfig.mk`,
   after the line that includes `vendor/google/<phone>-images/BoardConfigImages.mk`:

   ```make
   # Espada kernel (vendor/alch3my/tools/espada-kernel.sh): a boot + vendor_kernel_boot pair in
   # vendor/google/espada-kernel/<phone>, used together or not at all.
   ESPADA_KERNEL_DIR := vendor/google/espada-kernel/$(TARGET_BOOTLOADER_BOARD_NAME)
   ifneq ($(wildcard $(ESPADA_KERNEL_DIR)/boot.img $(ESPADA_KERNEL_DIR)/vendor_kernel_boot.img),)
   ifneq ($(words $(wildcard $(ESPADA_KERNEL_DIR)/boot.img $(ESPADA_KERNEL_DIR)/vendor_kernel_boot.img)),2)
   $(error $(ESPADA_KERNEL_DIR) holds only half of the Espada pair: reinstall it with vendor/alch3my/tools/espada-kernel.sh, or remove it)
   endif
   ifeq ($(shell grep -qs espada-kernel vendor/google/$(TARGET_BOOTLOADER_BOARD_NAME)-images/Android.mk && echo y),)
   $(error vendor/google/$(TARGET_BOOTLOADER_BOARD_NAME)-images/Android.mk would keep the stock vendor_kernel_boot under Espada's kernel: run vendor/alch3my/tools/espada-kernel.sh install again, or extract the images again)
   endif
   BOARD_PREBUILT_BOOTIMAGE := $(ESPADA_KERNEL_DIR)/boot.img
   endif
   ```

   The Alch3myOS grizzly and kodiak trees already have it.
3. **The Simple LMK fix in `system/memory/lmkd`** ("lmkd: skip LMK_START_MONITORING when using
   in-kernel interface"). Without it, lmkd can crash after boot on Espada. `install` warns
   when it's missing. Syncing to a new AOSP tag can drop it, so check after each sync.
4. **Tools:** `python3` and `lz4` (`sudo apt install lz4`).
5. **A reader for Google's erofs images.** Build it once with `m fsck.erofs`, which gives
   `out/host/linux-x86/bin/fsck.erofs`. A system `fsck.erofs` from an old erofs-utils can
   write damaged module copies, and the script stops rather than trust them.
6. **Optional:** the stock kernel prebuilts in `device/google/<phone>-kernels/`. The script
   reads the stock modules from there first, then falls back to the extracted images.
7. **The Espada zip for your phone** from the XDA thread. Use a build made for your phone's
   current firmware.

## Install

From the top of the source tree:

```
vendor/alch3my/tools/espada-kernel.sh install <Espada zip> [grizzly kodiak]
```

Leave out the phone names to install for every Pixel 11 tree that's there. If a check
fails, the script says why and nothing changes.

Then build and flash as usual (`m bacon`, no clean needed). Espada is inside the ROM zip,
so don't flash Espada's AnyKernel3 zip on top.

## After the first boot

```
adb shell uname -r              # Espada's version
adb shell 'dmesg | grep -iE "disagrees about|Unknown symbol|module verification"'   # no output
adb shell getprop init.svc.lmkd # running
```

If you root by patching boot, patch `out/target/product/<phone>/boot.img` from this build.

If the phone doesn't boot: Pixels have two system slots, and the slot you updated from still
has your previous build. The phone usually switches back by itself after a few failed boots.
If it doesn't, run `fastboot --set-active=other` from the bootloader.

## Later

| Command | What it does |
|---|---|
| `espada-kernel.sh status` | Espada's version per phone, or "stock kernel". Warns when the stock firmware changed since the pair was checked. |
| `espada-kernel.sh install <zip>` | After a monthly firmware update: run again, even with the same zip. It checks the modules against the new firmware, and boot.img takes the new patch level. |
| `espada-kernel.sh remove` | Back to Google's kernel on the next build. |

## Keeping the pair in a git repo

`vendor/google/espada-kernel/` can be its own git repo, for example
`Alch3myOS/vendor_google_espada-kernel`. It isn't in the Alch3myOS manifest, so clone it
into place yourself:

```
git clone https://github.com/Alch3myOS/vendor_google_espada-kernel vendor/google/espada-kernel
```

After `install` or `remove`, commit in that folder. Otherwise a later pull undoes the change.
Each image is tens of MB, so to keep the repo small you can replace the commit (amend and
force-push) on each update instead of adding a new one.

## When it stops

| Message | What to do |
|---|---|
| `run this inside your source tree` | Run it from the tree, or from `vendor/alch3my/tools` inside it. |
| `no Pixel 11 device tree ... under <tree>/device` | Sync the grizzly/kodiak device trees. |
| `no vendor/google/<phone>-images/...` | Extract the stock images with `pixel-update.sh`. |
| `has no Espada switch in its BoardConfig.mk` | Add the block from "What you need" (2). |
| `this zip is for <x>, not <phone>` | Get the Espada zip for your phone. |
| `stock modules couldn't be read` / `couldn't be read whole` | `m fsck.erofs`, then run install again. |
| `modules wouldn't load with this Espada build` | This Espada build doesn't match your firmware: get one made for it, or stay on stock. |
| `holds only half of the Espada pair` (build error) | Run install again, or remove. |
| `would keep the stock vendor_kernel_boot` (build error) | Run install again (it rewires `vendor/google/<phone>-images/Android.mk`). |
