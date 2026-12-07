#!/usr/bin/env bash
# Builds the unified SUNDIALS shared and static libraries for a single target
# using CMakeLists.unified.txt and copies the finished artifacts into <out-dir>
# under their release filenames (e.g. libsundials-linux-x64.so and
# libsundials-linux-x64.a, libsundials-macos-arm64.dylib and
# libsundials-macos-arm64.a, sundials-windows-x64.dll and
# sundials-windows-x64.lib). hook/link.dart links the position-independent
# static library into a shared library with only the functions an application
# uses.
#
# Usage:
#   build_sundials.sh <sundials-src-dir> <out-dir> <target-key> [cmake-args...]
#
# Environment:
#   STRIP   optional strip binary (e.g. llvm-strip from Android NDK)
set -euo pipefail

src_dir="$(cd "$1" && pwd)"
out_dir="$2"
target_key="$3"
shift 3

mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Stage a clean temporary CMake source + build directory so CMakeLists.txt
# is self-contained and never pollutes the repo or source tree.
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
cmake_src="$work_dir/cmake_src"
build_dir="$work_dir/build"
mkdir -p "$cmake_src" "$build_dir"
cp "$script_dir/CMakeLists.unified.txt" "$cmake_src/CMakeLists.txt"

# Use Ninja by default when available unless the caller explicitly passed -G.
has_generator=0
for arg in "$@"; do
  if [[ "$arg" == "-G" || "$arg" == -G* ]]; then
    has_generator=1
    break
  fi
done

cmake_args=(
  -S "$cmake_src"
  -B "$build_dir"
  -DCMAKE_BUILD_TYPE=Release
  "-DSUNDIALS_SOURCE_DIR=$src_dir"
)
if [[ "$has_generator" -eq 0 ]] && command -v ninja >/dev/null 2>&1; then
  cmake_args+=(-G Ninja)
fi
if [[ $# -gt 0 ]]; then
  cmake_args+=("$@")
fi

# Makes Apple's ar and ranlib write zero modification times, so that the same
# sources give the same static library.
export ZERO_AR_DATE=1

cmake "${cmake_args[@]}"
cmake --build "$build_dir" --config Release --parallel

static_build_dir="$work_dir/build-static"
static_args=("${cmake_args[@]}")
for i in "${!static_args[@]}"; do
  if [[ "${static_args[$i]}" == "$build_dir" ]]; then
    static_args[$i]="$static_build_dir"
  fi
done
cmake "${static_args[@]}" -DSUNDIALS_BUILD_STATIC=ON
cmake --build "$static_build_dir" --config Release --parallel

case "$target_key" in
  linux-*|android-*)
    built="$build_dir/libsundials.so"
    test -f "$built"
    out_file="$out_dir/libsundials-${target_key}.so"
    cp "$built" "$out_file"
    strip_bin="${STRIP:-strip}"
    "$strip_bin" --strip-unneeded "$out_file"
    ;;
  macos-*|ios-*)
    built="$build_dir/libsundials.dylib"
    test -f "$built"
    out_file="$out_dir/libsundials-${target_key}.dylib"
    cp "$built" "$out_file"
    install_name_tool -id "@rpath/libsundials.dylib" "$out_file"
    strip -x "$out_file"
    # install_name_tool and strip invalidate the signature; re-sign ad hoc.
    codesign --force --sign - "$out_file"
    ;;
  windows-*)
    if [[ -f "$build_dir/Release/sundials.dll" ]]; then
      built="$build_dir/Release/sundials.dll"
    elif [[ -f "$build_dir/sundials.dll" ]]; then
      built="$build_dir/sundials.dll"
    else
      echo "Could not find built sundials.dll under $build_dir" >&2
      ls -la "$build_dir" >&2
      exit 1
    fi
    out_file="$out_dir/sundials-${target_key}.dll"
    cp "$built" "$out_file"
    ;;
  *)
    echo "Unsupported target key: $target_key" >&2
    exit 1
    ;;
esac

ls -la "$out_file"

# The static library keeps its symbols for linking, only the debug
# information is stripped.
case "$target_key" in
  linux-*|android-*)
    static_out="$out_dir/libsundials-${target_key}.a"
    cp "$static_build_dir/libsundials.a" "$static_out"
    "${STRIP:-strip}" --strip-debug "$static_out"
    ;;
  macos-*|ios-*)
    static_out="$out_dir/libsundials-${target_key}.a"
    cp "$static_build_dir/libsundials.a" "$static_out"
    strip -S "$static_out"
    ranlib "$static_out"
    ;;
  windows-*)
    if [[ -f "$static_build_dir/Release/sundials.lib" ]]; then
      built_static="$static_build_dir/Release/sundials.lib"
    else
      built_static="$static_build_dir/sundials.lib"
    fi
    static_out="$out_dir/sundials-${target_key}.lib"
    cp "$built_static" "$static_out"
    ;;
esac
ls -la "$static_out"
