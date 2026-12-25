(** What the raw JSON card of the Work dive holds for one goal, task or
    verification request, and the row counts that bound its scrolling. The
    screens in [screens_ops] draw the goal and the task from here. They build
    their own verification card: the one here always reports [observed] in its
    [state] field, and theirs reports the review badge. *)

open Masc_tui_core
open Masc_tui_protocol

val rejection_diff_row_count :
  lang:Say.lang -> Wire_verification.verification_request -> int

val evidence_checklist_row_count : Wire_verification.verification_request -> int

val json_of_goal : Wire_goals.goal -> Yojson.Safe.t
(** id, title, phase, priority, due_date, measure, procedure,
    criterion_revision, criterion_verdict (pending and valid as plain strings,
    invalid and unavailable as single-key assocs carrying the reason),
    last_review_note, and proof_refusal (null, or a single-key assoc
    [refused] or [unreadable] carrying the text). *)

val json_of_task : Wire_tasks.task -> Yojson.Safe.t
(** The full [status] variant (state, assignee, timestamps, verification id,
    completion notes) and the goal link as [goal_id], null when unlinked. *)

val json_of_verification_store : Wire_verification.verification_request -> Yojson.Safe.t
