(** Whether what is dragged may land on a target, and which target the pointer snaps to. *)

val evaluate_target_compatibility :
  ctx:Patchbay_drop_board.patch_context ->
  subject:Patchbay_drop_board.drag_subject ->
  Patchbay_drop_board.snap_target ->
  (unit, Patchbay_drop_board.refusal_reason) result

val resolve_pointer_snap :
  ctx:Patchbay_drop_board.patch_context ->
  thresholds:Patchbay_drop_board.snap_thresholds ->
  subject:Patchbay_drop_board.drag_subject ->
  current_latch:Patchbay_drop_board.sticky_latch option ->
  pointer:Patchbay_drop_board.point2d ->
  candidates:Patchbay_drop_board.snap_candidate list ->
  Patchbay_drop_board.snap_resolution
