# Contributing to sundials_solvers

## Setup

By default, `hook/build.dart` downloads the pinned prebuilt SUNDIALS library
from GitHub releases and caches it, so running tests needs no local C build:

```bash
dart pub get
dart test
```

To test against a local SUNDIALS build instead (which is what
`.github/workflows/ci.yml` does), build the unified library with the scripts
in `.github/scripts/` and point the build hook at it in `pubspec.yaml`:

```bash
SUNDIALS_VERSION=7.9.0 SUNDIALS_SHA256=13f898a27b48fe3449483f9e438a800ed545abf93bc2e2ceec2d1e00ae8db5ef \
  bash .github/scripts/fetch_sundials.sh /tmp/sundials-src
bash .github/scripts/build_sundials.sh /tmp/sundials-src /tmp/sundials-lib linux-x64
```

```yaml
hooks:
  user_defines:
    sundials_solvers:
      buildMode: local
      localPath: /tmp/sundials-lib
```

## Tests

`dart test` runs three layers of tests:

- `test/hook_test.dart` covers the build hook modes, downloading and caching,
  and the SHA-256 checks. `test/link_hook_test.dart` covers the routing to the
  link hook, the symbol selection from recorded uses, and the link hook
  itself, with a small static library built by the C compiler of the host.
- `test/ffi_smoke_test.dart` and `test/sundials_api_test.dart` cover the
  binding ABI, memory lifecycle, isolate safety, and the high-level solver API.
- `test/conformance/` is a differential suite (tags `tier1`..`tier4`). It
  compares SUNDIALS ODE, DAE, and nonlinear solver results against SciPy via
  `tool/oracle/oracle.py`, and checks numerical invariants (conservation,
  residuals, and root accuracy).

The conformance tests need Python 3 with `numpy` and `scipy`. If that is not
the `python3` on `PATH`, point `ORACLE_PYTHON` at the right interpreter:

```bash
python3 -m pip install numpy scipy
ORACLE_PYTHON="$(command -v python3)" dart test
dart test -t tier1          # a single tier
```

## Bindings

`dart run tool/ffigen.dart` regenerates the raw bindings in
`lib/src/bindings/sundials_bindings.g.dart` from `ffigen.yaml` and the vendored
headers in `third_party/headers/`. Do not run `dart run ffigen` directly, as
the tool also adds the doc comments, the `@RecordUse()` annotations, and the
recorded address getters (`sundialsAddresses`) which the link hook relies on.

The headers have next to no comments, so the tool takes the summaries and
links from the SUNDIALS documentation of the vendored version (its
`objects.inv` inventory and pages), which it caches in
`.dart_tool/sundials_docs/`.

## Pull requests

- Add an entry to `CHANGELOG.md` for changes to published files, under a
  `-wip` version (`dart tool/update_changelog.dart --entry '...'` opens one
  if needed).
- The `Health` workflow runs [dart_apitool](https://pub.dev/packages/dart_apitool)
  against the latest version on pub.dev and fails if the version in
  `pubspec.yaml` is too low for the API changes.
- `main` requires CI, the health checks, and the native builds to pass.
