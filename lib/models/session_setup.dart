/// What was shot in a session: the rifle, the ammunition, and its lot
/// number. Free text the user types (e.g. "Anschutz 1827", "Eley Match",
/// "307654"); every field is optional and there are no defaults.
///
/// Values are trimmed and an empty string is stored as null, so "not
/// entered" has one representation.
class SessionSetup {
  final String? rifle;
  final String? ammo;
  final String? lot;

  /// Nothing entered.
  static const none = SessionSetup._(null, null, null);

  const SessionSetup._(this.rifle, this.ammo, this.lot);

  factory SessionSetup({String? rifle, String? ammo, String? lot}) =>
      SessionSetup._(_clean(rifle), _clean(ammo), _clean(lot));

  static String? _clean(String? s) {
    final t = s?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  bool get isEmpty => rifle == null && ammo == null && lot == null;

  /// One line for lists, e.g. "Anschutz 1827 · Eley Match · Lot 307654",
  /// with absent fields left out. Empty when nothing was entered.
  String get summary => [
        if (rifle != null) rifle!,
        if (ammo != null) ammo!,
        if (lot != null) 'Lot $lot',
      ].join(' · ');

  /// Reads the session JSON's optional `rifle`, `ammo` and `ammoLot` keys.
  /// Sessions saved before they existed read as [none]; a non-string value
  /// is ignored rather than failing the session.
  factory SessionSetup.fromJson(Map<String, dynamic> json) {
    String? str(String key) {
      final v = json[key];
      return v is String ? v : null;
    }

    return SessionSetup(
        rifle: str('rifle'), ammo: str('ammo'), lot: str('ammoLot'));
  }

  /// The keys to merge into the session JSON. Only fields that are set are
  /// written, so a session without a setup serialises exactly as before.
  Map<String, String> toJson() => {
        if (rifle != null) 'rifle': rifle!,
        if (ammo != null) 'ammo': ammo!,
        if (lot != null) 'ammoLot': lot!,
      };

  @override
  bool operator ==(Object other) =>
      other is SessionSetup &&
      other.rifle == rifle &&
      other.ammo == ammo &&
      other.lot == lot;

  @override
  int get hashCode => Object.hash(rifle, ammo, lot);

  @override
  String toString() => 'SessionSetup($rifle, $ammo, $lot)';
}
