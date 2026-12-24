#!/bin/bash
# Linux (OpenGL) build with librashader + koko-aio.
# Builds librashader v0.12.0 via cargo unless LIBRA_DIR already provides
# librashader.h and liblibrashader.so / liblibrashader.a.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/vice"
[[ $(uname -s) == 'Linux' ]] || { echo 'Requires Linux' >&2; exit 1; }
[[ -x configure ]] || ./autogen.sh
deps=$PWD/out/koko
build=$PWD/out/linux-koko
mkdir -p "$deps" "$build"
cd "$deps"

if [[ -n "${LIBRA_DIR:-}" ]]; then
    cp "$LIBRA_DIR/librashader.h" "$deps/"
    cp "$LIBRA_DIR"/liblibrashader.* "$deps/"
elif [[ ! -f librashader.h ]] || { [[ ! -f liblibrashader.so ]] && [[ ! -f liblibrashader.a ]]; }; then
    command -v cargo >/dev/null || { echo 'Install Rust/cargo or set LIBRA_DIR with prebuilt librashader' >&2; exit 1; }
    if [[ ! -d librashader-src ]]; then
        git clone --depth 1 --branch librashader-v0.12.0 https://github.com/SnowflakePowered/librashader librashader-src
    fi
    (cd librashader-src && cargo run -p librashader-build-package -- --profile optimized)
    cp librashader-src/target/optimized/librashader.h "$deps/"
    cp librashader-src/target/optimized/liblibrashader.* "$deps/"
fi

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
if [[ -f "$deps/liblibrashader.so" ]]; then
    lib_flags="-L$deps -Wl,-rpath,$deps -llibrashader"
else
    lib_flags="$deps/liblibrashader.a -lstdc++ -ldl -lm -lpthread"
fi
if ! grep -q '^LIBS += .*librashader' src/Makefile; then
    echo "LIBS += $lib_flags" >> src/Makefile
fi
make -C src -j"$(nproc)"
cp src/x64sc "$deps/x64sc"
