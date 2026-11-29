import '../services/true_ballistic_client.dart';
import 'drag_model.dart';

/// Chronograph drag-model ids → [DragModel]. Kept apart from the solver so
/// `drag_model.dart`, `atmosphere.dart` and `trajectory_solver.dart` stay
/// plain Dart with no BLE client in their import graph.
extension TrueBallisticDragModelBallistics on TrueBallisticDragModel {
  /// The solver's model for this device model. Null for "Basic", which has
  /// no BC. Exhaustive on purpose: a new device model will not compile
  /// until it is mapped here.
  DragModel? get ballisticsModel {
    switch (this) {
      case TrueBallisticDragModel.basic:
        return null;
      case TrueBallisticDragModel.g1Legacy:
      case TrueBallisticDragModel.g1:
        return DragModel.g1;
      case TrueBallisticDragModel.g7Legacy:
      case TrueBallisticDragModel.g7:
        return DragModel.g7;
      case TrueBallisticDragModel.ra4:
        return DragModel.ra4;
      case TrueBallisticDragModel.ga:
        return DragModel.ga;
    }
  }
}

/// Pocket Pro `bc_type` → [DragModel]. The client keeps this as a raw int
/// (`PocketProVelocity.bcType`: `0 = NONE, 1 = G1, 2 = G7, 3 = RA4,
/// 4 = GA`), so there is no enum to hang an extension on. Null for NONE
/// and unknown ids.
DragModel? dragModelFromPocketProBcType(int bcType) {
  switch (bcType) {
    case 1:
      return DragModel.g1;
    case 2:
      return DragModel.g7;
    case 3:
      return DragModel.ra4;
    case 4:
      return DragModel.ga;
  }
  return null;
}
