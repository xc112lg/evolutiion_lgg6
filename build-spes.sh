#!/usr/bin/env bash
# Build ArrowOS-HK ROM for Xiaomi spes (Redmi Note 11) + sign ROM + upload to GoFile.
#
# Usage (Ubuntu 22.04/24.04, git/curl/JDK 11 installed, >=150GB free disk):
#   bash /path/to/build-spes.sh            # builds in the current directory
# The script does everything from scratch: repo init (arrow-13.1_ext) + sync,
# clone device tree (branch 13.0), lunch arrow_spes-userdebug, m otapackage,
# upload the zip to GoFile and print the link.
# The device tree vendorsetup.sh clones kernel/vendor/gapps automatically
# when envsetup is sourced.
# If the network drops mid-sync, just run the same command again - it resumes.
#
# SIGNING:
#   - Signing keys live in $SIGN_DIR (default ~/spes-signing), outside the source
#     tree, so repo sync does not wipe them.
#   - If no keys exist yet, the script generates a fresh set (platform/shared/media/
#     networkstack/releasekey/testkey/signing/bluetooth/verity) with
#     development/tools/make_key and copies them into
#     build/make/target/product/security before building, so the OTA zip is
#     signed with these keys from the start.
#   - TO SIGN WITH YOUR OWN KEYS: put your <name>.pk8 + <name>.x509.pem files
#     into $SIGN_DIR before running. Later builds with this script then OTA
#     over this one because the signature matches.
#
# Optional env vars (e.g. UPLOAD=0 bash build.sh):
#   MANIFEST_BRANCH  manifest branch (arrow-13.1_ext)
#   RBE_ENV_URL      shell script that configures RBE for the checkout
#   RBE_CLIENT_DIR   optional path to an existing patched reclient
#   DEVICE_BRANCH    device tree branch     LUNCH            lunch target
#   SIGN_DIR         signing keys folder    UPLOAD=0         skip GoFile upload
#   UPLOAD_KEYS=1    also upload the keys tarball to GoFile (public link - only
#                    when you need to fetch the keys back, delete right after)
#   JOBS             parallel build jobs (default: nproc)

set -eo pipefail

BUILD_DIR="$(pwd -P)"
MANIFEST_URL="https://github.com/ArrowOS-HK/android_manifest.git"
MANIFEST_BRANCH="${MANIFEST_BRANCH:-arrow-13.1_ext}"
RBE_ENV_URL="${RBE_ENV_URL:-https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/rbe_env.sh}"
DEVICE_REPO="https://github.com/kuroyam1/device_xiaomi_spes.git"
DEVICE_BRANCH="${DEVICE_BRANCH:-13.0}"
LUNCH="${LUNCH:-arrow_spes-userdebug}"
SIGN_DIR="${SIGN_DIR:-$HOME/spes-signing}"
SIGN_SUBJECT="${SIGN_SUBJECT:-/C=VN/O=spes/OU=spes/CN=kuroyam1}"
UPLOAD="${UPLOAD:-1}"
UPLOAD_KEYS="${UPLOAD_KEYS:-0}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 8)}"

die() { echo "ERROR: $*" >&2; exit 1; }

# --- Check required tools ---------------------------------------------------------
for t in git curl; do
    command -v "$t" >/dev/null 2>&1 || die "missing command '$t' - install it before running this script"
done
command -v java >/dev/null 2>&1 \
    && echo "JDK: $(java -version 2>&1 | head -n1) (ArrowOS 13 needs JDK 11)" \
    || echo "WARNING: java not found - OpenJDK 11 is required to build Android 13" >&2
if ! command -v repo >/dev/null 2>&1; then
    echo "No 'repo' command found - downloading repo launcher to ~/bin/repo"
    mkdir -p "$HOME/bin"
    curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo" \
        || die "failed to download repo launcher (network error?)"
    chmod +x "$HOME/bin/repo"
    export PATH="$HOME/bin:$PATH"
fi

# --- Sync sources from scratch ----------------------------------------------------
printf 'Build directory: %s\n' "$BUILD_DIR"
# A previous run may have copied signing keys into the source tree - restore
# that folder first so 'repo sync' does not fail on a dirty project.
if [ -d build/make/.git ]; then
    git -C build/make checkout -- target/product/security/ 2>/dev/null || true
fi
if [ ! -f .repo/manifest.xml ]; then
    echo "repo init: $MANIFEST_URL (branch $MANIFEST_BRANCH)"
    repo init -u "$MANIFEST_URL" -b "$MANIFEST_BRANCH" --depth=1 --git-lfs || die "repo init failed"
fi
echo "Syncing sources with the shared resync script..."
curl -fsSL https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/resync.sh | bash \
    || die "source sync failed - run this script again to resume"

# --- Device tree for spes ---------------------------------------------------------
if [ ! -d device/xiaomi/spes ]; then
    git clone --depth=1 -b "$DEVICE_BRANCH" "$DEVICE_REPO" device/xiaomi/spes \
        || die "failed to clone device tree"
else
    git -C device/xiaomi/spes fetch origin "$DEVICE_BRANCH" \
        && git -C device/xiaomi/spes checkout "$DEVICE_BRANCH" \
        && git -C device/xiaomi/spes pull --ff-only \
        || echo "WARNING: could not update device tree, using the existing checkout" >&2
fi

# --- Signing keys: generate if missing, copy into the source tree -----------------
[ -x development/tools/make_key ] || die "development/tools/make_key not found - source sync incomplete?"
mkdir -p "$SIGN_DIR"
for k in platform shared media networkstack releasekey testkey signing bluetooth verity; do
    if [ ! -f "$SIGN_DIR/$k.pk8" ] || [ ! -f "$SIGN_DIR/$k.x509.pem" ]; then
        echo "Generating signing key: $k"
        # Some ArrowOS make_key versions return 1 after producing a valid pair.
        printf '\n\n' | development/tools/make_key "$SIGN_DIR/$k" "$SIGN_SUBJECT" >/dev/null 2>&1 || true
        key_public=$(openssl pkey -inform DER -in "$SIGN_DIR/$k.pk8" -pubout 2>/dev/null) \
            || die "failed to generate key $k (check openssl)"
        cert_public=$(openssl x509 -in "$SIGN_DIR/$k.x509.pem" -pubkey -noout 2>/dev/null) \
            || die "failed to generate certificate for $k (check openssl)"
        [ -n "$key_public" ] && [ "$key_public" = "$cert_public" ] \
            || die "generated key and certificate do not match for $k"
    fi
done
SEC_DIR="build/make/target/product/security"
for k in platform shared media networkstack releasekey testkey signing bluetooth verity; do
    if [ -f "$SIGN_DIR/$k.pk8" ] && [ -f "$SIGN_DIR/$k.x509.pem" ]; then
        cp "$SIGN_DIR/$k.pk8" "$SIGN_DIR/$k.x509.pem" "$SEC_DIR/"
    fi
done
echo "Signing keys: $SIGN_DIR (copied into $SEC_DIR)"

# --- Build ------------------------------------------------------------------------
# Sourcing envsetup runs the device tree vendorsetup.sh, which clones the
# kernel, vendor/xiaomi/spes, hardware/xiaomi (ArrowOS-Devices, arrow-13.1)
# and vendor/gapps (arrow-13.1) automatically.
source build/envsetup.sh

# Drop AIDL aliases generated by this tree and keep the Spes camera shim.
# Keep the global HIDL base library for Arrow interfaces.
python3 - <<'PYTHON' || die "could not resolve duplicate Spes modules"
from pathlib import Path
import re

compat_modules = {
    "android.frameworks.stats-V1-ndk_platform",
    "android.hardware.authsecret-V1-ndk_platform",
    "android.hardware.automotive.occupant_awareness-V1-ndk_platform",
    "android.hardware.common-V1-ndk_platform",
    "android.hardware.common-V2-ndk_platform",
    "android.hardware.common.fmq-V1-ndk_platform",
    "android.hardware.gnss-V1-ndk_platform",
    "android.hardware.graphics.common-V1-ndk_platform",
    "android.hardware.graphics.common-V2-ndk_platform",
    "android.hardware.health.storage-V1-ndk_platform",
    "android.hardware.identity-V2-ndk_platform",
    "android.hardware.identity-V3-ndk_platform",
    "android.hardware.keymaster-V2-ndk_platform",
    "android.hardware.keymaster-V3-ndk_platform",
    "android.hardware.light-V1-ndk_platform",
    "android.hardware.memtrack-V1-ndk_platform",
    "android.hardware.oemlock-V1-ndk_platform",
    "android.hardware.power-V1-ndk_platform",
    "android.hardware.power-V2-ndk_platform",
    "android.hardware.power.stats-V1-ndk_platform",
    "android.hardware.rebootescrow-V1-ndk_platform",
    "android.hardware.security.keymint-V1-ndk_platform",
    "android.hardware.security.secureclock-V1-ndk_platform",
    "android.hardware.security.sharedsecret-V1-ndk_platform",
    "android.hardware.vibrator-V1-ndk_platform",
    "android.hardware.vibrator-V2-ndk_platform",
    "android.hardware.weaver-V1-ndk_platform",
    "android.system.keystore2-V1-ndk_platform",
    "libpiex_shim",
}

def remove_modules(filename, names):
    path = Path(filename)
    if not path.is_file():
        return
    original = path.read_text()
    pattern = r'^cc_library_shared[ \t]*\{\n[ \t]*name: "([^"]+)",[^{}]*\n\}[ \t]*\n\n?'
    updated = re.sub(pattern, lambda match: "" if match[1] in names else match[0],
                     original, flags=re.M)
    if updated != original:
        path.write_text(updated.rstrip() + "\n")

remove_modules("hardware/arrow/compat/Android.bp", compat_modules)
remove_modules("device/xiaomi/spes/libhidl/Android.bp", {"android.hidl.base@1.0"})
PYTHON

echo "Loading RBE configuration..."
rbe_env=$(mktemp /tmp/spes-rbe.XXXXXX) || die "could not create RBE setup file"
trap 'rm -f -- "$rbe_env"' EXIT
curl -fsSL "$RBE_ENV_URL" -o "$rbe_env" || die "failed to download RBE configuration"
if ! source "$rbe_env" >/dev/null 2>&1; then
    die "RBE environment setup failed"
fi
rm -f -- "$rbe_env"
trap - EXIT
case "${USE_RBE:-}" in
    1|true) ;;
    *) die "RBE configuration did not enable USE_RBE" ;;
esac

if [ -n "${RBE_CLIENT_DIR:-}" ]; then
    export RBE_DIR="$RBE_CLIENT_DIR"
elif [ -x /tmp/rbe-share/reclient-fix/bootstrap ] &&
     [ -x /tmp/rbe-share/reclient-fix/reproxy ] &&
     [ -x /tmp/rbe-share/reclient-fix/rewrapper ]; then
    export RBE_DIR=/tmp/rbe-share/reclient-fix
fi
for binary in bootstrap reproxy rewrapper; do
    [ -x "${RBE_DIR:-}/$binary" ] || die "missing RBE $binary; set RBE_CLIENT_DIR to an existing patched reclient"
done

export RBE_re_proxy="$RBE_DIR/reproxy"

lunch "$LUNCH" || die "lunch $LUNCH failed"
echo "Building: m otapackage -j$JOBS"
m otapackage -j"$JOBS" || die "build failed - see log above"

ZIP="$(ls -t out/target/product/spes/*.zip 2>/dev/null | head -n1)"
[ -n "$ZIP" ] || die "build finished but no zip found in out/target/product/spes"
SHA256="$(sha256sum "$ZIP" | awk '{print $1}')"
if command -v unzip >/dev/null 2>&1; then
    unzip -l "$ZIP" | grep -q 'META-INF/CERT.RSA' \
        && echo "Signing: zip contains META-INF/CERT.RSA" \
        || echo "WARNING: no META-INF/CERT.RSA in zip - not signed?" >&2
fi

# --- Upload to GoFile -------------------------------------------------------------
upload_gofile() {
    local f="$1" server link
    server="$(curl -s https://api.gofile.io/servers | grep -o '"name":"[^"]*"' | head -n1 | cut -d'"' -f4)"
    [ -n "$server" ] || return 1
    link="$(curl -# -F "file=@$f" "https://${server}.gofile.io/uploadFile" \
        | grep -o '"downloadPage":"[^"]*"' | head -n1 | cut -d'"' -f4)"
    [ -n "$link" ] && echo "$link" || return 1
}

LINK=""
if [ "$UPLOAD" = "1" ]; then
    echo "Uploading ROM to GoFile..."
    LINK="$(upload_gofile "$ZIP")" || die "GoFile upload failed - zip is still at: $BUILD_DIR/$ZIP"
fi
KEYS_LINK=""
if [ "$UPLOAD_KEYS" = "1" ]; then
    echo "WARNING: UPLOAD_KEYS=1 uploads the signing keys to a public GoFile link!" >&2
    tar -czf "$BUILD_DIR/spes-signing-keys.tar.gz" -C "$SIGN_DIR" .
    KEYS_LINK="$(upload_gofile "$BUILD_DIR/spes-signing-keys.tar.gz")" \
        || echo "WARNING: GoFile upload of keys failed" >&2
fi

# --- Summary ----------------------------------------------------------------------
echo
echo "================ BUILD DONE ================"
echo "Build directory : $BUILD_DIR"
echo "ROM file        : $ZIP"
echo "SHA256          : $SHA256"
echo "Signing keys    : $SIGN_DIR"
[ -n "$LINK" ] && echo "GoFile ROM link : $LINK"
[ -n "$KEYS_LINK" ] && echo "GoFile keys link (SECRET - download then delete): $KEYS_LINK"
echo "============================================"
