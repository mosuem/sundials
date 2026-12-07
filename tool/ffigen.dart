// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

/// Generates the raw SUNDIALS bindings in lib/src/bindings/ from ffigen.yaml.
///
/// Run with `dart run tool/ffigen.dart` instead of `dart run ffigen`: on top
/// of the YAML configuration, this annotates every function with
/// `@RecordUse()` so that hook/link.dart only keeps the functions an
/// application uses, generates recorded getters for the addresses of the
/// functions that release SUNDIALS objects (for `NativeFinalizer`s), and adds
/// a doc comment to every binding which the SUNDIALS documentation describes. The vendored headers have next to no
/// comments, so the summaries and links come from the Sphinx inventory
/// (`objects.inv`) and the pages of the SUNDIALS documentation of the version
/// in third_party/headers/sundials/sundials_config.h. The pages are cached in
/// .dart_tool/sundials_docs/.
library;

import 'dart:convert';
import 'dart:io';

import 'package:ffigen/ffigen.dart';
import 'package:logging/logging.dart';

const _bindingsPath = 'lib/src/bindings/sundials_bindings.g.dart';
const _recordUseMappingPath =
    'lib/src/bindings/sundials_record_use_mapping.g.dart';

/// The functions which release SUNDIALS objects, and so need a recorded
/// address getter for a `NativeFinalizer`.
const _finalizers = {'N_VDestroy', 'SUNMatDestroy'};

Future<void> main() async {
  final packageRoot = Platform.script.resolve('../');
  final logger = Logger('ffigen')
    ..onRecord.listen((record) {
      if (record.level >= Level.WARNING) {
        stderr.writeln('${record.level.name}: ${record.message}');
      }
    });

  final config = YamlConfig.fromFile(
    File.fromUri(packageRoot.resolve('ffigen.yaml')),
    logger,
  ).configAdapter();
  final bindings = File.fromUri(packageRoot.resolve(_bindingsPath));

  await FfiGenerator(
    input: config.input,
    output: Output(
      dart: DartOutput(path: bindings.uri),
      // Maps the Dart names of the functions to their symbols, for the link
      // hook.
      // ignore: experimental_member_use
      recordUseMapping: packageRoot.resolve(_recordUseMappingPath),
      symbolFile: config.output.symbolFile,
      commentType: config.output.commentType,
      preamble: config.output.preamble,
      format: config.output.format,
      style: config.output.style,
    ),
    importType: config.importType,
    visitors: [
      ...config.visitors,
      Visitor(
        func: (node) {
          // Lets the link hook keep only the functions an application uses.
          node.recordUse = true;
          if (_finalizers.contains(node.originalName)) {
            node.exposeSymbolAddress = true;
          }
        },
      ),
    ],
    // ignore: deprecated_member_use
    libclangDylib: config.libclangDylib,
  ).generate(logger: logger);

  _recordAddressUses(bindings);

  final version = _sundialsVersion(packageRoot);
  final docs = await SundialsDocs.load(
    version: version,
    cacheDirectory: Directory.fromUri(
      packageRoot.resolve('.dart_tool/sundials_docs/v$version/'),
    ),
  );
  final (source, documented, total) = addDocComments(
    bindings.readAsStringSync(),
    docs,
  );
  bindings.writeAsStringSync(source);
  final format = await Process.run(Platform.resolvedExecutable, [
    'format',
    bindings.path,
  ]);
  if (format.exitCode != 0) {
    throw ProcessException(
      'dart',
      ['format', bindings.path],
      '${format.stdout}\n${format.stderr}',
      format.exitCode,
    );
  }
  stdout.writeln(
    'Generated $_bindingsPath, with doc comments for $documented of $total '
    'declarations.',
  );
}

/// Moves the `addresses` getters into the public extension type
/// `SundialsSymbolAddresses` and annotates them with `@RecordUse()`, so that
/// the link hook keeps the functions whose addresses are used.
///
/// `Native.addressOf` is not recorded as a use of the function, and ffigen
/// generates the getters as instance members of a private class, which can't
/// be recorded.
void _recordAddressUses(File bindings) {
  const classHeader =
      'const addresses = _SymbolAddresses();\n'
      '\n'
      'class _SymbolAddresses {\n'
      '  const _SymbolAddresses();\n';
  final source = bindings.readAsStringSync();
  final start = source.indexOf(classHeader);
  final end = source.indexOf('\n}\n', start);
  if (start < 0 || end < 0) {
    throw StateError('Could not find _SymbolAddresses in ${bindings.path}.');
  }

  final getters = source.substring(start + classHeader.length, end + 1);
  final annotated = getters.replaceAllMapped(
    RegExp(r'^  (?=ffi\.Pointer<)((?:.|\n)*?) get (\w+) =>', multiLine: true),
    (m) =>
        '  /// The address of [${m[2]}], for a `NativeFinalizer`.\n'
        '  @meta.RecordUse()\n'
        '  ${m[1]} get ${m[2]} =>',
  );
  final getterCount = RegExp(r'\bget \w+ =>').allMatches(getters).length;
  final annotationCount = '@meta.RecordUse'.allMatches(annotated).length;
  if (getterCount != _finalizers.length || getterCount != annotationCount) {
    throw StateError(
      'Annotated $annotationCount of $getterCount address getters.',
    );
  }

  bindings.writeAsStringSync(
    '${source.substring(0, start)}'
    '/// The addresses of the functions releasing SUNDIALS objects, for\n'
    '/// `NativeFinalizer`s.\n'
    '///\n'
    '/// Use these instead of `Native.addressOf`, which is not recorded as a\n'
    '/// use of the function, so the link hook would drop it.\n'
    'const sundialsAddresses = SundialsSymbolAddresses._(null);\n'
    '\n'
    '/// The type of [sundialsAddresses].\n'
    'extension type const SundialsSymbolAddresses._(Null _) {\n'
    '$annotated'
    '${source.substring(end + 1)}',
  );
}

/// The SUNDIALS version of the vendored headers, for example `7.9.0`.
String _sundialsVersion(Uri packageRoot) {
  final config = File.fromUri(
    packageRoot.resolve('third_party/headers/sundials/sundials_config.h'),
  ).readAsStringSync();
  final match = RegExp(
    r'^#define SUNDIALS_VERSION "(\d+\.\d+\.\d+)"',
    multiLine: true,
  ).firstMatch(config);
  if (match == null) {
    throw StateError('No SUNDIALS_VERSION in sundials_config.h.');
  }
  return match[1]!;
}

/// The documentation of a C declaration.
typedef Doc = ({String url, String? summary});

/// The C declarations of the SUNDIALS documentation of one version.
final class SundialsDocs {
  SundialsDocs(this.version, this._docs);

  /// The SUNDIALS version, for example `7.9.0`.
  final String version;

  final Map<String, Doc> _docs;

  /// The documentation of the C declaration [name], if any.
  Doc? operator [](String name) => _docs[name];

  /// Downloads the inventory and the pages of the documentation of
  /// [version], or reads them from [cacheDirectory].
  static Future<SundialsDocs> load({
    required String version,
    required Directory cacheDirectory,
  }) async {
    final baseUrl = Uri.parse('https://sundials.readthedocs.io/en/v$version/');
    final client = HttpClient();
    try {
      Future<List<int>> fetch(String path) async {
        final cached = File.fromUri(cacheDirectory.uri.resolve(path));
        if (cached.existsSync()) return cached.readAsBytesSync();
        final request = await client.getUrl(baseUrl.resolve(path));
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException(
            'HTTP ${response.statusCode}',
            uri: baseUrl.resolve(path),
          );
        }
        final bytes = await response.fold<List<int>>(
          <int>[],
          (bytes, chunk) => bytes..addAll(chunk),
        );
        cached.parent.createSync(recursive: true);
        cached.writeAsBytesSync(bytes);
        return bytes;
      }

      final inventory = parseInventory(await fetch('objects.inv'));
      final pages = <String, String>{};
      final docs = <String, Doc>{};
      for (final MapEntry(key: name, value: uri) in inventory.entries) {
        final page = uri.split('#').first;
        final html = pages[page] ??= utf8.decode(await fetch(page));
        docs[name] = (
          url: baseUrl.resolve(uri).toString(),
          summary: extractSummary(html, uri.split('#').last),
        );
      }
      return SundialsDocs(version, docs);
    } finally {
      client.close();
    }
  }
}

/// The C roles of the Sphinx inventory which bindings are generated for.
const _roles = {
  'c:function',
  'c:type',
  'c:struct',
  'c:enum',
  'c:enumerator',
  'c:macro',
};

/// Parses a Sphinx inventory (version 2) into the URIs of the C declarations,
/// relative to the documentation root, by name.
Map<String, String> parseInventory(List<int> bytes) {
  // Four header lines, then the zlib-compressed entries.
  var start = 0;
  for (var line = 0; line < 4; line++) {
    start = bytes.indexOf(10, start) + 1;
  }
  final header = utf8.decode(bytes.sublist(0, start));
  if (!header.startsWith('# Sphinx inventory version 2')) {
    throw const FormatException('Not a Sphinx inventory (version 2).');
  }
  final entries = utf8.decode(zlib.decode(bytes.sublist(start)));
  final entry = RegExp(r'^(\S+)\s+(\S+:\S+)\s+-?\d+\s+(\S+)\s+.*$');
  final uris = <String, String>{};
  for (final line in LineSplitter.split(entries)) {
    final match = entry.firstMatch(line);
    if (match == null || !_roles.contains(match[2])) continue;
    final name = match[1]!;
    // `$` abbreviates the name at the end of the URI.
    uris.putIfAbsent(name, () => match[3]!.replaceFirst(r'$', name));
  }
  return uris;
}

/// The first paragraph of the description of the declaration with the HTML
/// [id] in [html], as Markdown, or `null` if there is none.
String? extractSummary(String html, String id) {
  final start = html.indexOf('id="$id"');
  if (start < 0) return null;
  final definition = html.indexOf('<dd>', start);
  final end = html.indexOf('</dd>', start);
  if (definition < 0 || (end >= 0 && end < definition)) return null;
  final paragraph = RegExp(
    r'<p>(.*?)</p>',
    dotAll: true,
  ).firstMatch(html.substring(definition, end < 0 ? null : end));
  if (paragraph == null) return null;
  final markdown = _htmlToMarkdown(paragraph[1]!);
  return markdown.isEmpty ? null : markdown;
}

String _htmlToMarkdown(String html) {
  final code = <String>[];
  String placeholder(String text) {
    code.add(_unescape(text.replaceAll(RegExp('<[^>]+>'), '')));
    return '\u0000${code.length - 1}\u0000';
  }

  var text = html
      .replaceAllMapped(
        RegExp(r'<code[^>]*>(.*?)</code>', dotAll: true),
        (m) => placeholder(m[1]!),
      )
      .replaceAllMapped(
        RegExp(r'<span class="math[^"]*">\\\((.*?)\\\)</span>', dotAll: true),
        (m) => placeholder(m[1]!),
      )
      .replaceAll(RegExp('<[^>]+>'), '');
  // Escapes the Markdown syntax of the prose, but keeps the HTML entities
  // other than spaces and quotes, as `<` and `&` would otherwise start HTML.
  text = text
      .replaceAll('&#8217;', "'")
      .replaceAll('&#8216;', "'")
      .replaceAll('&#8220;', '"')
      .replaceAll('&#8221;', '"')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAllMapped(RegExp(r'[\[\]*`\\]'), (m) => '\\${m[0]}');
  text = text.replaceAllMapped(RegExp('\u0000(\\d+)\u0000'), (m) {
    final span = code[int.parse(m[1]!)].replaceAll(RegExp(r'\s+'), ' ').trim();
    return span.contains('`') ? '`` $span ``' : '`$span`';
  });
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _unescape(String text) => text
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#8217;', "'")
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&');

/// The suffixes of the implementations of the generic SUNDIALS operations,
/// for example `N_VLinearSum_Serial` of `N_VLinearSum`.
final _implementation = RegExp(
  r'^(\w+?)_(Serial|ManyVector|SensWrapper|Dense|Band|Sparse|SPGMR|SPFGMR|'
  r'SPBCGS|SPTFQMR|PCG|Newton|FixedPoint|ImExGus|MRIHTol|Soderlind|Power|'
  r'Sys)$',
);

/// The declarations in the ffigen output, and where their doc comment goes.
final _declarationStart = RegExp(
  r'^(@|external |typedef |const |final class |sealed class )',
);
final _declarationName = [
  RegExp(r'^external [^(]*?\b(\w+)\('),
  RegExp(r'^typedef (\w+)'),
  RegExp(r'^const (?:\w+ )?(\w+) ='),
  RegExp(r'^(?:final |sealed )class (\w+)'),
];
final _enumConstant = RegExp(r'^  static const (\w+) =');

/// Adds a doc comment to the top-level declarations and the enum constants
/// in the ffigen output [source] which [docs] describes.
///
/// Returns the new source, the number of documented declarations, and the
/// number of declarations.
(String, int, int) addDocComments(String source, SundialsDocs docs) {
  final lines = LineSplitter.split(source).toList();
  final output = <String>[];
  var documented = 0;
  var total = 0;
  var previous = '';
  var inEnum = false;

  void addDoc(String name, String indent) {
    total++;
    final doc = _docComment(name, docs);
    if (doc == null) return;
    documented++;
    output.addAll(_wrap(doc, indent));
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (inEnum) {
      if (line == '}') {
        inEnum = false;
      } else if (_enumConstant.firstMatch(line) case final match?) {
        addDoc(match[1]!, '  ');
      }
    } else if (_declarationStart.hasMatch(line) &&
        (previous.isEmpty || previous.endsWith(';') || previous == '}') &&
        !line.startsWith('@ffi.DefaultAsset')) {
      final name = _findName(lines, i);
      if (name != null) addDoc(name, '');
      inEnum = line.startsWith('sealed class ');
    }
    output.add(line);
    previous = line;
  }
  return ('${output.join('\n')}\n', documented, total);
}

String? _findName(List<String> lines, int start) {
  for (var i = start; i < lines.length; i++) {
    for (final pattern in _declarationName) {
      final match = pattern.firstMatch(lines[i]);
      if (match != null) return match[1];
    }
    if (lines[i].isEmpty) break;
  }
  return null;
}

/// The doc comment of the binding of the C declaration [name], as Markdown
/// paragraphs, or `null` if the documentation does not describe it.
List<String>? _docComment(String name, SundialsDocs docs) {
  // ffigen appends an underscore to C names which would be private in Dart,
  // or which collide with another declaration.
  final cName = docs[name] == null && name.endsWith('_')
      ? name.substring(0, name.length - 1)
      : name;
  final doc = docs[cName];
  if (doc != null) {
    return [
      doc.summary ?? 'Binds the SUNDIALS C declaration `$cName`.',
      'See the SUNDIALS [documentation](${doc.url}).',
    ];
  }
  final match = _implementation.firstMatch(name);
  if (match != null) {
    final generic = match[1]!;
    final genericDoc = docs[generic];
    if (genericDoc != null) {
      return [
        'The ${match[2]} implementation of [$generic].',
        'See the SUNDIALS [documentation](${genericDoc.url}).',
      ];
    }
  }
  return null;
}

/// Wraps the [paragraphs] into `///` lines of at most 80 columns.
List<String> _wrap(List<String> paragraphs, String indent) {
  final prefix = '$indent/// ';
  final lines = <String>[];
  for (final paragraph in paragraphs) {
    if (lines.isNotEmpty) lines.add('$indent///');
    var line = '';
    for (final word in paragraph.split(' ')) {
      if (line.isNotEmpty &&
          prefix.length + line.length + word.length >= 80 &&
          // A line starting with these would be a list, heading, or quote.
          !RegExp(r'^([-+*#>=]|\d+[.)])').hasMatch(word)) {
        lines.add('$prefix$line');
        line = word;
      } else {
        line = line.isEmpty ? word : '$line $word';
      }
    }
    if (line.isNotEmpty) lines.add('$prefix$line');
  }
  return lines;
}
