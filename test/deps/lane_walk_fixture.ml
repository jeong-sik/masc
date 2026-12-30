module Walk = Masc.Keeper_lane_walk

let walk
      ~run_attempt
      ?(allow_retry = fun ~runtime_id:_ ~attempt:_ _ -> true)
      ?retry_deferral
      ?(tool_results_saved = fun () -> false)
      ?(attempt_continuation = fun ~dispatch:_ _ -> Runtime_attempt_dispatch.Next_may_dispatch)
      ?(on_attempt_error = fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ -> ())
      ?(on_lane_terminal_error = ignore)
      ?contact_of
      ?(composed_request_of = fun ~attempt:_ -> Masc.Keeper_composed_request.Not_composed)
      ?(provider_answered = fun _ -> true)
      ?quota_scope_of
      ?candidate_backpressure_of
      ?candidate_dispatchable
      ?read_usage_after_account_refusal
      ?(member_of = fun _ -> Masc.Keeper_walk_order.Untried)
      ?(on_attempt_context = fun ~has_remaining_candidates:_ -> ())
      ~walk_owner
      ~runtime_id
      ~runtime_id_of
      ~emit_runtime_manifest
      candidates
  =
  let runtime_of candidate = Runtime.get_runtime_by_id (runtime_id_of candidate) in
  Walk.run
    { lane_id = runtime_id
    ; walk_owner
    ; standing =
        { runtime_id_of
        ; quota_scope_of =
            Option.value quota_scope_of ~default:(fun candidate ->
              Runtime.quota_scope_of_runtime_id (runtime_id_of candidate))
        ; backpressure_of =
            Option.value candidate_backpressure_of ~default:(fun candidate ->
              Option.map
                (fun (runtime : Runtime_instance.t) -> runtime.candidate_backpressure)
                (runtime_of candidate))
        ; dispatchable =
            Option.value candidate_dispatchable ~default:(fun candidate ->
              Option.is_some (runtime_of candidate))
        ; member_of
        }
    ; read_usage_after_account_refusal =
        Option.value read_usage_after_account_refusal ~default:(fun candidate ->
          Option.iter Walk.read_runtime_usage_after_account_refusal (runtime_of candidate))
    ; run_attempt =
        (fun ~ahead ~on_model_retry:_ ~idx ~runtime_id candidate ->
          on_attempt_context ~has_remaining_candidates:ahead.has_remaining_candidates;
          let result, checkpoint_after, effect_disposition, dispatch =
            run_attempt ~idx ~runtime_id candidate
          in
          let composed = composed_request_of ~attempt:idx in
          let contact =
            match contact_of with
            | Some contact -> contact ~attempt:idx
            | None -> Masc.Keeper_attempt_dispatch.of_turn dispatch
          in
          { Walk.result
          ; checkpoint_after
          ; effect_disposition
          ; contact
          ; composed
          ; observed_at = Unix.gettimeofday ()
          ; quota_reset_at = None
          })
    ; provider_answered
    ; pre_tool_reject_count = (fun () -> 0)
    ; attempt_continuation
    ; allow_retry
    ; tool_results_saved
    ; retry_deferral
    ; on_attempt_error =
        (fun ~runtime_id ~attempt ~dispatch ~input_dispatch:_ error ->
          on_attempt_error ~runtime_id ~attempt ~dispatch error)
    ; on_lane_terminal_error
    ; emit_runtime_manifest
    }
    candidates
;;
