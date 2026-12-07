// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

// Tests the routing of hook/build.dart when linking is enabled, the symbol
// selection, and hook/link.dart, which links a small fake static library with
// the C toolchain of the host.
@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:record_use/record_use.dart' as record_use;
import 'package:sundials_solvers/src/hook_helpers/symbols.dart';
import 'package:sundials_solvers/src/hook_helpers/target.dart';
import 'package:test/test.dart';

import '../hook/build.dart' as build_hook;
import '../hook/link.dart' as link_hook;

const _loadingUnit = record_use.LoadingUnit('1');
const _assetId = 'package:sundials_solvers/$sundialsAssetName';

PackageUserDefines _userDefines(Map<String, Object?> defines) =>
    PackageUserDefines(
      workspacePubspec: PackageUserDefinesSource(
        defines: defines,
        basePath: Directory.current.uri,
      ),
    );

/// Recorded calls of the functions or address getters [names] of the
/// bindings.
Map<record_use.DefinitionWithStaticCalls, List<record_use.CallReference>>
_calls(List<String> names, {List<String> addressGetters = const []}) {
  const addresses = record_use.ExtensionType(
    'SundialsSymbolAddresses',
    sundialsBindingsLibrary,
  );
  return {
    for (final name in names)
      record_use.Method(name, sundialsBindingsLibrary): [
        const record_use.CallTearoff(loadingUnit: _loadingUnit),
      ],
    for (final name in addressGetters)
      record_use.Getter(name, addresses, isInstanceMember: true): [
        const record_use.CallTearoff(loadingUnit: _loadingUnit),
      ],
  };
}

record_use.Recordings _recordings(
  Map<record_use.DefinitionWithStaticCalls, List<record_use.CallReference>>
  calls,
) => record_use.Recordings(calls: calls, instances: const {});

/// Serves [payloads] by artifact name under `/<version>/`, and records the
/// requested paths in [requested].
Future<String> _serve(
  String version,
  Map<String, List<int>> payloads,
  List<String> requested,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    requested.add(request.uri.path);
    final prefix = '/$version/';
    final body = request.uri.path.startsWith(prefix)
        ? payloads[request.uri.path.substring(prefix.length)]
        : null;
    if (body == null) {
      request.response.statusCode = HttpStatus.notFound;
    } else {
      request.response.add(body);
    }
    await request.response.close();
  });
  return 'http://127.0.0.1:${server.port}';
}

/// Runs [mainMethod] of hook/link.dart with a link input for the host, like
/// `testCodeBuildHook` does for hook/build.dart.
Future<void> _testLinkHook({
  required FutureOr<void> Function(List<String> arguments) mainMethod,
  required List<CodeAsset> assets,
  required record_use.Recordings? recordedUses,
  required FutureOr<void> Function(LinkInput input, LinkOutput output) check,
  PackageUserDefines? userDefines,
  CCompilerConfig? cCompiler,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('sundials_link_test_');
  addTearDown(() => tempDir.delete(recursive: true));
  final tempUri = Directory(
    await tempDir.resolveSymbolicLinks(),
  ).uri.normalizePath();
  final outputDirectoryShared = tempUri.resolve('output_shared/');
  await Directory.fromUri(outputDirectoryShared).create();

  Uri? recordedUsesFile;
  if (recordedUses != null) {
    recordedUsesFile = tempUri.resolve('recorded_uses.json');
    await File.fromUri(
      recordedUsesFile,
    ).writeAsString(jsonEncode(recordedUses.toJson()));
  }

  final extension = CodeAssetExtension(
    linkModePreference: LinkModePreference.dynamic,
    targetArchitecture: Architecture.current,
    targetOS: OS.current,
    cCompiler: cCompiler,
    macOS: OS.current == OS.macOS
        ? MacOSCodeConfig(deploymentVersion: AppleVersion(13))
        : null,
  )..setupLogger(Logger.detached('testLinkHook'));
  final builder = LinkInputBuilder()
    ..setupShared(
      packageRoot: Directory.current.uri,
      packageName: 'sundials_solvers',
      outputFile: tempUri.resolve('output.json'),
      outputDirectoryShared: outputDirectoryShared,
      userDefines: userDefines,
    )
    ..setupLink(
      assets: [for (final asset in assets) asset.encode()],
      assetsFromLinking: const [],
      recordedUsesFile: recordedUsesFile,
    )
    ..addExtension(extension);
  final input = builder.build();
  final inputErrors = [
    ...await ProtocolBase.validateLinkInput(input),
    ...await extension.validateLinkInput(input),
  ];
  expect(inputErrors, isEmpty);

  final inputFile = File.fromUri(tempUri.resolve('input.json'));
  await inputFile.writeAsString(jsonEncode(input.json));
  await mainMethod(['--config=${inputFile.path}']);

  final output = LinkOutput(
    jsonDecode(await File.fromUri(input.outputFile).readAsString())
        as Map<String, Object?>,
  );
  final outputErrors = [
    ...await ProtocolBase.validateLinkOutput(input, output),
    ...await extension.validateLinkOutput(input, output),
  ];
  expect(outputErrors, isEmpty);
  await check(input, output);
}

/// Whether the host has a C compiler and archiver to build fake static
/// libraries with.
final bool _hasCToolchain = () {
  try {
    return Process.runSync('cc', ['--version']).exitCode == 0 &&
        Process.runSync('which', ['ar']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();

/// Builds a static library defining a stub for every bound function, each in
/// its own section so that the linker can drop it.
Future<CodeAsset> _fakeStaticLibrary(Directory dir) async {
  final source = File(p.join(dir.path, 'sundials.c'));
  await source.writeAsString(
    [
      for (final (i, symbol) in allSundialsSymbols.indexed)
        'int $symbol(void) { return $i; }',
      '',
    ].join('\n'),
  );
  final object = p.join(dir.path, 'sundials.o');
  final library = p.join(dir.path, OS.current.staticlibFileName('sundials'));
  for (final (executable, arguments) in [
    ('cc', ['-c', '-fPIC', '-ffunction-sections', source.path, '-o', object]),
    ('ar', ['rcs', library, object]),
  ]) {
    final result = await Process.run(executable, arguments);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  }
  return CodeAsset(
    package: 'sundials_solvers',
    name: sundialsAssetName,
    linkMode: StaticLinking(),
    file: File(library).uri,
  );
}

/// A C compiler which always fails, as a stand-in for a missing or broken
/// toolchain.
Future<Uri> _brokenToolchain() async {
  final dir = await Directory.systemTemp.createTemp('sundials_broken_cc_');
  addTearDown(() => dir.delete(recursive: true));
  final script = File(p.join(dir.path, 'cc'));
  await script.writeAsString(
    '#!/bin/sh\necho "broken toolchain" >&2\nexit 1\n',
  );
  final chmod = await Process.run('chmod', ['+x', script.path]);
  expect(chmod.exitCode, 0);
  return script.uri;
}

void main() {
  group('usedSundialsSymbols', () {
    test('maps the recorded functions and address getters to symbols', () {
      final recordings = _recordings({
        ..._calls(
          ['CVodeCreate', 'CVode', 'N_VNew_Serial'],
          addressGetters: ['N_VDestroy', 'SUNMatDestroy'],
        ),
        // Uses of other libraries are ignored.
        const record_use.Method(
          'IDACreate',
          record_use.Library('package:other/other.dart'),
        ): [
          const record_use.CallTearoff(loadingUnit: _loadingUnit),
        ],
      });
      expect(
        usedSundialsSymbols(recordings),
        equals([
          'CVode',
          'CVodeCreate',
          'N_VDestroy',
          'N_VNew_Serial',
          'SUNMatDestroy',
        ]),
      );
    });

    test('is empty without recorded uses of the bindings', () {
      expect(usedSundialsSymbols(_recordings(const {})), isEmpty);
    });

    test('maps every bound function', () {
      expect(allSundialsSymbols.length, greaterThan(1800));
      expect(
        allSundialsSymbols,
        containsAll([
          'SUNContext_Create',
          'CVodeCreate',
          'ARKodeEvolve',
          'IDASolve',
          'KINSol',
          'N_VDestroy',
          'SUNMatDestroy',
        ]),
      );
    });
  });

  group('hook/build.dart with linking enabled', () {
    const testVersion = 'v0.1.0-static';
    const target = SundialsTarget.linuxX64;
    final payloads = <String, List<int>>{
      for (final artifact in [target.artifactName, target.staticArtifactName])
        artifact: utf8.encode('synthetic-$artifact'),
    };
    final digests = {
      for (final MapEntry(:key, :value) in payloads.entries)
        key: sha256.convert(value).toString(),
    };

    test('routes the verified static library to the link hook', () async {
      final requested = <String>[];
      final baseUrl = await _serve(testVersion, payloads, requested);
      await testCodeBuildHook(
        mainMethod: (args) => build_hook.runSundialsBuildHook(
          args,
          fileHashesOverride: digests,
          versionOverride: testVersion,
        ),
        linkingEnabled: true,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({'releaseBaseUrl': baseUrl}),
        check: (input, output) {
          expect(
            requested,
            equals(['/$testVersion/${target.staticArtifactName}']),
          );
          expect(output.assets.code, isEmpty);
          final forLinking = [
            for (final asset
                in output.assets.encodedAssetsForLinking['sundials_solvers']!)
              CodeAsset.fromEncoded(asset),
          ];
          final asset = forLinking.single;
          expect(asset.id, _assetId);
          expect(asset.linkMode, StaticLinking());
          final file = File.fromUri(asset.file!);
          expect(p.basename(file.path), 'libsundials.a');
          expect(file.readAsBytesSync(), payloads[target.staticArtifactName]);
        },
      );
    });

    test(
      'bundles the dynamic library if the release has no static one',
      () async {
        final requested = <String>[];
        final baseUrl = await _serve(testVersion, payloads, requested);
        await testCodeBuildHook(
          mainMethod: (args) => build_hook.runSundialsBuildHook(
            args,
            fileHashesOverride: {
              target.artifactName: digests[target.artifactName]!,
            },
            versionOverride: testVersion,
          ),
          linkingEnabled: true,
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          userDefines: _userDefines({'releaseBaseUrl': baseUrl}),
          check: (input, output) {
            expect(requested, equals(['/$testVersion/${target.artifactName}']));
            expect(output.assets.encodedAssetsForLinking, isEmpty);
            expect(output.assets.code.single.linkMode, DynamicLoadingBundled());
          },
        );
      },
    );

    test('bundles the dynamic library when linking is disabled', () async {
      final requested = <String>[];
      final baseUrl = await _serve(testVersion, payloads, requested);
      await testCodeBuildHook(
        mainMethod: (args) => build_hook.runSundialsBuildHook(
          args,
          fileHashesOverride: digests,
          versionOverride: testVersion,
        ),
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({'releaseBaseUrl': baseUrl}),
        check: (input, output) {
          expect(requested, equals(['/$testVersion/${target.artifactName}']));
          expect(output.assets.encodedAssetsForLinking, isEmpty);
          expect(output.assets.code.single.linkMode, DynamicLoadingBundled());
        },
      );
    });

    test('bundles the system library without tree-shaking', () async {
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        linkingEnabled: true,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({'buildMode': 'system'}),
        check: (input, output) {
          expect(output.assets.encodedAssetsForLinking, isEmpty);
          expect(
            output.assets.code.single.linkMode,
            isA<DynamicLoadingSystem>(),
          );
        },
      );
    });

    test('bundles a local library without tree-shaking', () async {
      final dir = await Directory.systemTemp.createTemp('sundials_local_');
      addTearDown(() => dir.delete(recursive: true));
      File(p.join(dir.path, 'libsundials.so')).writeAsStringSync('local');
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        linkingEnabled: true,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({
          'buildMode': 'local',
          'localPath': dir.path,
        }),
        check: (input, output) {
          expect(output.assets.encodedAssetsForLinking, isEmpty);
          expect(output.assets.code.single.linkMode, DynamicLoadingBundled());
        },
      );
    });
  });

  group('hook/link.dart', () {
    late Directory libraries;
    late CodeAsset staticLibrary;

    setUpAll(() async {
      if (!_hasCToolchain) return;
      libraries = await Directory.systemTemp.createTemp('sundials_static_');
      staticLibrary = await _fakeStaticLibrary(libraries);
    });

    tearDownAll(() async {
      if (_hasCToolchain) await libraries.delete(recursive: true);
    });

    final skip = _hasCToolchain ? false : 'needs a C compiler and archiver';

    test('links only the used functions', () async {
      const used = ['CVode', 'CVodeCreate', 'N_VDestroy', 'SUNMatDestroy'];
      await _testLinkHook(
        mainMethod: link_hook.main,
        assets: [staticLibrary],
        recordedUses: _recordings(
          _calls(
            ['CVodeCreate', 'CVode'],
            addressGetters: ['N_VDestroy', 'SUNMatDestroy'],
          ),
        ),
        check: (input, output) {
          final asset = output.assets.code.single;
          expect(asset.id, _assetId);
          expect(asset.linkMode, DynamicLoadingBundled());
          final library = DynamicLibrary.open(File.fromUri(asset.file!).path);
          addTearDown(library.close);
          for (final symbol in allSundialsSymbols) {
            expect(
              library.providesSymbol(symbol),
              used.contains(symbol),
              reason: symbol,
            );
          }
        },
      );
    }, skip: skip);

    test('keeps all functions without recorded uses', () async {
      await _testLinkHook(
        mainMethod: link_hook.main,
        assets: [staticLibrary],
        recordedUses: null,
        check: (input, output) {
          final asset = output.assets.code.single;
          final library = DynamicLibrary.open(File.fromUri(asset.file!).path);
          addTearDown(library.close);
          for (final symbol in allSundialsSymbols) {
            expect(library.providesSymbol(symbol), isTrue, reason: symbol);
          }
        },
      );
    }, skip: skip);

    test('leaves the library out if no function is used', () async {
      await _testLinkHook(
        mainMethod: link_hook.main,
        assets: [staticLibrary],
        recordedUses: _recordings(const {}),
        check: (input, output) {
          expect(output.assets.code, isEmpty);
        },
      );
    }, skip: skip);

    test('does nothing for a dynamic library from hook/build.dart', () async {
      await _testLinkHook(
        mainMethod: link_hook.main,
        assets: const [],
        recordedUses: _recordings(_calls(['CVodeCreate'])),
        check: (input, output) {
          expect(output.assets.code, isEmpty);
        },
      );
    });

    test(
      'falls back to the prebuilt dynamic library if linking fails',
      () async {
        final target = supportedSundialsTargets
            .where(
              (t) =>
                  t.os == OS.current &&
                  t.architecture == Architecture.current &&
                  t.iosSdk == null,
            )
            .firstOrNull;
        if (target == null) {
          markTestSkipped('No prebuilt library for the host.');
          return;
        }
        const testVersion = 'v0.1.0-fallback';
        final payload = utf8.encode('synthetic-${target.artifactName}');
        final requested = <String>[];
        final baseUrl = await _serve(testVersion, {
          target.artifactName: payload,
        }, requested);
        final broken = await _brokenToolchain();
        await _testLinkHook(
          mainMethod: (args) => link_hook.runSundialsLinkHook(
            args,
            fileHashesOverride: {
              target.artifactName: sha256.convert(payload).toString(),
            },
            versionOverride: testVersion,
          ),
          assets: [staticLibrary],
          recordedUses: _recordings(_calls(['CVodeCreate'])),
          userDefines: _userDefines({'releaseBaseUrl': baseUrl}),
          cCompiler: CCompilerConfig(
            compiler: broken,
            linker: broken,
            archiver: broken,
          ),
          check: (input, output) {
            expect(requested, ['/$testVersion/${target.artifactName}']);
            final asset = output.assets.code.single;
            expect(asset.id, _assetId);
            expect(asset.linkMode, DynamicLoadingBundled());
            expect(File.fromUri(asset.file!).readAsBytesSync(), payload);
          },
        );
      },
      skip: skip,
    );

    test('rethrows link errors outside the fetch build mode', () async {
      final broken = await _brokenToolchain();
      await expectLater(
        _testLinkHook(
          mainMethod: link_hook.main,
          assets: [staticLibrary],
          recordedUses: _recordings(_calls(['CVodeCreate'])),
          userDefines: _userDefines({'buildMode': 'system'}),
          cCompiler: CCompilerConfig(
            compiler: broken,
            linker: broken,
            archiver: broken,
          ),
          check: (_, _) {},
        ),
        throwsA(isNot(isA<TestFailure>())),
      );
    }, skip: skip);
  });
}
