#!/usr/bin/env bash
# Set up Android CPython for a given version.
#
# cp313: prebuilt Chaquopy Android prefix (Maven)
# cp314: prebuilt Python.org Android prefix
# cp310-312: cross-compile CPython from source with NDK r29
#
# Usage: PYVER=3.12 NDK=/tmp/android-ndk-r29 ./scripts/setup-android-python.sh
set -euo pipefail

PYVER=${PYVER:?PYVER required (e.g. 3.10)}
NDK=${NDK:?NDK required}
NDKBIN=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin
CLANG=$NDKBIN/aarch64-linux-android24-clang
PYROOT=/tmp/androidpy
PREFIX=$PYROOT/prefix
SRC=$PYROOT/src
BUILD=$PYROOT/build
HOST_BUILD=$PYROOT/build-host

mkdir -p "$PYROOT" "$SRC" "$BUILD" "$PREFIX"

export ANDROID_NDK_HOME="$NDK"
export PATH="$NDKBIN:$PATH"

case "$PYVER" in
  3.13)
    echo "=== downloading Chaquopy Python 3.13.15 Android prefix ==="
    curl -sSL --retry 3 --max-time 300 \
      "https://maven-central.storage-download.googleapis.com/maven2/com/chaquo/python/python/3.13.15/python-3.13.15-aarch64-linux-android.tar.gz" \
      -o "$PYROOT/py313.tar.gz"
    tar -xzf "$PYROOT/py313.tar.gz" -C "$PYROOT"
    # The tarball contains ./prefix/... already
    if [ ! -d "$PREFIX/include/python3.13" ]; then
      FOUND=$(find "$PYROOT" -maxdepth 3 -name "include" -type d | head -1 | xargs dirname 2>/dev/null || true)
      if [ -n "$FOUND" ] && [ "$FOUND" != "$PREFIX" ]; then
        mv "$FOUND" "$PREFIX"
      fi
    fi
    # Prebuilt prefix: skip python.c compilation
    HAVE_SOURCE=0
    ;;

  3.14)
    echo "=== downloading Python.org 3.14.11 Android prefix ==="
    curl -sSL --retry 3 --max-time 300 \
      "https://www.python.org/ftp/python/3.14.11/python-3.14.11-aarch64-linux-android.tar.gz" \
      -o "$PYROOT/py314.tar.gz"
    tar -xzf "$PYROOT/py314.tar.gz" -C "$PYROOT"
    if [ ! -d "$PREFIX/include/python3.14" ]; then
      FOUND=$(find "$PYROOT" -maxdepth 3 -name "include" -type d | head -1 | xargs dirname 2>/dev/null || true)
      if [ -n "$FOUND" ] && [ "$FOUND" != "$PREFIX" ]; then
        mv "$FOUND" "$PREFIX"
      fi
    fi
    # Prebuilt prefix: skip python.c compilation
    HAVE_SOURCE=0
    ;;

  3.10|3.11|3.12)
    echo "=== cross-compiling CPython $PYVER for Android (aarch64, API 24) ==="
    # Download CPython source
    SRC_TGZ="$PYROOT/Python-$PYVER.tgz"
    if [ ! -f "$SRC_TGZ" ]; then
      if ! curl -sSLf --retry 3 --max-time 600 \
        "https://www.python.org/ftp/python/$PYVER/Python-$PYVER.tgz" \
        -o "$SRC_TGZ"; then
        echo "ERROR: failed to download CPython $PYVER source" >&2
        exit 1
      fi
    fi
    if [ ! -d "$SRC/Python-$PYVER" ]; then
      tar -xzf "$SRC_TGZ" -C "$SRC"
    fi

    # --- Build host python (needed for cross-compilation tools) ---
    if [ ! -f "$HOST_BUILD/python" ]; then
      echo "=== building host CPython $PYVER ==="
      mkdir -p "$HOST_BUILD"
      cd "$HOST_BUILD"
      "$SRC/Python-$PYVER/configure" \
        --prefix="$PYROOT/hostpython" \
        --without-ensurepip \
        --disable-shared \
        > "$PYROOT/host-build.log" 2>&1
      make -j"$(nproc)" HOSTPYTHON=$(which python3) HOSTPGEN=$(which python3) \
        >> "$PYROOT/host-build.log" 2>&1
    fi

    # --- Cross-configure for Android ---
    cd "$BUILD"
    echo "=== cross-configuring CPython $PYVER for Android ==="
    HOST_TRIPLET=$(gcc -dumpmachine)
    "$SRC/Python-$PYVER/configure" \
      --host=aarch64-linux-android \
      --build="$HOST_TRIPLET" \
      --prefix="$PREFIX" \
      CC="$CLANG" CXX="$NDKBIN/aarch64-linux-android24-clang++" \
      AR=$NDKBIN/llvm-ar RANLIB=$NDKBIN/llvm-ranlib \
      --enable-shared \
      --disable-ipv6 \
      --without-ensurepip \
      --disable-test-modules \
      ac_cv_file__dev_ptmx=no \
      ac_cv_file__dev_ptc=no \
      > "$PYROOT/configure.log" 2>&1

    echo "=== cross-building CPython $PYVER for Android ==="
    make -j"$(nproc)" \
      HOSTPYTHON="$PYROOT/hostpython/bin/python" \
      HOSTPGEN="$PYROOT/hostpython/bin/python" \
      > "$PYROOT/build.log" 2>&1

    echo "=== installing CPython $PYVER to prefix ==="
    make install \
      HOSTPYTHON="$PYROOT/hostpython/bin/python" \
      HOSTPGEN="$PYROOT/hostpython/bin/python" \
      > "$PYROOT/install.log" 2>&1
    HAVE_SOURCE=1
    ;;

  *)
    echo "unsupported PYVER: $PYVER" >&2
    exit 1
    ;;
esac

# --- Compile the `python` interpreter binary against libpython (only if source available) ---
PY_MINOR=$(echo "$PYVER" | cut -d. -f1-2)
PY_DIR=$(ls -d "$PREFIX/lib/python$PY_MINOR."* 2>/dev/null | head -1 || echo "$PREFIX/lib/python$PY_MINOR")
PY_FULL=$(basename "$PY_DIR")

if [ "${HAVE_SOURCE:-0}" = "1" ] && [ -f "$SRC/Python-$PYVER/Programs/python.c" ]; then
  PY_LIB_NAME=$(basename "$PY_DIR" | sed 's/python//')
  echo "=== compiling python interpreter for $PYVER ==="
  $CLANG -O2 \
    -I"$PREFIX/include/$PY_FULL" \
    "$SRC/Python-$PYVER/Programs/python.c" \
    -L"$PREFIX/lib" -lpython"$PY_MINOR" \
    -Wl,-rpath,'$ORIGIN/../lib' \
    -o "$PREFIX/bin/$PY_FULL"
else
  echo "=== prebuilt prefix: interpreter already present, skipping python.c compile ==="
fi

# Symlink python3 -> python3.Y for convenience
ln -sf "$PY_FULL" "$PREFIX/bin/python3" 2>/dev/null || true

# --- Patch sysconfig ANDROID_API_LEVEL to 24 ---
SYS=$(find "$PREFIX/lib" -name "_sysconfigdata*android*.py" | head -1)
if [ -n "$SYS" ]; then
  echo "=== patching ANDROID_API_LEVEL to 24 in $SYS ==="
  sed -i "s/'ANDROID_API_LEVEL': [0-9]*/'ANDROID_API_LEVEL': 24/" "$SYS"
fi

echo "=== Android Python $PYVER ready at $PREFIX ==="
echo "PREFIX=$PREFIX" >> "$GITHUB_OUTPUT"
echo "PY_FULL=$PY_FULL" >> "$GITHUB_OUTPUT"
