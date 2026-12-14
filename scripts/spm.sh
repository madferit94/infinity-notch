#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/{module-cache,cache,config,security,tmp}
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
cmd="$1"
shift
exec swift "$cmd" --disable-sandbox --scratch-path build/spm --cache-path build/cache --config-path build/config --security-path build/security --manifest-cache local "$@"

