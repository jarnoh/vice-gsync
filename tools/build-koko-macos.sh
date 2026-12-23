#!/bin/bash
# Apple Silicon prototype. Keep third-party assets and binaries out of the source tree.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/vice"
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Requires Apple Silicon macOS' >&2; exit 1; }
[[ -x configure ]] || ./autogen.sh
deps=$PWD/out/koko
build=$PWD/out/macos-koko
mkdir -p "$deps" "$build"
cd "$deps"
if [[ ! -f libra.zip ]]; then
    curl -fL https://github.com/SnowflakePowered/librashader/releases/download/librashader-v0.12.0/librashader-aarch64-macos-v0.12.0-optimized.zip -o libra.zip.tmp
    mv libra.zip.tmp libra.zip
fi
echo '49808004a4904f6a99e0231092dcfdfe52b7b61f68430a4c9f1e165749c4c90e  libra.zip' | shasum -a 256 -c -
unzip -oq libra.zip librashader.a librashader.h
revision=d31ad43fa5f8610720389267af7d8e77691c51bb
if [[ ! -d koko ]]; then
    git init -q koko
    git -C koko fetch --depth 1 https://github.com/kokoko3k/koko-aio-slang "$revision"
    git -C koko checkout -q --detach FETCH_HEAD
fi
[[ $(git -C koko rev-parse HEAD) == "$revision" ]] || { echo 'Unexpected koko-aio revision' >&2; exit 1; }
cp "$root/tools/vice-1084s.slangp" 1084.slangp
cd "$build"
if [[ ! -f Makefile ]]; then
    ../../configure --enable-gtk3ui --with-fastsid CPPFLAGS="-I$deps -DVICE_LIBRA"
fi
# Keep the static archive out of recursive library builds (especially reSIDfp).
if ! grep -q '^LIBS += .*librashader.a' src/Makefile; then
    echo "LIBS += $deps/librashader.a -lc++ -liconv" >> src/Makefile
fi
make -C src -j"$(sysctl -n hw.logicalcpu)"
cp src/x64sc "$deps/x64sc"
