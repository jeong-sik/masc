(** A lane walk over candidates a test names. *)

(** {!Masc.Keeper_lane_walk.run} with what the test leaves out filled in. A
    candidate the test says nothing about is read from the published runtime
    table by its id, so one the table does not have cannot dispatch and rests on
    nothing. The walk defers nothing, saves nothing and reports to no one. *)
val walk
  :  run_attempt:
       (idx:int
        -> runtime_id:string
        -> 'candidate
        -> ('value, Agent_core.Error.t) result
           * Agent_core.Checkpoint.t option
           * Masc.Keeper_provider_attempt_effect.t
           * Masc.Keeper_attempt_dispatch.t)
  -> ?allow_retry:(runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool)
  -> ?retry_deferral:Masc.Keeper_walk_deferral.t
  -> ?tool_results_saved:(unit -> bool)
  -> ?attempt_continuation:
       (dispatch:Masc.Keeper_attempt_dispatch.t
        -> Agent_core.Error.t
        -> Runtime_attempt_dispatch.continuation)
  -> ?on_attempt_error:
       (runtime_id:string
        -> attempt:int
        -> dispatch:Masc.Keeper_attempt_dispatch.t
        -> Agent_core.Error.t
        -> unit)
  -> ?on_lane_terminal_error:(Masc.Keeper_lane_walk.lane_terminal_error -> unit)
  -> ?contact_of:(attempt:int -> Masc.Keeper_attempt_dispatch.contact)
  -> ?composed_request_of:(attempt:int -> Masc.Keeper_composed_request.t)
  -> ?provider_answered:('value -> bool)
  -> ?quota_scope_of:('candidate -> Runtime_quota_window.scope option)
  -> ?candidate_backpressure_of:
       ('candidate -> Runtime_candidate_backpressure.candidate option)
  -> ?candidate_dispatchable:('candidate -> bool)
  -> ?read_usage_after_account_refusal:('candidate -> unit)
  -> ?member_of:('candidate -> Masc.Keeper_walk_order.resumed_member)
  -> ?on_attempt_context:(has_remaining_candidates:bool -> unit)
  -> walk_owner:Masc.Keeper_walk_owner.walk_owner
  -> runtime_id:string
  -> runtime_id_of:('candidate -> string)
  -> emit_runtime_manifest:Masc.Keeper_walk_deferral.emit_manifest
  -> 'candidate list
  -> ('value, Agent_core.Error.t) result
