(** The Work dive card JSON and row counts that the store measures to bound
    scrolling for one goal, task or verification request. The screens in
    [screens_ops] build their own copy of each card and draw that copy, so this
    module only decides the scroll bounds. The verification card here always
    reports [observed] in its [state] field; the screen copy reports the review
    badge. *)

open Masc_tui_core
open Masc_tui_protocol

val rejection_diff_row_count :
  lang:Say.lang -> Wire_verification.verification_request -> int

val evidence_checklist_row_count : Wire_verification.verification_request -> int
val json_of_goal_store : Wire_goals.goal -> Yojson.Safe.t
val json_of_task_store : Wire_tasks.task -> Yojson.Safe.t
val json_of_verification_store : Wire_verification.verification_request -> Yojson.Safe.t
