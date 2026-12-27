(* A client that refuses this input before any call says nothing about the
   other candidates of the assignment. The receipt asks for a configuration
   change only when no other candidate was waiting or already probed. *)

open Test_keeper_terminal_reason_typed_fixture

let test_held_alternative () =
  let module Evidence = Keeper_runtime_walk_evidence in
  let module Refusal = Keeper_account_refusal in
  let module Blocker = Masc.Keeper_status_bridge_blocker in
  let module Unified = Masc.Keeper_unified_turn_types in
  let local = Refusal.Client_needs_native_tools in
  let declared = Refusal.Native_posture_not_permitted in
  let runtime_id = "incompatible.client" and attempt = 1 in
  let error = Refusal.core_error local in
  let failure = Evidence.observe_failure ~runtime_id ~attempt
      ~dispatch:Rejected_before_dispatch error in
  let spare = {Evidence.runtime_id = "spare.model"; until = 1800000000.} in
  let walk ?(rejected = failure) ?(terminal = local) ?(checked_waits = []) held =
    Some {Evidence.failures = [rejected];
          terminal = Evidence.observe_terminal ~runtime_id ~attempt ~held ~checked_waits
                       (Refusal.core_error terminal)}
  in
  let probe ?degraded_retry_deferred ?degraded_retry_applied
        name refusal runtime_lane_evidence ~action_required =
    let core_error = Refusal.core_error refusal in
    let receipt =
      {base_receipt with terminal_reason = Tr.Failed core_error; runtime_lane_evidence;
                        degraded_retry_deferred; degraded_retry_applied;
                        runtime_lane_attempt_count = 2; runtime_outcome = R.Runtime_failed}
    in
    let disposition = R.receipt_operator_disposition (R.to_json receipt) in
    let expected =
      if action_required then R.Disp_operator_action_required, R.Reason_config_invalid
      else if Option.is_some degraded_retry_deferred || Option.is_some degraded_retry_applied
      then R.Disp_fail_open_next_runtime, R.Reason_degraded_retry
      else R.Disp_retry_later, R.Reason_provider_runtime_error
    in
    check (name ^ " receipt disposition") (disposition = Some expected);
    check (name ^ " operator notification")
      (R.needs_operator_broadcast (fst (R.operator_disposition receipt)) = action_required);
    let raw_error = "opaque" in
    let terminal = Masc.Keeper_turn_terminal.of_failure core_error in
    let reason = Unified.registry_failure_reason_of_terminal_reason ~core_error terminal
        ~raw_error ~terminal_error_origin:(Unified.Terminal_error_from {runtime_id;attempt})
        |> Option.get in
    let blocker = Blocker.runtime_blocker_surface_of_failure_reason
        ~latest_receipt:(fun () -> R.No_receipt) reason in
    check (name ^ " attention")
      (match Blocker.attention_of_blocker ~disposition ~wakes_on_its_own:true blocker with
       | Attention_blocked _ -> action_required
       | Attention_retrying -> not action_required
       | Attention_clear -> false)
  in
  probe "another candidate held by its provider" local (walk [spare]) ~action_required:false;
  let waiting = KIE.Provider_paths_waiting {runtime_id = spare.runtime_id; release_at = spare.until} in
  let typed = KIE.core_error_of_masc_internal_error waiting in
  let reason = EC.recoverable_runtime_failure_reason ~deferred_to:spare.runtime_id in
  check "a held path needs its actual deferral"
    (EC.recoverable_runtime_failure_reason typed = None);
  check "a hold does not describe another target"
    (EC.recoverable_runtime_failure_reason ~deferred_to:runtime_id typed = None);
  let message =
    match typed with
    | Agent_core.Error.Internal_carried {message; _} -> message
    | _ -> failwith "expected the provider wait carrier"
  in
  check "the serialized message alone cannot authorize a wait label"
    (reason (Agent_core.Error.Internal message) = None);
  let retry = {EC.next_runtime = spare.runtime_id; fallback_reason = Option.get (reason typed)} in
  let checked = walk ~checked_waits:[spare] [] in
  probe "reschedule an earlier probe" ~degraded_retry_deferred:retry local checked ~action_required:false;
  probe "first cycle after a probe" local checked ~action_required:false;
  probe "unconfirmed wait" ~degraded_retry_deferred:retry local (walk []) ~action_required:true;
  probe "only the terminal candidate checked" local
    (walk ~checked_waits:[{spare with runtime_id}] []) ~action_required:true;
  probe "inbound retry alone" ~degraded_retry_applied:retry local (walk []) ~action_required:true;
  probe "inbound retry with a held alternative" ~degraded_retry_applied:retry local (walk [spare])
    ~action_required:false;
  probe "retry on same client" ~degraded_retry_deferred:{retry with next_runtime = runtime_id}
    local (walk []) ~action_required:true;
  probe "unspecified deferral" ~degraded_retry_deferred:{retry with fallback_reason = Deferred_runtime_lane}
    local (walk []) ~action_required:true;
  probe "rescheduled without matching admission" ~degraded_retry_deferred:retry
    local None ~action_required:true;
  probe "no alternative" local (walk []) ~action_required:true;
  probe "no observation" local None ~action_required:true;
  probe "same client" local (walk [{spare with runtime_id}]) ~action_required:true;
  probe "different terminal" local (walk ~terminal:declared [spare]) ~action_required:true;
  probe "different attempt" local (walk ~rejected:{failure with attempt = 0} [spare])
    ~action_required:true;
  probe "client was invoked" local (walk ~rejected:{failure with dispatch = Dispatched} [spare])
    ~action_required:true;
  probe "declaration refused" declared
    (walk ~terminal:declared ~rejected:(Evidence.observe_failure ~runtime_id ~attempt
       ~dispatch:Rejected_before_dispatch (Refusal.core_error declared)) [spare])
    ~action_required:true
;;

let suites =
  [ ( "a client refuses while another candidate waits"
    , [ Alcotest.test_case "receipt, notification and attention" `Quick test_held_alternative ] )
  ]
;;
