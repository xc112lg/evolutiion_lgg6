# Vanilla chagalllte build

Run from a dedicated Android source directory. `cc.sh crdroid` syncs crDroid 17.0, regenerates Samsung vendor makefiles, applies the bundled compatibility patches, loads RBE through `common_env_exports()`, and builds without GApps.

Provide `BUILDBUDDY_API_KEY` in the environment, or copy `rbe-credentials.env.example` to `.rbe-credentials.env` in the Android source root and set its permissions to 600. The actual credential file is ignored by Git.

A successful build that produces a new OTA ZIP publishes it to `xc112lg/chagalllte_releases`. The script uses `GH_TOKEN` or `GITHUB_TOKEN` from the environment or `.env`, then falls back to the GitHub CLI login. Set `CHAGALLLTE_AUTO_UPLOAD=0` for local builds.

```sh
bash cc.sh crdroid
# Reuse already synced source:
CHAGALLLTE_SKIP_SYNC=1 bash cc.sh crdroid
```

The patch installer accepts already-applied patches and stops on conflicts. RBE uses the patched BuildBuddy reclient, 900 remote jobs, and remote execution with local fallback, matching the Blossom environment. Build logs redact exported values. Remote execution can upload build inputs to the configured BuildBuddy service.

The dispatcher installs the maintainer-pinned ARM GCC 4.9 toolchain (`111258a10e017f067b27e6cfcea7619d753f3309`) when missing, without changing the manifest or replacing an existing checkout.
