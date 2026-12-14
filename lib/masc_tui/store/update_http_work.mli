(** Branches of [Update_http.apply_http_reply] for the work replies: planning
    goals, snapshot and backlog, verifications with one verification's
    evidence, the summary, specs and TLC results, schedules with their page
    and run history, asks, held tool approvals and one approval's decision,
    approval modes and late approval attempts, shop receipts and Keeper items,
    the candle ledger, work mutations, harness health and its start, the gate
    snapshot and gate mutations.

    Each function is named after one [Msg.http_reply] constructor without the
    [Reply_] prefix and takes its payload. A tuple payload comes as its
    components in order. *)
open Masc_tui_core
open Masc_tui_protocol

val planning_goals :
  now:Clock.Mono.t ->
  Wire_work.goal list ->
  Model.t ->
  Model.t * Cmd.t list

val planning :
  now:Clock.Mono.t ->
  (Wire_work.planning_snapshot, Msg.planning_failure) result ->
  Model.t ->
  Model.t * Cmd.t list

val planning_backlog :
  now:Clock.Mono.t ->
  Wire_work.task_backlog_counts ->
  Model.t ->
  Model.t * Cmd.t list

val verifications :
  now:Clock.Mono.t ->
  view:([ `All | `Pending ]) ->
  generation:int ->
  (Wire_work.verification_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val schedules :
  now:Clock.Mono.t ->
  (Wire_work.schedule_row list * string option, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val schedule_page :
  now:Clock.Mono.t ->
  Wire_work.schedule_page_query ->
  (Wire_work.schedule_page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val schedule_history :
  now:Clock.Mono.t ->
  Wire_work.schedule_history_query ->
  (Wire_work.schedule_history, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val asks :
  now:Clock.Mono.t ->
  (Wire_work.ask_row list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val tool_approvals :
  now:Clock.Mono.t ->
  (Wire_work.held_tool_approval list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val shop_receipts :
  now:Clock.Mono.t ->
  target:Wire_wardrobe.target ->
  generation:int ->
  before_seq:(int option) ->
  (Wire_wardrobe.receipt_page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_items :
  now:Clock.Mono.t ->
  target:Wire_wardrobe.target ->
  generation:int ->
  (Wire_wardrobe.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val candle_ledger :
  now:Clock.Mono.t ->
  (Wire_work.candle_ledger, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val work_mutation :
  now:Clock.Mono.t ->
  label:Say.t ->
  attention_id:(string option) ->
  decision_kind:(Work_store.decision_kind option) ->
  target_id:(string option) ->
  keeper:(string option) ->
  (unit, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val tool_approval :
  now:Clock.Mono.t ->
  keeper:string ->
  approval_id:string ->
  attention_id:string ->
  decision:Wire_work.tool_approval_decision ->
  (Wire_work.tool_approval_outcome, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val harness_health_started :
  Clock.Mono.t ->
  Model.t ->
  Model.t * Cmd.t list

val harness_health :
  now:Clock.Mono.t ->
  (Wire_work.harness_health, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val verification_evidence :
  now:Clock.Mono.t ->
  verification_id:string ->
  (Wire_work.verification_evidence_bundle, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val verification_summary :
  now:Clock.Mono.t ->
  (Wire_work.verification_summary, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val verification_specs :
  now:Clock.Mono.t ->
  generation:int ->
  (Wire_work.verification_specs, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

(** Settle only the outstanding source read for this epoch and generation.
    A notice while the request is out keeps its reply stale. Workspace
    mismatch is a session incident regardless of the request generation. *)

val verification_tlc_results :
  now:Clock.Mono.t ->
  (Wire_work.verification_tlc_results, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val gate_snapshot :
  now:Clock.Mono.t ->
  (Wire_work.gate_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val tool_approval_modes :
  now:Clock.Mono.t ->
  (Wire_work.tool_approval_modes_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val late_approval_attempts :
  now:Clock.Mono.t ->
  (Wire_work.late_approval_read, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val gate_mutation :
  now:Clock.Mono.t ->
  label:Say.t ->
  refresh_gate:bool ->
  refresh_modes:bool ->
  refresh_late:bool ->
  (unit, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
