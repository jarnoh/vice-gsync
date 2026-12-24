#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
deps=$root/vice/out/koko
export VICE_KOKO_PRESET="$deps/1084.slangp"
export PATH="$deps:$PATH"
exec "$deps/x64sc.exe" -directory "$root/vice/data" -VICIIfilter 3 -VICIIcrtshadersvideo "$@"
