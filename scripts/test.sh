#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -L build || -L build/tests ]]; then
    echo "테스트 임시 폴더는 프로젝트의 build/tests 아래에 있어야 합니다." >&2
    exit 1
fi
scripts/build.sh --product inotch
export INOTCH_TEST_CLI="$(scripts/build.sh --show-bin-path)/inotch"
mkdir -p build/tests
run_dir="$(mktemp -d "$PWD/build/tests/run-XXXXXX")"
export INOTCH_TEST_ROOT="$run_dir"
if scripts/spm.sh test --enable-swift-testing --disable-xctest "$@"; then
    rm -r -- "$run_dir"
else
    status=$?
    echo "테스트 실패 · 재현용 임시 폴더 $run_dir" >&2
    exit "$status"
fi

