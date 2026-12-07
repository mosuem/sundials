// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:sundials_solvers/src/hook_helpers/build_options.dart';
import 'package:sundials_solvers/src/hook_helpers/fetcher.dart';
import 'package:sundials_solvers/src/hook_helpers/hashes.dart'
    show fileHashes, version;
import 'package:sundials_solvers/src/hook_helpers/prebuilt.dart';
import 'package:sundials_solvers/src/hook_helpers/symbols.dart';
import 'package:sundials_solvers/src/hook_helpers/target.dart';

/// Entry point for the `sundials` native link hook.
Future<void> main(List<String> args) => runSundialsLinkHook(args);

/// Links the static library from hook/build.dart into a dynamic library with
/// only the SUNDIALS functions that the application uses, based on the
/// recorded uses of the bindings.
///
/// Leaves the library out if the application uses no SUNDIALS function. If
/// linking fails, for example without a C toolchain, falls back to the
/// prebuilt dynamic library of the `fetch` build mode.
///
/// Optional overrides are strictly for in-process testing, like those of
/// `runSundialsBuildHook` in hook/build.dart.
@visibleForTesting
Future<void> runSundialsLinkHook(
  List<String> args, {
  @visibleForTesting Map<String, String>? fileHashesOverride,
  @visibleForTesting String? versionOverride,
  @visibleForTesting ArtifactFetcher? fetcherOverride,
}) async {
  await link(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }
    final staticLibrary = input.assets.code
        .where(
          (asset) =>
              asset.id == 'package:${input.packageName}/$sundialsAssetName',
        )
        .firstOrNull;
    if (staticLibrary == null) {
      // hook/build.dart bundled a dynamic library instead.
      return;
    }

    final recordedUses = input.recordedUses;
    final List<String>? symbols;
    if (recordedUses == null) {
      // For example with `flutter config --no-enable-record-use`.
      stdout.writeln(
        'sundials_solvers: no recorded uses, keeping all functions.',
      );
      symbols = null;
    } else {
      symbols = usedSundialsSymbols(recordedUses);
      if (symbols.isEmpty) {
        stdout.writeln(
          'sundials_solvers: the application uses no SUNDIALS functions, so '
          'the library is left out.',
        );
        return;
      }
      stdout.writeln(
        'sundials_solvers: keeping the ${symbols.length} functions the '
        'application uses:\n  ${symbols.join('\n  ')}',
      );
    }

    try {
      await _link(input, output, staticLibrary.file!, symbols);
    } catch (e, s) {
      // Tree-shaking only makes the library smaller, so a missing or broken C
      // toolchain should not fail the build if there is an equivalent
      // prebuilt library. This also catches errors, as native_toolchain_c
      // throws a `ToolError`, which extends `Error`, if it finds no
      // toolchain.
      stdout.writeln('sundials_solvers: linking failed: $e\n$s');
      final fellBack = await _fallBackToPrebuiltLibrary(
        input,
        output,
        e,
        hashes: fileHashesOverride ?? fileHashes,
        releaseVersion: versionOverride ?? version,
        fetcher: fetcherOverride ?? ArtifactFetcher(),
      );
      if (!fellBack) rethrow;
    }
  });
}

/// Links [staticLibrary] into the dynamic SUNDIALS library, exporting
/// [symbols], or all bound functions if [symbols] is null.
Future<void> _link(
  LinkInput input,
  LinkOutputBuilder output,
  Uri staticLibrary,
  List<String>? symbols,
) async {
  final targetOS = input.config.code.targetOS;
  await CLinker.library(
    name: 'sundials',
    packageName: input.packageName,
    assetName: sundialsAssetName,
    sources: [staticLibrary.toFilePath()],
    frameworks: const [],
    libraries: switch (targetOS) {
      OS.linux || OS.android => const ['m'],
      _ => const [],
    },
    linkerOptions: targetOS == OS.windows
        ? await _windowsLinkerOptions(input, symbols)
        : LinkerOptions.treeshake(
            // Drops the symbol table, which lists every internal SUNDIALS
            // function, like the prebuilt dynamic libraries are stripped. GNU
            // ld only applies the last of `--strip-all` and `--strip-debug`,
            // so the latter is turned off.
            flags: switch (targetOS) {
              OS.macOS || OS.iOS => const ['-x'],
              _ => const ['--strip-all'],
            },
            stripDebug: targetOS == OS.macOS || targetOS == OS.iOS,
            symbolsToKeep: symbols,
          ),
    linkModePreference: LinkModePreference.dynamic,
  ).run(
    input: input,
    output: output,
    logger: Logger('')
      ..level = Level.ALL
      ..onRecord.listen((record) => stdout.writeln(record.message)),
  );
}

/// The options for linking a DLL exporting [symbols], or all bound functions
/// if [symbols] is null.
///
/// The static library is compiled without `__declspec(dllexport)`, so a
/// module-definition file determines what the DLL exports. This is also
/// needed to keep all functions: `LinkerOptions.treeshake` without symbols
/// links the whole archive, but the DLL would not export anything.
Future<LinkerOptions> _windowsLinkerOptions(
  LinkInput input,
  List<String>? symbols,
) async {
  final exports = symbols ?? allSundialsSymbols;
  final moduleDefinition = input.outputDirectory.resolve('sundials.def');
  await File.fromUri(moduleDefinition).writeAsString(
    ['EXPORTS', for (final symbol in exports) '    $symbol', ''].join('\n'),
  );
  return LinkerOptions.manual(
    linkerScript: moduleDefinition,
    symbolsToKeep: exports,
  );
}

/// Bundles the prebuilt, not tree-shaken, dynamic library after linking the
/// static library failed with [linkError].
///
/// Returns `false` if there is no equivalent prebuilt library to fall back
/// to.
Future<bool> _fallBackToPrebuiltLibrary(
  LinkInput input,
  LinkOutputBuilder output,
  Object linkError, {
  required Map<String, String> hashes,
  required String releaseVersion,
  required ArtifactFetcher fetcher,
}) async {
  final code = input.config.code;
  final options = SundialsBuildOptions.fromDefines(input.userDefines);
  final target = SundialsTarget.tryFromCodeConfig(code);
  if (options.buildMode != SundialsBuildMode.fetch || target == null) {
    // hook/build.dart only sends the static library in the `fetch` build
    // mode, so this is not expected.
    stderr.writeln(
      'package:sundials_solvers could not link the SUNDIALS library for '
      '${code.targetOS}-${code.targetArchitecture}. Install a C toolchain '
      '(compiler and linker) for the target.',
    );
    return false;
  }
  final prebuilt = SundialsPrebuiltLibraries(
    input: input,
    options: options,
    target: target,
    hashes: hashes,
    releaseVersion: releaseVersion,
    fetcher: fetcher,
  );
  final library = await prebuilt.fetch(static: false);
  final reason = switch (linkError) {
    // native_toolchain_c puts the whole linker command, which has an argument
    // for each used symbol, into the message.
    ProcessException(:final executable) =>
      'ProcessException: $executable failed',
    // The first line only, to keep the warning to one paragraph.
    _ => linkError.toString().split('\n').first,
  };
  stderr.writeln(
    'Warning: package:sundials_solvers could not tree-shake its SUNDIALS '
    'library for ${target.targetKey}, so it bundles the prebuilt dynamic '
    'library of release ${prebuilt.releaseVersion} instead, which is not '
    'tree-shaken and therefore larger. To enable tree-shaking, install a C '
    'toolchain (compiler and linker) for ${target.targetKey}. Linking failed '
    'with: $reason',
  );
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: sundialsAssetName,
      linkMode: DynamicLoadingBundled(),
      file: library,
    ),
  );
  return true;
}
