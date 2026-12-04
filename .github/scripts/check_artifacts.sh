#!/usr/bin/env bash
# Verifies the exported symbols and dynamic linkage of the unified SUNDIALS
# shared library artifact so that broken binaries are never released.
#
# Usage: check_artifacts.sh <format> <sundials-lib>
#   format: elf | macho | pe
#
# Environment:
#   NM        nm-compatible tool (default: nm)
#   READELF   readelf-compatible tool for ELF (default: readelf)
#   OBJDUMP   objdump-compatible tool for PE (default: objdump)
#   MAX_GLIBC maximum allowed GLIBC_x.y symbol version for ELF (optional)
#   PAGE_ALIGN required minimum ELF LOAD segment alignment (optional, e.g. 16384)
set -euo pipefail

format="$1"
lib="$2"
NM="${NM:-nm}"
READELF="${READELF:-readelf}"
OBJDUMP="${OBJDUMP:-objdump}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

expect_match() {
  local regex="$1" what="$2"
  shift 2
  local out
  out="$("$@")"
  if grep -Eq -- "$regex" <<<"$out"; then
    echo "OK: $what"
  else
    echo "$out" >&2
    fail "expected: $what"
  fi
}

required_symbols=(
  SUNContext_Create
  N_VNew_Serial
  SUNDenseMatrix
  SUNLinSol_Dense
  SUNLinSol_SPGMR
  SUNNonlinSol_Newton
  CVodeCreate
  CVodeSensInit
  ERKStepCreate
  ARKStepCreate
  ARKodeEvolve
  IDACreate
  IDASolve
  KINCreate
  KINSol
)

exported_symbols() {
  case "$format" in
    elf) "$NM" -D --defined-only "$1" | awk '{print $NF}' | sed 's/@.*//' ;;
    macho) "$NM" -gU "$1" | awk '{print $NF}' | sed 's/^_//' ;;
    pe)
      if command -v dumpbin >/dev/null 2>&1; then
        # MSVC dumpbin handles both x64 and ARM64 PE binaries natively.
        MSYS_NO_PATHCONV=1 dumpbin /NOLOGO /EXPORTS "$1" | tr -s ' \t\r' '\n\n\n'
      else
        "$OBJDUMP" -p "$1" | tr -s ' \t\r' '\n\n\n'
      fi
      ;;
  esac
}

syms="$(exported_symbols "$lib" | LC_ALL=C sort -u)"
count="$(wc -l <<<"$syms" | tr -d ' ')"
echo "$lib exports ${count} symbols"
for s in "${required_symbols[@]}"; do
  grep -qx "$s" <<<"$syms" || fail "$lib does not export $s"
done
echo "OK: all ${#required_symbols[@]} required SUNDIALS symbols are exported"

case "$format" in
  elf)
    expect_match 'SONAME.*\[libsundials\.so\]' "$lib SONAME is libsundials.so" \
      "$READELF" -d "$lib"
    if [[ -n "${MAX_GLIBC:-}" ]]; then
      newest="$(
        "$NM" -D "$lib" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' |
          sort -t. -k1,1n -k2,2n -k3,3n | tail -n1
      )"
      echo "$lib newest GLIBC symbol version: ${newest:-none}"
      if [[ -n "$newest" ]] &&
        [[ "$(printf '%s\n%s\n' "$newest" "$MAX_GLIBC" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n1)" != "$MAX_GLIBC" ]]; then
        fail "$lib requires GLIBC_$newest > GLIBC_$MAX_GLIBC"
      fi
    fi
    if [[ -n "${PAGE_ALIGN:-}" ]]; then
      "$READELF" -lW "$lib" | awk '$1=="LOAD"{print $NF}' | while read -r align; do
        if (($((align)) < PAGE_ALIGN)); then
          fail "$lib has LOAD segment alignment $align < $PAGE_ALIGN"
        fi
      done
      echo "$lib LOAD segments are aligned to >= $PAGE_ALIGN"
    fi
    ;;
  macho)
    expect_match '^@rpath/libsundials\.dylib$' "$lib install name" otool -D "$lib"
    if otool -L "$lib" | tail -n +2 | awk '{print $1}' |
      grep -Ev '^(@rpath/libsundials\.dylib|/usr/lib/|/System/)'; then
      fail "$lib links against non-system libraries (see above)"
    fi
    otool -l "$lib" | grep -A4 LC_BUILD_VERSION || true
    lipo -info "$lib"
    codesign --verify --verbose "$lib"
    ;;
  pe)
    if command -v dumpbin >/dev/null 2>&1; then
      pe_deps="$(
        MSYS_NO_PATHCONV=1 dumpbin /NOLOGO /DEPENDENTS "$lib" |
          tr -d '\r' |
          awk '/Image has the following dependencies:/{flag=1; next} /Summary/{flag=0} flag && NF==1 {print $1}'
      )"
    else
      pe_deps="$("$OBJDUMP" -p "$lib" | grep 'DLL Name' | awk '{print $3}')"
    fi
    if grep -Eiv '^(kernel32\.dll|msvcrt\.dll|ucrtbase\.dll|api-ms-win-.*\.dll|advapi32\.dll|user32\.dll)$' <<<"$pe_deps"; then
      fail "$lib imports non-system DLLs (see above)"
    fi
    echo "OK: $lib imports only system DLLs (static CRT)"
    ;;
  *)
    fail "unknown format: $format"
    ;;
esac

echo "Artifact checks passed for $lib"
