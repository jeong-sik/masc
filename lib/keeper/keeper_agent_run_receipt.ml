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

(** The lane an earlier turn deferred to, when this turn is the one that took
    it up. Empty when no lane was deferred, and empty when the turn ended
    without an observed request attempt or confirmed client send.

    A turn does not choose whether to honour the lane it was handed.
    [Keeper_turn_driver.run_named] builds its candidate list from the walk
    that resumes the hint whenever a lane is present and the contract is
    [Provider_default] ([Keeper_walk_candidates.choose]), and that walk leads
    with [Keeper_walk_order.resumed_head]. [run_turn] passes no
    [output_contract], so the contract is always [Provider_default] here: the
    [Tool_verdict] slot calls [run_named] directly. The walk therefore covers
    the lane's own candidates, whatever [~runtime_id] this turn was routed to.
    It calls the lane's head first unless that head is inside a wait its
    provider stated (RFC-provider-path-rest 6.1, K1).

    So the fact left to establish is whether the walk got that far, which is
    what [Keeper_run_facts.contact] carries.

    Two earlier readings were wrong in opposite directions. The caller used to
    assert a bool, and the unified path asserted [Option.is_some hint] with no
    dispatch condition at all, so a turn that never reached a provider still
    reported a retry (#37108). Comparing the lane against the turn's routed
    [~runtime_id] instead reads false on the direct path, where
    [Keeper_turn_resume.runtime_id] answers with an official
    client's checkpoint runtime while [run_named] still walks the lane. *)
let degraded_retry_taken_up
      ~(hint : Keeper_error_classify.degraded_retry option)
      ~(provider_reached : Keeper_run_facts.contact)
  =
  match provider_reached with
  | No_contact_observed -> None
  | Provider_attempt_observed | Client_handoff_observed -> hint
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
    ~turn_result
    ~run:
      { Keeper_run_facts.answer
      ; contact
      ; runtime = runtime_observation
      ; last_candidate
      ; walk = runtime_lane_evidence
      ; deferred = degraded_retry_deferred
      }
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
  (* A returned run can pause or yield. Its final stop, response and
     completion belong together. On failure a recorded answer may still
     describe the run that preceded the error. *)
  let terminal_reason, stop_reason, agent_core_turn_count, response_text_present,
      completion_contract_result =
    match turn_result with
    | Ok (result : Keeper_agent_result.run_result) ->
      ( Keeper_execution_receipt.terminal_reason_of_stop_reason result.stop_reason
      , Some result.stop_reason
      , Some result.turn_count
      , result.response_text <> ""
      , result.completion_contract_result )
    | Error err ->
      (match answer with
       | Some { stop_reason; agent_core_turns; has_text; completion; _ } ->
         ( Keeper_terminal_reason.Failed err, Some stop_reason, Some agent_core_turns
         , has_text, completion )
       | None ->
         ( Keeper_terminal_reason.Failed err, None, None, false
         , Keeper_execution_receipt.Completion_observation_unknown ))
  in
  let terminal_reason_code = Keeper_terminal_reason.to_wire terminal_reason in
  (* Both attempt and error callbacks observe the candidate, including a
     missing catalog entry. A terminal error alone leaves the index absent.
     Even a lane with no winner retains its last attempted index.
     Successful fallback remains stricter:
     only a turn that settled successfully on a later candidate sets
     [runtime_fallback_applied]. *)
  let lane_attempt_count, lane_failover_applied =
    lane_attempt_facts
      ~turn_succeeded:(Result.is_ok turn_result)
      ~last_attempt_index:last_candidate
  in
  (* Issuance and handoff are independent. A handoff can omit or split
     context and a refused request may have only an assembly. *)
  let extra_context_receipt =
    Keeper_run_tools_hook_accumulator.extra_system_context_receipt acc
  in
  let extra_system_context_digest = Option.map
      (fun (receipt : Keeper_context_assembly.receipt) -> receipt.sha256)
      extra_context_receipt in
  let extra_system_context_computed_size = Option.map
      (fun (receipt : Keeper_context_assembly.receipt) -> receipt.bytes)
      extra_context_receipt in
  let extra_system_context_injected_size = acc.injected_context_bytes in
  let runtime_outcome =
    Keeper_agent_error.runtime_outcome_of_observation
      ~lane_failover_applied
      runtime_observation
  in
  let degraded_retry_applied =
    degraded_retry_taken_up
      ~hint:degraded_retry_hint
      ~provider_reached:contact
  in
  let receipt =
    { Keeper_execution_receipt.keeper_name = meta.name
    ; trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id
    ; turn_count = Some manifest_keeper_turn_id
    ; agent_core_turn_count
    ; current_task_id =
        Option.map Keeper_id.Task_id.to_string acc.meta.current_task_id
    ; outcome =
        (match turn_result with
         | Ok _ -> `Ok
         | Error err ->
           Keeper_agent_error.receipt_outcome_kind_of_core_error err)
    ; terminal_reason
    ; response_text_present
    ; completion_contract_result
    ; actionable_signal =
        Option.bind answer (fun (answer : Keeper_run_facts.answer) -> answer.actionable_signal)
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
    ; stop_reason
    ; error_kind
    ; error_message
    ; started_at = receipt_started_at
    ; ended_at = receipt_ended_at
    ; extra_system_context_digest
    ; extra_system_context_computed_size
    ; extra_system_context_injected_size
    }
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
  let receipt_append_outcome :
      (Keeper_execution_receipt.operator_disposition, string) result =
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
  let turn_result_with_operator_disposition =
    match turn_result, receipt_append_outcome with
    | Ok result, Ok (disposition, reason) ->
      let operator_disposition =
        Some ({ disposition; reason } : Keeper_agent_result.operator_disposition)
      in
      Ok { result with operator_disposition }
    | Ok _, Error _ | Error _, (Ok _ | Error _) -> turn_result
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
      (Result.map
         (fun (_ : Keeper_execution_receipt.operator_disposition) -> ())
         receipt_append_outcome)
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
              `Bool (Result.is_ok receipt_append_outcome) );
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
