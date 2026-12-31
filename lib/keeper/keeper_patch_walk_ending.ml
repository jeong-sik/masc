(* See the interface. *)

module Laws = Patch_walk_laws

type turn_stop =
  | Window_full
  | Model_stop of Laws.model_stop
  | Unfinished

(* The visible text of a run that finished its request, whose provider ended
   its turn with no tool use left unread. It may be blank. A stop is named
   only when the provider stated it as its last word on this input. *)
let ended_text (named : Keeper_turn_driver.named_run_result) =
  let run = named.run_result in
  let response = run.response in
  match run.stop_reason with
  | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ -> Error Unfinished
  | Completed _ ->
    (match response.stop_reason with
     | EndTurn | StopSequence ->
       if response.unreadable_tool_uses <> []
       then Error Unfinished
       else Ok (String.trim (Agent_core.Types.visible_text_of_response response))
     | ContextWindowExceeded -> Error Window_full
     | MaxTokens -> Error (Model_stop Laws.Stop_output_limit)
     | Refusal | ContentFilter -> Error (Model_stop Laws.Stop_withheld)
     | RepetitionTruncation -> Error (Model_stop Laws.Stop_repeating)
     | StopToolUse | PauseTurn | Compaction | UnmatchedToolCalls | Unknown _ -> Error Unfinished)
;;

type walk_turn =
  | Walk_text of string
  | Walk_cut of turn_stop

(* A complete visible answer, as a fork reads one. *)
let answer named =
  match ended_text named with
  | Ok "" -> Walk_cut Unfinished
  | Ok text -> Walk_text text
  | Error stop -> Walk_cut stop
;;

type review_turn =
  | Turn_ended
  | Turn_cut of turn_stop

let review_turn named =
  match ended_text named with
  | Ok (_ : string) -> Turn_ended
  | Error stop -> Turn_cut stop
;;

let ended_saying_nothing { Keeper_turn_driver.error; attempt_errors = _; held = _ } =
  Keeper_turn_driver_try_provider.is_end_turn_empty_completion error
;;

(* Whether one error says the walk may not run where it was tried, or that
   its input was too large there. An account check that could not decide and a
   busy account say neither. *)
type verdict =
  | Refusal
  | Too_large of Laws.size_refusal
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

let verdict error =
  match Keeper_context_overflow.size_refusal error with
  | Some Keeper_context_overflow.Context_overflow -> Too_large Laws.Size_context_overflow
  | Some Keeper_context_overflow.Body_refused -> Too_large Laws.Size_body_refused
  | None ->
    (match Keeper_provider_refusal.of_core_error error with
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
       | Some { runtime_id = _; reason = No_tools_supplied } | None -> account_verdict error))
;;

(* The candidates that were called, read together. One that could run the
   same input later leaves nothing to say of the rest. *)
type called =
  | Any_could_run_later
  | None_can of Laws.size_refusal option  (* The first size refusal among them. *)

let called errors =
  List.fold_left
    (fun so_far error ->
       match so_far, verdict error with
       | Any_could_run_later, (Refusal | Too_large _ | Other_failure)
       | None_can _, Other_failure -> Any_could_run_later
       | None_can _, Refusal | None_can (Some _), Too_large _ -> so_far
       | None_can None, Too_large size -> None_can (Some size))
    (None_can None)
    errors
;;

type lane_end =
  | Lane_refused
  | Lane_too_large of Laws.size_refusal
  | Lane_held of { until : float }
  | Lane_crashed

(* The lane returns one candidate's error, so the others are read too, in the
   order they were called. While a candidate waits for its provider, [error]
   may be the lane's own word that every path waits, so only the called
   candidates' errors are read then. A time that is not finite has no moment
   to ask again at. *)
let lane_end { Keeper_turn_driver.error; attempt_errors; held } =
  match held with
  | [] ->
    (match called (attempt_errors @ [ error ]) with
     | Any_could_run_later -> Lane_crashed
     | None_can None -> Lane_refused
     | None_can (Some size) -> Lane_too_large size)
  | first :: rest ->
    let until (held : Keeper_runtime_walk_evidence.held) = held.until in
    if List.for_all (fun held -> Float.is_finite (until held)) (first :: rest)
    then (
      match called attempt_errors with
      | Any_could_run_later -> Lane_crashed
      | None_can _ ->
        Lane_held
          { until =
              List.fold_left (fun soonest held -> Float.min soonest (until held)) (until first) rest
          })
    else Lane_crashed
;;

let of_failure failure : (string, float) Laws.walk_end =
  match lane_end failure with
  | Lane_refused -> Laws.Walk_refused
  | Lane_too_large size -> Laws.Walk_too_large size
  | Lane_held { until } -> Laws.Walk_held until
  | Lane_crashed -> Laws.Walk_crashed
;;

let review_of_failure failure : float Laws.review_end =
  match lane_end failure with
  | Lane_refused -> Laws.Review_refused
  | Lane_too_large size -> Laws.Review_too_large size
  | Lane_held { until } -> Laws.Review_held until
  | Lane_crashed -> Laws.Review_crashed
;;
