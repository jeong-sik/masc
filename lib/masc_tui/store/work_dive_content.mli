(** What the raw JSON card of the Work dive holds for one goal, task or
    verification request, and the row counts that bound its scrolling. *)

open Masc_tui_core
open Masc_tui_protocol

val rejection_diff_row_count :
  lang:Say.lang -> Wire_verification.verification_request -> int

val evidence_checklist_row_count : Wire_verification.verification_request -> int

val raw_json_depth : int
(** How many levels of these the card opens. *)

val json_of_goal : Wire_goals.goal -> Yojson.Safe.t
(** id, title, phase, priority, due_date, measure, procedure,
    criterion_revision, criterion_verdict (pending and valid as plain strings,
    invalid and unavailable as single-key assocs carrying the reason),
    last_review_note, and proof_refusal (null, or a single-key assoc
    [refused] or [unreadable] carrying the text). *)

val json_of_task : Wire_tasks.task -> Yojson.Safe.t
(** The full [status] variant (state, assignee, timestamps, verification id,
    completion notes), [goal_id] and the author's [contract]. Both optional
    fields are null when absent. *)

val json_of_verification : Wire_verification.verification_request -> Yojson.Safe.t
