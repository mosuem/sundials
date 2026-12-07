// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'package:hooks/hooks.dart';

import 'build_options.dart';
import 'fetcher.dart';
import 'target.dart';

/// The prebuilt SUNDIALS libraries of the pinned release for one target, as
/// used by the `fetch` build mode of hook/build.dart and the fallback of
/// hook/link.dart.
final class SundialsPrebuiltLibraries {
  /// Creates the prebuilt libraries of [target] for [input], pinned by
  /// [hashes] of release [releaseVersion].
  SundialsPrebuiltLibraries({
    required this.input,
    required this.options,
    required this.target,
    required this.hashes,
    required String releaseVersion,
    required ArtifactFetcher fetcher,
  }) : releaseVersion = SundialsBuildOptions.validateReleaseVersion(
         releaseVersion,
       ),
       _fetcher = fetcher;

  /// The input of the hook which uses the libraries.
  final HookInput input;

  /// The options of the build hook.
  final SundialsBuildOptions options;

  /// The target of the libraries.
  final SundialsTarget target;

  /// The SHA-256 digests of the release artifacts by name.
  final Map<String, String> hashes;

  /// The release tag the libraries are downloaded from.
  final String releaseVersion;

  final ArtifactFetcher _fetcher;

  /// Whether the pinned release has the static library of [target].
  ///
  /// Releases published before the link hook only have dynamic libraries.
  bool get hasStaticLibrary => hashes.containsKey(target.staticArtifactName);

  /// Returns the verified static or dynamic library, downloading it if it is
  /// not cached.
  Future<Uri> fetch({required bool static}) {
    final artifactName = static
        ? target.staticArtifactName
        : target.artifactName;
    final expectedHash = hashes[artifactName];
    if (expectedHash == null) {
      throw StateError(
        'Missing pinned SHA-256 digest for $artifactName '
        'in hashes.dart (version: $releaseVersion).',
      );
    }
    return _fetcher.fetchVerified(
      outputDirectoryShared: input.outputDirectoryShared,
      version: releaseVersion,
      targetKey: target.targetKey,
      artifactName: artifactName,
      canonicalFileName: static
          ? target.staticCanonicalName
          : target.canonicalName,
      downloadUri: options.artifactUri(releaseVersion, artifactName),
      expectedSha256: expectedHash,
    );
  }
}
