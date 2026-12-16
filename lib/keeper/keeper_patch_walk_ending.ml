(* See the interface. *)

module Laws = Patch_walk_laws

(* A complete visible answer, as a fork reads one: the run finished its
   request and the provider ended its turn with readable text. *)
let answer (named : Keeper_turn_driver.named_run_result) =
  let run = named.run_result in
  let response = run.response in
  match run.stop_reason with
  | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ -> None
  | Completed _ ->
    (match response.stop_reason with
     | EndTurn | StopSequence ->
       let text = String.trim (Agent_core.Types.visible_text_of_response response) in
       if text = "" || response.unreadable_tool_uses <> [] then None else Some text
     | StopToolUse | MaxTokens | Refusal | ContentFilter | RepetitionTruncation | PauseTurn
     | Compaction | ContextWindowExceeded | UnmatchedToolCalls | Unknown _ -> None)
;;

(* A refusal is the runtime or the account check saying the walk may not
   run there; [run_named] has then tried the lane's other candidates. An
   account check that could not decide, a busy account and a request too
   large for the lane are not refusals: the walk failed. *)
let walk_end_of_account error : string Laws.walk_end =
  match Keeper_account_refusal.of_core_error error with
  | Some
      ( Keeper_account_refusal.Authorization_zone_uncertain
      | Keeper_account_refusal.Authorization_not_bootstrapped ) -> Laws.Walk_crashed
  | Some
      ( Keeper_account_refusal.Access_not_published | Keeper_account_refusal.Operator_turn_refused
      | Keeper_account_refusal.Channel_not_allowed | Keeper_account_refusal.Caller_not_authorized
      | Keeper_account_refusal.Pat_expired | Keeper_account_refusal.Pat_scope_not_explicit
      | Keeper_account_refusal.Scope_or_grant_refused | Keeper_account_refusal.Owner_inactive
      | Keeper_account_refusal.Provider_account_unavailable
      | Keeper_account_refusal.Runtime_reassigned | Keeper_account_refusal.Unknown_keeper
      | Keeper_account_refusal.Account_home_unresolved
      | Keeper_account_refusal.Account_home_invalid | Keeper_account_refusal.Key_unusable _
      | Keeper_account_refusal.Host_account_refused ) -> Laws.Walk_refused
  | None -> Laws.Walk_crashed
;;

let walk_end_of_session error : string Laws.walk_end =
  match Keeper_official_client_session_refusal.of_core_error error with
  | Some Keeper_official_client_session_refusal.Guest_sessions_in_server_home -> Laws.Walk_refused
  | Some
      ( Keeper_official_client_session_refusal.Gate_continuation_unresumable
      | Keeper_official_client_session_refusal.Gate_context_frontier_missing
      | Keeper_official_client_session_refusal.Gate_canonical_context_changed
      | Keeper_official_client_session_refusal.Claim_held_by_this_process
      | Keeper_official_client_session_refusal.Task_reference_unsupported
      | Keeper_official_client_session_refusal.Task_reference_unbound
      | Keeper_official_client_session_refusal.Continuation_on_other_runtime )
  | None -> walk_end_of_account error
;;

let of_error error : string Laws.walk_end =
  if Keeper_context_overflow.is_size_refusal error
  then Laws.Walk_crashed
  else (
    match Keeper_provider_refusal.of_core_error error with
    | Some (Keeper_provider_refusal.Account_busy _) -> Laws.Walk_crashed
    | Some (Keeper_provider_refusal.Key_refused _ | Keeper_provider_refusal.Spawn_refused _)
    | None ->
      (match Keeper_required_tools.of_core_error error with
       | Some { runtime_id = _; reason = Native_tools_cannot_be_disabled } -> Laws.Walk_refused
       | Some
           { runtime_id = _
           ; reason = Model_tools_disabled | Binding_tools_unsupported | No_tools_supplied
           }
       | None -> walk_end_of_session error))
;;
