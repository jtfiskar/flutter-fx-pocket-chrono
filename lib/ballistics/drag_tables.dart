/// Drag tables for the app's `DragModel`s, and which models the solver
/// can solve.
///
/// ## Drag table provenance
///
/// G1 and G7 are the U.S. Army Ballistic Research Laboratory (BRL, Aberdeen
/// Proving Ground) standard drag functions. They are U.S. government data,
/// first tabulated in E. D. Lowry, "Exterior Ballistic Tables Based on
/// Numerical Integration" (Winchester-Western, 1965), and reproduced in R. L.
/// McCoy, "Modern Exterior Ballistics" (1999) and in the drag-function files
/// JBM Ballistics distributed (`mcg1.txt`, `mcg7.txt`). The numbers below are
/// those standard tabulations: 79 Mach points for G1 and 84 for G7, Mach 0
/// to 5. They were checked digit for digit against the copies in the
/// `ballistics-engine` crate (`data/g1.csv`, `data/g7.csv`, v0.32.0), which
/// labels them public domain. That crate is MIT OR Apache-2.0. No code or
/// data here was taken from GPL/LGPL projects.
///
/// RA4 is the .22 rimfire reference function. Source: JBM Ballistics'
/// drag-function file `ra4.txt`, read from the Wayback Machine copy
/// https://web.archive.org/web/20231119224435id_/https://www.jbmballistics.com/ballistics/downloads/text/ra4.txt
/// (the live JBM path now returns 404). 87 Mach points, 0 to 4.0, sha256 of
/// the archived file 1b9fb011d01ef8284e0c4824380e97a266a8687e094b7c5e8e17714214de6dcd.
/// Cross-checked point by point, all identical: `ballistics-engine` 0.50.1
/// `data/ra4.csv` (MIT OR Apache-2.0, itself copied from JBM),
/// gehtsoft-usa/BallisticCalculator1 `RA4DragTable.cs` and py-ballisticcalc
/// `TableRA4` (both LGPL; only compared, nothing copied), and the RA4 column
/// compiled into Hawke ChairGun Pro (at every 0.1 Mach). These copies all
/// appear to descend from the JBM file, so they show transcription fidelity,
/// not an independent measurement. The curve's origin is undocumented:
/// JBM never stated it, `ballistics-engine` calls it the "British RA 1929
/// reference function" and py-ballisticcalc calls it ".22LR 40gr". ELEY
/// publishes BC 0.112 against RA4 for its 40 gr lead round-nose .22 LR,
/// whose sectional density is 0.114 lb/in², so RA4 behaves as a .22 LR
/// round-nose curve with a form factor near 1. Licence: none stated.
///
/// GA is the airgun diabolo-pellet model that originated in Hawke's
/// ChairGun Pro; the FX True Ballistic can report BCs against "GA" (FX does
/// not publish which GA table its firmware uses). ChairGun's own label is
/// "GA - Contender for Round-nosed diabolo Airgun pellets". Source: the `Cd`
/// table compiled into ChairGun Pro, as redistributed by the ChairGun "User
/// Supported Edition" (https://github.com/chairgun-use/chairgun-use.github.io,
/// `downloads/ChairGun-USE-ALL.zip`, `ChairGunJ8.jar`, class `cg4.Global`,
/// field `Cd`, column 2; the `ChairGunJ9P.jar` build carries the same
/// column). The same table holds G1, G7, RA4 and other columns, which
/// match the standard tables, confirming the column order. 41 points, Mach 0
/// to 4.0 on a 0.1 grid. ChairGun interpolates it linearly, as we do. The
/// table reproduces the GA trajectory in Hawke's own ChairGun Pro 4.3.1 help
/// file to 0.01 in (see `test/vectors/trajectories.json`).
///
/// A different table circulates as a Strelok Pro export headed "Chairgun GA
/// retardation table for Diabolo Airgun Pellet" (gatewaytoairguns.org topic
/// 159961 and airgunnation.com, July 2019). It is not ChairGun Pro 4.x's
/// built-in GA (it may be an older ChairGun table): it is 1.015 times
/// ChairGun's editable `CustomProfile.pro` default curve, 7 % lower at
/// Mach 0.8, and misses the ChairGun 4.3.1 table by 0.42 in at 100 yd. It
/// is not used.
///
/// Licence and provenance for GA are unclear: ChairGun Pro is freeware from
/// Hawke (Deben Group) with no data licence, and these numbers were read
/// from its compiled program. The project owner accepted that for this
/// non-commercial, educational app; upstream may decide otherwise.
///
/// A drag model without a table is refused with a clear message
/// (`unsupportedDragModelReason`) instead of being silently solved as G1.
/// Every `DragModel` now has one.
library;

import '../models/drag_model.dart';

/// The Mach/Cd table for [model] as flat (Mach, Cd) pairs, or null when
/// this app has no table for it.
List<double>? dragTableFor(DragModel model) => _tables[model];

/// Whether the solver can solve a BC expressed in [model].
bool hasDragTable(DragModel model) => _tables.containsKey(model);

/// Why [model] cannot be solved, phrased for the user; null when it can.
String? unsupportedDragModelReason(DragModel model) => hasDragTable(model)
    ? null
    : '${model.label} drag tables are not included in this app. Use a '
        'BC in another drag model instead.';

/// Standard drag coefficient of [model] at [mach], linearly interpolated
/// between table points and clamped to the table's ends (Mach 0 and 5 for
/// G1/G7, 4 for RA4 and GA).
///
/// Throws [UnsupportedError] for a model without a table; callers check
/// [hasDragTable] first.
double standardDragCoefficient(DragModel model, double mach) {
  final table = _tables[model];
  if (table == null) {
    throw UnsupportedError(unsupportedDragModelReason(model)!);
  }
  // Flat list of (mach, cd) pairs.
  final n = table.length ~/ 2;
  if (mach <= table[0]) return table[1];
  if (mach >= table[2 * (n - 1)]) return table[2 * n - 1];
  // Binary search for the bracketing interval.
  var lo = 0;
  var hi = n - 1;
  while (hi - lo > 1) {
    final mid = (lo + hi) >> 1;
    if (table[2 * mid] <= mach) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final m0 = table[2 * lo];
  final c0 = table[2 * lo + 1];
  final m1 = table[2 * hi];
  final c1 = table[2 * hi + 1];
  return c0 + (c1 - c0) * (mach - m0) / (m1 - m0);
}

const Map<DragModel, List<double>> _tables = {
  DragModel.g1: _g1,
  DragModel.g7: _g7,
  DragModel.ra4: _ra4,
  DragModel.ga: _ga,
};

/// G1 standard drag function: Mach, Cd pairs (see provenance above).
const List<double> _g1 = [
  0.00, 0.2629, 0.05, 0.2558, 0.10, 0.2487, 0.15, 0.2413, 0.20, 0.2344, //
  0.25, 0.2278, 0.30, 0.2214, 0.35, 0.2155, 0.40, 0.2104, 0.45, 0.2061,
  0.50, 0.2032, 0.55, 0.2020, 0.60, 0.2034, 0.70, 0.2165, 0.725, 0.2230,
  0.75, 0.2313, 0.775, 0.2417, 0.80, 0.2546, 0.825, 0.2706, 0.85, 0.2901,
  0.875, 0.3136, 0.90, 0.3415, 0.925, 0.3734, 0.95, 0.4084, 0.975, 0.4448,
  1.00, 0.4805, 1.025, 0.5136, 1.05, 0.5427, 1.075, 0.5677, 1.10, 0.5883,
  1.125, 0.6053, 1.15, 0.6191, 1.20, 0.6393, 1.25, 0.6518, 1.30, 0.6589,
  1.35, 0.6621, 1.40, 0.6625, 1.45, 0.6607, 1.50, 0.6573, 1.55, 0.6528,
  1.60, 0.6474, 1.65, 0.6413, 1.70, 0.6347, 1.75, 0.6280, 1.80, 0.6210,
  1.85, 0.6141, 1.90, 0.6072, 1.95, 0.6003, 2.00, 0.5934, 2.05, 0.5867,
  2.10, 0.5804, 2.15, 0.5743, 2.20, 0.5685, 2.25, 0.5630, 2.30, 0.5577,
  2.35, 0.5527, 2.40, 0.5481, 2.45, 0.5438, 2.50, 0.5397, 2.60, 0.5325,
  2.70, 0.5264, 2.80, 0.5211, 2.90, 0.5168, 3.00, 0.5133, 3.10, 0.5105,
  3.20, 0.5084, 3.30, 0.5067, 3.40, 0.5054, 3.50, 0.5040, 3.60, 0.5030,
  3.70, 0.5022, 3.80, 0.5016, 3.90, 0.5010, 4.00, 0.5006, 4.20, 0.4998,
  4.40, 0.4995, 4.60, 0.4992, 4.80, 0.4990, 5.00, 0.4988,
];

/// G7 standard drag function: Mach, Cd pairs (see provenance above).
const List<double> _g7 = [
  0.00, 0.1198, 0.05, 0.1197, 0.10, 0.1196, 0.15, 0.1194, 0.20, 0.1193, //
  0.25, 0.1194, 0.30, 0.1194, 0.35, 0.1194, 0.40, 0.1193, 0.45, 0.1193,
  0.50, 0.1194, 0.55, 0.1193, 0.60, 0.1194, 0.65, 0.1197, 0.70, 0.1202,
  0.725, 0.1207, 0.75, 0.1215, 0.775, 0.1226, 0.80, 0.1242, 0.825, 0.1266,
  0.85, 0.1306, 0.875, 0.1368, 0.90, 0.1464, 0.925, 0.1660, 0.95, 0.2054,
  0.975, 0.2993, 1.00, 0.3803, 1.025, 0.4015, 1.05, 0.4043, 1.075, 0.4034,
  1.10, 0.4014, 1.125, 0.3987, 1.15, 0.3955, 1.20, 0.3884, 1.25, 0.3810,
  1.30, 0.3732, 1.35, 0.3657, 1.40, 0.3580, 1.50, 0.3440, 1.55, 0.3376,
  1.60, 0.3315, 1.65, 0.3260, 1.70, 0.3209, 1.75, 0.3160, 1.80, 0.3117,
  1.85, 0.3078, 1.90, 0.3042, 1.95, 0.3010, 2.00, 0.2980, 2.05, 0.2951,
  2.10, 0.2922, 2.15, 0.2892, 2.20, 0.2864, 2.25, 0.2835, 2.30, 0.2807,
  2.35, 0.2779, 2.40, 0.2752, 2.45, 0.2725, 2.50, 0.2697, 2.55, 0.2670,
  2.60, 0.2643, 2.65, 0.2615, 2.70, 0.2588, 2.75, 0.2561, 2.80, 0.2533,
  2.85, 0.2506, 2.90, 0.2479, 2.95, 0.2451, 3.00, 0.2424, 3.10, 0.2368,
  3.20, 0.2313, 3.30, 0.2258, 3.40, 0.2205, 3.50, 0.2154, 3.60, 0.2106,
  3.70, 0.2060, 3.80, 0.2017, 3.90, 0.1975, 4.00, 0.1935, 4.20, 0.1861,
  4.40, 0.1793, 4.60, 0.1730, 4.80, 0.1672, 5.00, 0.1618,
];

/// RA4 .22 rimfire drag function: Mach, Cd pairs (see provenance above).
const List<double> _ra4 = [
  0.000, 0.2283, 0.050, 0.2283, 0.100, 0.2282, 0.150, 0.2281, 0.200, 0.2281, //
  0.250, 0.2281, 0.300, 0.2281, 0.350, 0.2281, 0.400, 0.2281, 0.450, 0.2281,
  0.500, 0.2281, 0.550, 0.2281, 0.600, 0.2281, 0.650, 0.2281, 0.700, 0.2288,
  0.725, 0.2296, 0.750, 0.2307, 0.775, 0.2320, 0.800, 0.2334, 0.825, 0.2359,
  0.850, 0.2389, 0.875, 0.2480, 0.900, 0.2604, 0.925, 0.2819, 0.950, 0.3111,
  0.975, 0.3496, 1.000, 0.3975, 1.025, 0.4530, 1.050, 0.5010, 1.075, 0.5476,
  1.100, 0.5719, 1.125, 0.5895, 1.150, 0.5943, 1.175, 0.5933, 1.200, 0.5881,
  1.225, 0.5810, 1.250, 0.5736, 1.275, 0.5690, 1.300, 0.5651, 1.325, 0.5629,
  1.350, 0.5609, 1.375, 0.5591, 1.400, 0.5575, 1.425, 0.5558, 1.450, 0.5543,
  1.475, 0.5527, 1.500, 0.5513, 1.525, 0.5499, 1.550, 0.5485, 1.575, 0.5472,
  1.600, 0.5460, 1.625, 0.5449, 1.650, 0.5438, 1.675, 0.5428, 1.700, 0.5419,
  1.725, 0.5410, 1.750, 0.5401, 1.775, 0.5393, 1.800, 0.5385, 1.825, 0.5377,
  1.850, 0.5369, 1.875, 0.5361, 1.900, 0.5354, 1.925, 0.5346, 1.950, 0.5338,
  2.000, 0.5323, 2.100, 0.5294, 2.200, 0.5267, 2.300, 0.5240, 2.400, 0.5216,
  2.500, 0.5193, 2.600, 0.5170, 2.650, 0.5160, 2.700, 0.5149, 2.800, 0.5129,
  2.900, 0.5109, 3.000, 0.5091, 3.100, 0.5074, 3.200, 0.5058, 3.300, 0.5043,
  3.400, 0.5029, 3.500, 0.5017, 3.600, 0.5006, 3.700, 0.4995, 3.800, 0.4986,
  3.900, 0.4977, 4.000, 0.4969,
];

/// GA airgun diabolo-pellet drag function (ChairGun Pro): Mach, Cd pairs
/// (see provenance above).
const List<double> _ga = [
  0.0, 0.2442, 0.1, 0.2301, 0.2, 0.2160, 0.3, 0.2036, 0.4, 0.1928, //
  0.5, 0.1880, 0.6, 0.1937, 0.7, 0.2123, 0.8, 0.2601, 0.9, 0.3467,
  1.0, 0.4901, 1.1, 0.5930, 1.2, 0.6411, 1.3, 0.6591, 1.4, 0.6620,
  1.5, 0.6572, 1.6, 0.6472, 1.7, 0.6349, 1.8, 0.6210, 1.9, 0.6071,
  2.0, 0.5932, 2.1, 0.5802, 2.2, 0.5688, 2.3, 0.5579, 2.4, 0.5481,
  2.5, 0.5398, 2.6, 0.5328, 2.7, 0.5262, 2.8, 0.5211, 2.9, 0.5169,
  3.0, 0.5132, 3.1, 0.5108, 3.2, 0.5082, 3.3, 0.5069, 3.4, 0.5052,
  3.5, 0.5040, 3.6, 0.5030, 3.7, 0.5021, 3.8, 0.5018, 3.9, 0.5010,
  4.0, 0.5008,
];
