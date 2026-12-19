#!/bin/bash
set +x
set -e
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
# Preserve the synced source and local build fixes unless sync is requested.
export CHAGALLLTE_SKIP_SYNC="${CHAGALLLTE_SKIP_SYNC:-1}"
exec bash ./cc.sh crdroid "$@"
