(** Builds the change of patch and bays that a drop and its answers make. *)

type commit_outcome =
  | Committed of Patchbay_drop_intake.dock_commit
  | Commit_failed of Patchbay_drop_intake.intake_error
  | Need_feedback_questions of Patchbay_drop_intake.intake_question list

val commit_drop :
  ctx:Patchbay_drop_board.patch_context -> asked_fields:string list ->
  subject:Patchbay_drop_board.drag_subject -> target:Patchbay_drop_board.snap_target ->
  answers:(string * Patchbay_drop_intake.intake_answer) list -> commit_outcome
