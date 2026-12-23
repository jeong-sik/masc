(* See the interface. *)

module Laws = Patch_walk_laws

(* The visible text of a run that finished its request, whose provider ended
   its turn with no tool use left unread. It may be blank. *)
let ended_text (named : Keeper_turn_driver.named_run_result) =
  let run = named.run_result in
  let response = run.response in
  match run.stop_reason with
  | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ -> None
  | Completed _ ->
    (match response.stop_reason with
     | EndTurn | StopSequence ->
       if response.unreadable_tool_uses <> []
       then None
       else Some (String.trim (Agent_core.Types.visible_text_of_response response))
     | StopToolUse | MaxTokens | Refusal | ContentFilter | RepetitionTruncation | PauseTurn
     | Compaction | ContextWindowExceeded | UnmatchedToolCalls | Unknown _ -> None)
;;

(* A complete visible answer, as a fork reads one. *)
let answer named =
  match ended_text named with
  | None | Some "" -> None
  | Some text -> Some text
;;

type review_turn =
  | Turn_ended
  | Turn_cut

let review_turn named =
  match ended_text named with
  | Some (_ : string) -> Turn_ended
  | None -> Turn_cut
;;

let ended_saying_nothing { Keeper_turn_driver.error; attempt_errors = _; held = _ } =
  Keeper_turn_driver_try_provider.is_end_turn_empty_completion error
;;

(* Whether one error says the walk may not run where it was tried. An account
   check that could not decide, a busy account and a request too large for the
   lane say nothing of the kind. *)
type verdict =
  | Refusal
  | Other_failure

let account_verdict error =
  match Keeper_account_refusal.of_core_error error with
  | Some
      ( Keeper_account_refusal.Authorization_zone_uncertain
      | Keeper_account_refusal.Authorization_not_bootstrapped ) -> Other_failure
  | Some
      ( Keeper_account_refusal.Access_not_published | Keeper_account_refusal.Operator_turn_refused
      | Keeper_account_refusal.Channel_not_allowed | Keeper_account_refusal.Caller_not_authorized
      | Keeper_account_refusal.Pat_expired | Keeper_account_refusal.Pat_scope_not_explicit
      | Keeper_account_refusal.Scope_or_grant_refused | Keeper_account_refusal.Owner_inactive
      | Keeper_account_refusal.Provider_account_unavailable
      | Keeper_account_refusal.Runtime_reassigned | Keeper_account_refusal.Unknown_keeper
      | Keeper_account_refusal.Account_home_unresolved
      | Keeper_account_refusal.Client_needs_native_tools
      | Keeper_account_refusal.Native_posture_not_permitted
      | Keeper_account_refusal.Account_home_invalid
      | Keeper_account_refusal.Account_home_unusable | Keeper_account_refusal.Key_unusable _
      | Keeper_account_refusal.Host_account_refused ) -> Refusal
  | None -> Other_failure
;;

let session_verdict error =
  match Keeper_official_client_session_refusal.of_core_error error with
  | Some Keeper_official_client_session_refusal.Guest_sessions_in_server_home -> Refusal
  | Some
      ( Keeper_official_client_session_refusal.Gate_continuation_unresumable
      | Keeper_official_client_session_refusal.Gate_context_frontier_missing
      | Keeper_official_client_session_refusal.Gate_canonical_context_changed
      | Keeper_official_client_session_refusal.Claim_held_by_this_process
      | Keeper_official_client_session_refusal.Task_reference_unsupported
      | Keeper_official_client_session_refusal.Task_reference_unbound
      | Keeper_official_client_session_refusal.Continuation_on_other_runtime )
  | None -> account_verdict error
;;

let verdict error =
  if Keeper_context_overflow.is_size_refusal error
  then Other_failure
  else (
    match Keeper_provider_refusal.of_core_error error with
    | Some (Keeper_provider_refusal.Account_busy _) -> Other_failure
    | Some (Keeper_provider_refusal.Key_refused _ | Keeper_provider_refusal.Spawn_refused _)
    | None ->
      (match Keeper_required_tools.of_core_error error with
       | Some
           { runtime_id = _
           ; reason =
               ( Native_tools_cannot_be_disabled | Installed_client_keeps_native_tools _
               | Model_tools_disabled | Binding_tools_unsupported )
           } -> Refusal
       | Some { runtime_id = _; reason = No_tools_supplied } | None -> session_verdict error))
;;

let refused error =
  match verdict error with
  | Refusal -> true
  | Other_failure -> false
;;

(* The lane returns one candidate's error, so the others are read too: a
   candidate that was rate limited before the last one refused, or one still
   waiting for its provider, could have run the walk later. *)
type lane_end =
  | Lane_refused
  | Lane_crashed

let lane_end { Keeper_turn_driver.error; attempt_errors; held } =
  match held with
  | _ :: _ -> Lane_crashed
  | [] -> if List.for_all refused (error :: attempt_errors) then Lane_refused else Lane_crashed
;;

let of_failure failure : string Laws.walk_end =
  match lane_end failure with
  | Lane_refused -> Laws.Walk_refused
  | Lane_crashed -> Laws.Walk_crashed
;;

let review_of_failure failure : Laws.review_end =
  match lane_end failure with
  | Lane_refused -> Laws.Review_refused
  | Lane_crashed -> Laws.Review_crashed
;;
