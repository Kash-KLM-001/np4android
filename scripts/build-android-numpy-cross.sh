#!/usr/bin/env bash
# Cross-build NumPy wheel for Android arm64/API 24 using host Linux Python
# + meson cross-compilation. Does NOT require running the Android python binary.
#
# Usage: PYVER=3.12 NDK=/tmp/android-ndk-r29 NDKBIN=... PYROOT=/tmp/androidpy ./scripts/build-android-numpy-cross.sh
set -euo pipefail

PYVER=${PYVER:?PYVER required (e.g. 3.12)}
NDK=${NDK:?NDK required}
NDKBIN=${NDKBIN:-$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin}
PYROOT=${PYROOT:-/tmp/androidpy}
PREFIX=$PYROOT/prefix
PY_MINOR=$(echo "$PYVER" | cut -d. -f1-2)   # e.g. 3.12
OUT=/tmp/androidpy/output
WORKSPACE=${GITHUB_WORKSPACE:-/root/project-cv2-abi3-android}

mkdir -p "$OUT"

export PYTHONHOME=$PREFIX
export LD_LIBRARY_PATH=$PREFIX/lib
export CC=$NDKBIN/aarch64-linux-android24-clang
export CXX=$NDKBIN/aarch64-linux-android24-clang++
export AR=$NDKBIN/llvm-ar
export RANLIB=$NDKBIN/llvm-ranlib
export STRIP=$NDKBIN/llvm-strip
export LDFLAGS="-L$PREFIX/lib -lpython$PY_MINOR"

# Find the actual pythonXY directory inside the prefix (minor or full version)
PY_DIR=$(ls -d "$PREFIX/lib/python$PY_MINOR" 2>/dev/null | head -1 \
         || ls -d "$PREFIX/lib/python$PY_MINOR."* 2>/dev/null | head -1 \
         || ls -d "$PREFIX/lib/python${PYVER}"* 2>/dev/null | head -1 \
         || echo "$PREFIX/lib/python$PY_MINOR")
PY_FULL=$(basename "$PY_DIR")

# Include dir uses minor version (python3.12), not full (python3.12.10)
export CFLAGS="-I$PREFIX/include/python$PY_MINOR -O2"
export CXXFLAGS="-I$PREFIX/include/python$PY_MINOR -O2"
export CPPFLAGS="-I$PREFIX/include/python$PY_MINOR"

export PATH="$PREFIX/bin:/usr/bin:$PATH"

# Pick numpy version: cp310/311 use 2.0.0, cp312+ uses 2.5.5
case "$PY_MINOR" in
  3.10|3.11) NPVER=2.0.0 ;;
  *) NPVER=2.5.5 ;;
esac

# --- Host Python (Linux) for running meson-python ---
HOST_PYTHON=$(command -v python3 || command -v python)

# --- Install pip + build deps in host Python ---
echo "=== installing build deps in host Python ==="
"$HOST_PYTHON" -m pip install --no-cache-dir --disable-pip-version-check -q \
  meson-python cython packaging pyproject-metadata 2>&1 | tail -3 || true

# --- Download NumPy source ---
NP_SRC=/tmp/androidpy/numpy-src
NP_TARBALL=/tmp/androidpy/numpy-$NPVER.tar.gz
mkdir -p "$NP_SRC"
if [ ! -f "$NP_TARBALL" ]; then
  echo "=== downloading NumPy $NPVER ==="
  curl -sSL --retry 3 --max-time 600 \
    "https://files.pythonhosted.org/packages/source/n/numpy/numpy-$NPVER.tar.gz" \
    -o "$NP_TARBALL"
fi
if [ ! -d "$NP_SRC/numpy-$NPVER" ]; then
  tar -xzf "$NP_TARBALL" -C "$NP_SRC"
fi

# --- Cross-build OpenBLAS for Android ---
OBLIB=/tmp/androidpy/openblas-android/libopenblas.so
OBLIB_DIR=/tmp/androidpy/openblas-android
mkdir -p "$OBLIB_DIR"
if [ ! -f "$OBLIB" ]; then
  echo "=== cross-building OpenBLAS for Android ==="
  OB_SRC=$(find /tmp/androidpy -maxdepth 2 -name "OpenBLAS-*" -type d 2>/dev/null | head -1 || true)
  if [ -z "$OB_SRC" ]; then
    if ! curl -sSLf --retry 3 --max-time 600 \
      "https://github.com/xianyi/OpenBLAS/archive/refs/tags/v0.3.29.tar.gz" \
      -o /tmp/androidpy/openblas.tgz; then
      echo "=== WARNING: OpenBLAS download failed, will build without bundled OpenBLAS ==="
    else
      mkdir -p /tmp/androidpy/obsrc
      tar -xzf /tmp/androidpy/openblas.tgz -C /tmp/androidpy/obsrc
      OB_SRC=$(find /tmp/androidpy/obsrc -maxdepth 1 -name "OpenBLAS-*" -type d | head -1)
    fi
  fi
  if [ -n "$OB_SRC" ] && [ -d "$OB_SRC" ]; then
    cd "$OB_SRC"
    make clean >/dev/null 2>&1 || true
    make HOSTCC=gcc \
      CC="$NDKBIN/aarch64-linux-android24-clang" \
      CXX="$NDKBIN/aarch64-linux-android24-clang++" \
      FC= \
      CROSS=aarch64-linux-android- \
      TARGET=ARMV8 \
      NO_LAPACK=1 \
      -j"$(nproc)" > "$PYROOT/openblas-build.log" 2>&1 || true
    if [ -f libopenblas.so ]; then
      cp -v libopenblas.so "$OBLIB"
      echo "=== OpenBLAS built: $(wc -c < "$OBLIB") bytes ==="
    else
      echo "=== WARNING: OpenBLAS build failed, see $PYROOT/openblas-build.log ==="
    fi
  fi
fi

# Locate libc++_shared.so from the NDK
LIBCXX_SHARED=$(find "$NDK" -name "libc++_shared.so" -path "*aarch64-linux-android*" 2>/dev/null | head -1 || true)
if [ -z "$LIBCXX_SHARED" ]; then
  LIBCXX_SHARED=$(find "$NDK" -name "libc++_shared.so" 2>/dev/null | head -1 || true)
fi

# --- Create meson cross file for Android ---
CROSS_FILE=$PYROOT/android-aarch64-cross.txt
cat > "$CROSS_FILE" << CROSS_EOF
[binaries]
c = '$NDKBIN/aarch64-linux-android24-clang'
cpp = '$NDKBIN/aarch64-linux-android24-clang++'
ar = '$NDKBIN/llvm-ar'
ranlib = '$NDKBIN/llvm-ranlib'
strip = '$NDKBIN/llvm-strip'
pkgconfig = 'pkg-config'

[host_machine]
system = 'android'
cpu = 'aarch64'
cpu_family = 'aarch64'
endian = 'little'

[properties]
c_args = ['-I$PREFIX/include/python$PY_MINOR', '-O2']
cpp_args = ['-I$PREFIX/include/python$PY_MINOR', '-O2']
c_link_args = ['-L$PREFIX/lib', '-lpython$PY_MINOR']
cpp_link_args = ['-L$PREFIX/lib', '-lpython$PY_MINOR']
CROSS_EOF

# --- Build NumPy wheel via cross-compilation ---
echo "=== cross-building NumPy $NPVER wheel for Android (Python $PY_MINOR) ==="
cd "$NP_SRC/numpy-$NPVER"
rm -rf .mesonpy-* builddir
mkdir -p "$OUT"

# meson-python cross-compilation: use MESON_CROSS_FILE to target Android
export MESON_CROSS_FILE="$CROSS_FILE"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"

"$HOST_PYTHON" -m pip wheel . --no-build-isolation --no-deps -w "$OUT" \
    --config-settings=setup-args=-Dallow-noblas=true \
    --config-settings=setup-args=--cross-file="$CROSS_FILE" \
    > "$PYROOT/numpy-build.log" 2>&1

WHL=$(ls -t "$OUT"/numpy-*.whl 2>/dev/null | head -1)
if [ -z "$WHL" ]; then
  echo "=== NumPy cross-build failed, tail of log ==="
  tail -60 "$PYROOT/numpy-build.log"
  exit 1
fi
echo "=== built wheel: $WHL ==="

# --- Bundle OpenBLAS + libc++_shared and patch RUNPATH ---
BUNDLE_DIR=/tmp/androidpy/bundle
rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR"
cd "$BUNDLE_DIR"
unzip -q "$WHL"

LIBS_DIR="$BUNDLE_DIR/numpy.libs"
mkdir -p "$LIBS_DIR"
if [ -f "$OBLIB" ]; then
  cp -v "$OBLIB" "$LIBS_DIR/"
fi
if [ -n "$LIBCXX_SHARED" ] && [ -f "$LIBCXX_SHARED" ]; then
  cp -v "$LIBCXX_SHARED" "$LIBS_DIR/"
fi

# Ensure patchelf is available
PATCHELF=$(which patchelf 2>/dev/null || true)
if [ -z "$PATCHELF" ]; then
  apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq patchelf >/dev/null 2>&1 || true
  PATCHELF=$(which patchelf || true)
fi

COUNT=0
for f in $(find "$BUNDLE_DIR/numpy" -name "*.so" | sort); do
  rel=$(python3 -c "import os; print(os.path.relpath('$LIBS_DIR', os.path.dirname('$f')))")
  if [ -n "$PATCHELF" ]; then
    "$PATCHELF" --set-rpath "\$ORIGIN/$rel" "$f"
    COUNT=$((COUNT+1))
  fi
done
echo "=== patched RUNPATH on $COUNT shared objects ==="

# Repack wheel with updated RECORD
RECORD_PATH=$(find "$BUNDLE_DIR" -name "RECORD" | head -1 || true)
RECORD_NAME=""
if [ -n "$RECORD_PATH" ]; then
  RECORD_NAME=$(echo "$RECORD_PATH" | sed "s|$BUNDLE_DIR/||")
fi

REPACKED="$OUT/numpy-repacked.whl"
python3 - "$BUNDLE_DIR" "$REPACKED" "$RECORD_NAME" <<'PYEOF'
import base64, csv, hashlib, io, os, sys, zipfile

stage = sys.argv[1]
tmp = sys.argv[2]
record_name = sys.argv[3]

rows = []
with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    for root, _, files in os.walk(stage):
        for name in sorted(files):
            path = os.path.join(root, name)
            arc = os.path.relpath(path, stage).replace(os.sep, "/")
            if arc == record_name:
                continue
            data = open(path, "rb").read()
            zi = zipfile.ZipInfo(arc, date_time=(2026, 12, 13, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = 0o644 << 16
            zout.writestr(zi, data)
            h = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
            rows.append((arc, f"sha256={h}", str(len(data))))
    rows.append((record_name, "", ""))
    buf = io.StringIO()
    csv.writer(buf, lineterminator="\n").writerows(rows)
    zout.writestr(record_name, buf.getvalue())

print("repacked wheel ->", tmp)
PYEOF

# Final wheel name: np4android-NPVER-cpXY-cpXY-android_24_arm64_v8a.whl
CP_TAG="cp${PY_MINOR//.}"
FINAL_WHL="$OUT/np4android-$NPVER-$CP_TAG-$CP_TAG-android_24_arm64_v8a.whl"
cp -v "$REPACKED" "$FINAL_WHL"

echo "=== final wheel: $FINAL_WHL ==="
ls -lh "$FINAL_WHL"

# Copy to workspace output
mkdir -p "$WORKSPACE/output"
cp -v "$FINAL_WHL" "$WORKSPACE/output/"
echo "=== done: $(basename "$FINAL_WHL") ==="
