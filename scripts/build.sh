#!/bin/bash
set -euo pipefail
exec "$(dirname "$0")/spm.sh" build "$@"

