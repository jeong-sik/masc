module Types = Keeper_approval_queue_rules_types

let waits_for_person ~base_path =
  (* [defer] in keeper_gate.ml starts the judge on the Keeper's queue when the
     row's lane asks for it, and only for the rows [judge_takes] admits. With
     the Keeper's judges all busy the row stays queued until one of them
     ends. *)
  let judge_takes = Keeper_gate_auto_judge_queue.judge_takes ~base_path in
  fun (row : Types.pending_approval) ->
    match
      Types.phase_of_summary_attempt ~disposition:row.summary_attempt_disposition
        ~exact_attempt:row.exact_attempt ~summary_status:row.summary_status
    with
    | Types.Phase_judging -> false
    | Types.Phase_human_required | Types.Phase_blocked -> true
    | Types.Phase_queued -> not (judge_takes row)
;;
