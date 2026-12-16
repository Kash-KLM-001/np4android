# np4android

NumPy wheels for Android arm64-v8a, API 24+ (Android 7+), built with the Android NDK r29.

## What this is

`np4android` is a NumPy distribution built specifically for Android Python runtimes (Pydroid, Chaquopy, python.org Android builds, etc.). Standard PyPI `numpy` wheels do not target Android, so this project provides Android-tagged wheels:

```
np4android-2.5.5-cp313-cp313-android_24_arm64_v8a.whl
np4android-2.5.5-cp314-cp314-android_24_arm64_v8a.whl
```

## Supported versions

| NumPy | Python | Wheel tag |
|-------|--------|-----------|
| 2.0.0 | cp310 | `android_24_arm64_v8a` |
| 2.0.0 | cp311 | `android_24_arm64_v8a` |
| 2.5.5 | cp312 | `android_24_arm64_v8a` |
| 2.5.5 | cp313 | `android_24_arm64_v8a` |
| 2.5.5 | cp314 | `android_24_arm64_v8a` |

## Install

On Pydroid / Android, use `--platform` and `--no-deps` (Android wheels are not on the default PyPI index for `numpy`):

```bash
pip install --platform android_24_arm64_v8a \
  --no-deps --only-binary=:all: \
  --target <site-packages> \
  np4android-2.5.5-cp313-cp313-android_24_arm64_v8a.whl
```

Each wheel bundles `libopenblas.so` and `libc++_shared.so` with `RUNPATH=$ORIGIN/../../numpy.libs`, so no Termux or system library path is needed at runtime.

## Build

Wheels are built via GitHub Actions (`.github/workflows/build-android-numpy.yml`) which cross-compiles CPython for Android (cp310–cp312) and builds NumPy against it. Releases are published to PyPI as `np4android`.

## OpenCV

OpenCV's `opencv-python-android` wheel declares `Requires-Dist: numpy>=1.25`. PEP 508 cannot express "numpy OR np4android", so install both with `--no-deps` on Android:

```bash
pip install --platform android_24_arm64_v8a --no-deps --only-binary=:all: \
  opencv_python_android-4.10.0-cp38-abi3-android_24_arm64_v8a.whl \
  np4android-2.5.5-cp313-cp313-android_24_arm64_v8a.whl
```

## Publishing

Publish to PyPI requires a `PYPI_API_TOKEN` secret in the repository settings scoped to the `np4android` project.
