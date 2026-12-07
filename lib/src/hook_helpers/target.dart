// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'package:code_assets/code_assets.dart';
import 'package:meta/meta.dart';

/// Relative code asset name for the unified SUNDIALS native bindings.
const String sundialsAssetName = 'src/bindings/sundials_bindings.g.dart';

/// Supported native build/distribution target for `package:sundials_solvers`.
@immutable
final class SundialsTarget {
  /// Stable release target identifier (e.g. `linux-x64`, `ios-arm64-sim`).
  final String targetKey;

  /// Target operating system.
  final OS os;

  /// Target CPU architecture.
  final Architecture architecture;

  /// Target iOS SDK when [os] is [OS.iOS], otherwise `null`.
  final IOSSdk? iosSdk;

  /// Pinned GitHub Release artifact filename for this target.
  final String artifactName;

  /// Canonical OS-native dynamic library filename for this target.
  final String canonicalName;

  const SundialsTarget._({
    required this.targetKey,
    required this.os,
    required this.architecture,
    required this.artifactName,
    required this.canonicalName,
    this.iosSdk,
  });

  /// Default dynamic library name used in `system` build mode.
  String get defaultSystemLibrary => canonicalName;

  /// Pinned GitHub Release artifact filename of the position-independent
  /// static library for this target, which hook/link.dart links into a
  /// tree-shaken dynamic library (e.g. `libsundials-linux-x64.a` or
  /// `sundials-windows-x64.lib`).
  String get staticArtifactName => os.staticlibFileName('sundials-$targetKey');

  /// Canonical OS-native static library filename for this target (e.g.
  /// `libsundials.a` or `sundials.lib`).
  String get staticCanonicalName => os.staticlibFileName('sundials');

  /// Linux x86_64 target.
  static const SundialsTarget linuxX64 = SundialsTarget._(
    targetKey: 'linux-x64',
    os: OS.linux,
    architecture: Architecture.x64,
    artifactName: 'libsundials-linux-x64.so',
    canonicalName: 'libsundials.so',
  );

  /// Linux AArch64 target.
  static const SundialsTarget linuxArm64 = SundialsTarget._(
    targetKey: 'linux-arm64',
    os: OS.linux,
    architecture: Architecture.arm64,
    artifactName: 'libsundials-linux-arm64.so',
    canonicalName: 'libsundials.so',
  );

  /// macOS Apple Silicon (ARM64) target.
  static const SundialsTarget macosArm64 = SundialsTarget._(
    targetKey: 'macos-arm64',
    os: OS.macOS,
    architecture: Architecture.arm64,
    artifactName: 'libsundials-macos-arm64.dylib',
    canonicalName: 'libsundials.dylib',
  );

  /// macOS Intel (x64) target.
  static const SundialsTarget macosX64 = SundialsTarget._(
    targetKey: 'macos-x64',
    os: OS.macOS,
    architecture: Architecture.x64,
    artifactName: 'libsundials-macos-x64.dylib',
    canonicalName: 'libsundials.dylib',
  );

  /// Windows x64 target.
  static const SundialsTarget windowsX64 = SundialsTarget._(
    targetKey: 'windows-x64',
    os: OS.windows,
    architecture: Architecture.x64,
    artifactName: 'sundials-windows-x64.dll',
    canonicalName: 'sundials.dll',
  );

  /// Windows ARM64 target.
  static const SundialsTarget windowsArm64 = SundialsTarget._(
    targetKey: 'windows-arm64',
    os: OS.windows,
    architecture: Architecture.arm64,
    artifactName: 'sundials-windows-arm64.dll',
    canonicalName: 'sundials.dll',
  );

  /// Android ARM64 target.
  static const SundialsTarget androidArm64 = SundialsTarget._(
    targetKey: 'android-arm64',
    os: OS.android,
    architecture: Architecture.arm64,
    artifactName: 'libsundials-android-arm64.so',
    canonicalName: 'libsundials.so',
  );

  /// Android x64 target.
  static const SundialsTarget androidX64 = SundialsTarget._(
    targetKey: 'android-x64',
    os: OS.android,
    architecture: Architecture.x64,
    artifactName: 'libsundials-android-x64.so',
    canonicalName: 'libsundials.so',
  );

  /// iOS device ARM64 target.
  static const SundialsTarget iosArm64 = SundialsTarget._(
    targetKey: 'ios-arm64',
    os: OS.iOS,
    architecture: Architecture.arm64,
    iosSdk: IOSSdk.iPhoneOS,
    artifactName: 'libsundials-ios-arm64.dylib',
    canonicalName: 'libsundials.dylib',
  );

  /// iOS Simulator ARM64 target.
  static const SundialsTarget iosArm64Sim = SundialsTarget._(
    targetKey: 'ios-arm64-sim',
    os: OS.iOS,
    architecture: Architecture.arm64,
    iosSdk: IOSSdk.iPhoneSimulator,
    artifactName: 'libsundials-ios-arm64-sim.dylib',
    canonicalName: 'libsundials.dylib',
  );

  /// iOS Simulator x64 target.
  static const SundialsTarget iosX64Sim = SundialsTarget._(
    targetKey: 'ios-x64-sim',
    os: OS.iOS,
    architecture: Architecture.x64,
    iosSdk: IOSSdk.iPhoneSimulator,
    artifactName: 'libsundials-ios-x64-sim.dylib',
    canonicalName: 'libsundials.dylib',
  );

  /// All 11 supported targets in canonical order.
  static const List<SundialsTarget> allTargets = supportedSundialsTargets;

  /// The 11 sorted release artifact filenames of the dynamic libraries,
  /// which the build hook bundles when linking is disabled.
  static final List<String> dynamicArtifactNames = List<String>.unmodifiable(
    <String>[for (final target in supportedSundialsTargets) target.artifactName]
      ..sort(),
  );

  /// The 11 sorted release artifact filenames of the static libraries, which
  /// the link hook links into tree-shaken dynamic libraries.
  static final List<String> staticArtifactNames = List<String>.unmodifiable(
    <String>[
      for (final target in supportedSundialsTargets) target.staticArtifactName,
    ]..sort(),
  );

  /// All 22 sorted release artifact filenames.
  static final List<String> allArtifactNames = List<String>.unmodifiable(
    <String>[...dynamicArtifactNames, ...staticArtifactNames]..sort(),
  );

  /// Resolves the target descriptor for [code], or returns `null` if
  /// unsupported.
  static SundialsTarget? tryFromCodeConfig(CodeConfig code) {
    final os = code.targetOS;
    final arch = code.targetArchitecture;

    if (os == OS.iOS) {
      final sdk = code.iOS.targetSdk;
      return switch ((arch, sdk)) {
        (Architecture.arm64, IOSSdk.iPhoneOS) => iosArm64,
        (Architecture.arm64, IOSSdk.iPhoneSimulator) => iosArm64Sim,
        (Architecture.x64, IOSSdk.iPhoneSimulator) => iosX64Sim,
        _ => null,
      };
    }

    return switch ((os, arch)) {
      (OS.linux, Architecture.x64) => linuxX64,
      (OS.linux, Architecture.arm64) => linuxArm64,
      (OS.macOS, Architecture.arm64) => macosArm64,
      (OS.macOS, Architecture.x64) => macosX64,
      (OS.windows, Architecture.x64) => windowsX64,
      (OS.windows, Architecture.arm64) => windowsArm64,
      (OS.android, Architecture.arm64) => androidArm64,
      (OS.android, Architecture.x64) => androidX64,
      _ => null,
    };
  }

  /// Resolves the target descriptor for the requested [CodeConfig].
  ///
  /// Throws [UnsupportedError] for unsupported OS/architecture/SDK tuples.
  factory SundialsTarget.fromCodeConfig(CodeConfig code) {
    final target = tryFromCodeConfig(code);
    if (target != null) {
      return target;
    }

    final os = code.targetOS;
    final arch = code.targetArchitecture;
    if (os == OS.iOS) {
      final sdk = code.iOS.targetSdk;
      throw UnsupportedError(
        'Unsupported iOS target: architecture=${arch.name}, '
        'sdk=${sdk.type}. Supported iOS targets are: '
        'ios-arm64 (iphoneos), ios-arm64-sim (iphonesimulator), '
        'and ios-x64-sim (iphonesimulator).',
      );
    }

    throw UnsupportedError(
      'Unsupported SUNDIALS target: os=${os.name}, '
      'architecture=${arch.name}. Supported targets: '
      '${supportedSundialsTargets.map((t) => t.targetKey).join(', ')}.',
    );
  }

  @override
  String toString() => 'SundialsTarget($targetKey)';
}

/// Complete list of all 11 supported prebuilt SUNDIALS release targets.
const List<SundialsTarget> supportedSundialsTargets = <SundialsTarget>[
  SundialsTarget.linuxX64,
  SundialsTarget.linuxArm64,
  SundialsTarget.macosArm64,
  SundialsTarget.macosX64,
  SundialsTarget.windowsX64,
  SundialsTarget.windowsArm64,
  SundialsTarget.androidArm64,
  SundialsTarget.androidX64,
  SundialsTarget.iosArm64,
  SundialsTarget.iosArm64Sim,
  SundialsTarget.iosX64Sim,
];

/// Sorted list of all 22 expected prebuilt SUNDIALS release artifact filenames
/// (11 dynamic and 11 static libraries).
final List<String> allArtifactNames = SundialsTarget.allArtifactNames;
