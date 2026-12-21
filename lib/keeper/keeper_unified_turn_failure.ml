(** Failure-path post-processing shared by the autonomous and chat lanes. *)

let execution_boundary_of_turn_failure error =
  match Keeper_internal_error.classify_masc_internal_error error with
  | Some
      ( Keeper_internal_error.Incomplete_tool_transcript _
      | Keeper_internal_error.Official_client_recovery_required _
      | Keeper_internal_error.Gate_replay_repair_required _
      | Keeper_internal_error.Receipt_persistence_failed _
      | Keeper_internal_error.Provider_paths_waiting _ ) ->
    (* These failures are produced by MASC, not by the provider turn:
       transcript validation, a durable session claim, host replay, or the
       execution-receipt write after the turn body succeeded. The shared
       carrier must not attribute these local boundaries to AGENT_CORE. *)
    Keeper_runtime_failure_route.Masc_execution
  | Some
      ( Keeper_internal_error.Runtime_exhausted _
      | Keeper_internal_error.Resumable_cli_session _
      | Keeper_internal_error.Accept_rejected _
      | Keeper_internal_error.Internal_unhandled_exception _
      | Keeper_internal_error.Internal_bridge_exception _
      | Keeper_internal_error.Internal_contract_rejected _
      | Keeper_internal_error.Terminal_effect_failed _
      | Keeper_internal_error.Provider_attempt_effect_fenced _
      | Keeper_internal_error.Tool_correction_lost _
      (* Both are reported by the runtime client, which is the agent-core
         side of this boundary. *)
      | Keeper_internal_error.Host_stopped_turn _
      | Keeper_internal_error.Runtime_connection_closed _ )
  | None ->
    Keeper_runtime_failure_route.Agent_core_execution
;;

let failure_route err =
  Keeper_runtime_failure_route.route_of_error
    ~boundary:(execution_boundary_of_turn_failure err)
    err
;;

type turn_failure_rest =
  | Not_a_rest
  | Quota_rest of Keeper_turn_driver.provider_rest
  | Seat_contention_rest of Keeper_turn_driver.provider_rest

(* A provider's dated quota refusal, or a shared account seat still busy
   after admission, whose next dispatch waits is a rest: neither a turn
   failure nor a success. Both lanes ask this one function, so a refusal
   counts the same whichever lane ran the turn. *)
let rest_of_turn_failure ?model_waits ?failure_release_at ~keeper_name ~now ~assignment_id ~route ~err deferred =
  match
    Keeper_turn_driver.provider_rest_of_failure ?model_waits ?failure_release_at
      ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now ~route ~assignment_id deferred
  with
  | Some rest -> Quota_rest rest
  | None ->
    (match route with
     | Keeper_runtime_failure_route.Wait_for_stated_release
         { release_at = _; waiting_on } ->
       (* K3 zero-call wait already exited [attempt_runtime_candidates] without
          calling any provider. If wall time crossed [release_at] during turn
          finalization, treat it as a zero-duration rest so the turn never
          pollutes failure streak / Health and retries immediately on the next
          heartbeat. *)
       Quota_rest
         { Keeper_turn_driver.release_at = now
         ; waiting_on
         ; basis = Keeper_turn_driver.Stated_walk_wait []
         }
     | Keeper_runtime_failure_route.Retry_after_observed _
     | Keeper_runtime_failure_route.Rotate_now _
     | Keeper_runtime_failure_route.Exhausted_visible_alive _ ->
       (match
          Keeper_turn_driver.seat_contention_rest_of_failure
            ~now
            ~error:err
            ~assignment_id
            deferred
        with
        | Some rest -> Seat_contention_rest rest
        | None -> Not_a_rest))
;;

(* Every turn failure advances the durable crash-accounting streak. There is
   no exemption class and no per-class budget. The historical exemption design
   kept a persistent transport outage retrying forever with [consecutive]
   pinned at 0 while fleet health stayed [ok] (#31958), and its "every
   exemption carries its own compensating accounting" invariant was enforced
   only by a comment that drifted from the code. Failure classification still
   exists for telemetry and routing; it no longer decides crash accounting. A
   provider's dated quota refusal with no tool effect is not a turn failure:
   the turn ends as [Turn_rested] and never reaches this function. *)
let record_failure_observation
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~terminal_reason
      ~err
      ~error_text
      ~terminal_error_origin
  =
  let base_path = config.base_path in
  let count =
    Keeper_turn_failure_streak.increment ~base_path ~keeper_name:meta.name
  in
  Health.record_failure
    ~agent_name:meta.name
    ~reason:(Keeper_types_profile.short_preview error_text);
  let reason =
    match
      Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
        ~core_error:err terminal_reason ~raw_error:error_text ~terminal_error_origin
    with
    | Some typed_cause -> typed_cause
    | None -> Keeper_registry.Turn_consecutive_failures count
  in
  let publish_reason () =
    Keeper_registry.set_failure_reason ~base_path meta.name (Some reason)
  in
  (match reason with
   | Keeper_registry.Official_client_recovery_required recovery ->
     (match
        Keeper_official_client_session_store.commit_if_input_recovery_current
          ~base_path
          ~keeper_name:meta.name
          ~expected:recovery
          ~commit:publish_reason
      with
      | Ok Keeper_official_client_session_store.Committed ->
        Log.Keeper.warn
          ~keeper_name:meta.name
          "official-client recovery committed: runtime=%s recovery_id=%s reason=%s; Keeper claims remain blocked until recovery is resolved"
          recovery.runtime_id
          recovery.recovery_id
          (Keeper_internal_error.official_client_input_rejection_to_string recovery.reason)
      | Ok Keeper_official_client_session_store.Recovery_already_resolved ->
        Log.Keeper.info
          ~keeper_name:meta.name
          "turn failure retained a resolved or replaced official-client recovery"
      | Error detail ->
        Log.Keeper.warn
          ~keeper_name:meta.name
          "turn failure could not verify current official-client recovery: %s"
          detail;
        (* The store could not prove that the recovery was resolved. Keep the
           actionable cause: dropping it makes fleet health misclassify the
           Keeper as retrying without operator help. A later successful turn
           or confirmed recovery resolution still clears the observation. *)
        publish_reason ())
   | Keeper_registry.Turn_consecutive_failures _
   | Keeper_registry.Provider_runtime_error _
   | Keeper_registry.Turn_configuration_error _
   | Keeper_registry.Fiber_unresolved _
   | Keeper_registry.Exception _
   | Keeper_registry.Operator_interrupt -> publish_reason ());
  Log.Keeper.warn
    ~keeper_name:meta.name
    "%s: turn failure observed (consecutive=%d); Keeper lifecycle remains active: %s"
    meta.name
    count
    (Keeper_types_profile.short_preview error_text)
;;

(* The chat lane's failed turn. Its lane names no failed candidate, so the
   cause carries no runtime id. *)
let record_chat_turn_failure
      ?failure_release_at
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~deferred_runtime_lane
      err
  =
  match
    rest_of_turn_failure
      ?failure_release_at
      ~keeper_name:meta.name
      ~now:(Time_compat.now ())
      ~assignment_id:(Keeper_meta_contract.runtime_id_of_meta meta)
      ~route:(failure_route err)
      ~err
      deferred_runtime_lane
  with
  | Quota_rest _ | Seat_contention_rest _ -> ()
  | Not_a_rest ->
    let error_text = Agent_core.Error.to_string err in
    record_failure_observation
      ~config
      ~meta
      ~terminal_reason:(Keeper_turn_terminal.of_failure ~raw_error:error_text err)
      ~err
      ~error_text
      ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
;;
