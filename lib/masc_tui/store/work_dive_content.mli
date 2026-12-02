(** What the Work dive shows for one goal, task or verification request: the
    JSON card and the row counts the scroll bounds are computed from. *)

open Masc_tui_core
open Masc_tui_protocol

val rejection_diff_row_count :
  lang:Say.lang -> Wire_work.verification_request -> int

val evidence_checklist_row_count : Wire_work.verification_request -> int
val json_of_goal_store : Wire_work.goal -> Yojson.Safe.t
val json_of_task_store : Wire_work.task -> Yojson.Safe.t
val json_of_verification_store : Wire_work.verification_request -> Yojson.Safe.t
