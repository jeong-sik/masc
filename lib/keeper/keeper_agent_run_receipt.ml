(** Keeper_agent_run_receipt — Receipt assembly, manifest writing, and
    turn finalization.

    Extracted from [Keeper_agent_run.run_turn] Section 6. Builds the
    execution receipt record, writes receipt manifests, appends with
    coverage-gap tracking, and determines the final turn result. *)

open Keeper_meta_contract
open Keeper_agent_result

let lane_attempt_facts ~turn_succeeded ~last_attempt_index =
  Turn_fsm_laws.Lane.facts turn_succeeded last_attempt_index
;;

(** Whether the runtime walk got as far as a provider on this turn.

    [runtime_observation] is written from the runtime's own observation hook
    and from the settled result, so it is [None] exactly when no provider
    attempt was observed: a deferred head that has left the catalog, a
    checkpoint continuation with nothing to continue, any pre-dispatch
    refusal. Named rather than passed as a bool so the only way to say
    [Provider_attempt_observed] is to hold an observation. *)
type provider_reached =
  | Provider_attempt_observed
  | No_provider_attempt

let provider_reached_of_observation = function
  | Some (_ : Runtime_observation.runtime_observation) -> Provider_attempt_observed
  | None -> No_provider_attempt
;;

(** The lane an earlier turn deferred to, when this turn is the one that took
    it up. Empty when no lane was deferred, and empty when the turn ended
    before any provider answered.

    A turn does not choose whether to honour the lane it was handed.
    [Keeper_turn_driver.run_named] builds its candidate list from the walk
    that resumes the hint whenever a lane is present and the contract is
    [Provider_default] (keeper_turn_driver.ml, [lane_candidate_ids]), and that
    walk leads with [Keeper_turn_driver.resumed_head]. [run_turn] passes no
    [output_contract], so the contract is always [Provider_default] here: the
    [Tool_verdict] slot calls [run_named] directly. The walk therefore covers
    the lane's own candidates, whatever [~runtime_id] this turn was routed to.
    It calls the lane's head first unless that head is inside a wait its
    provider stated (RFC-provider-path-rest 6.1, K1).

    So the fact left to establish is whether the walk got that far, which is
    what [provider_reached] carries.

    Two earlier readings were wrong in opposite directions. The caller used to
    assert a bool, and the unified path asserted [Option.is_some hint] with no
    dispatch condition at all, so a turn that never reached a provider still
    reported a retry (#37108). Comparing the lane against the turn's routed
    [~runtime_id] instead reads false on the direct path, where
    [Keeper_turn.resolve_direct_turn_runtime_id] answers with an official
    client's checkpoint runtime while [run_named] still walks the lane. *)
let degraded_retry_taken_up
      ~(hint : Keeper_error_classify.degraded_retry option)
      ~(provider_reached : provider_reached)
  =
  match provider_reached with
  | No_provider_attempt -> None
  | Provider_attempt_observed -> hint
;;

(* Called after the turn record attempt, before exiting the turn log
   wrapper. An error can follow a successful rename. A later committed
   turn retries only the notices still pending in the store. *)
let retire_delivered ~keeper_name ~turn_result ~settled delivered =
  match (delivered : Keeper_run_tools_hook_accumulator.delivered_source_invalidations option) with
  | None | Some { invalidations = []; _ } -> ()
  | Some { keepers_dir; invalidations = (_ :: _ as invalidations) } ->
    if Turn_fsm_laws.Finish.may_retire turn_result settled then
      match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_memory_os_recall.retire_after_turn_settlement
            ~keepers_dir ~keeper_id:keeper_name
            ~settlement:Keeper_memory_os_recall.Turn_committed ~delivered:invalidations ())
      with
      | Ok _ -> ()
      | Error detail ->
        Log.Keeper.warn ~keeper_name
          "source-bound invalidation retirement failed after committed turn: %s" detail
;;

let finalize
    ~finish
    ~execution_scope
    ~config
    ~meta
    ~manifest_keeper_turn_id
    ~runtime_id
    ~keeper_visible_sandbox_root
    ~receipt_started_at
    ~runtime_manifest_context
    ~(acc : Keeper_run_tools_hook_accumulator.hook_accumulator)
    ~(degraded_retry_hint : Keeper_error_classify.degraded_retry option)
    ~(degraded_retry_deferred : Keeper_error_classify.degraded_retry option)
    ~turn_result
    ~receipt_agent_core_turn_count_ref
    ~receipt_stop_reason_ref
    ~receipt_runtime_observation_ref
    ~receipt_lane_attempt_index_ref
    ~(runtime_lane_evidence : Keeper_runtime_walk_evidence.t option)
    ~receipt_response_text_present_ref
    ~(spend : Keeper_turn_spend.attempt list)
    ~(settled_start : Keeper_unsettled_spend.settled_start option)
    () =
  let receipt_ended_at = Masc_domain.now_iso () in
  let error_kind, error_message =
    match turn_result with
    | Ok _ -> None, None
    | Error err ->
      ( Some
          (Agent_core.Error.(category err |> category_label)
           |> Keeper_execution_receipt.error_kind_of_string)
      , Some (Agent_core.Error.to_string err) )
  in
  (* Carried from the accumulator whatever the turn did: the match here had
     one arm and never read [turn_result]. *)
  let completion_contract_result
      : Keeper_execution_receipt.completion_contract_result =
    acc.receipt_completion_contract_result
  in
  let terminal_reason : Keeper_terminal_reason.t =
    match turn_result with
    | Ok _ ->
      (match !receipt_stop_reason_ref with
       | Some sr -> Keeper_execution_receipt.terminal_reason_of_stop_reason sr
       | None -> Keeper_terminal_reason.Completed)
    | Error err -> Keeper_terminal_reason.Failed err
  in
  let terminal_reason_code = Keeper_terminal_reason.to_wire terminal_reason in
  let runtime_observation : Runtime_observation.runtime_observation option =
    !receipt_runtime_observation_ref
  in
  (* Both attempt and error callbacks observe the candidate, including a
     missing catalog entry. A terminal error alone leaves the index absent.
     Even a lane with no winner retains its last attempted index.
     Successful fallback remains stricter:
     only a turn that settled successfully on a later candidate sets
     [runtime_fallback_applied]. *)
  let lane_attempt_index = !receipt_lane_attempt_index_ref in
  let lane_attempt_count, lane_failover_applied =
    lane_attempt_facts
      ~turn_succeeded:(Result.is_ok turn_result)
      ~last_attempt_index:lane_attempt_index
  in
  (* #20936: the before_turn_params hook retains the final assembled
     extra_system_context assembly in the accumulator each agent-core turn;
     the receipt reports the last assembly's digest and byte size. Both size
     fields currently describe that issuer-side carrier; neither by itself
     proves what a provider or an official client actually transmitted. *)
  let extra_context_receipt =
    Keeper_run_tools_hook_accumulator.extra_system_context_receipt acc
  in
  let extra_system_context_digest = Option.map
      (fun (receipt : Keeper_context_assembly.receipt) -> receipt.sha256)
      extra_context_receipt in
  let extra_system_context_computed_size = Option.map
      (fun (receipt : Keeper_context_assembly.receipt) -> receipt.bytes)
      extra_context_receipt in
  let extra_system_context_injected_size = extra_system_context_computed_size in
  let runtime_outcome =
    Keeper_agent_error.runtime_outcome_of_observation
      ~lane_failover_applied
      runtime_observation
  in
  let degraded_retry_applied =
    degraded_retry_taken_up
      ~hint:degraded_retry_hint
      ~provider_reached:(provider_reached_of_observation runtime_observation)
  in
  let receipt =
    { Keeper_execution_receipt.keeper_name = meta.name
    ; trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id
    ; turn_count = Some manifest_keeper_turn_id
    ; agent_core_turn_count = !receipt_agent_core_turn_count_ref
    ; current_task_id =
        Option.map Keeper_id.Task_id.to_string acc.meta.current_task_id
    ; outcome =
        (match turn_result with
         | Ok _ -> `Ok
         | Error err ->
           Keeper_agent_error.receipt_outcome_kind_of_core_error err)
    ; terminal_reason
    ; response_text_present = !receipt_response_text_present_ref
    ; completion_contract_result
    ; actionable_signal = acc.receipt_actionable_signal
    ; tool_surface =
        { turn_lane = acc.tool_surface.turn_lane }
    ; sandbox_kind = Keeper_execution_receipt.sandbox_kind_of_meta meta
    ; sandbox_root = Some keeper_visible_sandbox_root
    ; network_mode = meta.network_mode
    ; runtime_id
    ; runtime_selected_model =
        Option.bind runtime_observation (fun obs -> obs.selected_model)
    ; runtime_attempt_count =
        (match runtime_observation with
         | Some obs -> List.length obs.attempts
         | None -> 0)
      (* Calls the winning runtime made, and candidates the lane routed to, are
         two counts. [attempts] belongs to one runtime_id, so on a failover it
         reports the winner's calls and says nothing about the ones before it:
         a turn that routed to two candidates read as attempt_count=1 next to
         fallback_applied=true. The index of the candidate that won is one less
         than the number routed, and the turn already has it. *)
    ; runtime_lane_attempt_count = lane_attempt_count
    ; runtime_lane_evidence
    ; runtime_fallback_applied = lane_failover_applied
    ; runtime_outcome
    ; agent_core_internal_runtime_allowed =
        (match runtime_observation with
         | Some obs -> obs.agent_core_internal_runtime_allowed
         | None -> false)
    ; degraded_retry_applied
    ; degraded_retry_deferred
    ; stop_reason = !receipt_stop_reason_ref
    ; error_kind
    ; error_message
    ; started_at = receipt_started_at
    ; ended_at = receipt_ended_at
    ; extra_system_context_digest
    ; extra_system_context_computed_size
    ; extra_system_context_injected_size
    }
  in
  let disposition, reason = Keeper_execution_receipt.operator_disposition receipt in
  let operator_disposition =
    Some ({ disposition; reason } : Keeper_agent_result.operator_disposition)
  in
  let turn_result_with_operator_disposition =
    match turn_result with
    | Ok result -> Ok { result with operator_disposition }
    | Error _ -> turn_result
  in
  let receipt_path = ref None in
  let receipt_manifest_decision ?receipt_append_ok () =
    `Assoc
      [
        ( "outcome",
          `String
            (Keeper_execution_receipt.outcome_kind_to_string receipt.outcome) );
        ("terminal_reason_code", `String terminal_reason_code);
        ( "runtime_id",
          `String (receipt.runtime_id) );
        ("runtime_attempt_count", `Int receipt.runtime_attempt_count);
        ("runtime_fallback_applied", `Bool receipt.runtime_fallback_applied);
        ( "runtime_outcome",
          `String
            (Keeper_execution_receipt.runtime_outcome_to_string
               receipt.runtime_outcome) );
        ( "receipt_append_ok",
          match receipt_append_ok with
          | None -> `Null
          | Some ok -> `Bool ok );
      ]
  in
  let append_receipt_manifest ?status ?decision ~site event =
    let agent_core_turn_count = receipt.agent_core_turn_count in
    let status =
      match status with
      | Some status -> status
      | None ->
        Keeper_execution_receipt.outcome_kind_to_string receipt.outcome
    in
    let decision =
      match decision with
      | Some decision -> decision
      | None -> receipt_manifest_decision ()
    in
    let tool_call_log_path =
      match acc.tool_calls with
      | [] -> None
      | _ -> Keeper_tool_call_log.current_log_path ()
    in
    let clock_refs =
      Keeper_runtime_manifest.clock_refs_for_context
        runtime_manifest_context ~event ()
    in
    let decision =
      Keeper_runtime_manifest.with_clock_refs ~clock_refs decision
    in
    Keeper_runtime_manifest.make ~ts:receipt.ended_at
      ~keeper_name:receipt.keeper_name
      ~trace_id:receipt.trace_id
      ~keeper_turn_id:manifest_keeper_turn_id ~event
      ?agent_core_turn_count
      ~runtime_id:(receipt.runtime_id)
      ~status ~decision ?receipt_path:!receipt_path ?tool_call_log_path ()
    |> Keeper_runtime_manifest.append_best_effort ~site config
  in
  let receipt_append_outcome : (unit, string) result =
    Keeper_agent_run_receipt_append.append_with_coverage_gap
      ~config
      ~receipt
      ~keeper_name:meta.name
      ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      ~on_committed:(fun path ->
        receipt_path := Some path;
        Keeper_turn_finish.published finish ~runtime_id:receipt.runtime_id ~receipt_path:path)
      ~on_appended:(fun () ->
        append_receipt_manifest
          ~site:"receipt_appended"
          Keeper_runtime_manifest.Receipt_appended)
  in
  Keeper_agent_run_phase5_task_link.run ~config ~keeper_name:meta.name
    ~trace_id:meta.runtime.trace_id ~task_id:acc.meta.current_task_id ~execution_scope;
  (* A recorded attempt can describe either outcome. A successful
     return additionally needs positive evidence for the append. *)
  let final_result =
    Turn_fsm_laws.Finish.settle
      (fun detail ->
         Keeper_internal_error.core_error_of_masc_internal_error
           (Keeper_internal_error.Receipt_persistence_failed { detail }))
      turn_result_with_operator_disposition
      receipt_append_outcome
  in
  let final_status =
    if Turn_fsm_laws.Finish.succeeded final_result then "ok" else "error"
  in
  Keeper_turn_finish.finish finish (fun () ->
    append_receipt_manifest
      ~site:"turn_finished"
      ~status:final_status
      ~decision:
        (`Assoc
          [
            ( "turn_result",
              `String
                (match turn_result with
                 | Ok _ -> "ok"
                 | Error _ -> "error") );
            ( "receipt_append_ok",
              `Bool
                (match receipt_append_outcome with
                 | Ok () -> true
                 | Error _ -> false) );
            ("terminal_reason_code", `String terminal_reason_code);
          ])
      Keeper_runtime_manifest.Turn_finished);
  (* The two lanes travel out beside the result, on either outcome. They are
     already on the receipt; the decision record reads them from here instead
     of computing its own answer, which is how the two surfaces came to
     disagree (#37376). *)
  ({ result = final_result
   ; reply_capture = None
   ; degraded_retry_applied
   ; degraded_retry_deferred
   ; spend
   ; settled_start
   }
   : Keeper_agent_result.turn_settlement)
;;

module For_testing = struct
  let lane_attempt_facts = lane_attempt_facts
end
