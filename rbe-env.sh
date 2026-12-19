#!/bin/bash
# BuildBuddy RBE settings used by Blossom common_env_exports(). Source from the Android root.
set +x
_chagall_rbe_root="$PWD"
if [ ! -f build/envsetup.sh ]; then
    echo "Source rbe-env.sh from the Android source root." >&2
    return 1
fi
if [ -f .rbe-credentials.env ]; then
    source ./.rbe-credentials.env || return 1
fi
if [ -z "${RBE_remote_headers:-}" ]; then
    if [ -z "${BUILDBUDDY_API_KEY:-}" ]; then
        echo "Set BUILDBUDDY_API_KEY or provide .rbe-credentials.env before enabling RBE." >&2
        return 1
    fi
    export RBE_remote_headers="x-buildbuddy-api-key=$BUILDBUDDY_API_KEY"
fi
# Build the same working-directory-fixed client used by Blossom, once per tree.
if [ ! -x prebuilts/remoteexecution-client/buildbuddyfix/rewrapper ] || \
   [ ! -x prebuilts/remoteexecution-client/buildbuddyfix/reproxy ]; then
    _chagall_rbe_setup="out/chagalllte-rbe-setup"
    if [ ! -d "$_chagall_rbe_setup/.git" ]; then
        git clone --depth=1 https://github.com/Rares6567/new_rbe_fix "$_chagall_rbe_setup" || return 1
    fi
    bash "$_chagall_rbe_setup/scripts/build_patched_reclient.sh" "$PWD" || return 1
    unset _chagall_rbe_setup
fi
export USE_RBE=1
export USE_REWRAPPER=true
export SOONG_NINJA=ninja

# 1. Parallelism & Resource Tuning
export NINJA_REMOTE_NUM_JOBS=900
export RBE_local_resource_fraction=0.85
export RBE_cas_concurrency=100
export RBE_download_buffer_size=50000

# 2. BuildBuddy Service & Auth
#export RBE_DIR="prebuilts/remoteexecution-client/buildbuddyfix"
export RBE_DIR="$_chagall_rbe_root/prebuilts/remoteexecution-client/buildbuddyfix"
export RBE_service="remote.buildbuddy.io:443"
export RBE_service_no_auth=true
export RBE_use_rpc_credentials=false
export RBE_use_unified_downloads=true
export RBE_use_unified_uploads=true

# 3. Include Scanner Dependency Cache (Eliminates local scandeps CPU bottleneck)
export RBE_enable_deps_cache=true
export RBE_deps_cache_max_mb=2048
export RBE_experimental_goma_deps_cache=true
export RBE_experimental_goma_deps_cache_size=500000

# 4. In-Memory Ramdisk for Temp Compiler Files
export TMPDIR=/dev/shm

# 5. JVM Tuning for 59 GB RAM
export _JAVA_OPTIONS="-XX:+UseParallelGC -Xms4g -Xmx16g -XX:MaxMetaspaceSize=1g"

# 6. Remote Execution Strategies (Cloud First with local fallback safety)
export RBE_CXX_EXEC_STRATEGY=remote_local_fallback
export RBE_CXX_LINKS_EXEC_STRATEGY=remote_local_fallback
export RBE_JAVAC_EXEC_STRATEGY=remote_local_fallback
export RBE_R8_EXEC_STRATEGY=remote_local_fallback
export RBE_D8_EXEC_STRATEGY=remote_local_fallback
export RBE_METALAVA_EXEC_STRATEGY=remote_local_fallback
export RBE_TURBINE_EXEC_STRATEGY=remote_local_fallback
export RBE_SIGNAPK_EXEC_STRATEGY=remote_local_fallback
export RBE_JAR_EXEC_STRATEGY=remote_local_fallback
export RBE_ZIP_EXEC_STRATEGY=remote_local_fallback

# 7. Enable RBE across all supported toolchains
export RBE_CXX=1
export RBE_CXX_LINKS=1
export RBE_JAVAC=1
export RBE_R8=1
export RBE_D8=1
export RBE_METALAVA=1
export RBE_TURBINE=1
export RBE_SIGNAPK=1
export RBE_JAR=1
export RBE_ZIP=1
export RBE_JAVA_POOL=default
export RBE_METALAVA_POOL=default
export RBE_LINT_POOL=default

export RBE_WRAPPER="$RBE_DIR/rewrapper -canonicalize_working_dir"
unset _chagall_rbe_root
