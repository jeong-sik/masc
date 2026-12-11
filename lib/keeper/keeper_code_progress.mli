(** Source observations for code-bearing cable turns. Unknown evidence is
    parked with its exact closure in engine state; it is never called empty. *)
module Evidence = Patchbay_code_obligation
type work_ref = Evidence.work_ref
type pull = Evidence.pull
type pull_reader =
  | Reader_not_declared
  | Reader_unavailable of string
  | Read_pulls of (work_ref -> (pull list, string) result)
type pull_provider = config:Workspace.config -> pull_reader
val install_pull_reader : pull_provider -> unit
(** Every call performs a fresh provider read; cached polls cannot implement it. *)
type output =
  | Git_output of { identity : string; revision : string }
  | Pull_work_revision of { identity : string; revision : string }
type comparison = { outputs : output list; unresolved : Evidence.unresolved list }
val compare_pulls :
  work:work_ref -> before:(pull list,string) result ->
  after:(pull list,string) result -> comparison
type observation
val begin_turn :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  Patchbay_runtime.started_turn -> observation option
val close_turn :
  config:Workspace.config -> observation option ->
  Patchbay_runtime.closed_turn -> Patchbay_runtime.close_route
(** Observe before admitting a closure. Progress, including already recorded
    Task/measurement output, admits it; a source failure parks it atomically. *)
val install_recovery : unit -> unit
(** Attach asynchronous source recovery to ordinary delivery recovery. *)
module For_testing : sig
  val observe_host : root:string -> keeper_name:string -> before:(unit -> unit) -> comparison
end
