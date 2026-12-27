(* An attempt starts an official CLI, Claude Code (plan
   D2-5), Codex (plan D2-6) or Muse (plan D3), only on an account the access
   authorized for this walk, and Antigravity only where the process shares
   its host account (plan D3b). The refusal is masc's own,
   made before anything is sent, so it is the non-rotating local refusal of a
   provider_config_transform: no provider evidence names the candidate. *)
(* What a turn stands on can be held by a revocation that the store gave up
   (design 8.3). It is refused then as it is once the revocation holds. *)
let account_refusal_of_held = function
  | Authz_records.Subject.Credential _ | Authz_records.Subject.Runtime _ ->
    Keeper_account_refusal.Provider_account_unavailable
  | Authz_records.Subject.Grant _
  | Authz_records.Subject.Policy _
  | Authz_records.Subject.Permission_set _ -> Keeper_account_refusal.Scope_or_grant_refused
  | Authz_records.Subject.Principal _
  | Authz_records.Subject.Session _
  | Authz_records.Subject.Pat _
  | Authz_records.Subject.Service_credential _
  | Authz_records.Subject.Player_credential _
  | Authz_records.Subject.Invite _
  | Authz_records.Subject.Registration _
  | Authz_records.Subject.Keeper_conversation _
  | Authz_records.Subject.Slack_link _
  | Authz_records.Subject.Slack_guest_grant _ -> Keeper_account_refusal.Caller_not_authorized
;;

let account_refusal_of_authz_deny_reason = function
  | Authz_decision.Authorization_uncertain ->
    Keeper_account_refusal.Authorization_zone_uncertain
  | Authz_decision.Principal_inactive Owner | Authz_decision.Membership_inactive Owner ->
    Keeper_account_refusal.Owner_inactive
  | Authz_decision.Principal_inactive (Initiator | Executor)
  | Authz_decision.Membership_inactive (Initiator | Executor)
  | Authz_decision.Auth_binding_inactive -> Keeper_account_refusal.Caller_not_authorized
  | Authz_decision.Pat_expired -> Keeper_account_refusal.Pat_expired
  | Authz_decision.Pat_scope_not_explicit -> Keeper_account_refusal.Pat_scope_not_explicit
  | Authz_decision.Channel_out_of_scope _ -> Keeper_account_refusal.Channel_not_allowed
  | Authz_decision.Runtime_unavailable _
  | Authz_decision.Provider_account_unavailable _ ->
    Keeper_account_refusal.Provider_account_unavailable
  | Authz_decision.Revocation_pending subject -> account_refusal_of_held subject
  | Authz_decision.Invocation_not_allowed
  | Authz_decision.Initiator_grant_not_current _
  | Authz_decision.Executor_grant_not_current _
  | Authz_decision.Runtime_out_of_scope _
  | Authz_decision.Effects_out_of_scope _
  | Authz_decision.Dependencies_not_cleared ->
    Keeper_account_refusal.Scope_or_grant_refused
;;

let key_unusable_reason_of_read_error = function
  | Runtime_api_key_file.Key_missing -> Keeper_account_refusal.Key_missing
  | Runtime_api_key_file.Key_unreadable Runtime_api_key_file.Path_not_absolute ->
    Keeper_account_refusal.Path_not_absolute
  | Runtime_api_key_file.Key_unreadable Runtime_api_key_file.Not_a_regular_file ->
    Keeper_account_refusal.Not_a_regular_file
  | Runtime_api_key_file.Key_unreadable Runtime_api_key_file.Open_to_others ->
    Keeper_account_refusal.Open_to_others
  | Runtime_api_key_file.Key_unreadable Runtime_api_key_file.Not_a_key ->
    Keeper_account_refusal.Not_a_key
;;

let account_refused refusal =
  let refused = Keeper_account_refusal.core_error in
  match refusal with
  | Runtime_account_access.Not_published -> refused Keeper_account_refusal.Access_not_published
  | Runtime_account_access.No_operator
  | Runtime_account_access.No_operator_keeper _
  | Runtime_account_access.Operator_cannot_use_person_home
  | Runtime_account_access.Operator_cannot_use_person_runtime _ ->
    refused Keeper_account_refusal.Operator_turn_refused
  | Runtime_account_access.Zone_uncertain _ ->
    refused Keeper_account_refusal.Authorization_zone_uncertain
  | Runtime_account_access.Turn_refused turn_refusal ->
    refused
      (match turn_refusal with
       | Authz_keeper_turn.Not_bootstrapped ->
         Keeper_account_refusal.Authorization_not_bootstrapped
       | Authz_keeper_turn.Keeper_not_made _ -> Keeper_account_refusal.Unknown_keeper
       | Authz_keeper_turn.No_authorized_runtime _ ->
         Keeper_account_refusal.Runtime_reassigned
       | Authz_keeper_turn.Denied reason -> account_refusal_of_authz_deny_reason reason)
  | Runtime_account_access.Not_the_assigned_runtime _ ->
    refused Keeper_account_refusal.Runtime_reassigned
  | Runtime_account_access.Runtime_lent ->
    (* The grant another person gave the owner does not cover a guest's turn. *)
    refused Keeper_account_refusal.Scope_or_grant_refused
  | Runtime_account_access.Not_active _ | Runtime_account_access.No_membership _ ->
    refused Keeper_account_refusal.Owner_inactive
  | Runtime_account_access.Home_unresolved _ ->
    refused Keeper_account_refusal.Account_home_unresolved
  | Runtime_account_access.Not_a_declared_home
  | Runtime_account_access.Not_the_account_home _
  | Runtime_account_access.Not_the_account_integration _
  | Runtime_account_access.Not_the_account_key _
  | Runtime_account_access.Home_asks_for_environment _ ->
    refused Keeper_account_refusal.Account_home_invalid
  | Runtime_account_access.Account_key_unusable { reason; _ } ->
    refused (Keeper_account_refusal.Key_unusable (key_unusable_reason_of_read_error reason))
  | Runtime_account_access.Account_unavailable _ ->
    refused Keeper_account_refusal.Provider_account_unavailable
  | Runtime_account_access.Account_unread { provider_id; why } ->
    (* A fact about this account and not about who asks, so the walk goes to
       the next account, as past an API account whose key this host lacks. *)
    (match why with
     | Runtime_account_fault.Key_file (_ : Runtime_api_key_file.read_error) ->
       Runtime_instance.dispatch_credential_error_to_core_error
         (Runtime_instance.Declared_credential_unavailable
            { provider_id; carrier = Agent_core.Error.FileCredential })
     | Runtime_account_fault.Home_config (_ : string) ->
       refused Keeper_account_refusal.Account_home_unusable)
  | Runtime_account_access.Host_account _ ->
    refused Keeper_account_refusal.Host_account_refused
;;

let authorize request account =
  Runtime_account_access.authorize request account
  |> Result.map_error account_refused
;;

let with_call_slot ~has_remaining_candidates ~(runtime : Runtime_instance.t) ~on_busy f =
  match Runtime_execution.provider_account_id runtime.execution with
  | None -> f ()
  | Some account_id ->
    let run (_ : Runtime_account_call.t) = f () in
    let acquired =
      if has_remaining_candidates
      then
        Runtime_account_call.try_acquire account_id run
      else (
        match Fs_compat.execution_context (), Eio_context.get_clock_opt () with
        | Fs_compat.Eio_fiber, Some clock ->
          Runtime_account_call.call_in_turn_of_with_timeout
            ~clock
            ~timeout_s:(Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec ())
            account_id
            run
        | Fs_compat.Non_eio, _ | Fs_compat.Eio_fiber, None ->
          Runtime_account_call.try_acquire account_id run)
    in
    (match acquired with
     | Runtime_account_call.Acquired value -> value
     | Runtime_account_call.Account_busy busy_id ->
       let err =
         Keeper_provider_refusal.core_error
           (Keeper_provider_refusal.Account_busy
              { provider = runtime.Runtime_instance.provider.id
              ; account_id = Authz_types.Provider_account_id.to_string busy_id
              })
       in
       on_busy err)
;;

let with_account_seat ~has_remaining_candidates ~(runtime : Runtime_instance.t) ~on_busy f =
  match Exact_lane_slots.account_scheduler runtime with
  | None -> f ()
  | Some scheduler ->
    let module Seats = Llm_provider.Slot_scheduler in
    let busy () =
      (* One provider is one account: its id names the seats. *)
      let provider = runtime.Runtime_instance.provider.id in
      on_busy
        (Keeper_provider_refusal.core_error
           (Keeper_provider_refusal.Account_busy { provider; account_id = provider })) in
    let now () =
      if Seats.try_acquire scheduler
      then Fun.protect ~finally:(fun () -> Seats.release scheduler) f
      else busy () in
    if has_remaining_candidates then now ()
    else (
      match Fs_compat.execution_context (), Eio_context.get_clock_opt () with
      | Fs_compat.Eio_fiber, Some clock ->
        (* A fork is side work of its Keeper. It waits in arrival order with
           the standalone verdicts, never at interactive chat priority, and
           only as long as a Keeper turn waits for its call slot. *)
        let deadline_at =
          Eio.Time.now clock +. Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec () in
        (match Seats.with_permit_until ~clock ~deadline_at
                 ~admission_class:(Standalone_lane.admission_class_of_caller Keeper_work)
                 scheduler f with
         | Ok result -> result
         | Error `Permit_wait_expired -> busy ())
      | Fs_compat.Non_eio, _ | Fs_compat.Eio_fiber, None -> now ())
;;

let authorize_host request client =
  Runtime_account_access.authorize_host_for request client
  |> Result.map_error account_refused
;;

(* An Agent_core candidate authorizes either the host operator key
   (Operator / Host_tool) or the person's API key account via
   [authorize_api_for]. *)
let authorize_api request sealed =
  Runtime_account_access.authorize_api_for request sealed
  |> Result.map_error account_refused
;;

(* On a person's HTTP API-key account, an HTTP 401 ([AuthError]) means the
   provider refused that key ([Key_refused]), whereas HTTP 403
   ([AuthorizationError]) stays [Not_signed_in] / account access denial
   (mirroring {!Runtime_verification} and {!Keeper_claude_code_runtime}). *)
let translate_api_result ~sealed ~provider = function
  | Ok _ as ok -> ok
  | Error err as orig ->
    if not (Runtime_account_access.is_person_api sealed)
    then orig
    else
      (match err with
       | Agent_core.Error.Api (Llm_provider.Retry.AuthError { message }) ->
         Error
           (Keeper_provider_refusal.core_error
              (Keeper_provider_refusal.Key_refused { provider; detail = message }))
       | Agent_core.Error.Provider (Llm_provider.Error.AuthError { provider; detail }) ->
         Error
           (Keeper_provider_refusal.core_error
              (Keeper_provider_refusal.Key_refused { provider; detail }))
       | Agent_core.Error.Api
           ( Llm_provider.Retry.AuthorizationError _
           | Llm_provider.Retry.RateLimited _
           | Llm_provider.Retry.Overloaded _
           | Llm_provider.Retry.ServerError _
           | Llm_provider.Retry.PaymentRequired _
           | Llm_provider.Retry.InvalidRequest _
           | Llm_provider.Retry.NotFound _
           | Llm_provider.Retry.ContextOverflow _
           | Llm_provider.Retry.InputCapacity _
           | Llm_provider.Retry.NetworkError _
           | Llm_provider.Retry.Connect_failed _
           | Llm_provider.Retry.Timeout _ )
       | Agent_core.Error.Provider
           ( Llm_provider.Error.AuthorizationError _
           | Llm_provider.Error.NetworkError _
           | Llm_provider.Error.Connect_failed _
           | Llm_provider.Error.RateLimit _
           | Llm_provider.Error.HardQuota _
           | Llm_provider.Error.Timeout _
           | Llm_provider.Error.InvalidConfig _
           | Llm_provider.Error.ParseError _
           | Llm_provider.Error.ProviderWireError _
           | Llm_provider.Error.ProviderReportedError _
           | Llm_provider.Error.UnknownVariant _
           | Llm_provider.Error.ProviderUnavailable _
           | Llm_provider.Error.EmptyCompletion _
           | Llm_provider.Error.CapacityExhausted _
           | Llm_provider.Error.ServerError _
           | Llm_provider.Error.InvalidRequest _
           | Llm_provider.Error.NotFound _
           | Llm_provider.Error.ProviderTerminal _ )
       | Agent_core.Error.Agent _
       | Agent_core.Error.Mcp _
       | Agent_core.Error.Config _
       | Agent_core.Error.Serialization _
       | Agent_core.Error.Io _
       | Agent_core.Error.Orchestration _
       | Agent_core.Error.Media _
       | Agent_core.Error.Internal _
       | Agent_core.Error.Internal_carried _ -> orig)
;;
