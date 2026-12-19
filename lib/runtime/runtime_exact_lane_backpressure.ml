module Exact = Agent_core.Exact_output
module Registry = Runtime_exact_output_registry
module Standing = Runtime_candidate_standing

let observation_of_slot (resolved : Registry.resolved_lane) slot_id =
  List.find_map
    (function
      | Registry.Http (slot : Registry.selected_slot) when String.equal slot.slot_id slot_id ->
        slot.runtime_observation
      | Registry.Http _ | Registry.Cli _ -> None)
    resolved.slots
;;

let observe_slot ~now ~resolved ~slot_id observation =
  Option.iter
    (fun (runtime : Registry.runtime_observation) ->
      Standing.observe_at ~now ~candidate:(Some runtime.candidate)
        ~quota_scope:(Some runtime.quota_scope) observation)
    (observation_of_slot resolved slot_id)
;;

(* Snapshot the attempt at the handoff. Neither flow finalization nor
   validation can supply a missing provider finish time. *)
let with_return receipt publish =
  match Exact.generation_receipt_snapshot_execution_finished_at receipt with
  | Some now when Float.is_finite now -> publish ~now
  | Some _ | None -> ()
;;

let note_cause ~now ~resolved ~slot_id (cause : Exact.execution_error_cause) =
  match cause with
  | Exact.Provider_response_refused { refusal = Exact.Rate_limited; retry_after_s; _ } ->
    observe_slot ~now ~resolved ~slot_id (Standing.Rate_limited {retry_after=retry_after_s})
  | Exact.Provider_response_refused {refusal=Exact.Payment_required; retry_after_s; http_status} ->
    let resets_at = Option.map (fun seconds -> now +. seconds)
      (Keeper_runtime_failure_route.usable_retry_after retry_after_s) in
    let source = Keeper_runtime_failure_route.http_quota_source ~status:http_status in
    observe_slot ~now ~resolved ~slot_id (Standing.Hard_quota {source; resets_at})
  | Exact.Completion_failed {error; dispatch=Exact.Generation_dispatch_started}
  | Exact.Provider_context_overflow
      {error; http_status=None; dispatch=Exact.Generation_dispatch_started} ->
    Option.iter
      (fun (runtime : Registry.runtime_observation) ->
        Standing.observe_http_error ~now
          ~candidate:runtime.candidate ~quota_scope:runtime.quota_scope error)
      (observation_of_slot resolved slot_id)
  | Exact.Provider_response_refused
      { refusal = Exact.Auth_failed | Exact.Authorization_refused; _ } ->
    observe_slot ~now ~resolved ~slot_id
      (Standing.Credential_refused { noted_at = now })
  | Exact.Provider_response_refused
      { refusal =
          ( Exact.Request_body_refused | Exact.Refusal_body_not_received | Exact.Overloaded
          | Exact.Server_error | Exact.Invalid_request | Exact.Unclassified_status
          | Exact.Not_found
          | Exact.Context_overflow | Exact.Input_capacity | Exact.Network_error
          | Exact.Connect_failed | Exact.Timeout )
      ; _
      }
  | Exact.Completion_failed {dispatch=Exact.No_generation_dispatch; _}
  | Exact.Provider_context_overflow {http_status=Some _; _}
  | Exact.Provider_context_overflow {http_status=None; dispatch=Exact.No_generation_dispatch; _}
  | Exact.Response_body_deadline_exceeded
  | Exact.Output_limit_reached
  | Exact.Window_reached _
  | Exact.Incomplete_output _
  | Exact.Missing_output
  | Exact.Ambiguous_output _
  | Exact.Unexpected_output_content
  | Exact.Invalid_json_output -> ()
;;

let note_answered ~resolved (success : Exact.flow_success) =
  let answered = Exact.flow_success_candidate success in
  let receipt = Exact.receipt_snapshot answered.receipt in
  let started_at = Exact.generation_receipt_snapshot_execution_started_at receipt in
  with_return receipt (fun ~now ->
    observe_slot ~now ~resolved ~slot_id:answered.visit.identity.candidate_id
      (Standing.Answered { started_at }))
;;

let note_failure ~resolved (candidate : Exact.flow_attempt_receipt) cause =
  with_return (Exact.receipt_snapshot candidate.receipt) (fun ~now ->
    note_cause ~now ~resolved ~slot_id:candidate.visit.identity.candidate_id cause)
;;

(* Each finished visit has one owner. The flow calls [validate] on every
   answer, including one that the consumer rejects. It calls [before_advance]
   only on failures with a successor. The last failure has no callback. *)
let execute_flow_once ~resolved ?seat ~net ~clock ~before_measurement_dispatch
    ~on_measurement_terminal ~before_dispatch ~before_advance ~validate attempt =
  let result =
    Exact.execute_flow_once ?seat ~net ~clock ~before_measurement_dispatch
      ~on_measurement_terminal ~before_dispatch
      ~before_advance:(fun ~failed ~next ->
        (match failed with
         | Exact.Flow_candidate_execution_failed { candidate; cause } ->
           note_failure ~resolved candidate cause.cause
         | Exact.Flow_candidate_rejected _ -> ());
        before_advance ~failed ~next)
      ~validate:(fun success ->
        note_answered ~resolved success;
        validate success)
      attempt
  in
  (match result with
   | Error (Exact.Flow_execution_terminal {
       cause = Exact.Flow_exact_execution_failed { candidate; cause; _ }; _ }) ->
     note_failure ~resolved candidate cause.cause
   | Error (Exact.Flow_execution_terminal {
       cause = (Exact.Flow_before_advance_callback_failed _
              | Exact.Flow_attempt_already_started _
              | Exact.Flow_attempt_start_failed _
              | Exact.Flow_measurement_start_failed _
              | Exact.Flow_before_measurement_dispatch_callback_failed _
              | Exact.Flow_measurement_terminal_callback_failed _
              | Exact.Flow_before_dispatch_callback_failed _
              | Exact.Flow_candidates_exhausted _); _ })
   | Error (Exact.Flow_semantic_candidates_exhausted _)
   | Ok _ -> ());
  result
;;

module For_testing = struct
  let note_failure = note_failure
end
