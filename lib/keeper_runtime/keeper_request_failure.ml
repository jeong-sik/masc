module Failure_kind = struct
  type t =
    | Not_signed_in
    | Key_refused
    | Key_unusable
    | No_quota
    | Silent
    | Not_started
    | Configuration_refused
    | Turn_refused
    | Runtime_reassigned
    | Server_unavailable
    | Cancelled
    | No_visible_reply
    | No_answer

  let all =
    [ Not_signed_in
    ; Key_refused
    ; Key_unusable
    ; No_quota
    ; Silent
    ; Not_started
    ; Configuration_refused
    ; Turn_refused
    ; Runtime_reassigned
    ; Server_unavailable
    ; Cancelled
    ; No_visible_reply
    ; No_answer
    ]
  ;;

  let equal left right = left = right

  let to_wire = function
    | Not_signed_in -> "not_signed_in"
    | Key_refused -> "key_refused"
    | Key_unusable -> "key_unusable"
    | No_quota -> "no_quota"
    | Silent -> "silent"
    | Not_started -> "not_started"
    | Configuration_refused -> "configuration_refused"
    | Turn_refused -> "turn_refused"
    | Runtime_reassigned -> "runtime_reassigned"
    | Server_unavailable -> "server_unavailable"
    | Cancelled -> "cancelled"
    | No_visible_reply -> "no_visible_reply"
    | No_answer -> "no_answer"
  ;;

  let of_wire raw =
    List.find_opt (fun item -> String.equal (to_wire item) raw) all
  ;;
end

type turn_resource =
  | Registry_entry_missing
  | Registry_entry_unhealthy

type continuation_stage =
  | Continuation_load
  | Gate_suspend
  | Runtime_continuation_defer
  | Checkpoint_retain

type failure_site =
  | Stream_dispatch
  | Stream_streaming_call
  | Stream_turn_body

type cause =
  | Core of Keeper_request_failure_core.t
  | Masc of Keeper_internal_error.masc_internal_error
  | Account_refused of Keeper_account_refusal.t
  | Provider_auth_required of
      { provider : string option
      ; detail : string
      }
  | Provider_key_refused of
      { provider : string
      ; detail : string
      }
  | Provider_quota_exhausted of
      { provider : string option
      ; retry_after : float option
      ; detail : string
      }
  | Provider_payment_required of
      { provider : string option
      ; retry_after : float option
      ; detail : string
      }
  | Provider_spawn_refused of
      { provider : string
      ; detail : string
      }
  | Provider_timeout of
      { provider : string option
      ; phase : string option
      ; detail : string
      }
  | Configuration_refused of
      { field : string
      ; detail : string
      }
  | Provider_network of
      { provider : string option
      ; kind : Llm_provider.Http_error.network_error_kind
      ; detail : string
      }
  | Provider_connect_failed of
      { provider : string option
      ; kind : Llm_provider.Http_error.network_error_kind
      ; detail : string
      }
  | Provider_rate_limited of
      { provider : string option
      ; retry_after : float option
      ; detail : string
      }
  | Context_overflow of { limit : int option }
  | Input_capacity
  | Operator_cancelled
  | Server_not_initialized
  | Server_restarted
  | Keeper_meta_unresolved of
      { keeper : string
      ; detail : string
      }
  | Keeper_not_registered of { keeper : string }
  | Chat_identity_mismatch
  | Turn_resources_unavailable of
      { resource : turn_resource
      ; detail : string
      }
  | Runtime_selection_failed of { detail : string }
  | Turn_continuation_unpersisted of
      { stage : continuation_stage
      ; detail : string
      }
  | User_row_unpersisted of { detail : string }
  | Gate_session_full of
      { approval_id : string
      ; runtime_id : string
      ; session_id : string
      ; recovery_id : string
      ; activity : Keeper_internal_error.vendor_session_activity
      }
  | No_visible_reply
  | Raised of
      { site : failure_site
      ; exn : string
      }

type t = { cause : cause }

(* ------------------------------------------------------------------ *)
(* Projection from agent-core                                          *)
(* ------------------------------------------------------------------ *)

module Session_refusal = Keeper_official_client_session_refusal

(* The request ran before it stopped where the client now refuses to go on, so
   it can have done more than its sender saw. *)
let then_check = ". Check what the request already did before you send it again."

(* Every agent-core error [cause_of_core_error] has no named arm for. A MASC
   error travels agent-core's carrier, so it is lifted back to the value it
   is before the residual projection sees it. *)
let unnamed_core_cause error =
  match Keeper_account_refusal.of_core_error error with
  | Some refusal -> Account_refused refusal
  | None ->
    (match Keeper_provider_refusal.of_core_error error with
     | Some (Keeper_provider_refusal.Key_refused { provider; detail }) ->
       Provider_key_refused { provider; detail }
     | Some (Keeper_provider_refusal.Spawn_refused { provider; detail }) ->
       Provider_spawn_refused { provider; detail }
     | Some (Keeper_provider_refusal.Account_busy { provider; _ } as refusal) ->
       Provider_timeout
         { provider = Some provider
         ; phase = Some "account_busy"
         ; detail = Keeper_provider_refusal.to_string refusal
         }
     | None ->
       (match Keeper_review_admission_error.of_core_error error with
        | Some refusal ->
          Configuration_refused
            { field = Keeper_review_admission_error.field refusal
            ; detail = Keeper_review_admission_error.detail refusal
            }
        | None ->
          (match Keeper_internal_error.classify_masc_internal_error error with
           | Some masc_error -> Masc masc_error
           | None ->
             (match Session_refusal.of_core_error error with
              (* The request waited, and its conversation cannot go on. *)
              | Some
                  (( Session_refusal.Gate_continuation_unresumable
                   | Session_refusal.Gate_context_frontier_missing
                   | Session_refusal.Gate_canonical_context_changed
                   | Session_refusal.Task_reference_unbound
                   | Session_refusal.Continuation_on_other_runtime ) as refusal) ->
                Turn_continuation_unpersisted
                  { stage = Continuation_load
                  ; detail = Session_refusal.to_string refusal ^ then_check
                  }
              | Some Session_refusal.Claim_held_by_this_process
              | None -> Core (Keeper_request_failure_core.of_core_error error)))))
;;

let cause_of_account_refusal ~provider ~retry_after ~detail
  : Llm_provider.Retry.account_refusal -> cause
  = function
  | Unpaid -> Provider_payment_required { provider; retry_after; detail }
  | Limit_spent -> Provider_quota_exhausted { provider; retry_after; detail }
;;

let cause_of_core_error (error : Agent_core.Error.t) =
  match error with
  | Agent_core.Error.Api (Agent_core.Retry.NetworkError { message; kind }) ->
    Provider_network { provider = None; kind; detail = message }
  | Agent_core.Error.Api (Agent_core.Retry.Connect_failed { message; kind }) ->
    Provider_connect_failed { provider = None; kind; detail = message }
  | Agent_core.Error.Api (Agent_core.Retry.RateLimited { message; retry_after }) ->
    Provider_rate_limited { provider = None; retry_after; detail = message }
  | Agent_core.Error.Api (Agent_core.Retry.PaymentRequired { status; message; retry_after }) ->
    cause_of_account_refusal
      ~provider:None
      ~retry_after
      ~detail:message
      (Llm_provider.Retry.account_refusal_of_status status)
  | Agent_core.Error.Api (Agent_core.Retry.AuthError { message })
  | Agent_core.Error.Api (Agent_core.Retry.AuthorizationError { message }) ->
    Provider_auth_required { provider = None; detail = message }
  | Agent_core.Error.Api (Agent_core.Retry.Timeout { message; phase }) ->
    Provider_timeout
      { provider = None
      ; phase = Option.map Llm_provider.Http_error.timeout_phase_to_label phase
      ; detail = message
      }
  | Agent_core.Error.Api (Agent_core.Retry.ContextOverflow { limit; _ }) ->
    Context_overflow { limit }
  | Agent_core.Error.Api (Agent_core.Retry.InputCapacity _) -> Input_capacity
  | Agent_core.Error.Api (Agent_core.Retry.Overloaded _)
  | Agent_core.Error.Api (Agent_core.Retry.ServerError _)
  | Agent_core.Error.Api (Agent_core.Retry.InvalidRequest _)
  | Agent_core.Error.Api (Agent_core.Retry.NotFound _) -> unnamed_core_cause error
  | Agent_core.Error.Provider
      (Llm_provider.Error.NetworkError { provider; kind = _; timeout_phase = Some phase; detail })
    ->
    Provider_timeout
      { provider = Some provider
      ; phase = Some (Llm_provider.Http_error.timeout_phase_to_label phase)
      ; detail
      }
  | Agent_core.Error.Provider
      (Llm_provider.Error.NetworkError { provider; kind; timeout_phase = None; detail }) ->
    Provider_network { provider = Some provider; kind; detail }
  | Agent_core.Error.Provider (Llm_provider.Error.Connect_failed { provider; kind; detail })
    -> Provider_connect_failed { provider = Some provider; kind; detail }
  | Agent_core.Error.Provider
      (Llm_provider.Error.RateLimit { provider; retry_after; detail }) ->
    Provider_rate_limited { provider = Some provider; retry_after; detail }
  | Agent_core.Error.Provider
      (Llm_provider.Error.HardQuota { provider; refusal; retry_after; detail }) ->
    cause_of_account_refusal ~provider:(Some provider) ~retry_after ~detail refusal
  | Agent_core.Error.Provider (Llm_provider.Error.AuthError { provider; detail })
  | Agent_core.Error.Provider (Llm_provider.Error.AuthorizationError { provider; detail }) ->
    Provider_auth_required { provider = Some provider; detail }
  | Agent_core.Error.Provider (Llm_provider.Error.Timeout { provider; timeout_phase; detail }) ->
    Provider_timeout
      { provider = Some provider
      ; phase = Option.map Llm_provider.Http_error.timeout_phase_to_label timeout_phase
      ; detail
      }
  | Agent_core.Error.Provider (Llm_provider.Error.InvalidConfig { field; detail }) ->
    Configuration_refused { field; detail }
  | Agent_core.Error.Provider
      ( Llm_provider.Error.ParseError _
      | Llm_provider.Error.ProviderWireError _
      | Llm_provider.Error.ProviderReportedError _
      | Llm_provider.Error.UnknownVariant _
      | Llm_provider.Error.ProviderUnavailable _
      | Llm_provider.Error.EmptyCompletion _
      | Llm_provider.Error.CapacityExhausted _
      | Llm_provider.Error.ServerError _
      | Llm_provider.Error.InvalidRequest _
      | Llm_provider.Error.NotFound _
      | Llm_provider.Error.ProviderTerminal _ ) -> unnamed_core_cause error
  | Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail }) ->
    Configuration_refused { field; detail }
  | Agent_core.Error.Config (Agent_core.Error.MissingEnvVar { var_name }) ->
    Configuration_refused
      { field = "env"; detail = "missing required environment variable " ^ var_name }
  | Agent_core.Error.Config (Agent_core.Error.UnsupportedProvider { detail }) ->
    Configuration_refused { field = "provider"; detail }
  | Agent_core.Error.Config (Agent_core.Error.CredentialUnavailable { provider_id; carrier = _ }) ->
    Configuration_refused
      { field = "credentials"; detail = "credentials unavailable for provider " ^ provider_id }
  | Agent_core.Error.Config (Agent_core.Error.SensitiveValueInConfig { detail }) ->
    Configuration_refused { field = "config"; detail }
  | Agent_core.Error.Agent _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> unnamed_core_cause error
;;

let of_core_error error = { cause = cause_of_core_error error }

(* ------------------------------------------------------------------ *)
(* Summary                                                             *)
(* ------------------------------------------------------------------ *)

(* A leaf message is its producer's own text and may span lines; the summary
   is one line. *)
let one_line text = String.map (function '\n' | '\r' -> ' ' | c -> c) text

let server_path_prefixes =
  [ "/Users/"
  ; "/home/"
  ; "/tmp/"
  ; "/private/"
  ; "/var/"
  ; "/etc/"
  ; "/opt/"
  ; "/srv/"
  ; "/mnt/"
  ; "/root/"
  ; "/usr/"
  ; "/System/"
  ; "/Library/"
  ; "/Volumes/"
  ]
;;

let is_path_delimiter = function
  | ' ' | '\t' | '\n' | '\r' | '"' | '\'' | '`' | '(' | ')' | '[' | ']'
  | '{' | '}' | '<' | '>' | ',' | ';' -> true
  | _ -> false
;;

let is_ascii_alpha = function
  | 'a' .. 'z' | 'A' .. 'Z' -> true
  | _ -> false
;;

let matches_at text idx prefix =
  let plen = String.length prefix in
  idx + plen <= String.length text
  && String.sub text idx plen = prefix
;;

let is_token_boundary text idx =
  if idx = 0
  then true
  else (
    match text.[idx - 1] with
    | ch when is_path_delimiter ch -> true
    | ':' | '=' -> true
    | _ -> false)
;;

let scan_path_end text start =
  let len = String.length text in
  let rec loop j =
    if j >= len || is_path_delimiter text.[j]
    then j
    else if text.[j] = ':' && (j + 1 >= len || is_path_delimiter text.[j + 1])
    then j
    else loop (j + 1)
  in
  loop start
;;

let has_masc_segment text start stop =
  let len = stop - start in
  len >= 5
  && (matches_at text start ".masc/"
      || String_util.contains_substring (String.sub text start len) "/.masc")
;;

let redact_server_paths text =
  let len = String.length text in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len
    then Buffer.contents buf
    else if is_token_boundary text i && matches_at text i "file://"
    then (
      let stop = scan_path_end text (i + 7) in
      Buffer.add_string buf "[REDACTED_PATH]";
      loop stop)
    else if
      is_token_boundary text i
      && i + 2 < len
      && is_ascii_alpha text.[i]
      && text.[i + 1] = ':'
      && (text.[i + 2] = '\\' || text.[i + 2] = '/')
    then (
      let stop = scan_path_end text (i + 2) in
      Buffer.add_string buf "[REDACTED_PATH]";
      loop stop)
    else if
      is_token_boundary text i
      && List.exists (matches_at text i) server_path_prefixes
    then (
      let stop = scan_path_end text i in
      Buffer.add_string buf "[REDACTED_PATH]";
      loop stop)
    else if is_token_boundary text i && (text.[i] = '/' || text.[i] = '.')
    then (
      let stop = scan_path_end text i in
      if has_masc_segment text i stop
      then (
        Buffer.add_string buf "[REDACTED_PATH]";
        loop stop)
      else (
        Buffer.add_char buf text.[i];
        loop (i + 1)))
    else (
      Buffer.add_char buf text.[i];
      loop (i + 1))
  in
  loop 0
;;

let sanitize_person_text text =
  text |> redact_server_paths |> Secret_patterns.redact_text |> one_line
;;

let runtime_provider_label provider =
  match Option.map String.trim provider with
  | Some provider when provider <> "" -> Printf.sprintf "Runtime provider '%s'" provider
  | _ -> "Runtime provider"
;;

(* One sentence, naming the failure once.

   The stacked form read "Runtime provider unavailable: connection closed.
   Check provider health or select another runtime. Detail: End_of_file" --
   the same failure named four times at decreasing abstraction, ending in
   OCaml's vocabulary rather than the operator's. Each layer prepended its own
   framing without reading what the layer below had already said.

   Two kinds let the detail speak instead of a condition phrase: a name
   resolution failure is about one host, and [Unknown] has no label worth the
   name. Writing both would repeat the fact -- "could not be resolved: failed
   to resolve hostname" -- which is the shape being removed. Every other kind
   states the condition and drops the exception, which restates it in OCaml's
   words ([End_of_file] renders exactly the constructor the kind already is)
   and stays in the typed value for logs regardless.

   Guidance stays only where the action is specific and not implied by the
   condition. A refused connection means nothing is listening; exhausted local
   resources mean too many requests at once. "Check provider health" after a
   dropped connection is not an instruction. *)
let provider_network_summary ~provider ~kind ~detail =
  let who = runtime_provider_label provider in
  let detail_speaks fallback =
    match String.trim detail with
    | "" -> who ^ " " ^ fallback
    | detail -> who ^ ": " ^ detail
  in
  match kind with
  | Llm_provider.Http_error.Connection_refused ->
    who ^ " refused the connection; nothing is listening on the runtime endpoint"
  | Llm_provider.Http_error.Dns_failure -> detail_speaks "could not be resolved"
  | Llm_provider.Http_error.Unreachable -> detail_speaks "has no network route from this host"
  | Llm_provider.Http_error.Tls_error -> who ^ " failed the TLS handshake"
  | Llm_provider.Http_error.Timeout -> who ^ " did not respond in time"
  | Llm_provider.Http_error.Local_resource_exhaustion ->
    "Local network resources are exhausted; fewer requests at once are needed"
  | Llm_provider.Http_error.Connection_reset -> who ^ " reset the connection"
  | Llm_provider.Http_error.End_of_file -> who ^ " closed the connection"
  | Llm_provider.Http_error.Unknown -> detail_speaks "could not be reached"
;;

(* A connection that did not open reads like any other network failure, so the
   summary adds what only this cause knows: the request never left. *)
let provider_connect_failed_summary ~provider ~kind ~detail =
  provider_network_summary ~provider ~kind ~detail ^ "; the request was not sent"
;;

(* [sentence], and the provider's own words after it when there are any. *)
let in_its_own_words ~detail sentence =
  match String.trim detail with
  | "" -> sentence
  | detail -> sentence ^ ": " ^ one_line detail
;;

(* The wait is shown when the provider stated one and omitted when it did not;
   it is never worked out from the provider's text. *)
let stated_wait = function
  | Some seconds -> Printf.sprintf " (retry after %.1fs)" seconds
  | None -> ""
;;

(* The raw provider diagnostic ("Context overflow: empty completion
   (stop_reason=model_context_window_exceeded): provider returned an empty
   assistant turn ...") reached dashboard chat verbatim, repeatedly, on
   2026-07-21. State the condition in the user's terms instead. Only the
   typed [Api ContextOverflow] arm exists: the [Provider] path collapses the
   overflow into [InvalidRequest] with a string reason (the classification is
   lost at the module boundary), and matching that string here would be a
   classifier -- the fix for that path is upstream type preservation. *)
let context_overflow_summary ~limit =
  let limit_part =
    match limit with
    | Some tokens -> Printf.sprintf " (model window ~%d tokens)" tokens
    | None -> ""
  in
  "This conversation no longer fits the model's context window"
  ^ limit_part
  ^ ". The message was not processed; a shorter message may fit."
;;

let turn_resource_clause = function
  | Registry_entry_missing -> "this keeper has no live registry entry"
  | Registry_entry_unhealthy -> "this keeper's registry entry is not usable"
;;

let continuation_stage_clause = function
  | Continuation_load -> "Loading this turn's continuation failed"
  | Gate_suspend -> "Suspending this turn for approval failed"
  | Runtime_continuation_defer -> "Saving this turn's runtime continuation failed"
  | Checkpoint_retain -> "Saving this turn's checkpoint failed"
;;

let failure_site_clause = function
  | Stream_dispatch -> "The keeper message dispatch"
  | Stream_streaming_call -> "The streaming turn dispatch"
  | Stream_turn_body -> "The queued turn"
;;

let summary_of_cause = function
  | Core core -> one_line core.Keeper_request_failure_core.message
  | Masc masc_error ->
    (match Keeper_internal_error.summary_of_masc_internal_error masc_error with
     | Some summary -> one_line summary
     (* No summary yet means the chat row's only carrier for the cause is its
        text, so the envelope has to survive: the pane reads it back to draw
        the lifecycle badge until the row carries the value.
        Regenerating it from the value keeps this the same string the carrier
        was built from. *)
     | None ->
       one_line
         (Agent_core.Error.to_string
            (Keeper_internal_error.core_error_of_masc_internal_error masc_error)))
  | Account_refused refusal -> Keeper_account_refusal.to_string refusal
  | Provider_auth_required { provider; detail } ->
    let who = runtime_provider_label provider in
    (match String.trim detail with
     | "" -> who ^ " requires authentication"
     | detail -> who ^ " authentication required: " ^ one_line detail)
  | Provider_key_refused { provider; detail = _ } ->
    Printf.sprintf "Provider '%s' refused the account's API key." provider
  | Provider_quota_exhausted { provider; retry_after; detail } ->
    runtime_provider_label provider ^ " quota is exhausted" ^ stated_wait retry_after
    |> in_its_own_words ~detail
  | Provider_payment_required { provider; retry_after; detail } ->
    runtime_provider_label provider
    ^ " refused the account until it is paid for"
    ^ stated_wait retry_after
    |> in_its_own_words ~detail
  | Provider_rate_limited { provider; retry_after; detail } ->
    runtime_provider_label provider ^ " rate-limited the request" ^ stated_wait retry_after
    |> in_its_own_words ~detail
  | Provider_spawn_refused { provider; detail } ->
    Printf.sprintf "Client '%s' could not start: %s" provider (one_line detail)
  | Provider_timeout { provider; phase; detail } ->
    let phase =
      match Option.map String.trim phase with
      | Some "" | None -> ""
      | Some phase -> " during " ^ phase
    in
    runtime_provider_label provider ^ " timed out" ^ phase |> in_its_own_words ~detail
  | Configuration_refused { field; detail } ->
    Printf.sprintf "Configuration error (%s): %s" (one_line field) (one_line detail)
  | Provider_network { provider; kind; detail } ->
    provider_network_summary ~provider ~kind ~detail
  | Provider_connect_failed { provider; kind; detail } ->
    provider_connect_failed_summary ~provider ~kind ~detail
  | Context_overflow { limit } -> context_overflow_summary ~limit
  | Input_capacity ->
    "The runtime flow reported a typed input-capacity failure. MASC did not \
     select another runtime; the failure is escalated as a deterministic \
     judgment."
  | Operator_cancelled -> "operator interrupted the turn"
  | Server_not_initialized ->
    Masc_domain.masc_error_to_string
      (Masc_domain.System Masc_domain.System_error.NotInitialized)
  | Server_restarted -> "the server restarted before this request finished."
  | Keeper_meta_unresolved { keeper = _; detail } -> one_line detail
  | Keeper_not_registered { keeper } ->
    Printf.sprintf
      "keeper %s is not registered in this server process; retry shortly or start \
       it before sending a message"
      keeper
  | Chat_identity_mismatch ->
    "Keeper chat payload identity does not match its direct message"
  | Turn_resources_unavailable { resource; detail } ->
    Printf.sprintf
      "Keeper turn resources are unavailable: %s (%s)"
      (turn_resource_clause resource)
      (one_line detail)
  | Runtime_selection_failed { detail } -> one_line detail
  | Turn_continuation_unpersisted { stage; detail } ->
    Printf.sprintf "%s: %s" (continuation_stage_clause stage) (one_line detail)
  | User_row_unpersisted { detail } ->
    Printf.sprintf "Storing the message failed: %s" (one_line detail)
  | Gate_session_full { approval_id; runtime_id; session_id; recovery_id; activity } ->
    Printf.sprintf
      "Gate %s cannot continue: the %s session %s is full, so this continuation \
       ended for good (recovery %s).%s The next message starts a new session."
      (one_line approval_id)
      (one_line runtime_id)
      (one_line session_id)
      (one_line recovery_id)
      (match activity with
       | Keeper_internal_error.No_activity_observed -> ""
       | Keeper_internal_error.Activity_observed ->
         " A response or tool effect was observed before the refusal.")
  | No_visible_reply ->
    "Keeper completed without a visible reply; the runtime returned only \
     thinking or internal state."
  | Raised { site; exn } ->
    Printf.sprintf "%s raised an exception: %s" (failure_site_clause site) (one_line exn)
;;

let summary { cause } = sanitize_person_text (summary_of_cause cause)

let failure_kind_of_account_refusal = function
  | Keeper_account_refusal.Key_unusable _ -> Failure_kind.Key_unusable
  | Keeper_account_refusal.Runtime_reassigned -> Failure_kind.Runtime_reassigned
  | Keeper_account_refusal.Authorization_zone_uncertain -> Failure_kind.Server_unavailable
  | Keeper_account_refusal.Account_home_unresolved
  | Keeper_account_refusal.Client_needs_native_tools
  | Keeper_account_refusal.Native_posture_not_permitted
  | Keeper_account_refusal.Account_home_invalid
  | Keeper_account_refusal.Account_home_unusable -> Failure_kind.Configuration_refused
  | Keeper_account_refusal.Unknown_keeper
  | Keeper_account_refusal.Access_not_published
  | Keeper_account_refusal.Operator_turn_refused
  | Keeper_account_refusal.Channel_not_allowed
  | Keeper_account_refusal.Caller_not_authorized
  | Keeper_account_refusal.Pat_expired
  | Keeper_account_refusal.Pat_scope_not_explicit
  | Keeper_account_refusal.Scope_or_grant_refused
  | Keeper_account_refusal.Owner_inactive
  | Keeper_account_refusal.Provider_account_unavailable
  | Keeper_account_refusal.Authorization_not_bootstrapped
  | Keeper_account_refusal.Host_account_refused -> Failure_kind.Turn_refused
;;

let failure_kind_of_cause = function
  | Account_refused refusal -> failure_kind_of_account_refusal refusal
  | Provider_auth_required _ -> Failure_kind.Not_signed_in
  | Provider_key_refused _ -> Failure_kind.Key_refused
  | Provider_rate_limited _ | Provider_quota_exhausted _ | Provider_payment_required _
  | Input_capacity ->
    Failure_kind.No_quota
  | Provider_timeout _ -> Failure_kind.Silent
  | Provider_spawn_refused _ -> Failure_kind.Not_started
  | Provider_connect_failed { kind = Llm_provider.Http_error.Timeout; _ }
  | Provider_network { kind = Llm_provider.Http_error.Timeout; _ } ->
    Failure_kind.Silent
  | Provider_connect_failed
      { kind =
          ( Connection_refused
          | Dns_failure
          | Unreachable
          | Tls_error
          | Local_resource_exhaustion
          | Connection_reset
          | End_of_file
          | Unknown )
      ; _
      } -> Failure_kind.Not_started
  | Provider_network
      { kind =
          ( Connection_refused
          | Dns_failure
          | Unreachable
          | Tls_error
          | Local_resource_exhaustion
          | Connection_reset
          | End_of_file
          | Unknown )
      ; _
      } -> Failure_kind.No_answer
  | Configuration_refused _ -> Failure_kind.Configuration_refused
  | Operator_cancelled -> Failure_kind.Cancelled
  | No_visible_reply -> Failure_kind.No_visible_reply
  | Server_not_initialized
  | Server_restarted
  | Turn_resources_unavailable _
  | Runtime_selection_failed _
  | Turn_continuation_unpersisted _
  | User_row_unpersisted _ -> Failure_kind.Server_unavailable
  | Masc (Keeper_internal_error.Accept_rejected _) -> Failure_kind.No_visible_reply
  | Masc
      ( Keeper_internal_error.Runtime_exhausted _
      | Keeper_internal_error.Resumable_cli_session _
      | Keeper_internal_error.Internal_unhandled_exception _
      | Keeper_internal_error.Internal_bridge_exception _
      | Keeper_internal_error.Internal_contract_rejected _
      | Keeper_internal_error.Incomplete_tool_transcript _
      | Keeper_internal_error.Terminal_effect_failed _
      | Keeper_internal_error.Provider_attempt_effect_fenced _
      | Keeper_internal_error.Tool_correction_lost _
      | Keeper_internal_error.Host_stopped_turn _
      | Keeper_internal_error.Runtime_connection_closed _
      | Keeper_internal_error.Receipt_persistence_failed _
      | Keeper_internal_error.Gate_replay_repair_required _
      | Keeper_internal_error.Provider_paths_waiting _ ) ->
    Failure_kind.No_answer
  | Core { Keeper_request_failure_core.category = Agent_core.Error.Config_category; _ } ->
    Failure_kind.Configuration_refused
  | Core
      { Keeper_request_failure_core.category =
          ( Agent_core.Error.Api_category
          | Agent_core.Error.Provider_category
          | Agent_core.Error.Agent_category
          | Agent_core.Error.Mcp_category
          | Agent_core.Error.Serialization_category
          | Agent_core.Error.Io_category
          | Agent_core.Error.Orchestration_category
          | Agent_core.Error.Media_category
          | Agent_core.Error.Internal_category )
      ; _
      }
  | Context_overflow _
  | Keeper_meta_unresolved _
  | Keeper_not_registered _
  | Chat_identity_mismatch
  | Gate_session_full _
  | Raised _ -> Failure_kind.No_answer
;;

let failure_kind { cause } = failure_kind_of_cause cause

(* ------------------------------------------------------------------ *)
(* Wire                                                                *)
(* ------------------------------------------------------------------ *)

let turn_resource_to_string = function
  | Registry_entry_missing -> "registry_entry_missing"
  | Registry_entry_unhealthy -> "registry_entry_unhealthy"
;;

let turn_resource_of_string = function
  | "registry_entry_missing" -> Some Registry_entry_missing
  | "registry_entry_unhealthy" -> Some Registry_entry_unhealthy
  | _ -> None
;;

let continuation_stage_to_string = function
  | Continuation_load -> "continuation_load"
  | Gate_suspend -> "gate_suspend"
  | Runtime_continuation_defer -> "runtime_continuation_defer"
  | Checkpoint_retain -> "checkpoint_retain"
;;

let continuation_stage_of_string = function
  | "continuation_load" -> Some Continuation_load
  | "gate_suspend" -> Some Gate_suspend
  | "runtime_continuation_defer" -> Some Runtime_continuation_defer
  | "checkpoint_retain" -> Some Checkpoint_retain
  | _ -> None
;;

let failure_site_to_string = function
  | Stream_dispatch -> "stream_dispatch"
  | Stream_streaming_call -> "stream_streaming_call"
  | Stream_turn_body -> "stream_turn_body"
;;

let failure_site_of_string = function
  | "stream_dispatch" -> Some Stream_dispatch
  | "stream_streaming_call" -> Some Stream_streaming_call
  | "stream_turn_body" -> Some Stream_turn_body
  | _ -> None
;;

let network_members ~provider ~kind ~detail =
  [ "provider", Json_encode.string_opt provider
  ; "network_kind", `String (Llm_provider.Http_error.network_error_kind_to_string kind)
  ; "detail", `String detail
  ]
;;

(* A cause's name on the wire, and the members beside it. *)
let kind_and_members : cause -> string * (string * Yojson.Safe.t) list = function
  | Core core -> "core", [ "core", Keeper_request_failure_core.to_yojson core ]
  | Masc error ->
    "masc", [ "error", Keeper_internal_error.masc_internal_error_to_json error ]
  | Account_refused refusal ->
    "account_refused", [ "refusal", `String (Keeper_account_refusal.to_wire refusal) ]
  | Provider_auth_required { provider; detail } ->
    ( "provider_auth_required"
    , [ "provider", Json_encode.string_opt provider; "detail", `String detail ] )
  | Provider_key_refused { provider; detail } ->
    "provider_key_refused", [ "provider", `String provider; "detail", `String detail ]
  | Provider_quota_exhausted { provider; retry_after; detail } ->
    ( "provider_quota_exhausted"
    , [ "provider", Json_encode.string_opt provider
      ; "retry_after", Json_encode.float_opt retry_after
      ; "detail", `String detail
      ] )
  | Provider_payment_required { provider; retry_after; detail } ->
    ( "provider_payment_required"
    , [ "provider", Json_encode.string_opt provider
      ; "retry_after", Json_encode.float_opt retry_after
      ; "detail", `String detail
      ] )
  | Provider_spawn_refused { provider; detail } ->
    "provider_spawn_refused", [ "provider", `String provider; "detail", `String detail ]
  | Provider_timeout { provider; phase; detail } ->
    ( "provider_timeout"
    , [ "provider", Json_encode.string_opt provider
      ; "phase", Json_encode.string_opt phase
      ; "detail", `String detail
      ] )
  | Configuration_refused { field; detail } ->
    "configuration_refused", [ "field", `String field; "detail", `String detail ]
  | Provider_network { provider; kind; detail } ->
    "provider_network", network_members ~provider ~kind ~detail
  | Provider_connect_failed { provider; kind; detail } ->
    "provider_connect_failed", network_members ~provider ~kind ~detail
  | Provider_rate_limited { provider; retry_after; detail } ->
    ( "provider_rate_limited"
    , [ "provider", Json_encode.string_opt provider
      ; "retry_after", Json_encode.float_opt retry_after
      ; "detail", `String detail
      ] )
  | Context_overflow { limit } -> "context_overflow", [ "limit", Json_encode.int_opt limit ]
  | Input_capacity -> "input_capacity", []
  | Operator_cancelled -> "operator_cancelled", []
  | Server_not_initialized -> "server_not_initialized", []
  | Server_restarted -> "server_restarted", []
  | Keeper_meta_unresolved { keeper; detail } ->
    "keeper_meta_unresolved", [ "keeper", `String keeper; "detail", `String detail ]
  | Keeper_not_registered { keeper } -> "keeper_not_registered", [ "keeper", `String keeper ]
  | Chat_identity_mismatch -> "chat_identity_mismatch", []
  | Turn_resources_unavailable { resource; detail } ->
    ( "turn_resources_unavailable"
    , [ "resource", `String (turn_resource_to_string resource); "detail", `String detail ] )
  | Runtime_selection_failed { detail } ->
    "runtime_selection_failed", [ "detail", `String detail ]
  | Turn_continuation_unpersisted { stage; detail } ->
    ( "turn_continuation_unpersisted"
    , [ "stage", `String (continuation_stage_to_string stage); "detail", `String detail ] )
  | User_row_unpersisted { detail } -> "user_row_unpersisted", [ "detail", `String detail ]
  | Gate_session_full { approval_id; runtime_id; session_id; recovery_id; activity } ->
    ( "gate_session_full"
    , [ "approval_id", `String approval_id
      ; "runtime_id", `String runtime_id
      ; "session_id", `String session_id
      ; "recovery_id", `String recovery_id
      ; ( "activity"
        , `String (Keeper_internal_error.vendor_session_activity_to_string activity) )
      ] )
  | No_visible_reply -> "no_visible_reply", []
  | Raised { site; exn } ->
    "raised", [ "site", `String (failure_site_to_string site); "exn", `String exn ]
;;

let cause_to_yojson cause : Yojson.Safe.t =
  let kind, members = kind_and_members cause in
  `Assoc (("kind", `String kind) :: members)
;;

let to_yojson { cause } = `Assoc [ "cause", cause_to_yojson cause ]

(* Reads the members beside [kind]. They have to be exactly the ones
   [kind_and_members] writes for it: [exactly] refuses a missing, an unknown and
   a repeated name, and each reader refuses a value of another shape. *)
let cause_of_members kind members =
  let open Result.Syntax in
  let exactly names =
    Json_decode_fields.object_members ~context:kind ~required:("kind" :: names) members
  in
  let wrong_shape name = Error (Printf.sprintf "%s field %S has the wrong shape" kind name) in
  let string name =
    match List.assoc_opt name members with
    | Some (`String value) -> Ok value
    | Some _ | None -> wrong_shape name
  in
  let nullable_string name =
    match List.assoc_opt name members with
    | Some `Null -> Ok None
    | Some _ | None -> Result.map Option.some (string name)
  in
  let nullable_seconds name =
    match List.assoc_opt name members with
    | Some (`Float value) when Float.is_finite value -> Ok (Some value)
    | Some (`Int value) -> Ok (Some (float_of_int value))
    | Some `Null -> Ok None
    | Some _ | None -> wrong_shape name
  in
  let label of_string name =
    let* raw = string name in
    Option.to_result
      (of_string raw)
      ~none:(Printf.sprintf "%s field %S has unknown value %S" kind name raw)
  in
  let network () =
    let* () = exactly [ "provider"; "network_kind"; "detail" ] in
    let* provider = nullable_string "provider" in
    let* network_kind =
      label Llm_provider.Http_error.network_error_kind_of_string "network_kind"
    in
    let+ detail = string "detail" in
    provider, network_kind, detail
  in
  let refused_for_now () =
    let* () = exactly [ "provider"; "retry_after"; "detail" ] in
    let* provider = nullable_string "provider" in
    let* retry_after = nullable_seconds "retry_after" in
    let+ detail = string "detail" in
    provider, retry_after, detail
  in
  let alone cause =
    let+ () = exactly [] in
    cause
  in
  match kind with
  | "core" ->
    let* () = exactly [ "core" ] in
    let+ core = Keeper_request_failure_core.of_yojson (List.assoc "core" members) in
    Core core
  | "masc" ->
    let* () = exactly [ "error" ] in
    (match
       Keeper_internal_error.parse_masc_internal_error_json (List.assoc "error" members)
     with
     | Some error -> Ok (Masc error)
     | None -> wrong_shape "error")
  | "account_refused" ->
    let* () = exactly [ "refusal" ] in
    let+ refusal =
      label (fun raw -> Result.to_option (Keeper_account_refusal.of_wire raw)) "refusal"
    in
    Account_refused refusal
  | "provider_auth_required" ->
    let* () = exactly [ "provider"; "detail" ] in
    let* provider = nullable_string "provider" in
    let+ detail = string "detail" in
    Provider_auth_required { provider; detail }
  | "provider_key_refused" ->
    let* () = exactly [ "provider"; "detail" ] in
    let* provider = string "provider" in
    let+ detail = string "detail" in
    Provider_key_refused { provider; detail }
  | "provider_quota_exhausted" ->
    let+ provider, retry_after, detail = refused_for_now () in
    Provider_quota_exhausted { provider; retry_after; detail }
  | "provider_payment_required" ->
    let+ provider, retry_after, detail = refused_for_now () in
    Provider_payment_required { provider; retry_after; detail }
  | "provider_rate_limited" ->
    let+ provider, retry_after, detail = refused_for_now () in
    Provider_rate_limited { provider; retry_after; detail }
  | "provider_spawn_refused" ->
    let* () = exactly [ "provider"; "detail" ] in
    let* provider = string "provider" in
    let+ detail = string "detail" in
    Provider_spawn_refused { provider; detail }
  | "provider_timeout" ->
    let* () = exactly [ "provider"; "phase"; "detail" ] in
    let* provider = nullable_string "provider" in
    let* phase = nullable_string "phase" in
    let+ detail = string "detail" in
    Provider_timeout { provider; phase; detail }
  | "configuration_refused" ->
    let* () = exactly [ "field"; "detail" ] in
    let* field = string "field" in
    let+ detail = string "detail" in
    Configuration_refused { field; detail }
  | "provider_network" ->
    let+ provider, kind, detail = network () in
    Provider_network { provider; kind; detail }
  | "provider_connect_failed" ->
    let+ provider, kind, detail = network () in
    Provider_connect_failed { provider; kind; detail }
  | "context_overflow" ->
    let* () = exactly [ "limit" ] in
    (match List.assoc_opt "limit" members with
     | Some (`Int limit) -> Ok (Context_overflow { limit = Some limit })
     | Some `Null -> Ok (Context_overflow { limit = None })
     | Some _ | None -> wrong_shape "limit")
  | "input_capacity" -> alone Input_capacity
  | "operator_cancelled" -> alone Operator_cancelled
  | "server_not_initialized" -> alone Server_not_initialized
  | "server_restarted" -> alone Server_restarted
  | "keeper_meta_unresolved" ->
    let* () = exactly [ "keeper"; "detail" ] in
    let* keeper = string "keeper" in
    let+ detail = string "detail" in
    Keeper_meta_unresolved { keeper; detail }
  | "keeper_not_registered" ->
    let* () = exactly [ "keeper" ] in
    let+ keeper = string "keeper" in
    Keeper_not_registered { keeper }
  | "chat_identity_mismatch" -> alone Chat_identity_mismatch
  | "turn_resources_unavailable" ->
    let* () = exactly [ "resource"; "detail" ] in
    let* resource = label turn_resource_of_string "resource" in
    let+ detail = string "detail" in
    Turn_resources_unavailable { resource; detail }
  | "runtime_selection_failed" ->
    let* () = exactly [ "detail" ] in
    let+ detail = string "detail" in
    Runtime_selection_failed { detail }
  | "turn_continuation_unpersisted" ->
    let* () = exactly [ "stage"; "detail" ] in
    let* stage = label continuation_stage_of_string "stage" in
    let+ detail = string "detail" in
    Turn_continuation_unpersisted { stage; detail }
  | "user_row_unpersisted" ->
    let* () = exactly [ "detail" ] in
    let+ detail = string "detail" in
    User_row_unpersisted { detail }
  | "gate_session_full" ->
    let* () =
      exactly [ "approval_id"; "runtime_id"; "session_id"; "recovery_id"; "activity" ]
    in
    let* approval_id = string "approval_id" in
    let* runtime_id = string "runtime_id" in
    let* session_id = string "session_id" in
    let* recovery_id = string "recovery_id" in
    let+ activity =
      label Keeper_internal_error.vendor_session_activity_of_string "activity"
    in
    Gate_session_full { approval_id; runtime_id; session_id; recovery_id; activity }
  | "no_visible_reply" -> alone No_visible_reply
  | "raised" ->
    let* () = exactly [ "site"; "exn" ] in
    let* site = label failure_site_of_string "site" in
    let+ exn = string "exn" in
    Raised { site; exn }
  | unknown -> Error (Printf.sprintf "request failure has unknown kind %S" unknown)
;;

let cause_of_yojson : Yojson.Safe.t -> (cause, string) result = function
  | `Assoc members ->
    (match List.assoc_opt "kind" members with
     | Some (`String kind) -> cause_of_members kind members
     | Some _ | None -> Error "request failure cause has no string \"kind\"")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "request failure cause is not an object"
;;

let of_yojson (json : Yojson.Safe.t) =
  Result.bind
    (Json_decode_fields.object_fields ~context:"request failure" ~required:[ "cause" ] json)
    (fun fields ->
       Result.map (fun cause -> { cause }) (cause_of_yojson (List.assoc "cause" fields)))
;;
