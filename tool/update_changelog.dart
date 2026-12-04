// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

// Adds an entry to the topmost CHANGELOG.md section, used by the automated
// upstream update pull requests.
//
// If the topmost section is already released (its version has no `-wip`
// suffix), a new `<next patch>-wip` section is opened first and pubspec.yaml
// is bumped to match. Existing entries of the topmost section that match
// --replace-pattern are replaced, so that repeated updates leave one entry.
//
// Usage:
//   dart run tool/update_changelog.dart --entry <text> [--replace-pattern <re>]
import 'dart:io';

const String _usage =
    'Usage: dart run tool/update_changelog.dart --entry <text> '
    '[--replace-pattern <regexp>]';

void main(List<String> args) {
  String? entry;
  RegExp? replacePattern;
  for (var i = 0; i < args.length; i++) {
    String value() {
      if (i + 1 >= args.length) _fail('Missing value for ${args[i]}.');
      return args[++i];
    }

    switch (args[i]) {
      case '--entry':
        entry = value().trim();
      case '--replace-pattern':
        replacePattern = RegExp(value());
      case '-h' || '--help':
        stdout.writeln(_usage);
        return;
      default:
        _fail('Unknown argument "${args[i]}".');
    }
  }
  if (entry == null || entry.isEmpty) _fail('--entry is required.');

  final changelog = File('CHANGELOG.md');
  final pubspec = File('pubspec.yaml');
  final lines = changelog.readAsLinesSync();

  final top = lines.indexWhere((line) => line.startsWith('## '));
  if (top == -1) _fail('CHANGELOG.md has no "## <version>" section.');

  final topVersion = lines[top].substring(3).trim();
  if (!topVersion.endsWith('-wip')) {
    final next = '${_nextPatch(topVersion)}-wip';
    lines.insertAll(top, <String>['## $next', '']);
    _setPubspecVersion(pubspec, next);
    stdout.writeln('Opened CHANGELOG section $next and bumped pubspec.yaml.');
  }

  // The topmost section now spans [top + 1, end).
  var end = lines.indexWhere((line) => line.startsWith('## '), top + 1);
  if (end == -1) end = lines.length;

  final bullet = '- $entry';
  var replaced = false;
  for (var i = end - 1; i > top; i--) {
    final line = lines[i];
    if (replacePattern != null &&
        line.startsWith('- ') &&
        replacePattern.hasMatch(line.substring(2))) {
      if (!replaced) {
        lines[i] = bullet;
        replaced = true;
      } else {
        lines.removeAt(i);
        end--;
      }
    }
  }

  if (!replaced) {
    // Append after the section's last bullet, or right after the heading.
    var insertAt = top + 1;
    for (var i = top + 1; i < end; i++) {
      if (lines[i].startsWith('- ') || lines[i].startsWith('  ')) {
        insertAt = i + 1;
      }
    }
    if (insertAt == top + 1) {
      lines.insertAll(top + 1, <String>['', bullet]);
      if (top + 3 < lines.length && lines[top + 3].isNotEmpty) {
        lines.insert(top + 3, '');
      }
    } else {
      lines.insert(insertAt, bullet);
    }
  }

  changelog.writeAsStringSync('${lines.join('\n')}\n');
  stdout.writeln('CHANGELOG.md: $bullet');
}

String _nextPatch(String version) {
  final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(version);
  if (match == null) _fail('Cannot parse CHANGELOG version "$version".');
  final patch = int.parse(match.group(3)!) + 1;
  return '${match.group(1)}.${match.group(2)}.$patch';
}

void _setPubspecVersion(File pubspec, String version) {
  final pattern = RegExp(r'^version:.*$', multiLine: true);
  final content = pubspec.readAsStringSync();
  if (!pattern.hasMatch(content)) _fail('pubspec.yaml has no version.');
  pubspec.writeAsStringSync(content.replaceFirst(pattern, 'version: $version'));
}

Never _fail(String message) {
  stderr
    ..writeln('Error: $message')
    ..writeln(_usage);
  exit(64);
}
