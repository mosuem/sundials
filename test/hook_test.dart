// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:hooks/hooks.dart';
import 'package:path/path.dart' as p;
import 'package:sundials_solvers/src/hook_helpers/build_options.dart';
import 'package:sundials_solvers/src/hook_helpers/fetcher.dart';
import 'package:sundials_solvers/src/hook_helpers/hashes.dart' as manifest;
import 'package:sundials_solvers/src/hook_helpers/target.dart';
import 'package:test/test.dart';

import '../hook/build.dart' as build_hook;

/// Produces minimal native library bytes with a valid target-matching binary
/// header (ELF64 LE, thin Mach-O 64 LE, or PE/COFF) so `code_assets`'s
/// `validateNativeLibrary` returns `matched()` with zero errors or warnings.
Uint8List syntheticBinaryPayload(SundialsTarget target, String label) {
  final tagBytes = utf8.encode('sundials-test:${target.targetKey}:$label');

  if (target.os == OS.linux || target.os == OS.android) {
    final bytes = Uint8List(64 + tagBytes.length);
    bytes[0] = 0x7f;
    bytes[1] = 0x45; // 'E'
    bytes[2] = 0x4c; // 'L'
    bytes[3] = 0x46; // 'F'
    bytes[4] = 2; // ELFCLASS64
    bytes[5] = 1; // ELFDATA2LSB
    bytes[6] = 1; // EV_CURRENT
    // e_type = ET_DYN (3)
    bytes[16] = 3;
    // e_machine (uint16 LE): 62 = EM_X86_64, 183 = EM_AARCH64
    final machine = target.architecture == Architecture.arm64 ? 183 : 62;
    bytes[18] = machine & 0xff;
    bytes[19] = (machine >> 8) & 0xff;
    bytes.setRange(64, 64 + tagBytes.length, tagBytes);
    return bytes;
  }

  if (target.os == OS.macOS || target.os == OS.iOS) {
    final bytes = Uint8List(32 + tagBytes.length);
    // MH_MAGIC_64 (0xfeedfacf) in little-endian.
    bytes[0] = 0xcf;
    bytes[1] = 0xfa;
    bytes[2] = 0xed;
    bytes[3] = 0xfe;
    // cputype (uint32 LE): 0x01000007 (x64), 0x0100000c (arm64).
    bytes[4] = target.architecture == Architecture.arm64 ? 0x0c : 0x07;
    bytes[5] = 0x00;
    bytes[6] = 0x00;
    bytes[7] = 0x01;
    // cpusubtype = 0 (must not be arm64e subtype 2).
    bytes.setRange(32, 32 + tagBytes.length, tagBytes);
    return bytes;
  }

  if (target.os == OS.windows) {
    final bytes = Uint8List(96 + tagBytes.length);
    // DOS header 'MZ'
    bytes[0] = 0x4d;
    bytes[1] = 0x5a;
    // e_lfanew = 0x40 (64) at offset 0x3c (uint32 LE)
    bytes[0x3c] = 0x40;
    // PE\0\0 signature at 0x40
    bytes[0x40] = 0x50;
    bytes[0x41] = 0x45;
    bytes[0x42] = 0x00;
    bytes[0x43] = 0x00;
    // COFF Machine at 0x44 (uint16 LE): 0x8664 (x64), 0xaa64 (arm64).
    if (target.architecture == Architecture.arm64) {
      bytes[0x44] = 0x64;
      bytes[0x45] = 0xaa;
    } else {
      bytes[0x44] = 0x64;
      bytes[0x45] = 0x86;
    }
    bytes.setRange(96, 96 + tagBytes.length, tagBytes);
    return bytes;
  }

  throw StateError('Unexpected target OS: ${target.os}');
}

PackageUserDefines _userDefines(
  Map<String, Object?> defines, {
  Uri? basePath,
}) => PackageUserDefines(
  workspacePubspec: PackageUserDefinesSource(
    defines: defines,
    basePath: basePath ?? Directory.current.uri,
  ),
);

CodeConfig _makeCodeConfig({
  required OS targetOS,
  required Architecture targetArchitecture,
  IOSSdk targetIOSSdk = IOSSdk.iPhoneOS,
}) {
  final tempDir = Directory.systemTemp.createTempSync('sundials_code_config_');
  try {
    final inputBuilder = BuildInputBuilder()
      ..setupShared(
        packageRoot: Directory.current.uri,
        packageName: 'sundials_solvers',
        outputFile: tempDir.uri.resolve('output.json'),
        outputDirectoryShared: tempDir.uri,
      )
      ..setupBuildInput()
      ..config.setupBuild(linkingEnabled: false);

    final extension = CodeAssetExtension(
      targetOS: targetOS,
      targetArchitecture: targetArchitecture,
      linkModePreference: LinkModePreference.dynamic,
      iOS: targetOS == OS.iOS
          ? IOSCodeConfig(
              targetSdk: targetIOSSdk,
              deploymentVersion: AppleVersion(17),
            )
          : null,
      macOS: targetOS == OS.macOS
          ? MacOSCodeConfig(deploymentVersion: AppleVersion(13))
          : null,
      android: targetOS == OS.android
          ? AndroidCodeConfig(targetNdkApi: 30)
          : null,
    );
    extension.setupBuildInput(inputBuilder);
    return inputBuilder.build().config.code;
  } finally {
    tempDir.deleteSync(recursive: true);
  }
}

/// Runs `runSundialsBuildHook` against an explicit shared cache directory so
/// multi-invocation cache reuse and corrupt-cache recovery can be tested
/// end-to-end (unlike `testCodeBuildHook`, which creates a fresh temp dir per
/// invocation).
Future<BuildOutput> _invokeHookWithSharedDir({
  required Directory workspaceDir,
  required Uri outputDirectoryShared,
  required SundialsTarget target,
  required PackageUserDefines userDefines,
  required Map<String, String> fileHashesOverride,
  required String versionOverride,
  required String runId,
  ArtifactFetcher? fetcherOverride,
}) async {
  final runDir = await Directory(
    p.join(workspaceDir.path, runId),
  ).create(recursive: true);
  final outputFile = runDir.uri.resolve('output.json');
  final inputFile = runDir.uri.resolve('input.json');

  final inputBuilder = BuildInputBuilder()
    ..setupShared(
      packageRoot: Directory.current.uri,
      packageName: 'sundials_solvers',
      outputFile: outputFile,
      outputDirectoryShared: outputDirectoryShared,
      userDefines: userDefines,
    )
    ..setupBuildInput()
    ..config.setupBuild(linkingEnabled: false);

  final extension = CodeAssetExtension(
    targetOS: target.os,
    targetArchitecture: target.architecture,
    linkModePreference: LinkModePreference.dynamic,
    iOS: target.os == OS.iOS
        ? IOSCodeConfig(
            targetSdk: target.iosSdk!,
            deploymentVersion: AppleVersion(17),
          )
        : null,
    macOS: target.os == OS.macOS
        ? MacOSCodeConfig(deploymentVersion: AppleVersion(13))
        : null,
    android: target.os == OS.android
        ? AndroidCodeConfig(targetNdkApi: 30)
        : null,
  );
  extension.setupBuildInput(inputBuilder);
  final input = inputBuilder.build();

  final inputErrors = await extension.validateBuildInput(input);
  expect(inputErrors, isEmpty);

  await File.fromUri(inputFile).writeAsString(jsonEncode(input.json));

  await build_hook.runSundialsBuildHook(
    <String>['--config=${inputFile.toFilePath()}'],
    fileHashesOverride: fileHashesOverride,
    versionOverride: versionOverride,
    fetcherOverride: fetcherOverride,
  );

  final outputJson =
      jsonDecode(await File.fromUri(outputFile).readAsString())
          as Map<String, Object?>;
  final output = BuildOutput(outputJson);

  final protocolErrors = await ProtocolBase.validateBuildOutput(input, output);
  final appErrors = await extension.validateApplicationAssets(
    output.assets.encodedAssets,
  );
  expect(protocolErrors, isEmpty);
  expect(appErrors, isEmpty);
  return output;
}

void main() {
  group('SundialsTarget', () {
    test('defines all 11 supported targets and sorted 22 artifact names', () {
      expect(supportedSundialsTargets, hasLength(11));
      expect(SundialsTarget.allTargets, equals(supportedSundialsTargets));
      expect(allArtifactNames, hasLength(22));
      expect(SundialsTarget.allArtifactNames, equals(allArtifactNames));

      final sortedCopy = List<String>.of(allArtifactNames)..sort();
      expect(allArtifactNames, equals(sortedCopy));

      expect(
        SundialsTarget.dynamicArtifactNames,
        equals(<String>[
          'libsundials-android-arm64.so',
          'libsundials-android-x64.so',
          'libsundials-ios-arm64-sim.dylib',
          'libsundials-ios-arm64.dylib',
          'libsundials-ios-x64-sim.dylib',
          'libsundials-linux-arm64.so',
          'libsundials-linux-x64.so',
          'libsundials-macos-arm64.dylib',
          'libsundials-macos-x64.dylib',
          'sundials-windows-arm64.dll',
          'sundials-windows-x64.dll',
        ]),
      );
      expect(
        SundialsTarget.staticArtifactNames,
        equals(<String>[
          'libsundials-android-arm64.a',
          'libsundials-android-x64.a',
          'libsundials-ios-arm64-sim.a',
          'libsundials-ios-arm64.a',
          'libsundials-ios-x64-sim.a',
          'libsundials-linux-arm64.a',
          'libsundials-linux-x64.a',
          'libsundials-macos-arm64.a',
          'libsundials-macos-x64.a',
          'sundials-windows-arm64.lib',
          'sundials-windows-x64.lib',
        ]),
      );
      expect(
        allArtifactNames,
        unorderedEquals([
          ...SundialsTarget.dynamicArtifactNames,
          ...SundialsTarget.staticArtifactNames,
        ]),
      );

      for (final target in supportedSundialsTargets) {
        expect(
          target.canonicalName,
          equals(target.os.dylibFileName('sundials')),
        );
        expect(target.defaultSystemLibrary, equals(target.canonicalName));
        expect(
          target.staticCanonicalName,
          equals(target.os.staticlibFileName('sundials')),
        );
        final code = _makeCodeConfig(
          targetOS: target.os,
          targetArchitecture: target.architecture,
          targetIOSSdk: target.iosSdk ?? IOSSdk.iPhoneOS,
        );
        expect(SundialsTarget.fromCodeConfig(code), same(target));
        expect(SundialsTarget.tryFromCodeConfig(code), same(target));
      }
    });

    test('rejects unsupported OS, architecture, and iOS SDK tuples', () {
      final unsupportedCases = <(OS, Architecture, IOSSdk)>[
        (OS.fuchsia, Architecture.x64, IOSSdk.iPhoneOS),
        (OS.linux, Architecture.ia32, IOSSdk.iPhoneOS),
        (OS.android, Architecture.arm, IOSSdk.iPhoneOS),
        (OS.windows, Architecture.ia32, IOSSdk.iPhoneOS),
        (OS.iOS, Architecture.x64, IOSSdk.iPhoneOS),
      ];

      for (final (os, arch, iosSdk) in unsupportedCases) {
        final code = _makeCodeConfig(
          targetOS: os,
          targetArchitecture: arch,
          targetIOSSdk: iosSdk,
        );
        expect(SundialsTarget.tryFromCodeConfig(code), isNull);
        expect(
          () => SundialsTarget.fromCodeConfig(code),
          throwsUnsupportedError,
          reason: 'Expected UnsupportedError for ($os, $arch, $iosSdk)',
        );
      }
    });
  });

  group('Manifest and SundialsBuildOptions validation', () {
    test('hashes.dart has valid format', () {
      expect(
        SundialsBuildOptions.validateReleaseVersion(manifest.version),
        equals(manifest.version),
      );

      if (manifest.fileHashes.isEmpty) {
        expect(manifest.version, endsWith('-unreleased'));
      } else {
        // Releases from before the link hook only have the dynamic libraries.
        expect(
          manifest.fileHashes.keys.toList(),
          anyOf(
            equals(allArtifactNames),
            equals(SundialsTarget.dynamicArtifactNames),
          ),
        );
        final sha256Regex = RegExp(r'^[0-9a-f]{64}$');
        for (final entry in manifest.fileHashes.entries) {
          expect(
            sha256Regex.hasMatch(entry.value),
            isTrue,
            reason: 'Invalid digest for ${entry.key}: ${entry.value}',
          );
        }
      }
    });

    test('default release URL points to mosuem/sundials GitHub Releases', () {
      final options = SundialsBuildOptions(
        buildMode: SundialsBuildMode.fetch,
        releaseBaseUrl: SundialsBuildOptions.parseReleaseBaseUrl(
          defaultReleaseBaseUrl,
        ),
      );
      final uri = options.artifactUri(
        manifest.version,
        'libsundials-linux-x64.so',
      );
      expect(
        uri.toString(),
        equals(
          'https://github.com/mosuem/sundials/releases/download/'
          '${manifest.version}/libsundials-linux-x64.so',
        ),
      );
    });

    test(
      'parseReleaseBaseUrl validates schemes, hosts, queries, fragments, ports',
      () {
        expect(
          SundialsBuildOptions.parseReleaseBaseUrl(
            'https://example.com/releases///',
          ).toString(),
          equals('https://example.com/releases'),
        );
        expect(
          SundialsBuildOptions.parseReleaseBaseUrl(
            'http://127.0.0.1:8080/dl/',
          ).toString(),
          equals('http://127.0.0.1:8080/dl'),
        );

        for (final bad in <String>[
          '',
          'ftp://example.com/releases',
          'file:///tmp/releases',
          'https:///no-host',
          'https://example.com/releases?token=abc',
          'https://example.com/releases#frag',
          'https://example.com:0/releases',
        ]) {
          expect(
            () => SundialsBuildOptions.parseReleaseBaseUrl(bad),
            throwsFormatException,
            reason: 'Should reject $bad',
          );
        }
      },
    );

    test('validateReleaseVersion accepts valid tags and rejects traversal', () {
      for (final good in <String>[
        'binaries-7.9.0-unreleased',
        'binaries-7.9.0-20261204-0123456789ab',
        'v0.1.0+1',
      ]) {
        expect(
          SundialsBuildOptions.validateReleaseVersion('  $good  '),
          equals(good),
        );
      }

      for (final bad in <String>[
        '',
        '   ',
        '../../evil',
        'v1/sub',
        'v 1',
        '.leadingdot',
        '-leadingdash',
      ]) {
        expect(
          () => SundialsBuildOptions.validateReleaseVersion(bad),
          throwsFormatException,
          reason: 'Should reject tag "$bad"',
        );
      }
    });
  });

  group('Real hook/build.dart main — system mode', () {
    test('Linux system default emits libsundials.so with file=null', () async {
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
        check: (input, output) {
          expect(output.assets.code, hasLength(1));
          final asset = output.assets.code.single;
          expect(
            asset.id,
            equals('package:sundials_solvers/$sundialsAssetName'),
          );
          expect(asset.file, isNull);
          expect(
            asset.linkMode,
            equals(DynamicLoadingSystem(Uri.file('libsundials.so'))),
          );
          expect(
            output.dependencies,
            contains(input.packageRoot.resolve('pubspec.yaml')),
          );
        },
      );
    });

    test(
      'macOS system default emits libsundials.dylib with file=null',
      () async {
        await testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.macOS,
          targetArchitecture: Architecture.arm64,
          userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
          check: (input, output) {
            expect(output.assets.code, hasLength(1));
            final asset = output.assets.code.single;
            expect(asset.file, isNull);
            expect(
              asset.linkMode,
              equals(DynamicLoadingSystem(Uri.file('libsundials.dylib'))),
            );
          },
        );
      },
    );

    test('Windows system default emits sundials.dll with file=null', () async {
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.windows,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
        check: (input, output) {
          expect(output.assets.code, hasLength(1));
          final asset = output.assets.code.single;
          expect(asset.file, isNull);
          expect(
            asset.linkMode,
            equals(DynamicLoadingSystem(Uri.file('sundials.dll'))),
          );
        },
      );
    });

    test('Android and iOS system defaults emit platform dylib names', () async {
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.android,
        targetArchitecture: Architecture.arm64,
        userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
        check: (input, output) {
          final asset = output.assets.code.single;
          expect(asset.file, isNull);
          expect(
            asset.linkMode,
            equals(DynamicLoadingSystem(Uri.file('libsundials.so'))),
          );
        },
      );

      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.iOS,
        targetArchitecture: Architecture.arm64,
        targetIOSSdk: IOSSdk.iPhoneOS,
        userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
        check: (input, output) {
          final asset = output.assets.code.single;
          expect(asset.file, isNull);
          expect(
            asset.linkMode,
            equals(DynamicLoadingSystem(Uri.file('libsundials.dylib'))),
          );
        },
      );
    });

    test('custom library override applies in system mode', () async {
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines(<String, Object?>{
          'buildMode': 'system',
          'library': '/opt/sundials/lib/libsundials_custom.so',
        }),
        check: (input, output) {
          final asset = output.assets.code.single;
          expect(
            asset.linkMode,
            equals(
              DynamicLoadingSystem(
                Uri.file('/opt/sundials/lib/libsundials_custom.so'),
              ),
            ),
          );
        },
      );
    });

    test(
      'invalid non-String or empty library throws FormatException',
      () async {
        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{
              'buildMode': 'system',
              'library': 42,
            }),
            check: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );

        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{
              'buildMode': 'system',
              'library': '   ',
            }),
            check: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });

  group('Real hook/build.dart main — local mode', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sundials_local_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'localLibraryPath (relative) copies to canonical name and tracks dependency',
      () async {
        final libDir = await Directory(
          p.join(tempDir.path, 'custom_dir'),
        ).create(recursive: true);
        final srcFile = File(p.join(libDir.path, 'libmy_sundials_build.so'));
        final payload = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'explicit-local',
        );
        await srcFile.writeAsBytes(payload);

        await testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          userDefines: _userDefines(<String, Object?>{
            'buildMode': 'local',
            'localLibraryPath': 'custom_dir/libmy_sundials_build.so',
          }, basePath: tempDir.uri),
          check: (input, output) {
            expect(output.assets.code, hasLength(1));
            final asset = output.assets.code.single;
            expect(
              asset.id,
              equals('package:sundials_solvers/$sundialsAssetName'),
            );
            expect(asset.linkMode, equals(DynamicLoadingBundled()));
            expect(
              p.basename(asset.file!.toFilePath()),
              equals('libsundials.so'),
            );
            expect(
              File.fromUri(asset.file!).readAsBytesSync(),
              equals(payload),
            );
            expect(output.dependencies, contains(srcFile.uri));
            expect(
              output.dependencies,
              contains(input.packageRoot.resolve('pubspec.yaml')),
            );
          },
        );
      },
    );

    test(
      'localPath without trailing slash prefers canonical name over artifact name and falls back to artifact name',
      () async {
        final bothDir = await Directory(
          p.join(tempDir.path, 'libs_both'),
        ).create(recursive: true);
        final artifactOnlyDir = await Directory(
          p.join(tempDir.path, 'libs_artifact'),
        ).create(recursive: true);

        final canonicalBytes = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'canonical-wins',
        );
        final artifactBytes = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'artifact-fallback',
        );

        await File(
          p.join(bothDir.path, 'libsundials.so'),
        ).writeAsBytes(canonicalBytes);
        await File(
          p.join(bothDir.path, 'libsundials-linux-x64.so'),
        ).writeAsBytes(artifactBytes);

        // Canonical name wins when both exist.
        await testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          userDefines: _userDefines(<String, Object?>{
            'buildMode': 'local',
            'localPath': 'libs_both',
          }, basePath: tempDir.uri),
          check: (input, output) {
            final asset = output.assets.code.single;
            expect(
              File.fromUri(asset.file!).readAsBytesSync(),
              equals(canonicalBytes),
            );
          },
        );

        // Falls back to artifact name when canonical name is absent.
        await File(
          p.join(artifactOnlyDir.path, 'libsundials-linux-x64.so'),
        ).writeAsBytes(artifactBytes);

        await testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          userDefines: _userDefines(<String, Object?>{
            'buildMode': 'local',
            'localPath': 'libs_artifact',
          }, basePath: tempDir.uri),
          check: (input, output) {
            final asset = output.assets.code.single;
            expect(
              p.basename(asset.file!.toFilePath()),
              equals('libsundials.so'),
            );
            expect(
              File.fromUri(asset.file!).readAsBytesSync(),
              equals(artifactBytes),
            );
          },
        );
      },
    );

    test('local mode copies symlinked shared library cleanly', () async {
      final realFile = File(p.join(tempDir.path, 'libsundials.so.7.9.0'));
      final payload = syntheticBinaryPayload(
        SundialsTarget.linuxX64,
        'symlink-target',
      );
      await realFile.writeAsBytes(payload);

      final linkPath = p.join(tempDir.path, 'libsundials.so');
      await Link(linkPath).create(realFile.path);

      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines(<String, Object?>{
          'buildMode': 'local',
          'localLibraryPath': linkPath,
        }),
        check: (input, output) {
          final asset = output.assets.code.single;
          expect(asset.linkMode, equals(DynamicLoadingBundled()));
          expect(File.fromUri(asset.file!).readAsBytesSync(), equals(payload));
        },
      );
    });

    test(
      'missing local files and missing path options fail explicitly',
      () async {
        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{'buildMode': 'local'}),
            check: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );

        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{
              'buildMode': 'local',
              'localPath': 'does_not_exist',
            }, basePath: tempDir.uri),
            check: (_, _) {},
          ),
          throwsA(isA<FileSystemException>()),
        );

        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{
              'buildMode': 'local',
              'localLibraryPath': 'missing.so',
            }, basePath: tempDir.uri),
            check: (_, _) {},
          ),
          throwsA(isA<FileSystemException>()),
        );
      },
    );
  });

  group('Real hook/build.dart main — fail-closed, errors, and edge cases', () {
    test(
      'omitted buildMode defaults to fetch, ignores injected hash defines, and fails closed',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final requestedPaths = <String>[];
        final untrustedBytes = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'untrusted',
        );
        final untrustedHash = sha256.convert(untrustedBytes).toString();

        server.listen((request) async {
          requestedPaths.add(request.uri.path);
          request.response
            ..statusCode = HttpStatus.ok
            ..add(untrustedBytes);
          await request.response.close();
        });

        // 1. Test against pinned override: hash mismatch rejects untrusted
        // bytes even when user-defines try to inject matching hash keys.
        const testVersion = 'binaries-7.9.0-test';
        await expectLater(
          () => testCodeBuildHook(
            mainMethod: (args) => build_hook.runSundialsBuildHook(
              args,
              fileHashesOverride: <String, String>{
                'libsundials-linux-x64.so': '0' * 64,
              },
              versionOverride: testVersion,
            ),
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{
              'releaseBaseUrl': 'http://127.0.0.1:${server.port}',
              'fileHashes': <String, String>{
                'libsundials-linux-x64.so': untrustedHash,
              },
              'sha256': untrustedHash,
            }),
            check: (_, _) {},
          ),
          throwsA(isA<ArtifactHashMismatchException>()),
        );
        expect(
          requestedPaths,
          equals(<String>['/$testVersion/libsundials-linux-x64.so']),
        );

        // 2. Test real build_hook.main directly: fails closed with StateError
        // when hashes.dart is unreleased/empty, or ArtifactHashMismatchException
        // once hashes.dart is populated.
        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{
              'releaseBaseUrl': 'http://127.0.0.1:${server.port}',
              'fileHashes': <String, String>{
                'libsundials-linux-x64.so': untrustedHash,
              },
              'sha256': untrustedHash,
            }),
            check: (_, _) {},
          ),
          throwsA(
            manifest.fileHashes.isEmpty
                ? isA<StateError>()
                : isA<ArtifactHashMismatchException>(),
          ),
        );
      },
    );

    test('missing hash in manifest throws StateError', () async {
      await expectLater(
        () => testCodeBuildHook(
          mainMethod: (args) => build_hook.runSundialsBuildHook(
            args,
            fileHashesOverride: const <String, String>{},
            versionOverride: 'binaries-7.9.0-test',
          ),
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          userDefines: _userDefines(<String, Object?>{'buildMode': 'fetch'}),
          check: (_, _) {},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test(
      'invalid buildMode, URL, and path types throw FormatException',
      () async {
        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(<String, Object?>{'buildMode': 'bogus'}),
            check: (_, _) {},
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('Unsupported buildMode'),
                contains('user_defines'),
              ),
            ),
          ),
        );

        for (final badDefines in <Map<String, Object?>>[
          <String, Object?>{'buildMode': 123},
          <String, Object?>{
            'buildMode': 'fetch',
            'releaseBaseUrl': 'ftp://example.com/releases',
          },
          <String, Object?>{'buildMode': 'fetch', 'releaseBaseUrl': 99},
          <String, Object?>{'buildMode': 'local', 'localPath': 42},
          <String, Object?>{'buildMode': 'local', 'localPath': '   '},
          <String, Object?>{'buildMode': 'local', 'localLibraryPath': true},
          <String, Object?>{'buildMode': 'local', 'localLibraryPath': ''},
        ]) {
          await expectLater(
            () => testCodeBuildHook(
              mainMethod: build_hook.main,
              targetOS: OS.linux,
              targetArchitecture: Architecture.x64,
              userDefines: _userDefines(badDefines),
              check: (_, _) {},
            ),
            throwsA(isA<FormatException>()),
            reason: 'Should reject defines $badDefines',
          );
        }
      },
    );

    test('LinkModePreference.static throws UnsupportedError', () async {
      await expectLater(
        () => testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          linkModePreference: LinkModePreference.static,
          userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
          check: (_, _) {},
        ),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('unsupported targets throw UnsupportedError', () async {
      final unsupportedCases = <(OS, Architecture, IOSSdk)>[
        (OS.fuchsia, Architecture.x64, IOSSdk.iPhoneOS),
        (OS.linux, Architecture.ia32, IOSSdk.iPhoneOS),
        (OS.iOS, Architecture.x64, IOSSdk.iPhoneOS),
      ];

      for (final (os, arch, iosSdk) in unsupportedCases) {
        await expectLater(
          () => testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: os,
            targetArchitecture: arch,
            targetIOSSdk: iosSdk,
            userDefines: _userDefines(<String, Object?>{'buildMode': 'system'}),
            check: (_, _) {},
          ),
          throwsA(isA<UnsupportedError>()),
          reason: 'Expected UnsupportedError for ($os, $arch, $iosSdk)',
        );
      }
    });

    test('buildCodeAssets == false returns cleanly with 0 assets', () async {
      await testBuildHook(
        mainMethod: build_hook.main,
        extensions: const <ProtocolExtension>[],
        check: (input, output) {
          expect(input.config.buildCodeAssets, isFalse);
          expect(output.assets.encodedAssets, isEmpty);
        },
      );
    });
  });

  group('End-to-end fetch mode across all 11 targets & HTTP redirects', () {
    const testVersion = 'v0.1.0-test';
    late HttpServer server;
    late Map<String, Uint8List> payloads;
    late Map<String, String> testHashes;
    late List<String> requestedPaths;

    setUp(() async {
      payloads = <String, Uint8List>{};
      testHashes = <String, String>{};
      requestedPaths = <String>[];

      for (final target in supportedSundialsTargets) {
        final bytes = syntheticBinaryPayload(target, 'sundials');
        payloads[target.artifactName] = bytes;
        testHashes[target.artifactName] = sha256.convert(bytes).toString();
      }

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final reqPath = request.uri.path;
        requestedPaths.add(reqPath);

        if (reqPath.startsWith('/redirect/$testVersion/')) {
          final artifact = reqPath.substring('/redirect/$testVersion/'.length);
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/cdn/$artifact');
          await request.response.close();
          return;
        }

        String? artifact;
        if (reqPath.startsWith('/$testVersion/')) {
          artifact = reqPath.substring('/$testVersion/'.length);
        } else if (reqPath.startsWith('/cdn/')) {
          artifact = reqPath.substring('/cdn/'.length);
        }

        final bytes = artifact == null ? null : payloads[artifact];
        if (bytes == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }

        request.response
          ..statusCode = HttpStatus.ok
          ..add(bytes);
        await request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    for (final target in supportedSundialsTargets) {
      test('fetch + verify succeeds for ${target.targetKey}', () async {
        requestedPaths.clear();
        await testCodeBuildHook(
          mainMethod: (args) => build_hook.runSundialsBuildHook(
            args,
            fileHashesOverride: testHashes,
            versionOverride: testVersion,
          ),
          targetOS: target.os,
          targetArchitecture: target.architecture,
          targetIOSSdk: target.iosSdk ?? IOSSdk.iPhoneOS,
          userDefines: _userDefines(<String, Object?>{
            'buildMode': 'fetch',
            'releaseBaseUrl': 'http://127.0.0.1:${server.port}',
          }),
          check: (input, output) {
            expect(
              requestedPaths,
              equals(<String>['/$testVersion/${target.artifactName}']),
            );

            expect(output.assets.code, hasLength(1));
            final asset = output.assets.code.single;
            expect(
              asset.id,
              equals('package:sundials_solvers/$sundialsAssetName'),
            );
            expect(asset.linkMode, equals(DynamicLoadingBundled()));
            expect(
              p.basename(asset.file!.toFilePath()),
              equals(target.canonicalName),
            );
            expect(
              asset.file!.toFilePath(),
              contains('sundials-$testVersion/${target.targetKey}'),
            );
            expect(
              File.fromUri(asset.file!).readAsBytesSync(),
              equals(payloads[target.artifactName]),
            );
          },
        );
      });
    }

    test('follows HTTP 302 redirects and verifies SHA-256', () async {
      requestedPaths.clear();
      await testCodeBuildHook(
        mainMethod: (args) => build_hook.runSundialsBuildHook(
          args,
          fileHashesOverride: testHashes,
          versionOverride: testVersion,
        ),
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines(<String, Object?>{
          'releaseBaseUrl': 'http://127.0.0.1:${server.port}/redirect',
        }),
        check: (input, output) {
          expect(
            requestedPaths,
            equals(<String>[
              '/redirect/$testVersion/libsundials-linux-x64.so',
              '/cdn/libsundials-linux-x64.so',
            ]),
          );
          expect(output.assets.code, hasLength(1));
        },
      );
    });
  });

  group('ArtifactFetcher retries, cache reuse, corruption & timeouts', () {
    const testVersion = 'v0.1.0-cache';
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sundials_cache_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('SHA-256 mismatch throws and leaves 0 files in cache dir', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..add(utf8.encode('tampered-artifact-bytes'));
        await request.response.close();
      });

      final sharedDir = await Directory(
        p.join(tempDir.path, 'shared_mismatch'),
      ).create(recursive: true);

      final fetcher = ArtifactFetcher(
        initialRetryDelay: const Duration(milliseconds: 5),
      );
      await expectLater(
        () => fetcher.fetchVerified(
          outputDirectoryShared: sharedDir.uri,
          version: testVersion,
          targetKey: 'linux-x64',
          artifactName: 'libsundials-linux-x64.so',
          canonicalFileName: 'libsundials.so',
          downloadUri: Uri.parse(
            'http://127.0.0.1:${server.port}/$testVersion/libsundials-linux-x64.so',
          ),
          expectedSha256: 'a' * 64,
        ),
        throwsA(isA<ArtifactHashMismatchException>()),
      );

      final remainingFiles = sharedDir
          .listSync(recursive: true)
          .whereType<File>()
          .toList();
      expect(remainingFiles, isEmpty);
    });

    test('HTTP 404 fails immediately without retry and leaves 0 files', () async {
      var requestCount = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        requestCount++;
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final sharedDir = await Directory(
        p.join(tempDir.path, 'shared_404'),
      ).create(recursive: true);

      final fetcher = ArtifactFetcher(
        maxAttempts: 3,
        initialRetryDelay: const Duration(milliseconds: 5),
      );
      await expectLater(
        () => fetcher.fetchVerified(
          outputDirectoryShared: sharedDir.uri,
          version: testVersion,
          targetKey: 'linux-x64',
          artifactName: 'libsundials-linux-x64.so',
          canonicalFileName: 'libsundials.so',
          downloadUri: Uri.parse(
            'http://127.0.0.1:${server.port}/$testVersion/libsundials-linux-x64.so',
          ),
          expectedSha256: 'b' * 64,
        ),
        throwsA(
          isA<ArtifactDownloadException>().having(
            (e) => e.statusCode,
            'statusCode',
            equals(HttpStatus.notFound),
          ),
        ),
      );

      expect(requestCount, equals(1));
      expect(sharedDir.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test(
      'HTTP 500 retries with backoff and succeeds when server recovers',
      () async {
        final goodBytes = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'retry-ok',
        );
        final goodHash = sha256.convert(goodBytes).toString();
        var requestCount = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          requestCount++;
          if (requestCount < 3) {
            request.response.statusCode = HttpStatus.internalServerError;
          } else {
            request.response
              ..statusCode = HttpStatus.ok
              ..add(goodBytes);
          }
          await request.response.close();
        });

        final sharedDir = await Directory(
          p.join(tempDir.path, 'shared_retry_ok'),
        ).create(recursive: true);

        final fetcher = ArtifactFetcher(
          maxAttempts: 3,
          initialRetryDelay: const Duration(milliseconds: 5),
        );
        final cachedUri = await fetcher.fetchVerified(
          outputDirectoryShared: sharedDir.uri,
          version: testVersion,
          targetKey: 'linux-x64',
          artifactName: 'libsundials-linux-x64.so',
          canonicalFileName: 'libsundials.so',
          downloadUri: Uri.parse(
            'http://127.0.0.1:${server.port}/$testVersion/libsundials-linux-x64.so',
          ),
          expectedSha256: goodHash,
        );

        expect(requestCount, equals(3));
        expect(File.fromUri(cachedUri).readAsBytesSync(), equals(goodBytes));
      },
    );

    test(
      'persistent HTTP 503 exhausts retries and throws ArtifactDownloadException',
      () async {
        var requestCount = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          requestCount++;
          request.response.statusCode = HttpStatus.serviceUnavailable;
          await request.response.close();
        });

        final sharedDir = await Directory(
          p.join(tempDir.path, 'shared_retry_fail'),
        ).create(recursive: true);

        final fetcher = ArtifactFetcher(
          maxAttempts: 3,
          initialRetryDelay: const Duration(milliseconds: 5),
        );
        await expectLater(
          () => fetcher.fetchVerified(
            outputDirectoryShared: sharedDir.uri,
            version: testVersion,
            targetKey: 'linux-x64',
            artifactName: 'libsundials-linux-x64.so',
            canonicalFileName: 'libsundials.so',
            downloadUri: Uri.parse(
              'http://127.0.0.1:${server.port}/$testVersion/libsundials-linux-x64.so',
            ),
            expectedSha256: 'c' * 64,
          ),
          throwsA(
            isA<ArtifactDownloadException>().having(
              (e) => e.statusCode,
              'statusCode',
              equals(HttpStatus.serviceUnavailable),
            ),
          ),
        );

        expect(requestCount, equals(3));
        expect(sharedDir.listSync(recursive: true).whereType<File>(), isEmpty);
      },
    );

    test(
      'ArtifactFetcher reuses verified cache (0 HTTP) and heals or deletes corrupt cache',
      () async {
        final goodBytes = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'good',
        );
        final goodHash = sha256.convert(goodBytes).toString();
        var serveMode = 'good';
        var requestCount = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          requestCount++;
          if (serveMode == '404') {
            request.response.statusCode = HttpStatus.notFound;
          } else if (serveMode == 'bad-hash') {
            request.response
              ..statusCode = HttpStatus.ok
              ..add(utf8.encode('remote-tampered-bytes'));
          } else {
            request.response
              ..statusCode = HttpStatus.ok
              ..add(goodBytes);
          }
          await request.response.close();
        });

        final sharedDir = await Directory(
          p.join(tempDir.path, 'shared_unit'),
        ).create(recursive: true);
        final fetcher = ArtifactFetcher(
          initialRetryDelay: const Duration(milliseconds: 5),
        );
        final downloadUri = Uri.parse(
          'http://127.0.0.1:${server.port}/$testVersion/libsundials-linux-x64.so',
        );

        // 1. Cold fetch downloads once.
        final cachedUri = await fetcher.fetchVerified(
          outputDirectoryShared: sharedDir.uri,
          version: testVersion,
          targetKey: 'linux-x64',
          artifactName: 'libsundials-linux-x64.so',
          canonicalFileName: 'libsundials.so',
          downloadUri: downloadUri,
          expectedSha256: goodHash,
        );
        expect(requestCount, equals(1));
        expect(File.fromUri(cachedUri).readAsBytesSync(), equals(goodBytes));

        // 2. Warm cache hit makes 0 HTTP requests.
        final secondUri = await fetcher.fetchVerified(
          outputDirectoryShared: sharedDir.uri,
          version: testVersion,
          targetKey: 'linux-x64',
          artifactName: 'libsundials-linux-x64.so',
          canonicalFileName: 'libsundials.so',
          downloadUri: downloadUri,
          expectedSha256: goodHash,
        );
        expect(secondUri, equals(cachedUri));
        expect(requestCount, equals(1));

        // 3. Corrupt cache with healthy server: re-fetches and heals.
        await File.fromUri(cachedUri).writeAsBytes(utf8.encode('corrupted!'));
        final healedUri = await fetcher.fetchVerified(
          outputDirectoryShared: sharedDir.uri,
          version: testVersion,
          targetKey: 'linux-x64',
          artifactName: 'libsundials-linux-x64.so',
          canonicalFileName: 'libsundials.so',
          downloadUri: downloadUri,
          expectedSha256: goodHash,
        );
        expect(healedUri, equals(cachedUri));
        expect(requestCount, equals(2));
        expect(File.fromUri(healedUri).readAsBytesSync(), equals(goodBytes));

        // 4. Corrupt cache with 404 server: deletes corrupt file AND throws.
        await File.fromUri(cachedUri).writeAsBytes(utf8.encode('poisoned!'));
        serveMode = '404';
        await expectLater(
          () => fetcher.fetchVerified(
            outputDirectoryShared: sharedDir.uri,
            version: testVersion,
            targetKey: 'linux-x64',
            artifactName: 'libsundials-linux-x64.so',
            canonicalFileName: 'libsundials.so',
            downloadUri: downloadUri,
            expectedSha256: goodHash,
          ),
          throwsA(isA<ArtifactDownloadException>()),
        );
        expect(File.fromUri(cachedUri).existsSync(), isFalse);

        // 5. Corrupt cache with bad-hash server: deletes corrupt file AND
        // throws ArtifactHashMismatchException, leaving 0 files on disk.
        await File.fromUri(cachedUri).writeAsBytes(utf8.encode('poisoned-2!'));
        serveMode = 'bad-hash';
        await expectLater(
          () => fetcher.fetchVerified(
            outputDirectoryShared: sharedDir.uri,
            version: testVersion,
            targetKey: 'linux-x64',
            artifactName: 'libsundials-linux-x64.so',
            canonicalFileName: 'libsundials.so',
            downloadUri: downloadUri,
            expectedSha256: goodHash,
          ),
          throwsA(isA<ArtifactHashMismatchException>()),
        );
        expect(sharedDir.listSync(recursive: true).whereType<File>(), isEmpty);
      },
    );

    test(
      'end-to-end 3-invocation hook run shares cache (0 GETs on run 2) and recovers corrupt cache',
      () async {
        const target = SundialsTarget.linuxX64;
        final libBytes = syntheticBinaryPayload(target, 'e2e-sundials');
        final hashes = <String, String>{
          target.artifactName: sha256.convert(libBytes).toString(),
        };

        final requestedPaths = <String>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          requestedPaths.add(request.uri.path);
          if (request.uri.pathSegments.last == target.artifactName) {
            request.response
              ..statusCode = HttpStatus.ok
              ..add(libBytes);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });

        final sharedDir = await Directory(
          p.join(tempDir.path, 'shared_e2e'),
        ).create(recursive: true);
        final defines = _userDefines(<String, Object?>{
          'buildMode': 'fetch',
          'releaseBaseUrl': 'http://127.0.0.1:${server.port}',
        });

        // Invocation 1: downloads once.
        final out1 = await _invokeHookWithSharedDir(
          workspaceDir: tempDir,
          outputDirectoryShared: sharedDir.uri,
          target: target,
          userDefines: defines,
          fileHashesOverride: hashes,
          versionOverride: testVersion,
          runId: 'run1',
        );
        expect(requestedPaths, hasLength(1));
        expect(out1.assets.code, hasLength(1));

        // Invocation 2: warm cache hit (0 additional GETs).
        final out2 = await _invokeHookWithSharedDir(
          workspaceDir: tempDir,
          outputDirectoryShared: sharedDir.uri,
          target: target,
          userDefines: defines,
          fileHashesOverride: hashes,
          versionOverride: testVersion,
          runId: 'run2',
        );
        expect(requestedPaths, hasLength(1));
        expect(out2.assets.code, hasLength(1));

        // Invocation 3: corrupt cache -> re-fetches and heals (+1 GET).
        final cachedAsset = out2.assets.code.single;
        await File.fromUri(
          cachedAsset.file!,
        ).writeAsBytes(utf8.encode('tampered-in-cache'));

        final out3 = await _invokeHookWithSharedDir(
          workspaceDir: tempDir,
          outputDirectoryShared: sharedDir.uri,
          target: target,
          userDefines: defines,
          fileHashesOverride: hashes,
          versionOverride: testVersion,
          runId: 'run3',
        );
        expect(requestedPaths, hasLength(2));
        expect(requestedPaths.last, endsWith('/${target.artifactName}'));
        expect(
          File.fromUri(out3.assets.code.single.file!).readAsBytesSync(),
          equals(libBytes),
        );
      },
    );

    test(
      'stalled HTTP 404 body respects requestTimeout and concurrent corrupt-cache self-heals',
      () async {
        // 1. Stalled HTTP 404 body does not hang past requestTimeout.
        final socketServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(socketServer.close);
        socketServer.listen((client) {
          client.write(
            'HTTP/1.1 404 Not Found\r\nContent-Length: 1024\r\n\r\nhello',
          );
        });

        final sharedDir = await Directory(
          p.join(tempDir.path, 'stalled_404'),
        ).create(recursive: true);
        final fastFetcher = ArtifactFetcher(
          maxAttempts: 1,
          requestTimeout: const Duration(milliseconds: 150),
        );
        await expectLater(
          fastFetcher
              .fetchVerified(
                outputDirectoryShared: sharedDir.uri,
                version: 'v0.1.0',
                targetKey: 'linux-x64',
                artifactName: 'libsundials-linux-x64.so',
                canonicalFileName: 'libsundials.so',
                downloadUri: Uri.parse(
                  'http://127.0.0.1:${socketServer.port}/v0.1.0/libsundials-linux-x64.so',
                ),
                expectedSha256: 'a' * 64,
              )
              .timeout(const Duration(seconds: 2)),
          throwsA(isA<ArtifactDownloadException>()),
        );

        // 2. Concurrent corrupt-cache self-heal recovers without PathNotFoundException.
        final goodBytes = syntheticBinaryPayload(
          SundialsTarget.linuxX64,
          'conc',
        );
        final goodHash = sha256.convert(goodBytes).toString();
        final httpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => httpServer.close(force: true));
        httpServer.listen((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..add(goodBytes);
          await req.response.close();
        });

        final concShared = await Directory(
          p.join(tempDir.path, 'conc_shared'),
        ).create(recursive: true);
        final fetcher = ArtifactFetcher();
        final cacheUri = fetcher.cacheFileUri(
          outputDirectoryShared: concShared.uri,
          version: 'v0.1.0',
          targetKey: 'linux-x64',
          canonicalFileName: 'libsundials.so',
        );
        await File.fromUri(cacheUri).parent.create(recursive: true);
        await File.fromUri(cacheUri).writeAsBytes(utf8.encode('corrupt'));

        final uris = await Future.wait(<Future<Uri>>[
          for (var i = 0; i < 6; i++)
            fetcher.fetchVerified(
              outputDirectoryShared: concShared.uri,
              version: 'v0.1.0',
              targetKey: 'linux-x64',
              artifactName: 'libsundials-linux-x64.so',
              canonicalFileName: 'libsundials.so',
              downloadUri: Uri.parse(
                'http://127.0.0.1:${httpServer.port}/v0.1.0/libsundials-linux-x64.so',
              ),
              expectedSha256: goodHash,
            ),
        ]);
        expect(uris, hasLength(6));
        expect(File.fromUri(cacheUri).readAsBytesSync(), equals(goodBytes));
      },
    );
  });

  group('tool/regenerate_hashes.dart CLI', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sundials_regen_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      '--dir and --base-url emit identical valid hashes.dart; incomplete dir fails unless --allow-partial',
      () async {
        final artifactDir = await Directory(
          p.join(tempDir.path, 'artifacts'),
        ).create(recursive: true);
        final expectedHashes = <String, String>{};
        final payloadByName = <String, Uint8List>{};

        for (final target in supportedSundialsTargets) {
          for (final (artifact, label) in [
            (target.artifactName, 'regen-sundials'),
            (target.staticArtifactName, 'regen-sundials-static'),
          ]) {
            final bytes = syntheticBinaryPayload(target, label);
            payloadByName[artifact] = bytes;
            expectedHashes[artifact] = sha256.convert(bytes).toString();
            await File(p.join(artifactDir.path, artifact)).writeAsBytes(bytes);
          }
        }

        // 1. Test --dir mode.
        final dirOutputPath = p.join(tempDir.path, 'hashes_dir.dart');
        final dirResult =
            await Process.run(Platform.resolvedExecutable, <String>[
              'tool/regenerate_hashes.dart',
              '--version',
              'binaries-7.9.0-test',
              '--dir',
              artifactDir.path,
              '--output',
              dirOutputPath,
            ]);
        expect(
          dirResult.exitCode,
          equals(0),
          reason: 'stderr: ${dirResult.stderr}',
        );
        final dirGenerated = await File(dirOutputPath).readAsString();
        expect(
          dirGenerated,
          contains("const String version = 'binaries-7.9.0-test';"),
        );
        for (final entry in expectedHashes.entries) {
          expect(dirGenerated, contains("'${entry.key}':"));
          expect(dirGenerated, contains("'${entry.value}',"));
        }

        // Verify generated file passes `dart analyze --fatal-infos`.
        final analyzeResult = await Process.run(
          Platform.resolvedExecutable,
          <String>['analyze', '--fatal-infos', dirOutputPath],
        );
        expect(
          analyzeResult.exitCode,
          equals(0),
          reason:
              'stdout: ${analyzeResult.stdout}\nstderr: ${analyzeResult.stderr}',
        );

        // 2. Test --base-url mode against local HttpServer.
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          final name = request.uri.pathSegments.last;
          final bytes = payloadByName[name];
          if (bytes == null) {
            request.response.statusCode = HttpStatus.notFound;
          } else {
            request.response
              ..statusCode = HttpStatus.ok
              ..add(bytes);
          }
          await request.response.close();
        });

        final httpOutputPath = p.join(tempDir.path, 'hashes_http.dart');
        final httpResult =
            await Process.run(Platform.resolvedExecutable, <String>[
              'tool/regenerate_hashes.dart',
              '--version',
              'binaries-7.9.0-test',
              '--base-url',
              'http://127.0.0.1:${server.port}',
              '--output',
              httpOutputPath,
            ]);
        expect(
          httpResult.exitCode,
          equals(0),
          reason: 'stderr: ${httpResult.stderr}',
        );
        expect(await File(httpOutputPath).readAsString(), equals(dirGenerated));

        // 3. Test incomplete directory (10/11 files) refuses to overwrite.
        await File(p.join(artifactDir.path, allArtifactNames.last)).delete();
        final sentinelFile = File(p.join(tempDir.path, 'sentinel_hashes.dart'));
        const sentinelContent = '// DO NOT OVERWRITE\n';
        await sentinelFile.writeAsString(sentinelContent);

        final incompleteResult =
            await Process.run(Platform.resolvedExecutable, <String>[
              'tool/regenerate_hashes.dart',
              '--version',
              'binaries-7.9.0-test',
              '--dir',
              artifactDir.path,
              '--output',
              sentinelFile.path,
            ]);
        expect(incompleteResult.exitCode, isNot(equals(0)));
        expect(await sentinelFile.readAsString(), equals(sentinelContent));

        // 4. --allow-partial writes partial manifest.
        final partialOutputPath = p.join(tempDir.path, 'hashes_partial.dart');
        final partialResult =
            await Process.run(Platform.resolvedExecutable, <String>[
              'tool/regenerate_hashes.dart',
              '--version',
              'binaries-7.9.0-test',
              '--dir',
              artifactDir.path,
              '--output',
              partialOutputPath,
              '--allow-partial',
            ]);
        expect(
          partialResult.exitCode,
          equals(0),
          reason: 'stderr: ${partialResult.stderr}',
        );
        final partialContent = await File(partialOutputPath).readAsString();
        expect(partialContent, isNot(contains(allArtifactNames.last)));
        expect(partialContent, contains(allArtifactNames.first));
      },
    );

    test(
      'CLI rejects invalid flag combinations cleanly with exit code 2',
      () async {
        final badCli1 = await Process.run(Platform.resolvedExecutable, <String>[
          'tool/regenerate_hashes.dart',
          '--dir',
          tempDir.path,
          '--repo',
          'mosuem/other',
          '--version',
          'v0.1.0',
        ]);
        expect(badCli1.exitCode, equals(2));

        final badCli2 = await Process.run(Platform.resolvedExecutable, <String>[
          'tool/regenerate_hashes.dart',
          '--dir',
          tempDir.path,
          '--version',
          '../../evil',
        ]);
        expect(badCli2.exitCode, equals(2));

        final badCli3 = await Process.run(Platform.resolvedExecutable, <String>[
          'tool/regenerate_hashes.dart',
          '--dir',
          tempDir.path,
          '--version',
          'v0.1.0',
          '--output',
          tempDir.path,
        ]);
        expect(badCli3.exitCode, equals(2));
      },
    );
  });
}
