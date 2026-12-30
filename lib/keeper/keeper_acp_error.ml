module Host = Keeper_official_client_host
module Session_store = Keeper_official_client_session_store

let config_error = Host.config_error
let internal_error = Host.internal_error

(* The wait until the moment a host says a spent quota comes back (Muse Code
   dates it), [None] once that moment has passed. The route keeps a wait to a
   day, so the moment itself goes to the attempt's clock, where the account's
   quota window takes it from, as it does for a Claude Code refusal. *)
let wait_until_reset ?response_clock resets_at =
  let module Clock = Keeper_official_client_attempt.Response_clock in
  let observed_at =
    match Option.bind response_clock Clock.read with
    | Some returned_at -> returned_at
    | None -> Time_compat.now ()
  in
  Option.iter
    (fun clock -> Clock.record ~quota_reset_at:resets_at clock observed_at)
    response_clock;
  if Float.compare resets_at observed_at > 0
  then Some (resets_at -. observed_at)
  else None
;;

(* One table for a provider refusal, whether the host answered the request with
   a JSON-RPC error or recorded the failure in its own session record. *)
let core_error_of_refusal ?response_clock ~detail ~overflow_message ~unclassified = function
  | Some (Llm_provider.Retry.Signal_context_overflow { limit; _ }) ->
    Agent_core.Error.Api
      (Agent_core.Retry.ContextOverflow { message = overflow_message; limit })
  | Some (Llm_provider.Retry.Signal_request_body_too_large _) ->
    Agent_core.Error.Api
      (Agent_core.Retry.InvalidRequest
         { message = detail
         ; reason = Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
         })
  | Some (Llm_provider.Retry.Signal_hard_quota { refusal; retry_after; resets_at; _ }) ->
    let retry_after =
      match Option.bind resets_at (wait_until_reset ?response_clock) with
      | Some _ as wait -> wait
      | None -> retry_after
    in
    Agent_core.Error.Provider
      (Llm_provider.Error.HardQuota { provider = "acp"; refusal; retry_after; detail })
  | Some (Llm_provider.Retry.Signal_rate_limited { retry_after; _ }) ->
    Agent_core.Error.Provider
      (Llm_provider.Error.RateLimit { provider = "acp"; retry_after; detail })
  | Some (Llm_provider.Retry.Signal_auth_error _) ->
    Agent_core.Error.Provider (Llm_provider.Error.AuthError { provider = "acp"; detail })
  | Some (Llm_provider.Retry.Signal_authorization_error _) ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthorizationError { provider = "acp"; detail })
  | Some (Llm_provider.Retry.Signal_provider_unavailable _) ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable { provider = "acp"; detail })
  | None -> unclassified
;;

(* A Keeper row keeps the host's error code and how long its message was, not
   the message: a host relays whatever its upstream answered, an HTML error
   page that names the caller's address included (#57370). [Acp] writes the
   whole message to the server log where the error arrives. *)
let host_message_length message =
  Printf.sprintf "message of %d bytes in the server log" (String.length message)
;;

let acp_error_to_core_error ?response_clock = function
  | Runtime_acp_error.Invalid_config detail -> config_error ~field:"acp" detail
  | Runtime_acp_error.Login_missing as missing ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError
         { provider = "acp"; detail = Runtime_acp_error.error_to_string missing })
  | Runtime_acp_error.Spawn_refused refusal ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "acp"
         ; detail =
             "ACP client spawn refused: " ^ Process_eio.spawn_refusal_to_string refusal
         })
  | Runtime_acp_error.Protocol_error { stage; detail } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ParseError
         { detail = Printf.sprintf "ACP protocol error (%s): %s" stage detail })
  | Runtime_acp_error.Rpc_error { method_name; code; message; refusal; _ } ->
    let detail =
      Printf.sprintf
        "ACP RPC error in %s (code %d): %s"
        method_name
        code
        (host_message_length message)
    in
    core_error_of_refusal
      ?response_clock
      ~detail
      ~overflow_message:
        (Printf.sprintf
           "ACP RPC %s context overflow (%d): %s"
           method_name
           code
           (host_message_length message))
      ~unclassified:
        (Agent_core.Error.Provider
           (Llm_provider.Error.ProviderReportedError
              { provider = "acp"; error_type = Some (Printf.sprintf "rpc_%d" code); detail }))
      refusal
  | Runtime_acp_error.Host_turn_failed { code; message; refusal; _ } ->
    let detail =
      Printf.sprintf
        "ACP host recorded the prompt as failed (%s): %s"
        code
        (host_message_length message)
    in
    core_error_of_refusal
      ?response_clock
      ~detail
      ~overflow_message:detail
      ~unclassified:
        (Agent_core.Error.Provider
           (Llm_provider.Error.ProviderReportedError
              { provider = "acp"; error_type = Some code; detail }))
      refusal
  | Runtime_acp_error.Timeout { seconds; stage = Some stage; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message = Printf.sprintf "ACP timeout in %s after %.1fs" stage seconds
         ; phase = None
         })
  | Runtime_acp_error.Timeout { seconds; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message = Printf.sprintf "ACP timeout after %.1fs" seconds
         ; phase = None
         })
  | Runtime_acp_error.Process_exited _ as exited ->
    (* The rendering carries the agent's last activity, so the blocker summary
       and the turn record say where the agent stopped. *)
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "acp"; detail = Runtime_acp_error.error_to_string exited })
  | Runtime_acp_error.Client_closed ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "acp"; detail = "ACP client closed" })
  (* The host would cut this message (#41906), so the binding refuses the
     turn before sending it.
     [Attempt_rejected] moves the walk to the next candidate and rests no
     account. The prompt writer independently records dispatch. This is not a size
     refusal, so the same candidate gets no shorter retry. *)
  | Runtime_acp_error.Message_over_client_limit _ as over ->
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = Runtime_acp_error.error_to_string over
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
;;

(* Preserve a healthy persistent ACP child across upstream quota / rate-limit
   RPC refusals so quota exhaustion does not trigger infinite CLI respawn
   storms. Transport, timeout, protocol, and non-quota RPC failures still evict
   the entry to keep session state clean. *)
let should_evict_persistent_child_on_error = function
  | Runtime_acp_error.Rpc_error { refusal; _ } | Runtime_acp_error.Host_turn_failed { refusal; _ } ->
    (match refusal with
     | Some (Llm_provider.Retry.Signal_hard_quota _ | Llm_provider.Retry.Signal_rate_limited _) -> false
     | Some (Llm_provider.Retry.Signal_context_overflow _)
     | Some (Llm_provider.Retry.Signal_request_body_too_large _)
     | Some (Llm_provider.Retry.Signal_auth_error _)
     | Some (Llm_provider.Retry.Signal_authorization_error _)
     | Some (Llm_provider.Retry.Signal_provider_unavailable _)
     | None -> true)
  | Runtime_acp_error.Invalid_config _
  | Runtime_acp_error.Login_missing
  | Runtime_acp_error.Spawn_refused _
  | Runtime_acp_error.Protocol_error _
  | Runtime_acp_error.Timeout _
  | Runtime_acp_error.Process_exited _
  | Runtime_acp_error.Client_closed -> true
  (* Refused before sending: the child and its session saw nothing. *)
  | Runtime_acp_error.Message_over_client_limit _ -> false
;;

let session_failure_of_acp_error : _ -> Session_store.failure = function
  | Runtime_acp_error.Invalid_config _ | Runtime_acp_error.Login_missing -> Transient Pre_dispatch_failed
  | Runtime_acp_error.Spawn_refused refusal -> Session_store.failure_of_spawn_refusal refusal
  | Runtime_acp_error.Protocol_error _ -> Recovery Protocol_failed
  | Runtime_acp_error.Rpc_error { refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ }
  | Runtime_acp_error.Host_turn_failed
      { refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ } ->
    Recovery (Input_rejected Bootstrap_floor_exceeded)
  | Runtime_acp_error.Host_turn_failed
      { refusal =
          ( None
          | Some
              ( Llm_provider.Retry.Signal_request_body_too_large _
              | Llm_provider.Retry.Signal_hard_quota _
              | Llm_provider.Retry.Signal_rate_limited _
              | Llm_provider.Retry.Signal_auth_error _
              | Llm_provider.Retry.Signal_authorization_error _
              | Llm_provider.Retry.Signal_provider_unavailable _ ) )
      ; _
      }
  | Runtime_acp_error.Rpc_error
      { refusal =
          ( None
          | Some
              ( Llm_provider.Retry.Signal_request_body_too_large _
              | Llm_provider.Retry.Signal_hard_quota _
              | Llm_provider.Retry.Signal_rate_limited _
              | Llm_provider.Retry.Signal_auth_error _
              | Llm_provider.Retry.Signal_authorization_error _
              | Llm_provider.Retry.Signal_provider_unavailable _ ) )
      ; _
      } -> Recovery Provider_rejected
  | Runtime_acp_error.Timeout _ | Runtime_acp_error.Process_exited _ | Runtime_acp_error.Client_closed -> Recovery Transport_interrupted
  | Runtime_acp_error.Message_over_client_limit _ -> Transient Pre_dispatch_failed
;;

(* A context overflow is judged by when it came: in a Gate continuation the
   vendor session is full; after observed activity the effects are fenced; before
   any activity the bootstrap floor was too high. *)
let classify_context_overflow
      ~is_gate_continuation
      ~activity_observed
      ~error_type
      ~session_full_detail
      ~after_activity_detail
      ~before_activity_error
  : Session_store.failure * Agent_core.Error.t
  =
  let reported detail =
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "acp"; error_type = Some error_type; detail })
  in
  if is_gate_continuation
  then
    ( Recovery
        (Vendor_session_full
           (if activity_observed then Activity_observed else No_activity_observed))
    , reported session_full_detail )
  else if activity_observed
  then Recovery (Input_rejected Effect_fenced), reported after_activity_detail
  else Recovery (Input_rejected Bootstrap_floor_exceeded), before_activity_error
;;

let classify_prompt_error ?response_clock ~is_gate_continuation ~activity_observed
  : _ -> Session_store.failure * Agent_core.Error.t
  = function
  | ( Runtime_acp_error.Rpc_error {refusal=Some (Llm_provider.Retry.Signal_request_body_too_large _); _}
    | Runtime_acp_error.Host_turn_failed {refusal=Some (Llm_provider.Retry.Signal_request_body_too_large _); _}
    ) as err ->
    (match Keeper_fork_laws.body_decision Provider_413 activity_observed with
     | Refused_body -> session_failure_of_acp_error err, acp_error_to_core_error err
     | Fence_response | Fit_locally ->
       Recovery (Input_rejected Effect_fenced),
       Agent_core.Error.Provider
         (Llm_provider.Error.ProviderReportedError
            { provider="acp"; error_type=Some "body_refused_after_activity"
            ; detail="ACP returned a body refusal after observed activity" }))
  | Runtime_acp_error.Rpc_error
      { method_name
      ; code
      ; message
      ; refusal = Some (Llm_provider.Retry.Signal_context_overflow _)
      ; _
      } as rpc_err ->
    classify_context_overflow
      ~is_gate_continuation
      ~activity_observed
      ~error_type:(Printf.sprintf "rpc_%d" code)
      ~session_full_detail:
        (Printf.sprintf
           "ACP Gate continuation session full in %s (%d): %s"
           method_name
           code
           (host_message_length message))
      ~after_activity_detail:
        (Printf.sprintf
           "ACP RPC %s context overflow after observed activity (%d): %s"
           method_name
           code
           (host_message_length message))
      ~before_activity_error:(acp_error_to_core_error rpc_err)
  | Runtime_acp_error.Host_turn_failed
      { code; message; refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ } as
    failed ->
    classify_context_overflow
      ~is_gate_continuation
      ~activity_observed
      ~error_type:code
      ~session_full_detail:
        (Printf.sprintf
           "ACP Gate continuation session full; the host recorded the prompt as failed \
            (%s): %s"
           code
           (host_message_length message))
      ~after_activity_detail:
        (Printf.sprintf
           "ACP host recorded a context overflow after observed activity (%s): %s"
           code
           (host_message_length message))
      ~before_activity_error:(acp_error_to_core_error failed)
  | ( Runtime_acp_error.Invalid_config _
    | Runtime_acp_error.Login_missing
    | Runtime_acp_error.Spawn_refused _
    | Runtime_acp_error.Protocol_error _
    | Runtime_acp_error.Rpc_error
        { refusal =
            ( None
            | Some
                ( Llm_provider.Retry.Signal_hard_quota _
                | Llm_provider.Retry.Signal_rate_limited _
                | Llm_provider.Retry.Signal_auth_error _
                | Llm_provider.Retry.Signal_authorization_error _
                | Llm_provider.Retry.Signal_provider_unavailable _ ) )
        ; _
        }
    | Runtime_acp_error.Host_turn_failed
        { refusal =
            ( None
            | Some
                ( Llm_provider.Retry.Signal_hard_quota _
                | Llm_provider.Retry.Signal_rate_limited _
                | Llm_provider.Retry.Signal_auth_error _
                | Llm_provider.Retry.Signal_authorization_error _
                | Llm_provider.Retry.Signal_provider_unavailable _ ) )
        ; _
        }
    | Runtime_acp_error.Timeout _
    | Runtime_acp_error.Process_exited _
    | Runtime_acp_error.Client_closed
    | Runtime_acp_error.Message_over_client_limit _ ) as err ->
    session_failure_of_acp_error err, acp_error_to_core_error ?response_clock err
;;

let refused_as_too_large_for_context : Runtime_acp_error.error -> bool = function
  | Rpc_error { refusal = Some (Signal_context_overflow _); _ } -> true
  | Rpc_error
      { refusal =
          ( None
          | Some
              ( Signal_request_body_too_large _ | Signal_hard_quota _ | Signal_rate_limited _
              | Signal_auth_error _ | Signal_authorization_error _ | Signal_provider_unavailable _
              ) )
      ; _
      }
  | Invalid_config _ | Login_missing | Spawn_refused _ | Protocol_error _ | Host_turn_failed _
  | Timeout _ | Process_exited _ | Client_closed | Message_over_client_limit _ -> false
;;

let should_evict_on_session_setup_error = function
  | Runtime_acp_error.Timeout _ | Runtime_acp_error.Protocol_error _ | Runtime_acp_error.Process_exited _ | Runtime_acp_error.Client_closed -> true
  | Runtime_acp_error.Invalid_config _
  | Runtime_acp_error.Login_missing
  | Runtime_acp_error.Spawn_refused _
  | Runtime_acp_error.Rpc_error _
  | Runtime_acp_error.Host_turn_failed _
  | Runtime_acp_error.Message_over_client_limit _ -> false
;;
