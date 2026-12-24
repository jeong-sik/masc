(** A drag from pick-up to drop: the latch, the questions waiting for answers, and the JSON the screen reads. *)

type session_state =
  | Session_idle
  | Session_dragging of {
      subject : Patchbay_drop_board.drag_subject;
      latch : Patchbay_drop_board.sticky_latch option;
      last_refused : (Patchbay_drop_board.snap_target * float * Patchbay_drop_board.refusal_reason) option;
    }
  | Session_awaiting_intake of {
      subject : Patchbay_drop_board.drag_subject;
      latch : Patchbay_drop_board.sticky_latch;
      questions : Patchbay_drop_intake.intake_question list;
      draft_answers : (string * Patchbay_drop_intake.intake_answer) list;
    }

type drop_outcome =
  | Drop_no_target
  | Drop_committed of Patchbay_drop_intake.dock_commit
  | Drop_awaiting_intake of {
      latch : Patchbay_drop_board.sticky_latch;
      questions : Patchbay_drop_intake.intake_question list;
    }

val start_drag : Patchbay_drop_board.drag_subject -> session_state

val move_drag :
  ctx:Patchbay_drop_board.patch_context ->
  thresholds:Patchbay_drop_board.snap_thresholds ->
  pointer:Patchbay_drop_board.point2d ->
  candidates:Patchbay_drop_board.snap_candidate list ->
  session_state ->
  session_state
(** Updates magnetic sticky latch while dragging. In {!Session_awaiting_intake},
    the sticky latch stays frozen regardless of pointer movement. *)

val drop_drag :
  ctx:Patchbay_drop_board.patch_context ->
  session_state ->
  (session_state * drop_outcome, Patchbay_drop_intake.intake_error) result

val submit_intake :
  ctx:Patchbay_drop_board.patch_context ->
  answers:(string * Patchbay_drop_intake.intake_answer) list ->
  session_state ->
  (session_state * Patchbay_drop_intake.dock_commit, session_state * Patchbay_drop_intake.intake_error) result
(** Validates [answers] merged over [draft_answers]. On [Error], preserves
    {!Session_awaiting_intake}, its sticky latch, and merged [draft_answers]. *)

val cancel_session : session_state -> session_state

val session_to_yojson : session_state -> Yojson.Safe.t
