# chagalllte log fixes — December 30, 2026

Seven additional patches are registered in apply_chagalllte_build_fixes() in
cc.sh. The earlier permissive userdebug configuration remains included; see
[build instructions](CHAGALLLTE-BUILD.md). These changes require a rebuilt ROM. The installer now checks for an already
applied patch before trying forward application, preventing duplicate additions
when the dispatcher runs again.

| Patch | Change and scope |
| --- | --- |
| codec2-ion-properties.patch | Apply the device maintainer's ION property handling to platform clients as well as the swcodec APEX; platform previously ignored the configured heap mask. |
| codec2-ion-buffer-lifetime.patch | Release opaque negative ARM32 ION handles; map the existing exported dma-buf, serialize mapping bookkeeping, reject invalid ranges/overflow and failed allocations, and guard a null allocation output. |
| codec2-legacy-ion-cleanup.patch | Codec2 private libion: suppress expected FREE(handle=0) ABI-probe errors, retry detection after unexpected errors, preserve error codes through logging, and close an exported fd after failed mmap. |
| legacy-ion-cleanup.patch | Apply the same corrections to platform libion. |
| audio-hal-fallback.patch | Try older common devices/effects HAL versions if a newer library or factory fails; release a failed factory's library reference. AudioFlinger reports an explicit fatal error if no devices factory can be created. This last guard diagnoses total factory failure; it does not recover audio. |
| exynos-vsync-validation.patch | Check callbacks, terminate at actual read length, and reject empty/non-numeric timestamps before invoking vsync. This does not establish callback lifetime synchronization or repair corrupted pointers. |
| chagalllte-mobicore-label.patch | Label mcDriverDaemon with existing tee_exec policy so its existing init-to-TEE transition can apply. |

The allocator change uses the kernel's existing dma-buf export path: legacy
ION_IOC_MAP and ION_IOC_SHARE both export through the same kernel helper. Host
mapping tests do not establish compatibility with every device buffer heap.

## Log evidence and remaining investigation

Reviewed the four December 29 files from xc112lg/logs: both diagnostic reports
and both ZIP bundles. Git blob hashes, ZIP CRCs, and all 317 internal SHA256
entries matched. Old tombstones copied into later boots were treated as repeats.

Both early streams contain two near-simultaneous raw-decoder allocations in
system_server, failed codec configurations, and ION_FREE EINVAL before the crash
wave. The diagnostic report incorrectly says the failed configuration/ION error
is absent: logcat_stream_1_20261229_141801.txt has failed configurations at lines
13706 and 13716, the ION error at 13710, and system_server SIGSEGV at 13719.
ION_FREE EINVAL can also be the intentional ABI probe; it alone does not prove
buffer corruption or the cause of the crash.

Boot A directly captures a system_server NDK MediaCodec_ fault executing
non-executable memory in libcodec2_vndk.so, and 44 audioserver null dereferences in
AudioFlinger::onFirstRef(). Boot B captures adbd crashes explaining logcat loss;
it does not contain a direct system_server tombstone. The boot-wide native
memory faults, linker faults, and codec failure root cause remain unproven.
These patches address identified source defects and improve failure handling;
they do not establish that the crash wave is fixed.

The attempted permissive boot was still enforcing (199/199 AVCs permissive=0).
The earlier dispatcher commit a5489a7 changes actual build/kernel configuration;
this is still awaiting a ROM rebuild, flash, and getenforce verification.

## Validation

- Patched source: 33/33 host checks passed.
- Unpatched source: 32/32 backtest expectations passed, including 20 reproduced
  defects. The nondeterministic old concurrency case is skipped.
- All 29 dispatcher patches apply in order against local project HEADs and pass
  reverse checks after the full list. Running the actual dispatcher again leaves
  every reconstructed file unchanged. The eight
  files changed by these seven additions match the tested working source.
- cc.sh passes bash syntax checking. Git whitespace checks pass for the
  dispatcher source, tests, and documentation; patch files preserve required
  upstream context whitespace.
- Targeted Android compilation was attempted for libcodec2_vndk, libion,
  libaudiohal and hwcomposer.exynos5. Soong stopped before compiling them:
  vendor/lineage/build/soong/Android.bp:25:8, generated_kernel_includes,
  unknown variable '$(KERNEL_BUILD_OUT_PREFIX)'. Android compilation has not
  passed. No policy compilation, full ROM build, flash, or device boot test has
  been completed for these fixes.

Reproduction instructions and machine-readable results are in
[tests/chagalllte](tests/chagalllte/README.md). Results include exact local project
HEAD revisions; use those revisions for reproducing prepatch expectations.
