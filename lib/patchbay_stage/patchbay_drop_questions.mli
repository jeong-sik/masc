(** The questions one drop asks before it is committed. *)

val feedback_questions :
  default_wake:Patchbay_first_class.wake_mode -> Patchbay_drop_intake.intake_question list

val questions_for_drop :
  ctx:Patchbay_drop_board.patch_context -> subject:Patchbay_drop_board.drag_subject ->
  answers:(string * Patchbay_drop_intake.intake_answer) list ->
  Patchbay_drop_board.snap_target -> Patchbay_drop_intake.intake_question list
