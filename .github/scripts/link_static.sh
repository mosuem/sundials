#!/usr/bin/env bash
# Links a prebuilt static SUNDIALS library into a shared library that exports
# the C symbols of the package's Dart FFI bindings, like hook/link.dart does
# when it keeps all functions. This checks that the archive defines every
# bound function and that it was compiled position-independent, so that the
# output can then go through check_artifacts.sh and the smoke test.
#
# Usage: link_static.sh <static-lib> <elf|macho|pe> <out>
#
# Environment:
#   CC          compiler driver for elf/macho (default: cc), may include flags
#               such as -target and -isysroot.
#   LINK_LIBS   libraries for elf (default: -lm).
#   LDFLAGS     extra linker flags for elf (for example the Android page
#               size).
# For pe, cl.exe from the MSVC developer environment links the DLL.
set -euo pipefail

lib="$1"
format="$2"
out="$3"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mapping="${here}/../../lib/src/bindings/sundials_record_use_mapping.g.dart"

# The values of the `'<Dart name>': '<symbol>',` entries, which dart format
# splits over two lines when they are long.
symbols="$(tr -d ' \n' < "${mapping}" | grep -oE "'[A-Za-z0-9_]+':'[A-Za-z0-9_]+'" |
  sed -E "s/^'[A-Za-z0-9_]+':'([A-Za-z0-9_]+)'$/\1/" | sort -u)"
count="$(printf '%s\n' "${symbols}" | wc -l | tr -d ' ')"
if [ "${count}" -lt 1000 ]; then
  echo "Only extracted ${count} symbols from ${mapping}; refusing to continue" >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

case "${format}" in
  elf)
    {
      echo '{'
      echo '  global:'
      printf '    %s;\n' ${symbols}
      echo '  local:'
      echo '    *;'
      echo '};'
    } > "${tmp}/symbols.lds"
    # shellcheck disable=SC2086
    ${CC:-cc} -shared -o "${out}" \
      -Wl,--whole-archive "${lib}" -Wl,--no-whole-archive \
      -Wl,--gc-sections -Wl,--strip-all -Wl,-soname,libsundials.so \
      -Wl,--version-script="${tmp}/symbols.lds" \
      ${LDFLAGS:-} ${LINK_LIBS--lm}
    ;;
  macho)
    printf '_%s\n' ${symbols} > "${tmp}/symbols.txt"
    # shellcheck disable=SC2086
    ${CC:-cc} -dynamiclib -o "${out}" \
      -Wl,-force_load,"${lib}" -Wl,-dead_strip -Wl,-x \
      -Wl,-install_name,@rpath/libsundials.dylib \
      -Wl,-exported_symbols_list,"${tmp}/symbols.txt"
    codesign --force --sign - "${out}"
    ;;
  pe)
    # The objects are compiled without __declspec(dllexport), so the
    # module-definition file determines the exports, like in hook/link.dart.
    {
      echo 'EXPORTS'
      printf '    %s\n' ${symbols}
    } > "${tmp}/symbols.def"
    MSYS_NO_PATHCONV=1 cl -nologo -LD "-Fe:${out}" "${lib}" \
      -link "-DEF:$(cygpath -w "${tmp}/symbols.def" 2>/dev/null || echo "${tmp}/symbols.def")"
    ;;
  *)
    echo "unknown format ${format}" >&2
    exit 64
    ;;
esac
echo "Linked ${lib} into ${out} exporting ${count} symbols"
