(** Builds the change of patch and bays that a drop and its answers make. *)

val alloc_cable_id : string list -> string -> string
(** [alloc_cable_id taken base] keeps [base] if free, or gives it a free suffix. *)

type commit_outcome =
  | Committed of Patchbay_drop_intake.dock_commit
  | Commit_failed of Patchbay_drop_intake.intake_error
  | Need_feedback_questions of Patchbay_drop_intake.intake_question list

val commit_drop :
  ctx:Patchbay_drop_board.patch_context -> asked_fields:string list ->
  subject:Patchbay_drop_board.drag_subject -> target:Patchbay_drop_board.snap_target ->
  answers:(string * Patchbay_drop_intake.intake_answer) list -> commit_outcome
(** For a target that takes the subject: {!Patchbay_drop.drop} has asked
    {!Patchbay_drop_target.evaluate_target_compatibility}. *)
