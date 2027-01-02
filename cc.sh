#!/bin/bash
# Samsung Galaxy Tab S 10.5 LTE (SM-T805) multi-ROM build dispatcher.
# Run in a dedicated Android source directory for the selected ROM.
set +x
shopt -s nullglob

redact_build_output() {
    python3 -u /dev/fd/3 3<<'PY'
import base64
import os
from pathlib import Path
import re
import shlex
import sys

secret_name = re.compile(
    r"(?:TOKEN|SECRET|PASSWORD|CREDENTIALS?|API[_-]?KEY|ACCESS[_-]?KEY|PRIVATE[_-]?KEY|AUTHORIZATION)(?:$|_)|^RBE_remote_headers$",
    re.IGNORECASE,
)
secrets = set()
short_values = set()
exported_names = set(os.environ)


def remember(name, value):
    # Cover every exported value, not just names ending in TOKEN or SECRET.
    # Very short/common values are also removed as standalone tokens.
    # This deliberately favors confidentiality over unmodified diagnostics.
    if not value:
        return
    for part in (value, *value.splitlines()):
        if len(part) >= 4:
            secrets.add(part)
        elif part:
            short_values.add(part)
    if secret_name.search(name):
        if name.upper() in ("GH_TOKEN", "GITHUB_TOKEN"):
            secrets.add(base64.b64encode(f"x-access-token:{value}".encode()).decode())
        # RBE headers sometimes expose the API key without its header prefix.
        for key in re.findall(r"(?i)x-buildbuddy-api-key\s*[:=]\s*([^,;\s]+)", value):
            secrets.add(key.strip("'\""))


for name, value in os.environ.items():
    remember(name, value)

env_file = next((path for path in (Path(".env"), Path("../.env")) if path.is_file()), None)
if env_file:
    for line in env_file.read_text().splitlines():
        entry = re.match(r"\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)", line)
        if not entry:
            continue
        try:
            fields = shlex.split(entry[2], comments=True)
        except ValueError:
            continue
        exported_names.add(entry[1])
        remember(entry[1], " ".join(fields))

# Ninja/Soong can print a failed shell command with every export embedded in
# one long line. Drop the entire line, not just the first assignment.
ansi = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
export_command = re.compile(
    r"\bexport\s*(?=\s|$)|\b(?:declare|typeset)\s+-[A-Za-z]*x[A-Za-z]*(?=\s|$)"
)
bare_assignment = re.compile(
    r"^\s*(?:[+]+\s*)?(?:['\"])?[A-Za-z_][A-Za-z0-9_]*\s*="
)
env_command = re.compile(r"\b(?:env|printenv)\b[^\n]*\b[A-Za-z_][A-Za-z0-9_]*\s*=")
secret_assignment = re.compile(
    r"(?i)\b(?:[A-Za-z0-9_]*(?:TOKEN|SECRET|PASSWORD|CREDENTIALS?|API[_-]?KEY|ACCESS[_-]?KEY|PRIVATE[_-]?KEY)|"
    r"RBE_remote_headers|x-buildbuddy-api-key)\s*[:=]"
)
exported_assignment = re.compile(
    r"(?<![\w])(?:" + "|".join(re.escape(name) for name in sorted(exported_names, key=len, reverse=True))
    + r")\s*="
)
token_formats = re.compile(
    r"\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|"
    r"[0-9]{7,12}:[A-Za-z0-9_-]{25,})\b"
)
auth_headers = re.compile(r"(?i)(Authorization:\s*(?:Basic|Bearer)\s+)[A-Za-z0-9+/=_-]+")
secrets = sorted(filter(None, secrets), key=len, reverse=True)
# One regex avoids repeatedly scanning every line for every value.
value_pattern = re.compile("|".join(re.escape(value) for value in secrets)) if secrets else None
short_pattern = (
    re.compile(r"(?<![A-Za-z0-9_])(?:" + "|".join(re.escape(v) for v in sorted(short_values, key=len, reverse=True)) + r")(?![A-Za-z0-9_])")
    if short_values else None
)

# A multiline export can contain a quoted literal or a backslash continuation.
# Keep dropping its continuation lines until the shell quoting is closed.
quote = None
continued = False

def continuation_state(line, quote):
    escaped = False
    for ch in line.rstrip("\r\n"):
        if escaped:
            escaped = False
        elif ch == "\\" and quote != "'":
            escaped = True
        elif quote:
            if ch == quote:
                quote = None
        elif ch in ("'", '"'):
            quote = ch
    return quote, escaped

for line in sys.stdin:
    plain = ansi.sub("", line)
    # Do not emit raw export/declare commands, environment dumps, or a failed
    # build command containing an exported variable assignment.
    if continued or quote or export_command.search(plain) or bare_assignment.search(plain) or env_command.search(plain) or exported_assignment.search(plain) or secret_assignment.search(plain):
        quote, continued = continuation_state(plain, quote)
        continue

    # Also scrub sensitive values when tools print them without a variable name.
    if plain.strip() in short_values:
        continue
    if value_pattern:
        line = value_pattern.sub("[redacted]", line)
    if short_pattern:
        line = short_pattern.sub("[redacted]", line)
    line = token_formats.sub("[redacted]", line)
    line = auth_headers.sub(r"\1[redacted]", line)
    sys.stdout.write(line)

PY
}

on_interrupt() {
    trap '' INT TERM
    printf '\nBuild cancelled.\n'
    exit "$1"
}
trap 'on_interrupt 130' INT
trap 'on_interrupt 143' TERM

TARGET="${1:-lineage}"
MODE="${2:-build}"

usage() {
    cat <<'EOF'
Usage: bash build19_a_chagalllte.sh <rom> [build|patch|upload]
ROMs: lineage (or chagalllte/chaga), evolution, derpfest, crdroid,
      alphadroid, infinity, lunaris, axion, mist, penguinos, risingos.

build: initialize selected ROM, sync manifest, apply Samsung vendor fixes, compile.
patch: patch existing Samsung source and regenerate vendor makefiles without sync.
upload: publish a selected chagalllte ZIP to xc112lg/chagalllte_releases.

Overrides:
  CHAGALLLTE_SKIP_SYNC=1                 use existing source
  CHAGALLLTE_MANIFEST_PATH=path.xml       select XML in chagalllte_releases
  CHAGALLLTE_BUILD_VARIANT=user           user, userdebug or eng
  CHAGALLLTE_SELINUX_PERMISSIVE=0         restore enforcing (crdroid defaults to permissive userdebug)
  CHAGALLLTE_BOOT_LOG=1                   crdroid diagnostic userdebug build with rotating logcat
  CHAGALLLTE_LUNCH=product-release-type   override lunch and use generic build
  CHAGALLLTE_BUILD_MODULE=bacon           override build module
  CHAGALLLTE_EXTRACT_UTILS_BRANCH=lineage-18.1  legacy shell helper branch
  CHAGALLLTE_LEGACY_EXTRACT_UTILS=/path/to/checkout  use local helper (offline)
  CHAGALLLTE_AUTO_UPLOAD=0               disable automatic OTA publishing
EOF
}

case "$TARGET" in
    -h|--help|help) usage; exit 0 ;;
    lineage|chagalllte|chaga|evolution|derpfest|crdroid|alphadroid|infinity|lunaris|axion|mist|penguinos|risingos) ;;
    *) usage >&2; exit 1 ;;
esac
case "$MODE" in
    build|patch|upload) ;;
    *) usage >&2; exit 1 ;;
esac

# Apply eightscrow's LineageOS 24.0 blob fixups to an already synced tree.
# Never run with xtrace: this may be called in an authenticated build shell.
fix_chagalllte_vendor() (
    set +x
    set -euo pipefail
    local root="${1:-$PWD}"
    cd "$root" || return 1
    root="$PWD"
    local dt=device/samsung
    local d
    for d in chagalllte chagall-common universal5420-common; do
        [ -f "$dt/$d/proprietary-files.txt" ] &&
        [ -f "$dt/$d/setup-makefiles.sh" ] &&
        [ -d "vendor/samsung/$d/proprietary" ] || {
            echo "Missing Samsung source/vendor tree: $d" >&2
            return 1
        }
    done
    [ -f "$dt/chagalllte/patch-ril-apn-paths.py" ] || {
        echo "Missing eightscrow RIL APN patch helper" >&2
        return 1
    }
    command -v python3 >/dev/null || return 1

    # Shell-based Samsung DTs need the old extract-utils API. Keep the full
    # legacy checkout separate from the ROM's (possibly Python-only) tools.
    local cache_root="$root/out/chagalllte-extract-utils"
    local branch="${CHAGALLLTE_EXTRACT_UTILS_BRANCH:-lineage-18.1}"
    local legacy="${CHAGALLLTE_LEGACY_EXTRACT_UTILS:-}"
    local work overlay entry name
    mkdir -p "$cache_root" || return 1
    work=$(mktemp -d "$cache_root/.setup.XXXXXX") || return 1
    trap 'rm -rf -- "$work"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    if [ -z "$legacy" ]; then
        # Branch names form a cache-directory component; do not allow paths.
        if [[ ! "$branch" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
            echo "Invalid CHAGALLLTE_EXTRACT_UTILS_BRANCH." >&2
            return 1
        fi
        legacy="$cache_root/$branch"
        if [ ! -f "$legacy/extract_utils.sh" ]; then
            if [ -e "$legacy" ] || [ -L "$legacy" ]; then
                echo "Incomplete legacy extractor cache: $legacy; remove it or set CHAGALLLTE_LEGACY_EXTRACT_UTILS." >&2
                return 1
            fi
            echo "Fetching legacy extract-utils ($branch)..."
            git clone --quiet --depth=1 --single-branch --branch "$branch" \
                https://github.com/LineageOS/android_tools_extract-utils.git \
                "$work/clone" || {
                echo "Legacy extractor download failed. Set CHAGALLLTE_LEGACY_EXTRACT_UTILS to a local checkout to work offline." >&2
                return 1
            }
            [ -f "$work/clone/extract_utils.sh" ] || {
                echo "Selected extract-utils branch has no shell helper." >&2
                return 1
            }
            # Publish the complete checkout, not a half-downloaded helper.
            mv -T -- "$work/clone" "$legacy" || return 1
        fi
    fi
    [ -f "$legacy/extract_utils.sh" ] || {
        echo "Missing extract_utils.sh in legacy extractor checkout: $legacy" >&2
        return 1
    }
    legacy=$(cd "$legacy" && pwd -P) || return 1
    bash -n "$legacy/extract_utils.sh" || return 1
    echo "Using legacy Samsung extractor: $legacy"

    # The DT scripts compute ANDROID_ROOT relative to their own location.
    # Give them an isolated temporary root with the legacy tools at the
    # expected path, and vendor pointing to the real synced vendor tree.
    # Never overwrite or add files to the ROM's tools/extract-utils project.
    overlay="$work/android"
    mkdir -p "$overlay/tools" "$overlay/device/samsung" || return 1
    ln -s "$legacy" "$overlay/tools/extract-utils" || return 1
    ln -s "$root/vendor" "$overlay/vendor" || return 1
    # Some legacy helper functions reference these trees.
    for name in prebuilts build system; do
        if [ -d "$root/$name" ]; then
            ln -s "$root/$name" "$overlay/$name" || return 1
        fi
    done
    for d in chagalllte chagall-common universal5420-common; do
        mkdir -p "$overlay/device/samsung/$d" || return 1
        # Use a real copy of each setup script (not a symlink), preserving
        # its relative path even if it resolves BASH_SOURCE with realpath.
        cp -p "$root/$dt/$d/setup-makefiles.sh" "$overlay/$dt/$d/" || return 1
        for entry in "$root/$dt/$d/"*; do
            [ -e "$entry" ] || continue
            name=${entry##*/}
            [ "$name" = setup-makefiles.sh ] && continue
            ln -s "$entry" "$overlay/$dt/$d/$name" || return 1
        done
    done

    python3 - "$root" <<'PY_VENDOR_FIX' || return 1
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(sys.argv[1])
dev = root / "device/samsung"
vendor = root / "vendor/samsung"
backup = root / "out/chagalllte-vendor-backup"
old = root / "prebuilts/extract-tools/linux-x86/bin/patchelf-0_9"
modern = os.environ.get("CHAGALLLTE_PATCHELF") or shutil.which("patchelf")
if not old.is_file() or not os.access(old, os.X_OK):
    sys.exit("Missing executable prebuilts/extract-tools/linux-x86/bin/patchelf-0_9")
if not modern:
    sys.exit("Install patchelf or set CHAGALLLTE_PATCHELF to the maintainer-compatible executable.")

def fail(msg):
    raise RuntimeError(msg)

def run(tool, *args):
    # Do not dump subprocess environments or arbitrary command text on failure.
    result = subprocess.run([str(tool), *map(str, args)], capture_output=True)
    if result.returncode:
        fail(f"{Path(str(tool)).name} failed ({result.returncode}) on {Path(str(args[-1])).name}")
    return result.stdout.decode("utf-8", errors="replace")

def needed(p):
    return run(old, "--print-needed", p).splitlines()

def replace_needed(p, before, after, elf=old):
    deps = needed(p)
    if before in deps:
        run(elf, "--replace-needed", before, after, p)
    if before in needed(p) or after not in needed(p):
        fail(f"Unexpected dependency layout in {p.name}: expected {after}")

def remove_needed(p, *names):
    for name in names:
        if name in needed(p):
            run(old, "--remove-needed", name, p)
    if set(names) & set(needed(p)):
        fail(f"Obsolete dependencies remain in {p.name}")

def add_needed(p, name, first=False):
    deps = needed(p)
    if first and name in deps and deps[0] != name:
        remove_needed(p, name)
    if name not in needed(p):
        run(old, "--add-needed", name, p)
    deps = needed(p)
    if name not in deps or (first and deps[0] != name):
        fail(f"Could not position {name} in {p.name}")

def byte_replace(p, before, after):
    if len(before) != len(after):
        fail("Unsafe binary replacement length")
    data = p.read_bytes()
    if before in data:
        p.write_bytes(data.replace(before, after))

def sha(p):
    return hashlib.sha1(p.read_bytes()).hexdigest()

def assert_arm(p):
    data = p.read_bytes()[:20]
    if len(data) != 20 or data[:6] != b"\x7fELF\x01\x01" or data[18:20] != b"\x28\x00":
        fail(f"Not a 32-bit little-endian ARM ELF: {p.name}")

def inventory(tree):
    # Parse AOSP extract-utils list syntax, including source:destination,
    # leading module marker, semicolon arguments, and optional SHA1 pins.
    result = {}
    for line in (dev / tree / "proprietary-files.txt").read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split("|")
        path = fields[0].lstrip("-").split(";", 1)[0].split(":")[-1]
        rel = Path(path)
        if rel.is_absolute() or ".." in rel.parts:
            fail(f"Unsafe blob path in {tree}")
        hashes = [x for x in fields[1:] if len(x) == 40 and all(c in "0123456789abcdef" for c in x)]
        result[path] = hashes
    return result

trees = ("chagalllte", "chagall-common", "universal5420-common")
inv = {t: inventory(t) for t in trees}
# Fail before changing any blob if the vendor checkout lacks a required file.
missing = [(t, f) for t in trees for f in inv[t] if not (vendor/t/"proprietary"/f).is_file()]
if missing:
    for t, f in missing:
        print(f"Missing: vendor/samsung/{t}/proprietary/{f}", file=sys.stderr)
    sys.exit("Vendor inventory incomplete; supply missing original blobs first.")

lte = "chagalllte"
soc = "universal5420-common"
targets = {
    "ril": (lte, "vendor/lib/libsec-ril.so"),
    "gpslib": (lte, "vendor/lib/libwrappergps.so"),
    "gpsd": (lte, "vendor/bin/gpsd"),
    "floating": (lte, "vendor/lib/libfloatingfeature.so"),
    "mcd": (soc, "vendor/bin/mcDriverDaemon"),
    "mc": (soc, "vendor/lib/libMcClient.so"),
    "mali": (soc, "vendor/lib/egl/libGLES_mali.so"),
    "rx": (soc, "vendor/lib/soundfx/liblvverx.so"),
    "tx": (soc, "vendor/lib/soundfx/liblvvetx.so"),
}
try:
    with tempfile.TemporaryDirectory(prefix="chagalllte-vendor-") as tmp:
        stage = {}
        original = {}
        for key, (tree, rel) in targets.items():
            src = vendor/tree/"proprietary"/rel
            if src.is_symlink() or not src.is_file():
                fail(f"Expected regular vendor blob: {rel}")
            assert_arm(src)
            dst = Path(tmp)/key/src.name
            dst.parent.mkdir()
            shutil.copy2(src, dst)
            stage[key], original[key] = dst, src

        ril, gpslib, gpsd = (stage[k] for k in ("ril", "gpslib", "gpsd"))
        # Match the maintainer's extraction ordering. The supplied APN helper
        # validates its input hash; never bypass that guard for unknown blobs.
        replace_needed(ril, "libprotobuf-cpp-full.so", "libprotobuf-cpp-haxx.so", modern)
        byte_replace(ril, b"/system/bin/gpsd", b"/vendor/bin/gpsd")
        for p in (ril, stage["floating"]):
            byte_replace(p, b"system/etc", b"vendor/etc")
        # Presence of the final RIL shim alone is not proof that the APN fix
        # ran. Only skip the helper for a result previously verified by this
        # stage or for the DT's pinned post-fixup digest.
        ril_pins = inv[lte].get(targets["ril"][1], [])
        marker = backup / "ril-verified.sha1"
        prior = marker.read_text().strip() if marker.is_file() else ""
        current = sha(ril)
        if current != prior and not (len(ril_pins) > 1 and current == ril_pins[-1]):
            run(sys.executable, dev/lte/"patch-ril-apn-paths.py", ril)
        replace_needed(ril, "libril.so", "libril-samsung.so")
        replace_needed(gpslib, "libril.so", "libril-samsung.so")
        byte_replace(gpsd, b"SSLv3_client_method", b"SSLv23_method" + b"\0"*6)
        add_needed(ril, "libcutils_shim.so")
        add_needed(gpsd, "libshim_gpsd.so")
        remove_needed(gpsd, "libicuuc.so")
        add_needed(ril, "libshim_secril.so", first=True)

        byte_replace(stage["mcd"], b"system/app", b"vendor/app")
        # Exynos5420 also ships a known McClient variant using libc++ with
        # no dynamic protobuf dependency. Do not add a needless library.
        mc = stage["mc"]
        mc_deps = set(needed(mc))
        if (sha(mc) == "82904f600e87ba717d2ebade8f036c645d009186"
                and mc_deps == {"liblog.so", "libc++.so", "libdl.so", "libc.so", "libm.so"}):
            print("libMcClient.so: known libc++ variant; no protobuf replacement needed.")
        else:
            replace_needed(mc, "libprotobuf-cpp-lite.so", "libprotobuf-cpp-lite-v29.so", modern)
        remove_needed(stage["mali"], "libstdc++.so", "libui.so", "libbinder.so")
        for key in ("rx", "tx"):
            remove_needed(stage[key], "libstdc++.so")

        # The common tree contains text Wi-Fi NVRAM files. Apply the
        # maintainer's Wi-Fi fixups independently of the ELF stage.
        wifi = {
            "nvram_mfg.txt_4354_a0": ((b"ccode=ALL", b"ccode=00"),),
            "nvram_mfg.txt_4354_a1": ((b"ccode=ALL", b"ccode=00"),),
            "nvram_net.txt_4354_a0": ((b"ccode=GB", b"ccode=00"),),
            "nvram_net.txt_4354_a1": ((b"ccode=GB", b"ccode=00"),),
        }
        for name, changes in wifi.items():
            key = "wifi-" + name
            src = vendor/"chagall-common/proprietary/etc/wifi"/name
            if src.is_symlink() or not src.is_file():
                fail(f"Expected regular Wi-Fi blob: {name}")
            dst = Path(tmp)/key
            shutil.copy2(src, dst)
            data = dst.read_bytes()
            for before, after in changes:
                data = data.replace(before, after)
            dst.write_bytes(data)
            original[key], stage[key] = src, dst

        # Verify staged outputs, report digest mismatch without assuming that
        # different patchelf versions produce identical bytes.
        for key, (tree, rel) in targets.items():
            assert_arm(stage[key])
            pins = inv[tree].get(rel, [])
            if len(pins) > 1 and sha(stage[key]) != pins[-1]:
                print(f"Warning: {rel} differs from DT post-fixup SHA1; verify runtime compatibility.")

        # All risky binary operations completed successfully. Back up changed
        # files once and atomically replace each individual file.
        for key, src in original.items():
            dst = stage[key]
            if sha(src) == sha(dst):
                continue
            saved = backup / src.relative_to(vendor)
            saved.parent.mkdir(parents=True, exist_ok=True)
            if not saved.exists():
                shutil.copy2(src, saved)
            fd, tempname = tempfile.mkstemp(prefix=".vendor-fix-", dir=src.parent)
            os.close(fd)
            try:
                shutil.copy2(dst, tempname)
                os.replace(tempname, src)
            finally:
                if os.path.exists(tempname):
                    os.unlink(tempname)
            print(f"Patched: {src.relative_to(root)}")
        backup.mkdir(parents=True, exist_ok=True)
        marker.write_text(sha(original["ril"]) + "\n")
except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
    sys.exit(f"Vendor fix failed: {exc}")
print("Vendor blob fixups complete.")
PY_VENDOR_FIX

    # Regenerate vendor build definitions with the exact current DT lists.
    # No extraction is performed here; obsolete blobs are not copied into the ROM.
    (
        cd "$overlay" || exit 1
        bash device/samsung/chagalllte/setup-makefiles.sh || exit 1
        DEVICE_COMMON=chagall-common VENDOR=samsung \
            bash device/samsung/chagall-common/setup-makefiles.sh || exit 1
        bash device/samsung/universal5420-common/setup-makefiles.sh || exit 1
    ) || return 1
    echo "Samsung vendor makefiles regenerated."
)

# Fetch the Samsung local manifest from the user's releases repository.
# Intentionally do not delete unrelated local manifests or force-sync worktrees.
sync_chagalllte_sources() (
    set +x
    local manifest_repo="https://github.com/xc112lg/chagalllte_releases.git"
    local manifest_branch=main
    local manifest_path="${CHAGALLLTE_MANIFEST_PATH:-}"
    local jobs="${CHAGALLLTE_SYNC_JOBS:-$(nproc)}"
    local tempdir
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || {
        echo "Invalid CHAGALLLTE_SYNC_JOBS." >&2
        return 1
    }
    command -v repo >/dev/null || { echo "repo is required." >&2; return 1; }
    tempdir=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tempdir"' EXIT

    echo "Fetching chagalllte manifest from xc112lg/chagalllte_releases (main)."
    git clone --quiet --depth=1 --single-branch --branch "$manifest_branch" \
        --filter=blob:none --no-checkout "$manifest_repo" "$tempdir/manifest" || return 1

    # The exact filename may differ. Locate the XML that declares chagalllte;
    # never install an unrelated XML or silently choose between multiple matches.
    python3 - "$tempdir/manifest" "$manifest_path" "$tempdir/chagalllte.xml" "$ROM_TARGET" <<'PY_CHAGA_MANIFEST' || return 1
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path, PurePosixPath

checkout, requested, output, rom = sys.argv[1:]
def git(*args):
    return subprocess.check_output(["git", "-C", checkout, *args])

def validate(path):
    raw = git("show", "HEAD:" + path)
    try:
        parsed = ET.fromstring(raw)
    except ET.ParseError:
        return None
    if parsed.tag != "manifest":
        return None
    if not any(p.get("path", p.get("name", "")).rstrip("/") ==
               "device/samsung/chagalllte" for p in parsed.findall("project")):
        return None
    if parsed.findall("include"):
        sys.exit("Manifest uses includes; provide a self-contained local manifest.")
    return raw

tracked = [p.decode("utf-8", "surrogateescape") for p in
           git("ls-tree", "-r", "--name-only", "-z", "HEAD").split(b"\0") if p]
if requested:
    if (PurePosixPath(requested).is_absolute() or
            ".." in PurePosixPath(requested).parts or requested not in tracked):
        sys.exit("CHAGALLLTE_MANIFEST_PATH does not identify a tracked file.")
    data = validate(requested)
    if data is None:
        sys.exit("Selected XML is not a chagalllte local manifest.")
    chosen = requested
else:
    matches = []
    for path in tracked:
        if path.lower().endswith(".xml"):
            data = validate(path)
            if data is not None:
                matches.append((path, data))
    if not matches:
        sys.exit("No chagalllte local manifest found in main.")
    if len(matches) != 1:
        preferred = [(p, d) for p, d in matches if PurePosixPath(p).stem.lower() in
                     (rom.lower(), f"{rom.lower()}_chagalllte", f"chagalllte_{rom.lower()}")]
        if len(preferred) == 1:
            matches = preferred
    if len(matches) != 1:
        print("Multiple chagalllte manifests. Set CHAGALLLTE_MANIFEST_PATH to one:",
              file=sys.stderr)
        for path, _ in matches:
            print("  " + path, file=sys.stderr)
        sys.exit(1)
    chosen, data = matches[0]
Path(output).write_bytes(data)
print("Selected manifest: " + chosen)
PY_CHAGA_MANIFEST

    local flags=()
    [ "$ROM_TARGET" != infinity ] || flags+=(-g default,-mips,-darwin,-notdefault)
    local old_manifests=(.repo/local_manifests/*.xml)
    if [ "${#old_manifests[@]}" -gt 0 ] &&
       grep -Eq 'path[[:space:]]*=[[:space:]]*"device/xiaomi/blossom"' "${old_manifests[@]}" 2>/dev/null; then
        echo "A Xiaomi device manifest remains in this checkout; use a dedicated Samsung source directory or remove that manifest yourself." >&2
        return 1
    fi
    repo init -u "$ROM_MANIFEST" -b "$ROM_BRANCH" --git-lfs --depth=1 "${flags[@]}" || return 1
    mkdir -p .repo/local_manifests || return 1
    # Stage in the same directory, then replace only our managed manifest.
    local staged
    staged=$(mktemp .repo/local_manifests/.chagalllte.XXXXXX) || return 1
    if ! cp "$tempdir/chagalllte.xml" "$staged" ||
       ! mv -f -- "$staged" .repo/local_manifests/chagalllte.xml; then
        rm -f -- "$staged"
        return 1
    fi
    echo "Syncing $ROM_TARGET ($ROM_BRANCH) and Samsung device sources."
    repo sync -c -j"$jobs" --fail-fast || return 1
    echo "Samsung source sync finished."
)

# Every ROM uses the same Samsung device/vendor trees; choose the upstream
# manifest and build entrypoint independently. Branches come from build19_a.
select_rom() {
    case "$TARGET" in
        lineage|chagalllte|chaga)
            ROM_TARGET=lineage; ROM_MANIFEST=https://github.com/LineageOS/android.git
            ROM_BRANCH=lineage-24.0; ROM_RELEASE=cp2a; ROM_VARIANT=userdebug
            ROM_PREFIX=lineage; ROM_MODULE=bacon; ROM_WRAPPER= ;;
        evolution)
            ROM_TARGET=evolution; ROM_MANIFEST=https://github.com/Evolution-X/manifest
            ROM_BRANCH=cnb; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=evolution; ROM_WRAPPER= ;;
        derpfest)
            ROM_TARGET=derpfest; ROM_MANIFEST=https://github.com/DerpFest-AOSP/android_manifest.git
            ROM_BRANCH=17; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=derp; ROM_WRAPPER= ;;
        crdroid)
            ROM_TARGET=crdroid; ROM_MANIFEST=https://github.com/crdroidandroid/android.git
            ROM_BRANCH=17.0; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=bacon; ROM_WRAPPER= ;;
        alphadroid)
            ROM_TARGET=alphadroid; ROM_MANIFEST=https://github.com/alphadroid-project/manifest
            ROM_BRANCH=alpha-16.2; ROM_RELEASE=bp4a; ROM_VARIANT=user
            ROM_PREFIX=alpha; ROM_MODULE=bacon; ROM_WRAPPER= ;;
        infinity)
            ROM_TARGET=infinity; ROM_MANIFEST=https://github.com/ProjectInfinity-X/manifest
            ROM_BRANCH=17; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=infinity; ROM_MODULE=bacon; ROM_WRAPPER= ;;
        lunaris)
            ROM_TARGET=lunaris; ROM_MANIFEST=https://github.com/Lunaris-AOSP/android
            ROM_BRANCH=16.2; ROM_RELEASE=bp4a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=bacon; ROM_WRAPPER= ;;
        axion)
            ROM_TARGET=axion; ROM_MANIFEST=https://github.com/AxionAOSP/android.git
            ROM_BRANCH=lineage-23.2; ROM_RELEASE=bp4a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=bacon; ROM_WRAPPER=axion ;;
        mist)
            ROM_TARGET=mist; ROM_MANIFEST=https://github.com/Project-Mist-OS/manifest.git
            ROM_BRANCH=17.0; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=bacon; ROM_WRAPPER=mist ;;
        penguinos)
            ROM_TARGET=penguinos; ROM_MANIFEST=https://github.com/Project-PenguinOS/manifest.git
            ROM_BRANCH=celerity; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=aospa; ROM_MODULE=otapackage; ROM_WRAPPER=penguinos ;;
        risingos)
            ROM_TARGET=risingos; ROM_MANIFEST=https://github.com/RisingOS-Revived/android.git
            ROM_BRANCH=seventeen; ROM_RELEASE=cp2a; ROM_VARIANT=user
            ROM_PREFIX=lineage; ROM_MODULE=bacon; ROM_WRAPPER=risingos ;;
        *) echo "Unknown ROM target." >&2; return 1 ;;
    esac
    ROM_MANIFEST="${CHAGALLLTE_ROM_MANIFEST:-$ROM_MANIFEST}"
    ROM_BRANCH="${CHAGALLLTE_ROM_BRANCH:-$ROM_BRANCH}"
    ROM_RELEASE="${CHAGALLLTE_RELEASE_CONFIG:-$ROM_RELEASE}"
    local permissive_default=0
    [ "$ROM_TARGET" != crdroid ] || permissive_default=1
    CHAGALLLTE_SELINUX_PERMISSIVE="${CHAGALLLTE_SELINUX_PERMISSIVE:-$permissive_default}"
    case "$CHAGALLLTE_SELINUX_PERMISSIVE" in
        0) ;;
        1)
            if [ -n "${CHAGALLLTE_LUNCH:-}" ]; then
                echo "Permissive mode requires the default chagalllte lunch target." >&2
                return 1
            fi
            ROM_VARIANT=userdebug
            ;;
        *) echo "CHAGALLLTE_SELINUX_PERMISSIVE must be 0 or 1." >&2; return 1 ;;
    esac
    if [ "${CHAGALLLTE_BOOT_LOG:-0}" = 1 ]; then
        if [ "$ROM_TARGET" != crdroid ] || [ "${CHAGALLLTE_BUILD_VARIANT:-userdebug}" != userdebug ] || [ -n "${CHAGALLLTE_LUNCH:-}" ]; then
            echo "Boot logging requires crdroid userdebug with the default lunch target." >&2
            return 1
        fi
        ROM_VARIANT=userdebug
    fi
    ROM_VARIANT="${CHAGALLLTE_BUILD_VARIANT:-$ROM_VARIANT}"
    ROM_PREFIX="${CHAGALLLTE_PRODUCT_PREFIX:-$ROM_PREFIX}"
    ROM_MODULE="${CHAGALLLTE_BUILD_MODULE:-$ROM_MODULE}"
    case "$ROM_VARIANT" in user|userdebug|eng) ;; *) echo "Invalid build variant." >&2; return 1 ;; esac
    if [ "$CHAGALLLTE_SELINUX_PERMISSIVE" = 1 ] && [ "$ROM_VARIANT" = user ]; then
        echo "Permissive mode requires userdebug or eng; set CHAGALLLTE_SELINUX_PERMISSIVE=0 for user builds." >&2
        return 1
    fi
    [[ "$ROM_PREFIX" =~ ^[a-zA-Z0-9_]+$ ]] || return 1
    [[ "$ROM_RELEASE" =~ ^[a-zA-Z0-9_]+$ ]] || return 1
    [[ "$ROM_MODULE" =~ ^[a-zA-Z0-9_.-]+$ ]] || return 1
}

# Some ROMs require a different product prefix (e.g. alpha/infinity/aospa).
# Keep the existing DT if a native product is available. Otherwise generate a
# product from the Lineage makefile only if all replacement configs exist.
# Refuse an incomplete port rather than producing a misleading build target.
prepare_chagalllte_product() {
    [ "$ROM_PREFIX" = lineage ] && return 0
    python3 - "$ROM_PREFIX" <<'PY_CHAGA_PRODUCT'
import re
import sys
from pathlib import Path

prefix = sys.argv[1]
dt = Path("device/samsung/chagalllte")
products = dt / "AndroidProducts.mk"
base = dt / "lineage_chagalllte.mk"
name = f"{prefix}_chagalllte"
target = dt / f"{name}.mk"
if not products.is_file():
    sys.exit("Missing Samsung AndroidProducts.mk")
registration = products.read_text()
if target.is_file() and re.search(r"\b" + re.escape(name) + r"\.mk\b", registration):
    print("ROM-specific Samsung product already registered.")
    sys.exit(0)
if not base.is_file():
    sys.exit("No base Lineage Samsung product; provide a ROM-specific device tree.")
body = base.read_text()
configs = set(re.findall(r"vendor/lineage/[^\s,)]+\.mk", body))
missing = []
for config in configs:
    replacement = config.replace("vendor/lineage/", f"vendor/{prefix}/", 1)
    if not Path(replacement).is_file():
        missing.append(replacement)
if missing:
    print("ROM-specific product config is missing:", file=sys.stderr)
    for path in sorted(missing):
        print("  " + path, file=sys.stderr)
    sys.exit("This ROM needs a device-tree port or CHAGALLLTE_PRODUCT_PREFIX override.")
if not re.search(r"(?m)^\s*PRODUCT_NAME\s*:?=\s*lineage_chagalllte\s*$", body):
    sys.exit("Base product does not declare lineage_chagalllte.")
if "lineage_chagalllte.mk" not in registration:
    sys.exit("Base product is not registered; refusing automatic modification.")
new = body.replace("lineage_chagalllte", name).replace("vendor/lineage/", f"vendor/{prefix}/")
# Retain the original product registration so future Lineage builds still work.
# Never overwrite a hand-maintained, unregistered product makefile.
if target.exists() and target.read_text() != new:
    sys.exit("Existing ROM-specific product differs; register or port it manually.")
target.write_text(new)
products.write_text(registration.rstrip() + "\n\nPRODUCT_MAKEFILES += $(LOCAL_DIR)/" + name + ".mk\n")
print("Registered Samsung product: " + name)
PY_CHAGA_PRODUCT
}

# Only chagalllte release artifacts are eligible. Publishing is opt-in and
# intentionally excludes the former device's Telegram notification settings.
chagalllte_release_gh() {
    python3 - "$@" <<'PY_CHAGA_GH'
import os
from pathlib import Path
import re
import shlex
import sys

if not (os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")):
    for path in (Path(".env"), Path("../.env")):
        if not path.is_file():
            continue
        for line in path.read_text().splitlines():
            entry = re.fullmatch(r"\s*(?:export\s+)?(GH_TOKEN|GITHUB_TOKEN)\s*=(.*)", line)
            if not entry:
                continue
            try:
                fields = shlex.split(entry[2], comments=True)
            except ValueError:
                continue
            if len(fields) == 1 and fields[0]:
                os.environ[entry[1]] = fields[0]
        if os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN"):
            break

os.execvp("gh", ["gh", *sys.argv[1:]])
PY_CHAGA_GH
}

upload_chagalllte() (
    set +x
    local build_started="${1:-}"
    local release_repo="${CHAGALLLTE_RELEASE_REPO:-xc112lg/chagalllte_releases}"
    local zip="${CHAGALLLTE_RELEASE_ZIP:-}"
    local tag="${CHAGALLLTE_RELEASE_TAG:-${ROM_TARGET}-chagalllte-$(date -u +%Y%m%d-%H%M%S)}"
    local dir=out/target/product/chagalllte
    command -v gh >/dev/null || { echo "GitHub CLI (gh) is required for upload." >&2; return 1; }
    if [ -z "$zip" ]; then
        local files=() ota=() f
        for f in "$dir"/*.zip; do
            [ -s "$f" ] || continue
            [ -z "$build_started" ] || [ "$f" -nt "$build_started" ] || continue
            case "$f" in
                *target_files*|*target-files*) ;;
                *-ota.zip) ota+=("$f") ;;
                *) files+=("$f") ;;
            esac
        done
        if [ "${#files[@]}" -eq 0 ]; then files=("${ota[@]}"); fi
        if [ "${#files[@]}" -eq 0 ] && [ -n "$build_started" ]; then
            echo "This build produced no new OTA ZIP to publish."
            return 0
        fi
        if [ "${#files[@]}" -ne 1 ]; then
            echo "Select the intended chagalllte ZIP with CHAGALLLTE_RELEASE_ZIP." >&2
            return 1
        fi
        zip="${files[0]}"
    fi
    if [ -n "$build_started" ] && [ ! "$zip" -nt "$build_started" ]; then
        echo "The selected ZIP was not produced by this build: $zip" >&2
        return 1
    fi
    # Prevent accidental publication of a stale or unrelated device artifact.
    python3 - "$zip" "$dir" <<'PY_CHAGA_ZIP' || return 1
from pathlib import Path
import sys
import zipfile
p, root = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
if not p.is_file() or p.suffix != ".zip" or root not in p.parents or not p.stat().st_size:
    sys.exit("Select a nonempty ZIP inside out/target/product/chagalllte.")
try:
    with zipfile.ZipFile(p) as ota:
        metadata = dict(line.split("=", 1) for line in
                        ota.read("META-INF/com/android/metadata").decode().splitlines()
                        if "=" in line)
except (OSError, KeyError, ValueError, zipfile.BadZipFile):
    sys.exit("The ZIP does not contain readable Android OTA metadata.")
if "chagalllte" not in metadata.get("pre-device", "").split("|"):
    sys.exit("OTA metadata does not target chagalllte.")
PY_CHAGA_ZIP
    chagalllte_release_gh release create "$tag" "$zip" --repo "$release_repo" --draft \
        --title "${ROM_TARGET} chagalllte $tag" \
        --notes "Unofficial Samsung Galaxy Tab S 10.5 LTE (SM-T805) build. Test before daily use." || return 1
    chagalllte_release_gh release edit "$tag" --repo "$release_repo" --draft=false || return 1
)

# Load BuildBuddy RBE as in the Blossom dispatcher's common_env_exports().
common_env_exports() {
    set +x
    local script_dir rbe_script status
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-cc.sh}")" && pwd)" || return 1
    if [ -f "$script_dir/rbe-env.sh" ]; then
        source "$script_dir/rbe-env.sh" || return 1
    else
        rbe_script=$(mktemp) || return 1
        if ! curl -fsSL \
            https://raw.githubusercontent.com/xc112lg/evolutiion_lgg6/main/rbe-env.sh \
            -o "$rbe_script" || ! bash -n "$rbe_script"; then
            rm -f -- "$rbe_script"
            echo "Failed to download a valid RBE environment script." >&2
            return 1
        fi
        source "$rbe_script"
        status=$?
        rm -f -- "$rbe_script"
        [ "$status" -eq 0 ] || return "$status"
    fi
    export WITH_GMS=false WITH_GAPPS=false CHAGALLLTE_WITH_GAPPS=false
}

# Keep the build compatibility fixes with the dispatcher, including curl | bash.

apply_chagalllte_debloat() {
    local file="vendor/lineage/config/crdroid.mk"

    [[ -f "$file" ]] || return 0

    python3 - "$file" <<'PY_DEBLOAT' || return 1
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])

remove = {
    "GameSpace",
    "LMOFreeformSidebar",
    "OmniJaws",
    "OmniStyle",
    "ThemeStore",
}

def debloat(match):
    prefix = match.group(1)
    packages = match.group(2).replace("\\\n", " ").split()

    if not remove.intersection(packages):
        return match.group(0)

    packages = [p for p in packages if p not in remove]

    if not packages:
        return ""

    return prefix + " \\\n    " + " \\\n    ".join(packages)

data = path.read_text()

data = re.sub(
    r"(?m)^([ \t]*PRODUCT_PACKAGES[ \t]*[+:?]?=)[ \t]*"
    r"((?:[^\n]*\\\n)*[^\n]*)",
    debloat,
    data,
)

path.write_text(data)
PY_DEBLOAT

    echo "Chagalllte source debloat completed."
}


apply_chagalllte_build_fixes() (
    set +x
    local script_dir work tree name file
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-cc.sh}")" && pwd)" || return 1
    work=$(mktemp -d) || return 1
    trap 'rm -rf -- "$work"' EXIT
    while read -r tree name; do
        if [[ "$tree" == packages/apps/crDroidSettings && "$ROM_TARGET" != crdroid ]]; then
            continue
        fi
        file="$script_dir/patches/chagalllte-build/$name"
        if [ ! -f "$file" ]; then
            file="$work/$name"
            curl -fsSL "https://raw.githubusercontent.com/xc112lg/evolutiion_lgg6/chagalllte-log-fixes/patches/chagalllte-build/$name" \
                -o "$file" || return 1
        fi
        if git -C "$tree" apply --reverse --check "$file" >/dev/null 2>&1; then
            echo "Build fix already present: $name"
        elif git -C "$tree" apply --check "$file" >/dev/null 2>&1; then
            git -C "$tree" apply "$file" || return 1
            echo "Applied build fix: $name"
        else
            echo "Build fix conflicts with $tree: $name; preserve and review local changes." >&2
            return 1
        fi
    done <<'CHAGALLLTE_BUILD_FIXES'
device/samsung_slsi/sepolicy samsung-sepolicy.patch
device/samsung/chagalllte chagalllte-vanilla.patch
device/samsung/chagalllte chagalllte-patch-docs.patch
device/samsung/chagalllte chagalllte-first-boot.patch
device/samsung/chagalllte chagalllte-mobicore-label.patch
device/samsung/universal5420-common universal5420-common.patch
packages/apps/FaceUnlock faceunlock-arm64.patch
hardware/samsung_slsi/exynos exynos-hal.patch
hardware/samsung_slsi/exynos exynos-header-path.patch
hardware/samsung_slsi/exynos exynos-compile-api.patch
hardware/samsung_slsi/exynos exynos-mpp-thread-ref.patch
hardware/samsung_slsi/exynos exynos-vsync-validation.patch
hardware/samsung_slsi/exynos5420 exynos5420-hal.patch
hardware/samsung_slsi/openmax openmax-hal.patch
packages/modules/Connectivity legacy-networking.patch
packages/modules/Connectivity connectivity-boot-log-timestamps.patch
packages/modules/DnsResolver legacy-dns.patch
system/netd legacy-netd.patch
system/core tombstoned-otmpfile.patch
frameworks/av codec2-ion-properties.patch
frameworks/av codec2-ion-buffer-lifetime.patch
frameworks/av codec2-legacy-ion-cleanup.patch
frameworks/av audio-hal-fallback.patch
system/memory/libion legacy-ion-cleanup.patch
art art-memfd-backport.patch
external/perfetto perfetto-memfd-probe.patch
bootable/deprecated-ota updater-wipeonfork.patch
build/soong build-display-id.patch
build/make rbe-wrapper.patch
hardware/lineage/interfaces hardware_lineage_interfaces-chagalllte.patch
frameworks/opt/telephony frameworks_opt_telephony-chagalllte.patch
frameworks/base frameworks_base-chagalllte.patch
frameworks/native frameworks_native-chagalllte.patch
system/core system_core-chagalllte.patch
system/libhwbinder system_libhwbinder-chagalllte.patch
system/memory/lmkd system_memory_lmkd-chagalllte.patch
system/vold system_vold-chagalllte.patch
hardware/samsung_slsi/openmax hardware_samsung_slsi_openmax-chagalllte.patch
hardware/samsung_slsi/exynos hardware_samsung_slsi_exynos-chagalllte.patch
packages/apps/Launcher3 packages_apps_Launcher3-chagalllte.patch
vendor/samsung/universal5420-common vendor_samsung_universal5420-common-chagalllte.patch
build/make build_make-chagalllte.patch
kernel/samsung/exynos5420 tc300k-suspend.patch
packages/apps/crDroidSettings crdroid-optional-activities.patch
packages/apps/WallpaperPicker2 chagalllte-preview-size.patch
device/samsung/chagalllte chagalllte-camera-link.patch
CHAGALLLTE_BUILD_FIXES
)

# Android 17 no longer includes the GCC required by the legacy 3.4 kernel.
# Use the revision specified by the device maintainer, without editing manifests.
ensure_chagalllte_kernel_toolchain() (
    set +x
    local dest=prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9
    local revision=111258a10e017f067b27e6cfcea7619d753f3309
    local compiler="$dest/bin/real-arm-linux-androideabi-gcc"
    local work
    if [ ! -x "$compiler" ]; then
        if [ -e "$dest" ] || [ -L "$dest" ]; then
            echo "Incomplete kernel GCC checkout: $dest; preserve and review it before retrying." >&2
            return 1
        fi
        mkdir -p out "$(dirname -- "$dest")" || return 1
        work=$(mktemp -d "$PWD/out/.chagalllte-gcc.XXXXXX") || return 1
        trap 'rm -rf -- "$work"' EXIT
        echo "Fetching the maintainer-pinned GCC 4.9 kernel toolchain."
        git init --quiet "$work/checkout" || return 1
        git -C "$work/checkout" remote add origin \
            https://github.com/LineageOS/android_prebuilts_gcc_linux-x86_arm_arm-linux-androideabi-4.9.git || return 1
        git -C "$work/checkout" fetch --quiet --depth=1 origin "$revision" || return 1
        git -C "$work/checkout" checkout --quiet --detach FETCH_HEAD || return 1
        [ "$(git -C "$work/checkout" rev-parse HEAD)" = "$revision" ] || return 1
        [ -x "$work/checkout/bin/real-arm-linux-androideabi-gcc" ] || return 1
        mv -T -- "$work/checkout" "$dest" || return 1
    fi
    if ! "$compiler" --version >/dev/null 2>&1; then
        echo "Kernel GCC exists but cannot run on this host: $compiler" >&2
        return 1
    fi
    echo "Kernel GCC 4.9 is ready."
)

configure_chagalllte_selinux() {
    python3 - "$CHAGALLLTE_SELINUX_PERMISSIVE" <<'PY_SELINUX'
from pathlib import Path
import re
import shlex
import sys

device = Path("device/samsung/chagalllte")
product = device / "lineage_chagalllte.mk"
board = device / "BoardConfig.mk"
fragment = device / "selinux-permissive.config"
enabled = sys.argv[1] == "1"
original_product = product.read_text()
original_board = board.read_text()

# An empty product value inherits vendor/lineage's true value again. An explicit
# false survives product inheritance and enables init's debuggable code paths.
anchor = "$(call inherit-product, vendor/lineage/config/common_full_tablet.mk)"
if original_product.count(anchor) != 1:
    raise SystemExit("Cannot locate chagalllte's common product inheritance.")
updated_product = re.sub(
    r"(?m)^(?:# Clear the inherited flag for userdebug builds\.\n)?"
    r"PRODUCT_NOT_DEBUGGABLE_IN_USERDEBUG[ \t]*:=[^\n]*\n?",
    "", original_product)
updated_product = updated_product.replace(
    anchor, anchor + "\nPRODUCT_NOT_DEBUGGABLE_IN_USERDEBUG := false")

begin = "# cc.sh chagalllte permissive SELinux\n"
end = "# end cc.sh chagalllte permissive SELinux\n"
pattern = re.escape(begin) + r".*?" + re.escape(end)
if original_board.count(begin) != original_board.count(end) or original_board.count(begin) > 1:
    raise SystemExit("Malformed managed SELinux block in BoardConfig.mk.")
updated_board = re.sub(pattern, "", original_board, flags=re.S)
header = "# Generated by cc.sh for chagalllte SELinux diagnostics.\n"
if fragment.exists() and not fragment.read_text().startswith(header):
    raise SystemExit("Preserve and review the existing selinux-permissive.config.")

if enabled:
    config = Path("kernel/samsung/exynos5420/arch/arm/configs/lineageos_chagalllte_defconfig").read_text()
    command = re.search(r'^CONFIG_CMDLINE=(.*)$', config, re.M)
    if not command or "CONFIG_CMDLINE_EXTEND=y" not in config.splitlines():
        raise SystemExit("Expected the Exynos kernel's built-in, extended command line.")
    values = shlex.split(command[1])
    if len(values) != 1:
        raise SystemExit("Cannot parse the Exynos kernel command line.")
    tokens = [token for token in values[0].split() if not token.startswith("androidboot.selinux=")]
    tokens.append("androidboot.selinux=permissive")
    command_line = " ".join(tokens)
    if any(char in command_line for char in ('\"', chr(92))):
        raise SystemExit("Unsupported quoting in the kernel command line.")
    contents = (header + 'CONFIG_CMDLINE="' + command_line + '"\n'
                'CONFIG_CMDLINE_EXTEND=y\n'
                '# CONFIG_CMDLINE_FORCE is not set\n'
                'CONFIG_SECURITY_SELINUX_DEVELOP=y\n'
                '# CONFIG_ALWAYS_ENFORCE is not set\n')
    updated_board = updated_board.rstrip() + "\n\n" + begin + (
        "ifeq ($(filter userdebug eng,$(TARGET_BUILD_VARIANT)),)\n"
        "$(error chagalllte permissive SELinux requires userdebug or eng)\n"
        "endif\n"
        "TARGET_KERNEL_CONFIG_EXT += device/samsung/chagalllte/selinux-permissive.config\n"
    ) + end
    fragment.write_text(contents)
elif fragment.exists():
    fragment.unlink()

if updated_product != original_product:
    product.write_text(updated_product)
if updated_board != original_board:
    board.write_text(updated_board)
print("Chagalllte SELinux: " + ("permissive (built-in kernel command line, debuggable build)" if enabled else "enforcing"))
PY_SELINUX
}

configure_chagalllte_boot_log() {
    python3 - "${CHAGALLLTE_BOOT_LOG:-0}" <<'PY_BOOT_LOG'
from pathlib import Path
import sys

path = Path("device/samsung/chagalllte/system_prop.mk")
original = path.read_text()
# Use volatile properties so a later normal build stops collecting logs.
block = """
# cc.sh diagnostic boot log
ifeq ($(TARGET_BUILD_VARIANT),userdebug)
PRODUCT_SYSTEM_PROPERTIES += logd.logpersistd.size=8
PRODUCT_SYSTEM_PROPERTIES += logd.logpersistd=logcatd
endif
# end cc.sh diagnostic boot log
"""
updated = original.replace(block, "")
if sys.argv[1] == "1":
    updated += block
if updated != original:
    path.write_text(updated)
PY_BOOT_LOG
}

# SM-T805: both SoundPool and the boot notification can trigger a panic
# during Vorbis setup. Keep UI lookup names, Android sniffs the RIFF header.
prepare_crdroid_sounds() {
    python3 - <<'PY_AUDIO'
from pathlib import Path
import re
import subprocess
import tempfile
import shutil
import sys

sounds = Path("frameworks/base/data/sounds")
mobile = Path("vendor/lineage/config/common_mobile.mk")
aosp = mobile.with_name("aosp_audio.mk")
package = sounds / "AudioPackage14.mk"
argon = sounds / "notifications/ogg/Argon.ogg"
sources = {argon, sounds / "effects/ogg/Effect_Tick_48k.ogg"}
data = package.read_text().replace("\\\n", " ")
for variable, directory in [("EFFECT_FILES", "effects/ogg"),
                            ("MATERIAL_EFFECT_FILES", "effects/material/ogg")]:
    names = re.search(r"^" + variable + r"\s*:=([^\n]+)", data, re.M)
    if not names:
        raise SystemExit(f"Missing {variable} in {package}")
    sources.update(sounds / directory / (name + ".ogg") for name in names[1].split())
sources.add(sounds / "effects/ogg/screenshot.ogg")

# Stage all conversions before changing the copy lists. Preserve original sources.
with tempfile.TemporaryDirectory(dir=sounds) as tmp:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        # Use a private binary wheel without modifying the host Python installation.
        tools = Path(tmp) / "tools"
        print("Fetching temporary FFmpeg for crDroid sound conversion...", flush=True)
        if subprocess.call([sys.executable, "-m", "pip", "install", "--target", str(tools),
                            "--only-binary=:all:", "--no-deps", "imageio-ffmpeg==0.6.0"]):
            raise SystemExit("Install ffmpeg or python3-pip and retry cc.sh crdroid.")
        ffmpeg = next((tools / "imageio_ffmpeg/binaries").glob("ffmpeg-linux-*"), None)
        if not ffmpeg:
            raise SystemExit("Missing Linux FFmpeg binary. Install ffmpeg and retry.")
    for source in sorted(sources):
        output = Path(tmp) / source.with_suffix(".wav").name
        subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-y", "-i", str(source),
                        "-map", "0:a:0", "-c:a", "pcm_s16le", str(output)], check=True)
        output.replace(source.with_suffix(".wav"))

for path, replacements in [
    (package, [("/effects/ogg/$(fn).ogg", "/effects/ogg/$(fn).wav"),
               ("/effects/material/ogg/$(fn).ogg", "/effects/material/ogg/$(fn).wav"),
               ("/effects/ogg/screenshot.ogg", "/effects/ogg/screenshot.wav")]),
    (aosp, [("/effects/ogg/Effect_Tick_48k.ogg", "/effects/ogg/Effect_Tick_48k.wav"),
            ("/notifications/ogg/Argon.ogg:", "/notifications/ogg/Argon.wav:"),
            ("/notifications/Argon.ogg", "/notifications/Argon.wav")]),
    (mobile, [("ro.config.notification_sound=Argon.ogg", "ro.config.notification_sound=Argon.wav")]),
]:
    content = path.read_text()
    for old, new in replacements:
        if old not in content and new not in content:
            raise SystemExit(f"Unexpected audio configuration in {path}: missing {old}")
        content = content.replace(old, new)
    if content != path.read_text():
        path.write_text(content)
PY_AUDIO
}

run_chagalllte() (
    set +x
    select_rom || return 1
    if [ "$MODE" = upload ]; then
        upload_chagalllte
        return $?
    fi
    if [ "$MODE" = build ] && [ "${CHAGALLLTE_SKIP_SYNC:-0}" != 1 ]; then
        sync_chagalllte_sources || return 1
    fi

    # This is the mandatory shared pre-build stage for ALL ROM targets.
    # Patch mode skips ROM sync; it may fetch the legacy helper on first use.
    fix_chagalllte_vendor "$PWD" || return 1
    apply_chagalllte_build_fixes || return 1
    apply_chagalllte_debloat || return 1
    configure_chagalllte_selinux || return 1
    configure_chagalllte_boot_log || return 1
    if [ "$ROM_TARGET" = crdroid ]; then
        prepare_crdroid_sounds || return 1
    fi
    [ "$MODE" = patch ] && return 0
    ensure_chagalllte_kernel_toolchain || return 1

    [ -f build/envsetup.sh ] || { echo "Missing Android build/envsetup.sh." >&2; return 1; }
    if [ -z "${CHAGALLLTE_LUNCH:-}" ]; then
        prepare_chagalllte_product || return 1
    fi
    . build/envsetup.sh || return 1
    set +x
    source <(curl -sf https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/rbe_env.sh) >/dev/null 2>&1

    common_env_exports || return 1
    # Use the same builder on each run so Ninja can reuse its dependency log.
    export SOONG_NINJA=ninja
    export WITH_GMS=false WITH_GAPPS=false CHAGALLLTE_WITH_GAPPS=false
    # Keep existing pre-sourced RBE settings. Refresh the redactor with any
    # exports introduced by envsetup before invoking ROM commands.
    exec > >(redact_build_output) 2>&1
    echo "Building $ROM_TARGET for Samsung chagalllte ($ROM_VARIANT) with Ninja."

    local build_started=
    if [ "${CHAGALLLTE_AUTO_UPLOAD:-1}" = 1 ]; then
        build_started=$(mktemp) || return 1
        trap 'rm -f -- "$build_started"' EXIT
    fi

    # Explicit lunch or module overrides use the generic Android build path.
    if [ -n "${CHAGALLLTE_LUNCH:-}" ] || [ -n "${CHAGALLLTE_BUILD_MODULE:-}" ]; then
        lunch "${CHAGALLLTE_LUNCH:-${ROM_PREFIX}_chagalllte-${ROM_RELEASE}-${ROM_VARIANT}}" || return 1
        m "$ROM_MODULE" || return 1
    else
        case "$ROM_WRAPPER" in
            axion)
                axion chagalllte "$ROM_VARIANT" va || return 1
                ax -br || return 1 ;;
            mist)
                mistify chagalllte "$ROM_VARIANT" || return 1
                mist b || return 1 ;;
            penguinos)
                [ -x ./rom-build.sh ] || { echo "Missing ROM build wrapper." >&2; return 1; }
                ./rom-build.sh chagalllte --build-type "$ROM_VARIANT" --vanilla --module otapackage || return 1 ;;
            risingos)
                riseup chagalllte "$ROM_VARIANT" || return 1
                rise b || return 1 ;;
            *)
                lunch "${ROM_PREFIX}_chagalllte-${ROM_RELEASE}-${ROM_VARIANT}" || return 1
                if [ "$ROM_TARGET" = derpfest ] && type mka >/dev/null 2>&1; then
                    mka "$ROM_MODULE" || return 1
                else
                    m "$ROM_MODULE" || return 1
                fi ;;
        esac
    fi
    echo "Samsung build complete: out/target/product/chagalllte"
    if [ -n "$build_started" ]; then
        upload_chagalllte "$build_started" || return 1
    fi
)

if ! command -v python3 >/dev/null; then
    echo "Python 3 is required for manifest validation, vendor fixes and log redaction." >&2
    exit 1
fi
exec > >(redact_build_output) 2>&1
run_chagalllte
exit $?
