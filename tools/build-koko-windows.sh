#!/bin/bash
# Windows (MSYS2 / MinGW64, DirectX 11) build with librashader + koko-aio.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/vice"
[[ -x configure ]] || ./autogen.sh
deps=$PWD/out/koko
build=$PWD/out/windows-koko
mkdir -p "$deps" "$build"
cd "$deps"

if [[ ! -f libra-win.zip ]]; then
    curl -fL https://github.com/SnowflakePowered/librashader/releases/download/librashader-v0.12.0/librashader-x86_64-windows-v0.12.0-optimized.zip -o libra-win.zip.tmp
    mv libra-win.zip.tmp libra-win.zip
fi
unzip -oq libra-win.zip

revision=d31ad43fa5f8610720389267af7d8e77691c51bb
if [[ ! -d koko ]]; then
    git init -q koko
    git -C koko fetch --depth 1 https://github.com/kokoko3k/koko-aio-slang "$revision"
    git -C koko checkout -q --detach FETCH_HEAD
fi
[[ $(git -C koko rev-parse HEAD) == "$revision" ]] || { echo 'Unexpected koko-aio revision' >&2; exit 1; }
"$root/tools/write-koko-presets.sh" "$deps"

cd "$build"
if [[ ! -f Makefile ]]; then
    ../../configure --enable-gtk3ui --with-fastsid --enable-koko CPPFLAGS="-I$deps"
fi
if ! grep -q '^LIBS += .*librashader' src/Makefile; then
    if [[ -f "$deps/librashader.dll.lib" ]]; then
        echo "LIBS += $deps/librashader.dll.lib" >> src/Makefile
    elif [[ -f "$deps/librashader.lib" ]]; then
        echo "LIBS += $deps/librashader.lib" >> src/Makefile
    else
        echo "LIBS += -L$deps -llibrashader" >> src/Makefile
    fi
fi
make -C src -j"$(nproc)"
cp src/x64sc.exe "$deps/x64sc.exe"
