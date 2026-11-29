import 'dart:math';

import '../ballistics/trajectory_solver.dart' show BallisticUnits;

/// A point on a target photo, in pixels of the stored image as decoded
/// (orientation already applied), +x right and +y down.
class TargetPoint {
  final double x;
  final double y;

  const TargetPoint(this.x, this.y);

  double distanceTo(TargetPoint o) {
    final dx = x - o.x;
    final dy = y - o.y;
    return sqrt(dx * dx + dy * dy);
  }

  /// Stored to 0.1 px: finer than any tap, and keeps the JSON short.
  Map<String, dynamic> toJson() => {'x': _tenth(x), 'y': _tenth(y)};

  static double _tenth(double v) => (v * 10).round() / 10;

  /// Null for anything that is not an object with two finite numbers.
  static TargetPoint? tryParse(Object? json) {
    if (json is! Map) return null;
    final x = json['x'];
    final y = json['y'];
    if (x is! num || y is! num || !x.isFinite || !y.isFinite) return null;
    return TargetPoint(x.toDouble(), y.toDouble());
  }

  @override
  bool operator ==(Object other) =>
      other is TargetPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => 'TargetPoint($x, $y)';
}

/// Plain geometry on a set of points in any one length unit (pixels or
/// metres). Every result is in the same unit as the input.
class GroupGeometry {
  GroupGeometry._();

  /// Mean position, or null with no points.
  static TargetPoint? centroid(List<TargetPoint> points) {
    if (points.isEmpty) return null;
    var sx = 0.0, sy = 0.0;
    for (final p in points) {
      sx += p.x;
      sy += p.y;
    }
    return TargetPoint(sx / points.length, sy / points.length);
  }

  /// Extreme spread, centre to centre: the largest distance between any
  /// two impacts, with no calibre added (the convention the FX app uses).
  /// Null below two impacts.
  static double? extremeSpread(List<TargetPoint> points) {
    if (points.length < 2) return null;
    var best = 0.0;
    for (var i = 0; i < points.length; i++) {
      for (var j = i + 1; j < points.length; j++) {
        best = max(best, points[i].distanceTo(points[j]));
      }
    }
    return best;
  }

  /// Mean distance of the impacts from their centroid. 0 for a single
  /// impact, null with none.
  static double? meanRadius(List<TargetPoint> points) {
    final c = centroid(points);
    if (c == null) return null;
    var sum = 0.0;
    for (final p in points) {
      sum += p.distanceTo(c);
    }
    return sum / points.length;
  }

  /// Horizontal extent (max x - min x), centre to centre. Null below two
  /// impacts, like [extremeSpread].
  static double? width(List<TargetPoint> points) {
    if (points.length < 2) return null;
    final xs = points.map((p) => p.x);
    return xs.reduce(max) - xs.reduce(min);
  }

  /// Vertical extent (max y - min y), centre to centre. Null below two
  /// impacts.
  static double? height(List<TargetPoint> points) {
    if (points.length < 2) return null;
    final ys = points.map((p) => p.y);
    return ys.reduce(max) - ys.reduce(min);
  }
}

/// Angles subtended by a length at a range. True MOA (1/60 degree, 1.047 in
/// at 100 yd) as in the FX app and this app's ballistics table, not
/// "shooter's MOA" (1.000 in at 100 yd).
class TargetAngle {
  TargetAngle._();

  /// Angle of [lengthM] at [rangeM], true MOA; signed like [lengthM].
  static double moa(double lengthM, double rangeM) =>
      atan2(lengthM, rangeM) / BallisticUnits.radiansPerMoa;

  /// Angle of [lengthM] at [rangeM], milliradians; signed like [lengthM].
  static double mrad(double lengthM, double rangeM) =>
      atan2(lengthM, rangeM) * 1000;
}

/// Scope adjustment that moves the group onto the point of aim.
enum ScopeCorrection {
  up('UP'),
  down('DOWN'),
  left('LEFT'),
  right('RIGHT');

  const ScopeCorrection(this.label);
  final String label;
}

/// Results of a [GroupAnalysis], lengths in metres. Each value is null
/// when the inputs it needs are missing: anything in length needs the
/// scale, anything relative to the aim point needs the aim point.
class GroupResult {
  /// Number of marked impacts.
  final int shots;

  /// Centre-to-centre extreme spread. Null below two impacts or without
  /// a scale.
  final double? extremeSpreadM;

  /// Mean radius about the group centre. 0 for one impact.
  final double? meanRadiusM;

  final double? widthM;
  final double? heightM;

  /// Group centre above (+) or below (-) the point of aim.
  final double? elevationM;

  /// Group centre right (+) or left (-) of the point of aim.
  final double? windageM;

  /// Distance to the target, or null if not entered.
  final double? rangeM;

  const GroupResult({
    required this.shots,
    this.extremeSpreadM,
    this.meanRadiusM,
    this.widthM,
    this.heightM,
    this.elevationM,
    this.windageM,
    this.rangeM,
  });

  /// [lengthM] as an angle at [rangeM], true MOA; null if either is.
  double? moa(double? lengthM) => lengthM == null || rangeM == null
      ? null
      : TargetAngle.moa(lengthM, rangeM!);

  /// [lengthM] as an angle at [rangeM], mrad; null if either is.
  double? mrad(double? lengthM) => lengthM == null || rangeM == null
      ? null
      : TargetAngle.mrad(lengthM, rangeM!);

  /// Group high: dial the scope down; group low: up. Null when on the
  /// line (within [onLineM]) or unknown.
  ScopeCorrection? get elevationCorrection {
    final e = elevationM;
    if (e == null || e.abs() < onLineM) return null;
    return e > 0 ? ScopeCorrection.down : ScopeCorrection.up;
  }

  /// Group right: dial the scope left; group left: right.
  ScopeCorrection? get windageCorrection {
    final w = windageM;
    if (w == null || w.abs() < onLineM) return null;
    return w > 0 ? ScopeCorrection.left : ScopeCorrection.right;
  }

  /// Offsets smaller than this (1 µm) are floating-point noise from
  /// mapping taps to pixels, not a correction.
  static const double onLineM = 1e-6;
}

/// A target photo attached to a session and what was marked on it: an
/// optional point of aim, a two-point scale with its known length, the
/// range, and the impacts. One per session; it belongs to its image, so
/// replacing or removing the image discards it.
///
/// Points are stored in the image's own pixels. [quarterTurns] only says
/// which way is up: it rotates the view (and the elevation / windage
/// axes) without moving any stored point.
class GroupAnalysis {
  /// Image file, relative to the app documents directory
  /// (see `TargetImageStore`).
  final String imagePath;

  /// Decoded image size, pixels.
  final int imageWidth;
  final int imageHeight;

  /// Clockwise quarter turns, 0-3, from the image as decoded to the view
  /// where the top of the target is up.
  final int quarterTurns;

  final TargetPoint? aimPoint;
  final TargetPoint? scaleA;
  final TargetPoint? scaleB;

  /// Real distance between [scaleA] and [scaleB], m.
  final double? referenceLengthM;

  /// Distance to the target, m.
  final double? rangeM;

  /// Diameter impact markers are drawn at, m. Display only.
  final double? markerDiameterM;

  final List<TargetPoint> impacts;

  const GroupAnalysis({
    required this.imagePath,
    required this.imageWidth,
    required this.imageHeight,
    this.quarterTurns = 0,
    this.aimPoint,
    this.scaleA,
    this.scaleB,
    this.referenceLengthM,
    this.rangeM,
    this.markerDiameterM,
    this.impacts = const [],
  });

  /// Bounds the wizard enforces, matching the FX app's dialogs
  /// (1-50 in reference, 1-1000 yd range).
  static const double minReferenceM = 1 * BallisticUnits.metresPerInch;
  static const double maxReferenceM = 50 * BallisticUnits.metresPerInch;
  static const double minRangeM = 1 * BallisticUnits.metresPerYard;
  static const double maxRangeM = 1000 * BallisticUnits.metresPerYard;

  /// Closest the two scale points may be, image pixels. Closer than this
  /// a one-pixel tap error is a 10 % scale error, and is almost certainly
  /// a slip rather than a reference.
  static const double minScalePixels = 10;

  /// Image pixels per metre on the target, from the two scale points and
  /// [referenceLengthM]. Null until both points and a positive length are
  /// set, or if the points are under [minScalePixels] apart.
  double? get pixelsPerMetre {
    final a = scaleA, b = scaleB, len = referenceLengthM;
    if (a == null || b == null || len == null || len <= 0) return null;
    final px = a.distanceTo(b);
    return px >= minScalePixels ? px / len : null;
  }

  /// Folder, relative to the app documents directory, that every stored
  /// target image lives in.
  static const String imageFolder = 'target_images';

  /// True for `target_images/<name>` with no further path components:
  /// the only paths this app writes, reads or deletes. Anything else in
  /// stored JSON is refused.
  static bool isStoredImagePath(String path) {
    final parts = path.split('/');
    return parts.length == 2 &&
        parts[0] == imageFolder &&
        parts[1].isNotEmpty &&
        parts[1] != '.' &&
        parts[1] != '..' &&
        !parts[1].contains(r'\');
  }

  /// Width and height of the view after [quarterTurns].
  int get viewWidth => quarterTurns.isOdd ? imageHeight : imageWidth;
  int get viewHeight => quarterTurns.isOdd ? imageWidth : imageHeight;

  /// [p] (image pixels) in the rotated view, pixels.
  TargetPoint toView(TargetPoint p) {
    final w = imageWidth.toDouble(), h = imageHeight.toDouble();
    return switch (quarterTurns % 4) {
      1 => TargetPoint(h - p.y, p.x),
      2 => TargetPoint(w - p.x, h - p.y),
      3 => TargetPoint(p.y, w - p.x),
      _ => p,
    };
  }

  /// Inverse of [toView].
  TargetPoint fromView(TargetPoint v) {
    final w = imageWidth.toDouble(), h = imageHeight.toDouble();
    return switch (quarterTurns % 4) {
      1 => TargetPoint(v.y, h - v.x),
      2 => TargetPoint(w - v.x, h - v.y),
      3 => TargetPoint(w - v.y, v.x),
      _ => v,
    };
  }

  /// Everything computable from what is marked so far.
  GroupResult get result {
    final ppm = pixelsPerMetre;
    // Work in the rotated view so width/height and elevation/windage use
    // the target's own axes; scaling to metres last.
    final view = impacts.map(toView).toList();
    double? m(double? px) => px == null || ppm == null ? null : px / ppm;

    double? elevation, windage;
    final c = GroupGeometry.centroid(view);
    final aim = aimPoint;
    if (c != null && aim != null && ppm != null) {
      final a = toView(aim);
      windage = (c.x - a.x) / ppm;
      elevation = (a.y - c.y) / ppm; // +y is down in pixels
    }
    return GroupResult(
      shots: impacts.length,
      extremeSpreadM: m(GroupGeometry.extremeSpread(view)),
      meanRadiusM: m(GroupGeometry.meanRadius(view)),
      widthM: m(GroupGeometry.width(view)),
      heightM: m(GroupGeometry.height(view)),
      elevationM: elevation,
      windageM: windage,
      rangeM: rangeM,
    );
  }

  GroupAnalysis copyWith({
    int? quarterTurns,
    TargetPoint? aimPoint,
    TargetPoint? scaleA,
    TargetPoint? scaleB,
    double? referenceLengthM,
    double? rangeM,
    double? markerDiameterM,
    List<TargetPoint>? impacts,
    bool clearAim = false,
    bool clearScale = false,
  }) {
    return GroupAnalysis(
      imagePath: imagePath,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      quarterTurns: quarterTurns ?? this.quarterTurns,
      aimPoint: clearAim ? null : aimPoint ?? this.aimPoint,
      scaleA: clearScale ? null : scaleA ?? this.scaleA,
      scaleB: clearScale ? null : scaleB ?? this.scaleB,
      referenceLengthM: referenceLengthM ?? this.referenceLengthM,
      rangeM: rangeM ?? this.rangeM,
      markerDiameterM: markerDiameterM ?? this.markerDiameterM,
      impacts: impacts ?? this.impacts,
    );
  }

  /// Optional values are written only when set.
  Map<String, dynamic> toJson() => {
        'image': imagePath,
        'imageWidth': imageWidth,
        'imageHeight': imageHeight,
        if (quarterTurns % 4 != 0) 'quarterTurns': quarterTurns % 4,
        if (aimPoint != null) 'aim': aimPoint!.toJson(),
        if (scaleA != null) 'scaleA': scaleA!.toJson(),
        if (scaleB != null) 'scaleB': scaleB!.toJson(),
        if (referenceLengthM != null) 'referenceLengthM': referenceLengthM,
        if (rangeM != null) 'rangeM': rangeM,
        if (markerDiameterM != null) 'markerDiameterM': markerDiameterM,
        'impacts': [for (final p in impacts) p.toJson()],
      };

  /// Null unless [json] names an image in [imageFolder] (see
  /// [isStoredImagePath]) with a positive size; every other
  /// field is optional, and a malformed one reads as absent. A bad
  /// analysis must never cost the user the session it is attached to.
  static GroupAnalysis? tryParse(Object? json) {
    if (json is! Map) return null;
    final image = json['image'];
    final w = json['imageWidth'];
    final h = json['imageHeight'];
    if (image is! String || !isStoredImagePath(image)) return null;
    if (w is! int || h is! int) return null;
    if (w <= 0 || h <= 0) return null;
    double? positive(Object? v) =>
        v is num && v.isFinite && v > 0 ? v.toDouble() : null;
    final turns = json['quarterTurns'];
    final rawImpacts = json['impacts'];
    return GroupAnalysis(
      imagePath: image,
      imageWidth: w,
      imageHeight: h,
      quarterTurns: turns is int ? turns % 4 : 0,
      aimPoint: TargetPoint.tryParse(json['aim']),
      scaleA: TargetPoint.tryParse(json['scaleA']),
      scaleB: TargetPoint.tryParse(json['scaleB']),
      referenceLengthM: positive(json['referenceLengthM']),
      rangeM: positive(json['rangeM']),
      markerDiameterM: positive(json['markerDiameterM']),
      impacts: rawImpacts is List
          ? [
              for (final p in rawImpacts)
                if (TargetPoint.tryParse(p) case final TargetPoint t) t,
            ]
          : const [],
    );
  }
}
