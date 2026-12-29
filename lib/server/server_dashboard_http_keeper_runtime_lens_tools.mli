(** Only the selected Keeper turn's tool-call ledger can name a scheduled
    cohort. The manifest and the availability of tools say nothing about
    whether the scheduler ran a batch. *)

type t =
  { edges : Yojson.Safe.t list
  ; groups : Yojson.Safe.t list
  ; gaps : Server_dashboard_http_keeper_runtime_lens_swimlane.runtime_lens_gap list
  ; status : string
  ; coverage : Yojson.Safe.t
  }

val event : string
(** The single ledger-backed event displayed by this lane. *)

val read :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  keeper_turn_id:int option ->
  t
