#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
deps=$root/vice/out/koko
export VICE_KOKO_PRESET="$deps/1084.slangp"
export LD_LIBRARY_PATH="$deps${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$deps/x64sc" -directory "$root/vice/data" -VICIIfilter 3 -VICIIcrtshadersvideo "$@"
