(** Whether what is dragged may land on a target. *)

val evaluate_target_compatibility :
  ctx:Patchbay_drop_board.patch_context ->
  subject:Patchbay_drop_board.drag_subject ->
  Patchbay_drop_board.snap_target ->
  (unit, Patchbay_drop_board.refusal_reason) result
