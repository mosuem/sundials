// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'package:record_use/record_use.dart' as record_use;

import '../bindings/sundials_record_use_mapping.g.dart';
import 'target.dart';

/// The bindings library, whose recorded uses decide which functions the link
/// hook keeps.
const record_use.Library sundialsBindingsLibrary = record_use.Library(
  'package:sundials_solvers/$sundialsAssetName',
);

/// The native symbols of the bound functions that [recordedUses] records a
/// call, tear-off, or address getter use of, sorted.
///
/// The getters of `sundialsAddresses` have the same names as the functions,
/// so they map to the same symbols.
List<String> usedSundialsSymbols(record_use.Recordings recordedUses) => {
  for (final definition in recordedUses.calls.keys)
    if (definition.library == sundialsBindingsLibrary)
      ?recordUseMapping[definition.name],
}.toList()..sort();

/// All bound native symbols, sorted.
List<String> get allSundialsSymbols =>
    recordUseMapping.values.toSet().toList()..sort();
