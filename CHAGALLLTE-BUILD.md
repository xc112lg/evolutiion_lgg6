# Vanilla chagalllte build

Run from a dedicated Android source directory. `cc.sh crdroid` syncs crDroid 17.0, regenerates Samsung vendor makefiles, applies the bundled compatibility patches, loads RBE through `common_env_exports()`, and builds without GApps.

crDroid defaults to a permissive SELinux `userdebug` build for boot diagnosis. The dispatcher sets `PRODUCT_NOT_DEBUGGABLE_IN_USERDEBUG := false` explicitly and adds `androidboot.selinux=permissive` to a device-specific kernel configuration fragment. This device's bootloader ignores the boot-image cmdline; its kernel prepends the built-in cmdline before the bootloader arguments. The fragment preserves the existing console/vmalloc settings and permits runtime SELinux enforcement changes. Other ROM targets retain their existing defaults.

To return to enforcing mode, use `CHAGALLLTE_SELINUX_PERMISSIVE=0 bash cc.sh crdroid`. To also select a release build, add `CHAGALLLTE_BUILD_VARIANT=user`. Selecting permissive mode with `user` or a custom lunch target is rejected.

Provide `BUILDBUDDY_API_KEY` in the environment, or copy `rbe-credentials.env.example` to `.rbe-credentials.env` in the Android source root and set its permissions to 600. The actual credential file is ignored by Git.

A successful build that produces a new OTA ZIP publishes it to `xc112lg/chagalllte_releases`. The script uses `GH_TOKEN` or `GITHUB_TOKEN` from the environment or `.env`, then falls back to the GitHub CLI login. Set `CHAGALLLTE_AUTO_UPLOAD=0` for local builds.

```sh
bash cc.sh crdroid
# Reuse already synced source:
CHAGALLLTE_SKIP_SYNC=1 bash cc.sh crdroid
# Include rotating on-device boot logs for the diagnostic build:
CHAGALLLTE_BOOT_LOG=1 bash cc.sh crdroid
```

After flashing the rebuilt ROM, verify `adb shell getenforce` reports `Permissive` and `adb shell getprop ro.debuggable` reports `1`. Properties such as `ro.boot.selinux` can still reflect duplicate bootloader arguments; `getenforce` and `/sys/fs/selinux/enforce` report the actual enforcement state. Changing the build configuration does not change an already flashed device.

The patch installer accepts already-applied patches and stops on conflicts. RBE uses the patched BuildBuddy reclient, 900 remote jobs, and remote execution with local fallback, matching the Blossom environment. Build logs redact exported values. Remote execution can upload build inputs to the configured BuildBuddy service.

The dispatcher installs the maintainer-pinned ARM GCC 4.9 toolchain (`111258a10e017f067b27e6cfcea7619d753f3309`) when missing, without changing the manifest or replacing an existing checkout.

For the December 29 log fixes, patch list, regression results, and remaining build/device validation, see [patch status](CHAGALLLTE-PATCH-STATUS.md).
