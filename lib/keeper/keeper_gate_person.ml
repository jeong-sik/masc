module Types = Keeper_approval_queue_rules_types

let in_auto_judge = function
  | Ok Keeper_gate_mode.Auto_judge -> true
  | Ok (Keeper_gate_mode.Manual | Keeper_gate_mode.Always_allow) | Error (_ : string) -> false
;;

let waits_for_person ~base_path =
  (* [defer] in keeper_gate.ml starts the judge on the Keeper's queue when the
     row's lane asks for it, and the drain runs only while the workspace lane is
     in [Auto_judge]. With the Keeper's judges all busy the row stays queued
     until one of them ends. *)
  let workspace_lane = in_auto_judge (Keeper_gate_mode.read ~base_path) in
  let external_lane = workspace_lane && in_auto_judge (Keeper_gate_mode.read_external ~base_path) in
  fun (row : Types.pending_approval) ->
    match
      Types.phase_of_disposition_and_summary ~disposition:row.summary_attempt_disposition
        ~summary_status:row.summary_status
    with
    | Types.Phase_judging -> false
    | Types.Phase_human_required | Types.Phase_blocked -> true
    | Types.Phase_queued ->
      let is_external_call =
        String.equal row.tool_name Keeper_gate_types.identity_call_gate_operation
      in
      not (if is_external_call then external_lane else workspace_lane)
;;
