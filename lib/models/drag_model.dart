/// The drag model a BC is expressed in, independent of which chronograph
/// reported it.
///
/// Shots store each device's raw drag-model id (`Shot.dragModelId` for the
/// True Ballistic, `Shot.pocketProBcType` for the Pocket Pro), because the
/// two number their models differently. These mappings turn either into
/// one value, so BCs from the same model can be compared and averaged.
enum DragModel {
  g1('G1'),
  g7('G7'),
  ra4('RA4'),
  ga('GA');

  const DragModel(this.label);

  /// Short human label.
  final String label;

  /// Model for a True Ballistic wire id (0x0B byte 8; `TrueBallisticDragModel`
  /// in `true_ballistic_client.dart`): 1 and 3 are G1, 2 and 4 are G7
  /// (1 and 2 are the first-generation tables, no longer selectable), 5 RA4,
  /// 6 GA. 0 is Basic, which has no drag model, so it and any unknown id
  /// give null.
  static DragModel? fromTrueBallisticId(int id) => switch (id) {
        1 || 3 => g1,
        2 || 4 => g7,
        5 => ra4,
        6 => ga,
        _ => null,
      };

  /// Model for a Pocket Pro `bc_type`, whose firmware enum is
  /// `0 = NONE, 1 = G1, 2 = G7, 3 = RA4, 4 = GA` (`session_sender.c`).
  /// NONE and unknown ids give null.
  static DragModel? fromPocketProBcType(int bcType) => switch (bcType) {
        1 => g1,
        2 => g7,
        3 => ra4,
        4 => ga,
        _ => null,
      };
}
