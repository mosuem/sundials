#!/usr/bin/env bash
# Runs `dart build cli` on a small app that only uses the CVODE solver, with
# the libraries in <prebuilt-dir> served as if they were a release, so that
# hook/build.dart fetches the static library and hook/link.dart links a
# tree-shaken dynamic library from it. Checks that the app works and that the
# bundled library only exports the functions the app uses.
#
# Usage: tree_shaking_smoke.sh <package-dir> <prebuilt-dir> <work-dir>
#
#   package-dir   this package (copied, so that its hashes.dart can pin the
#                 libraries in prebuilt-dir)
#   prebuilt-dir  the release artifacts of the current target (dynamic and
#                 static libraries, named like the release assets)
#   work-dir      scratch directory
#
# Needs dart, python3 (to serve the libraries), and a C toolchain.
set -euo pipefail

package_dir="$(cd "$1" && pwd)"
prebuilt_dir="$(cd "$2" && pwd)"
mkdir -p "$3"
work_dir="$(cd "$3" && pwd)"
tag=binaries-smoke

# Runs a command quietly, but prints its output if it fails.
quiet() {
  "$@" >"$work_dir/command.log" 2>&1 || {
    status=$?
    echo "Failed ($status): $*" >&2
    cat "$work_dir/command.log" >&2
    return "$status"
  }
}

rm -rf "$work_dir/release" "$work_dir/package" "$work_dir/consumer"
mkdir -p "$work_dir/release/$tag"
cp "$prebuilt_dir"/* "$work_dir/release/$tag/"

# Port 0 picks a free port, which the server prints.
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$work_dir/release" \
  >"$work_dir/http.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
port=""
# Python can take a while to start on a cold runner.
for _ in $(seq 300); do
  port="$(sed -nE 's/^Serving HTTP on .* port ([0-9]+) .*/\1/p' "$work_dir/http.log")"
  [[ -n "$port" ]] && break
  sleep 0.2
done
if [[ -z "$port" ]]; then
  echo "The HTTP server did not start:" >&2
  cat "$work_dir/http.log" >&2
  exit 1
fi
echo "Serving $work_dir/release on port $port"

# A copy of the package which pins the libraries in prebuilt-dir.
mkdir -p "$work_dir/package"
(cd "$package_dir" && tar --exclude=.dart_tool --exclude=build -cf - .) |
  (cd "$work_dir/package" && tar -xf -)
(
  cd "$work_dir/package"
  quiet dart pub get
  quiet dart run tool/regenerate_hashes.dart --dir "$work_dir/release/$tag" \
    --version "$tag" --allow-partial
)

mkdir -p "$work_dir/consumer/bin"
cat >"$work_dir/consumer/pubspec.yaml" <<EOF
name: sundials_tree_shaking_smoke
publish_to: none
environment:
  sdk: '>=3.10.0 <4.0.0'
dependencies:
  sundials_solvers:
    path: $work_dir/package
hooks:
  user_defines:
    sundials_solvers:
      releaseBaseUrl: http://127.0.0.1:$port
EOF
cat >"$work_dir/consumer/bin/main.dart" <<'EOF'
import 'dart:math' as math;

import 'package:sundials_solvers/sundials_solvers.dart';

void main() {
  // y' = -y, y(0) = 1.
  final result = solveOde(
    t0: 0.0,
    y0: [1.0],
    tEval: [0.0, 1.0],
    rhs: (t, y, ydot) {
      ydot[0] = -y[0];
    },
    method: CvodeMethod.bdf,
    rtol: 1e-8,
    atol: 1e-10,
  );
  final error = (result.y.last[0] - math.exp(-1)).abs();
  print('CVODE y(1) = ${result.y.last[0]}, error $error');
  if (error > 1e-6) throw StateError('Wrong CVODE result.');
}
EOF

cd "$work_dir/consumer"
quiet dart pub get
dart build cli
# `dart build` does not print the output of the hooks.
link_log="$(grep -ls 'sundials_solvers: keeping' .dart_tool/hooks_runner/sundials_solvers/*/stdout.txt || true)"
if [[ -z "$link_log" ]]; then
  echo "The link hook did not tree-shake the library." >&2
  cat .dart_tool/hooks_runner/sundials_solvers/*/std*.txt >&2 || true
  exit 1
fi
grep '^sundials_solvers: ' "$link_log"
kept="$(grep -c '^  ' "$link_log")"

bundle="$(dirname "$(find build/cli -type d -name bundle | head -n1)")/bundle"
ls -la "$bundle/lib"
"$bundle/bin/main" | tee output.txt
grep -qF 'CVODE y(1) = ' output.txt

case "$(uname -s)" in
  Linux)
    library="$bundle/lib/libsundials.so"
    exports="$(nm -D --defined-only "$library" | wc -l)"
    ;;
  Darwin)
    library="$bundle/lib/libsundials.dylib"
    exports="$(nm -gU "$library" | wc -l)"
    ;;
  *)
    echo "Unsupported OS $(uname -s)" >&2
    exit 1
    ;;
esac
exports="$(tr -d ' ' <<<"$exports")"
size="$(wc -c <"$library" | tr -d ' ')"
dynamic="$(find "$prebuilt_dir" -name 'libsundials-*.so' -o -name 'libsundials-*.dylib' | head -n1)"
echo "Tree-shaken library: $size bytes, $exports exports ($kept used functions)"
echo "Prebuilt dynamic library: $(wc -c <"$dynamic" | tr -d ' ') bytes"
# The app only uses a few dozen functions of the ~1900 bound ones.
if ((exports > 200)); then
  echo "The library exports $exports symbols, so it was not tree-shaken." >&2
  exit 1
fi
if ((size * 2 > $(wc -c <"$dynamic"))); then
  echo "The tree-shaken library is not even half the size of the prebuilt one." >&2
  exit 1
fi
