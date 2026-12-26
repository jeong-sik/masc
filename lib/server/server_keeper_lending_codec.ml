module Lending = Keeper_process_lending_wire
module Access = Runtime_account_access
module Pool = Llm_provider.Provider_admission_state
module Account_name = Llm_provider.Provider_config.Admission_account
module Quota = Runtime_quota_window
module Refusal = Runtime_credential_refusal
module Candidate = Runtime_candidate_backpressure
module T = Authz_types
open Result.Syntax

let id render = Result.map_error render
let authz_id of_string text = of_string text |> id Authz_id.error_to_string

let pool_to_wire : Pool.key -> Lending.pool = function
  | Endpoint { kind; base_url; credential } -> Endpoint { kind; base_url; credential }
  | Account { id; kind; base_url } -> Account { id = Account_name.to_string id; kind; base_url }
;;

let pool_of_wire : Lending.pool -> (Pool.key, string) result = function
  | Endpoint { kind; base_url; credential } -> Ok (Endpoint { kind; base_url; credential })
  | Account { id; kind; base_url } ->
    let+ id = Account_name.of_string id in
    Pool.Account { id; kind; base_url }
;;

let class_to_wire : Llm_provider.Admission_class.t -> Lending.admission_class = function
  | Priority -> Priority
  | Standard -> Standard
  | Background -> Background
;;

let class_of_wire : Lending.admission_class -> Llm_provider.Admission_class.t = function
  | Priority -> Priority
  | Standard -> Standard
  | Background -> Background
;;

(* {1 A turn and its grant} *)

let scope_to_wire scope =
  Authz_scope_body.to_body scope
  |> Result.map Authz_body.to_yojson
  |> id Authz_body.error_to_string
;;

let scope_of_wire json =
  let* body = Authz_body.of_yojson json |> id Authz_body.error_to_string in
  Authz_scope_body.of_body body |> id Authz_scope_body.error_to_string
;;

let turn_to_wire : Access.request -> (Lending.account_turn, string) result = function
  | Operator_keeper_turn { keeper_name = _; runtime_id } -> Ok (Operator_turn { runtime_id })
  | Guest_turn { owner; keeper_id; runtime_id } ->
    Ok
      (Guest_turn
         { owner = T.User_id.to_string owner
         ; keeper_id = T.Keeper_id.to_string keeper_id
         ; runtime_id
         })
  | Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id } ->
    let* stored_scope = scope_to_wire stored_scope in
    let+ token_scope =
      match pat with
      | T.Pat_binding.Not_pat -> Ok None
      | Pat { scope; expires_at } ->
        let+ scope = scope_to_wire scope in
        Some { Lending.scope; expires_at }
    in
    Lending.Person_turn
      { owner = T.User_id.to_string owner
      ; keeper_id = T.Keeper_id.to_string keeper_id
      ; channel = T.Channel.to_string channel
      ; stored_scope
      ; token_scope
      ; runtime_id
      }
  | Own_account _ -> Error "a call of a person outside a Keeper's turn"
  | Operator_call -> Error "a call of the operator outside a Keeper's turn"
;;

let turn_of_wire ~keeper_name : Lending.account_turn -> (Access.request, string) result = function
  | Operator_turn { runtime_id } -> Ok (Operator_keeper_turn { keeper_name; runtime_id })
  | Guest_turn { owner; keeper_id; runtime_id } ->
    let* owner = authz_id T.User_id.of_string owner in
    let+ keeper_id = authz_id T.Keeper_id.of_string keeper_id in
    Access.Guest_turn { owner; keeper_id; runtime_id }
  | Person_turn { owner; keeper_id; channel; stored_scope; token_scope; runtime_id } ->
    let* owner = authz_id T.User_id.of_string owner in
    let* keeper_id = authz_id T.Keeper_id.of_string keeper_id in
    let* channel =
      T.Channel.of_string channel
      |> Option.to_result ~none:(Printf.sprintf "%S names no channel" channel)
    in
    let* stored_scope = scope_of_wire stored_scope in
    let+ pat =
      match token_scope with
      | None -> Ok T.Pat_binding.Not_pat
      | Some { scope; expires_at } ->
        let+ scope = scope_of_wire scope in
        T.Pat_binding.Pat { scope; expires_at }
    in
    Access.Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id }
;;

let grant_to_wire ({ provider_account_id; runtime_root; kind } : Access.grant) : Lending.grant =
  { provider_account_id = T.Provider_account_id.to_string provider_account_id
  ; runtime_root
  ; kind =
      (match kind with
       | Login { integration_id } ->
         Login { integration_id = T.Integration_id.to_string integration_id }
       | Key { integration_id; generation } ->
         Key
           { integration_id = T.Integration_id.to_string integration_id
           ; generation = T.Key_generation.to_int generation
           })
  }
;;

let grant_of_wire ({ provider_account_id; runtime_root; kind } : Lending.grant) =
  let* provider_account_id = authz_id T.Provider_account_id.of_string provider_account_id in
  let+ kind =
    match kind with
    | Login { integration_id } ->
      let+ integration_id = authz_id T.Integration_id.of_string integration_id in
      Authz_provider_account_state.Login { integration_id }
    | Key { integration_id; generation } ->
      let* integration_id = authz_id T.Integration_id.of_string integration_id in
      let+ generation =
        T.Key_generation.of_int generation
        |> Option.to_result ~none:(Printf.sprintf "%d is no key generation" generation)
      in
      Authz_provider_account_state.Key { integration_id; generation }
  in
  { Access.provider_account_id; runtime_root; kind }
;;

(* {1 Notes} *)

let quota_scope_to_wire scope : Lending.scope =
  match Quota.owner scope with
  | Credential_at (Source_provider_row row) -> Provider_row row
  | Credential_at (Source_env name) -> Credential_env name
  | Credential_at (Source_file path) -> Credential_file path
  | Credential_at (Source_official_client_home { client; home }) ->
    Official_client_home { client; home }
  | Person_api_key_of account -> Person_api_key (T.Provider_account_id.to_string account)
;;

let quota_scope_of_wire (scope : Lending.scope) =
  let* owner =
    match scope with
    | Provider_row row -> Ok (Quota.Credential_at (Source_provider_row row))
    | Credential_env name -> Ok (Quota.Credential_at (Source_env name))
    | Credential_file path -> Ok (Quota.Credential_at (Source_file path))
    | Official_client_home { client; home } ->
      Ok (Quota.Credential_at (Source_official_client_home { client; home }))
    | Person_api_key account ->
      let+ account = authz_id T.Provider_account_id.of_string account in
      Quota.Person_api_key_of account
  in
  Quota.scope_of_owner owner
;;

let cause_to_wire : Quota.cause -> Lending.quota_cause = function
  | Refused Payment_refused -> Payment_refused
  | Refused Provider_quota_refused -> Provider_quota_refused
  | Usage_read -> Usage_read
;;

let cause_of_wire : Lending.quota_cause -> Quota.cause = function
  | Payment_refused -> Refused Payment_refused
  | Provider_quota_refused -> Refused Provider_quota_refused
  | Usage_read -> Usage_read
;;

let observed_to_wire ({ cause; noted_at; rests_until } : Quota.observed) : Lending.observed =
  { cause = cause_to_wire cause; noted_at; rests_until }
;;

let observed_of_wire ({ cause; noted_at; rests_until } : Lending.observed) : Quota.observed =
  { cause = cause_of_wire cause; noted_at; rests_until }
;;

let quota_to_wire : Quota.noted -> Lending.quota_note = function
  | Spent_until { resets_at; cause } -> Spent_until { resets_at; cause = cause_to_wire cause }
  | Spent observed -> Spent (observed_to_wire observed)
  | Room_left at -> Room_left at
  | Succeeded at -> Succeeded at
  | Payment_answered observed -> Payment_answered (observed_to_wire observed)
  | Small_request_answered at -> Small_request_answered at
;;

let quota_of_wire : Lending.quota_note -> Quota.noted = function
  | Spent_until { resets_at; cause } -> Spent_until { resets_at; cause = cause_of_wire cause }
  | Spent observed -> Spent (observed_of_wire observed)
  | Room_left at -> Room_left at
  | Succeeded at -> Succeeded at
  | Payment_answered observed -> Payment_answered (observed_of_wire observed)
  | Small_request_answered at -> Small_request_answered at
;;

let refused_to_wire ((refusal, at) : Refusal.refusal * float) : Lending.refused =
  let refusal : Lending.credential_refusal =
    match refusal with
    | Credential_rejected -> Credential_rejected
    | Refused_without_reason -> Refused_without_reason
    | Every_request_refused -> Every_request_refused
  in
  { refusal; at }
;;

let refused_of_wire ({ refusal; at } : Lending.refused) : Refusal.refusal * float =
  let refusal : Refusal.refusal =
    match refusal with
    | Credential_rejected -> Credential_rejected
    | Refused_without_reason -> Refused_without_reason
    | Every_request_refused -> Every_request_refused
  in
  refusal, at
;;

let credential_to_wire : Refusal.noted -> Lending.credential_note = function
  | Refused { refusal; at } -> Refused (refused_to_wire (refusal, at))
  | Answered at -> Answered at
  | Probe_answered (refusal, at) -> Probe_answered (refused_to_wire (refusal, at))
  | Probe_refused { observed; at } -> Probe_refused { observed = refused_to_wire observed; at }
;;

let credential_of_wire : Lending.credential_note -> Refusal.noted = function
  | Refused refused ->
    let refusal, at = refused_of_wire refused in
    Refused { refusal; at }
  | Answered at -> Answered at
  | Probe_answered refused ->
    let refusal, at = refused_of_wire refused in
    Probe_answered (refusal, at)
  | Probe_refused { observed; at } -> Probe_refused { observed = refused_of_wire observed; at }
;;

let failure_to_wire : Candidate.attempt_failure -> Lending.attempt_failure = function
  | Server_error -> Server_error
  | Provider_capacity -> Provider_capacity
  | Network_transient -> Network_transient
  | Provider_timeout -> Provider_timeout
;;

let failure_of_wire : Lending.attempt_failure -> Candidate.attempt_failure = function
  | Server_error -> Server_error
  | Provider_capacity -> Provider_capacity
  | Network_transient -> Network_transient
  | Provider_timeout -> Provider_timeout
;;

let candidate_to_wire : Candidate.noted -> Lending.candidate_note = function
  | Rate_limited { noted_at; retry_after } -> Rate_limited { noted_at; retry_after }
  | Attempt_failed { noted_at; failure; recorded_by } ->
    Attempt_failed
      { noted_at
      ; failure = failure_to_wire failure
      ; recorded_by = Candidate.recorder_keeper_name recorded_by
      }
  | Answered { started_at; at } -> Attempt_answered { started_at; at }
;;

let candidate_of_wire : Lending.candidate_note -> Candidate.noted = function
  | Rate_limited { noted_at; retry_after } -> Rate_limited { noted_at; retry_after }
  | Attempt_failed { noted_at; failure; recorded_by } ->
    Attempt_failed
      { noted_at
      ; failure = failure_of_wire failure
      ; recorded_by = Candidate.keeper_recorder ~keeper_name:recorded_by
      }
  | Attempt_answered { started_at; at } -> Answered { started_at; at }
;;

(* {1 Standings} *)

let quota_held_to_wire (held : Quota.held) : Lending.quota_held =
  let observed = Option.map observed_to_wire in
  { entry =
      Option.map
        (function
          | Quota.Until { resets_at; cause } ->
            Lending.Until { resets_at; cause = cause_to_wire cause }
          | Quota.Observed entry -> Lending.Observed (observed_to_wire entry))
        held.entry
  ; paid = observed held.paid
  ; refused_call = observed held.refused_call
  ; spent_read = observed held.spent_read
  ; answered_at = held.answered_at
  ; settled_at = held.settled_at
  ; room_at = held.room_at
  }
;;

let quota_held_of_wire (held : Lending.quota_held) : Quota.held =
  let observed = Option.map observed_of_wire in
  { entry =
      Option.map
        (function
          | Lending.Until { resets_at; cause } ->
            Quota.Until { resets_at; cause = cause_of_wire cause }
          | Lending.Observed entry -> Quota.Observed (observed_of_wire entry))
        held.entry
  ; paid = observed held.paid
  ; refused_call = observed held.refused_call
  ; spent_read = observed held.spent_read
  ; answered_at = held.answered_at
  ; settled_at = held.settled_at
  ; room_at = held.room_at
  }
;;

let for_person_to_wire : Refusal.for_person -> Lending.for_person = function
  | Rejected_credential -> Rejected_credential
  | Refused_smallest_request -> Refused_smallest_request
;;

let for_person_of_wire : Lending.for_person -> Refusal.for_person = function
  | Rejected_credential -> Rejected_credential
  | Refused_smallest_request -> Refused_smallest_request
;;

let credential_held_to_wire (held : Refusal.held) : Lending.credential_held =
  { last = Option.map refused_to_wire held.last
  ; for_person = Option.map (fun (cause, at) -> for_person_to_wire cause, at) held.for_person
  ; answered_at = held.answered_at
  ; settled_at = held.settled_at
  }
;;

let credential_held_of_wire (held : Lending.credential_held) : Refusal.held =
  { last = Option.map refused_of_wire held.last
  ; for_person = Option.map (fun (cause, at) -> for_person_of_wire cause, at) held.for_person
  ; answered_at = held.answered_at
  ; settled_at = held.settled_at
  }
;;

let candidate_held_to_wire (held : Candidate.observation) : Lending.candidate_held =
  { rate_limit =
      Option.map
        (fun (Candidate.Unknown_scope_rate_limit { noted_at; retry_after }) : Lending.rate_limited ->
           { noted_at; retry_after })
        held.backpressure.rate_limit
  ; failed_attempt =
      Option.map
        (fun (Candidate.Failed_attempt { noted_at; failure; recorded_by }) : Lending.attempt_failed ->
           { noted_at
           ; failure = failure_to_wire failure
           ; recorded_by = Candidate.recorder_keeper_name recorded_by
           })
        held.backpressure.failed_attempt
  ; waits =
      List.map
        (fun ({ noted_at; seconds } : Candidate.provider_wait) : Lending.provider_wait ->
           { noted_at; seconds })
        held.waits
  ; cleared_before = held.cleared_before
  ; answered =
      Option.map
        (fun ({ started_at; at } : Candidate.answered) : Lending.answered -> { started_at; at })
        held.answered
  }
;;

let candidate_held_of_wire (held : Lending.candidate_held) : Candidate.observation =
  { backpressure =
      { rate_limit =
          Option.map
            (fun ({ noted_at; retry_after } : Lending.rate_limited) ->
               Candidate.Unknown_scope_rate_limit { noted_at; retry_after })
            held.rate_limit
      ; failed_attempt =
          Option.map
            (fun ({ noted_at; failure; recorded_by } : Lending.attempt_failed) ->
               Candidate.Failed_attempt
                 { noted_at
                 ; failure = failure_of_wire failure
                 ; recorded_by = Candidate.keeper_recorder ~keeper_name:recorded_by
                 })
            held.failed_attempt
      }
  ; waits =
      List.map
        (fun ({ noted_at; seconds } : Lending.provider_wait) : Candidate.provider_wait ->
           { noted_at; seconds })
        held.waits
  ; cleared_before = held.cleared_before
  ; answered =
      Option.map
        (fun ({ started_at; at } : Lending.answered) : Candidate.answered -> { started_at; at })
        held.answered
  }
;;

let standing_to_wire : Runtime_shared_standing.standing -> Lending.standing = function
  | Of_account { scope; quota; credential } ->
    Of_account
      { scope = quota_scope_to_wire scope
      ; quota = quota_held_to_wire quota
      ; credential = credential_held_to_wire credential
      }
  | Of_runtime { runtime_id; candidate } ->
    Of_runtime { runtime_id; candidate = candidate_held_to_wire candidate }
;;

let standing_of_wire : Lending.standing -> (Runtime_shared_standing.standing, string) result
  = function
  | Of_account { scope; quota; credential } ->
    let+ scope = quota_scope_of_wire scope in
    Runtime_shared_standing.Of_account
      { scope
      ; quota = quota_held_of_wire quota
      ; credential = credential_held_of_wire credential
      }
  | Of_runtime { runtime_id; candidate } ->
    Ok (Of_runtime { runtime_id; candidate = candidate_held_of_wire candidate })
;;

let note_to_wire : Runtime_shared_standing.noted -> Lending.note = function
  | Quota (scope, noted) ->
    Quota { scope = quota_scope_to_wire scope; note = quota_to_wire noted }
  | Credential (scope, noted) ->
    Credential { scope = quota_scope_to_wire scope; note = credential_to_wire noted }
  | Candidate { runtime_id; noted } ->
    Candidate { runtime_id; note = candidate_to_wire noted }
;;

let note_of_wire : Lending.note -> (Runtime_shared_standing.noted, string) result = function
  | Quota { scope; note } ->
    let+ scope = quota_scope_of_wire scope in
    Runtime_shared_standing.Quota (scope, quota_of_wire note)
  | Credential { scope; note } ->
    let+ scope = quota_scope_of_wire scope in
    Runtime_shared_standing.Credential (scope, credential_of_wire note)
  | Candidate { runtime_id; note } ->
    Ok (Candidate { runtime_id; noted = candidate_of_wire note })
;;
