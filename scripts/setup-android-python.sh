#!/usr/bin/env bash
# Set up Android CPython for a given version.
#
# cp313: prebuilt Chaquopy Android prefix (Maven) + compile python.c from source
# cp314: prebuilt Python.org Android prefix + compile python.c from source
# cp310-312: cross-compile CPython from source with NDK r29
#
# Usage: PYVER=3.12 NDK=/tmp/android-ndk-r29 ./scripts/setup-android-python.sh
set -euo pipefail

PYVER=${PYVER:?PYVER required (e.g. 3.10)}
NDK=${NDK:?NDK required}
NDKBIN=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin
CLANG=$NDKBIN/aarch64-linux-android24-clang
PYROOT=${PYROOT:-/tmp/androidpy}
PREFIX=$PYROOT/prefix
SRC=$PYROOT/src
BUILD=$PYROOT/build
HOST_BUILD=$PYROOT/build-host

# Map short version -> full version for source tarballs
case "$PYVER" in
  3.10) PY_FULL_VER=3.10.15 ;;
  3.11) PY_FULL_VER=3.11.9 ;;
  3.12) PY_FULL_VER=3.12.10 ;;
  3.13) PY_FULL_VER=3.13.15 ;;
  3.14) PY_FULL_VER=3.14.11 ;;
  *) echo "unsupported PYVER: $PYVER" >&2; exit 1 ;;
esac

mkdir -p "$PYROOT" "$SRC" "$BUILD" "$PREFIX"

export ANDROID_NDK_HOME="$NDK"
export PATH="$NDKBIN:$PATH"

case "$PYVER" in
  3.13)
    echo "=== downloading Chaquopy Python ${PY_FULL_VER} Android prefix ==="
    curl -sSL --retry 3 --max-time 300 \
      "https://maven-central.storage-download.googleapis.com/maven2/com/chaquo/python/python/${PY_FULL_VER}/python-${PY_FULL_VER}-aarch64-linux-android.tar.gz" \
      -o "$PYROOT/py${PYVER}.tar.gz"
    tar -xzf "$PYROOT/py${PYVER}.tar.gz" -C "$PYROOT"
    # The tarball contains ./prefix/... already; ensure $PREFIX has the content
    if [ ! -d "$PREFIX/include/python3.13" ]; then
      FOUND=$(find "$PYROOT" -maxdepth 3 -name "include" -type d | head -1 | xargs dirname 2>/dev/null || true)
      if [ -n "$FOUND" ] && [ "$FOUND" != "$PREFIX" ]; then
        mv "$FOUND" "$PREFIX"
      fi
    fi
    # Prebuilt prefix: download python.c source to compile interpreter
    echo "=== downloading python.c source for ${PY_FULL_VER} ==="
    curl -sSL --retry 3 --max-time 60 \
      "https://raw.githubusercontent.com/python/cpython/v${PY_FULL_VER}/Programs/python.c" \
      -o "$SRC/python-${PY_FULL_VER}.c"
    HAVE_SOURCE=0
    PY_SRC_DIR="python${PY_FULL_VER}"
    ;;

  3.14)
    echo "=== downloading Python.org ${PY_FULL_VER} Android prefix ==="
    curl -sSL --retry 3 --max-time 300 \
      "https://www.python.org/ftp/python/${PY_FULL_VER}/python-${PY_FULL_VER}-aarch64-linux-android.tar.gz" \
      -o "$PYROOT/py${PYVER}.tar.gz"
    tar -xzf "$PYROOT/py${PYVER}.tar.gz" -C "$PYROOT"
    if [ ! -d "$PREFIX/include/python3.14" ]; then
      FOUND=$(find "$PYROOT" -maxdepth 3 -name "include" -type d | head -1 | xargs dirname 2>/dev/null || true)
      if [ -n "$FOUND" ] && [ "$FOUND" != "$PREFIX" ]; then
        mv "$FOUND" "$PREFIX"
      fi
    fi
    echo "=== downloading python.c source for ${PY_FULL_VER} ==="
    curl -sSL --retry 3 --max-time 60 \
      "https://raw.githubusercontent.com/python/cpython/v${PY_FULL_VER}/Programs/python.c" \
      -o "$SRC/python-${PY_FULL_VER}.c"
    HAVE_SOURCE=0
    PY_SRC_DIR="python${PY_FULL_VER}"
    ;;

  3.10|3.11|3.12)
    echo "=== cross-compiling CPython ${PY_FULL_VER} for Android (aarch64, API 24) ==="
    # Download CPython source
    SRC_TGZ="$PYROOT/Python-${PY_FULL_VER}.tgz"
    if [ ! -f "$SRC_TGZ" ]; then
      if ! curl -sSLf --retry 3 --max-time 600 \
        "https://www.python.org/ftp/python/${PY_FULL_VER}/Python-${PY_FULL_VER}.tgz" \
        -o "$SRC_TGZ"; then
        echo "ERROR: failed to download CPython ${PY_FULL_VER} source" >&2
        exit 1
      fi
    fi
    if [ ! -d "$SRC/Python-${PY_FULL_VER}" ]; then
      tar -xzf "$SRC_TGZ" -C "$SRC"
    fi
    # --- Build host python (needed for cross-compilation tools) ---
    if [ ! -f "$HOST_BUILD/python" ]; then
      echo "=== building host CPython ${PY_FULL_VER} ==="
      mkdir -p "$HOST_BUILD"
      cd "$HOST_BUILD"
      # _GNU_SOURCE needed for sem_clockwait (Python 3.12+ on newer glibc)
      # --without-threads to avoid sem_clockwait issues on older glibc
      CFLAGS="-D_GNU_SOURCE -Wno-error=implicit-function-declaration" \
      "$SRC/Python-${PY_FULL_VER}/configure" \
        --prefix="$PYROOT/hostpython" \
        --without-ensurepip \
        --disable-shared \
        --without-threads \
        > "$PYROOT/host-build.log" 2>&1
      make -j"$(nproc)" HOSTPYTHON=$(which python3) HOSTPGEN=$(which python3) \
        >> "$PYROOT/host-build.log" 2>&1
      make install >> "$PYROOT/host-build.log" 2>&1
    fi

    # Android does not provide these optional CPython modules/libs.
    cat > "$SRC/Python-${PY_FULL_VER}/Modules/Setup.local" <<'SETUP_LOCAL'
*disabled*
grp
_crypt
_bz2
_lzma
readline
_ctypes
SETUP_LOCAL
    for setup_file in \
      "$SRC/Python-${PY_FULL_VER}/Modules/Setup" \
      "$SRC/Python-${PY_FULL_VER}/Modules/Setup.stdlib" \
      "$SRC/Python-${PY_FULL_VER}/Modules/Setup.stdlib.in"; do
      if [ -f "$setup_file" ]; then
        sed -i -E '/^[[:space:]#]*(grp|_crypt|_bz2|_lzma|readline|_ctypes)([[:space:]#]|$)/d' "$setup_file"
      fi
    done
    PY_MODULE_SOURCES=(
      "$SRC/Python-${PY_FULL_VER}/Modules/grpmodule.c"
      "$SRC/Python-${PY_FULL_VER}/Modules/_cryptmodule.c"
      "$SRC/Python-${PY_FULL_VER}/Modules/_bz2module.c"
      "$SRC/Python-${PY_FULL_VER}/Modules/_lzmamodule.c"
      "$SRC/Python-${PY_FULL_VER}/Modules/readline.c"
    )
    for module_source in "${PY_MODULE_SOURCES[@]}"; do
      if [ -f "$module_source" ] && ! grep -q "Android: module disabled" "$module_source"; then
        { printf '/* Android: module disabled */\n#if 0\n'; cat "$module_source"; printf '\n#endif\n'; } > "$module_source.tmp"
        mv "$module_source.tmp" "$module_source"
      fi
    done
    if [ -d "$SRC/Python-${PY_FULL_VER}/Modules/_ctypes" ]; then
      while IFS= read -r -d '' module_source; do
        if ! grep -q "Android: module disabled" "$module_source"; then
          { printf '/* Android: module disabled */\n#if 0\n'; cat "$module_source"; printf '\n#endif\n'; } > "$module_source.tmp"
          mv "$module_source.tmp" "$module_source"
        fi
      done < <(find "$SRC/Python-${PY_FULL_VER}/Modules/_ctypes" -name '*.c' -print0)
    fi

    # --- Cross-configure for Android ---
    cd "$BUILD"
    echo "=== cross-configuring CPython ${PY_FULL_VER} for Android ==="
    HOST_TRIPLET=$(gcc -dumpmachine)
    export READELF="$NDKBIN/llvm-readelf"
    export STRIP="$NDKBIN/llvm-strip"
    BUILD_PYTHON_ARGS=()
    if [ "$PYVER" != "3.10" ]; then
      BUILD_PYTHON_ARGS+=(--with-build-python="$PYROOT/hostpython/bin/python3")
    fi
    PATH="$PYROOT/hostpython/bin:$PATH" \
    CFLAGS="-O3 -fPIC -mcpu=cortex-a53" \
    CXXFLAGS="-O3 -fPIC -mcpu=cortex-a53" \
    LDFLAGS="-fPIC -Wl,--allow-shlib-undefined" \
    ac_cv_file__dev_ptmx=yes \
    ac_cv_file__dev_ptc=no \
    ac_cv_buggy_getaddrinfo=no \
    ac_cv_header_bzlib_h=no \
    ac_cv_lib_bz2_BZ2_bzCompressInit=no \
    ac_cv_header_lzma_h=no \
    ac_cv_lib_lzma_lzma_version_number=no \
    ac_cv_header_readline_readline_h=no \
    ac_cv_lib_readline_readline=no \
    ac_cv_func_setgrent=no \
    ac_cv_func_getgrent=no \
    ac_cv_func_endgrent=no \
    "$SRC/Python-${PY_FULL_VER}/configure" \
      --host=aarch64-linux-android \
      --build="$HOST_TRIPLET" \
      --prefix="$PREFIX" \
      CC="$CLANG" CXX="$NDKBIN/aarch64-linux-android24-clang++" \
      AR=$NDKBIN/llvm-ar RANLIB=$NDKBIN/llvm-ranlib \
      --enable-shared \
      --disable-ipv6 \
      --without-ensurepip \
      --disable-test-modules \
      "${BUILD_PYTHON_ARGS[@]}" \
      > "$PYROOT/configure.log" 2>&1
    sed -i 's/ -lbz2//g; s/ -llzma//g' "$BUILD/Makefile"

    echo "=== building libpython ${PY_FULL_VER} for Android ==="
    PATH="$PYROOT/hostpython/bin:$PATH" make -j"$(nproc)" "libpython${PYVER}.so" SHAREDMODS= \
      HOSTPYTHON="$PYROOT/hostpython/bin/python3" \
      HOSTPGEN="$PYROOT/hostpython/bin/python3" \
      >> "$PYROOT/build.log" 2>&1
    sed -i 's/ -lbz2//g; s/ -llzma//g' "$BUILD/Makefile"

    echo "=== cross-building CPython ${PY_FULL_VER} for Android ==="
    PATH="$PYROOT/hostpython/bin:$PATH" make -j"$(nproc)" \
      SHAREDMODS= \
      HOSTPYTHON="$PYROOT/hostpython/bin/python3" \
      HOSTPGEN="$PYROOT/hostpython/bin/python3" \
      >> "$PYROOT/build.log" 2>&1

    echo "=== installing CPython ${PY_FULL_VER} to prefix ==="
    PATH="$PYROOT/hostpython/bin:$PATH" make install \
      SHAREDMODS= \
      HOSTPYTHON="$PYROOT/hostpython/bin/python3" \
      HOSTPGEN="$PYROOT/hostpython/bin/python3" \
      > "$PYROOT/install.log" 2>&1
    HAVE_SOURCE=1
    PY_SRC_DIR="Python-${PY_FULL_VER}"
    ;;
esac

# --- Find the actual python directory name in the prefix ---
# Prebuilt prefixes use minor version dir (python3.14), cross-built use full (python3.11.9)
PY_DIR=$(ls -d "$PREFIX/lib/python${PY_FULL_VER}"* 2>/dev/null | head -1 \
         || ls -d "$PREFIX/lib/python$(echo "$PY_FULL_VER" | cut -d. -f1-2)"* 2>/dev/null | head -1 \
         || echo "$PREFIX/lib/python$(echo "$PY_FULL_VER" | cut -d. -f1-2)")
PY_FULL=$(basename "$PY_DIR")
PY_MINOR=$(echo "$PY_FULL_VER" | cut -d. -f1-2)

echo "=== compiling python interpreter for ${PY_FULL_VER} (dir=$PY_FULL) ==="
mkdir -p "$PREFIX/bin"
PY_C="$SRC/python-${PY_FULL_VER}.c"
if [ ! -f "$PY_C" ]; then
  # Cross-compiled from source: python.c is inside the source tree
  PY_C="$SRC/${PY_SRC_DIR}/Programs/python.c"
fi
$CLANG -O2 \
  -I"$PREFIX/include/python${PY_MINOR}" \
  "$PY_C" \
  -L"$PREFIX/lib" -lpython"${PY_MINOR}" \
  -Wl,-rpath,'$ORIGIN/../lib' \
  -o "$PREFIX/bin/$PY_FULL"

# Symlink python3 -> python3.Y for convenience
ln -sf "$PY_FULL" "$PREFIX/bin/python3" 2>/dev/null || true

# --- Patch sysconfig ANDROID_API_LEVEL to 24 ---
SYS=$(find "$PREFIX/lib" -name "_sysconfigdata*android*.py" | head -1)
if [ -n "$SYS" ]; then
  echo "=== patching ANDROID_API_LEVEL to 24 in $SYS ==="
  sed -i "s/'ANDROID_API_LEVEL': [0-9]*/'ANDROID_API_LEVEL': 24/" "$SYS"
fi

echo "=== Android Python ${PY_FULL_VER} ready at $PREFIX ==="
echo "PREFIX=$PREFIX" >> "$GITHUB_OUTPUT"
echo "PY_FULL=$PY_FULL" >> "$GITHUB_OUTPUT"
