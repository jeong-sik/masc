(** Unified Keeper projection for persistent ACP v1 official runtimes
    (Antigravity, Kimi Code, Mistral Vibe, Muse Code). *)

open Result.Syntax
module Host = Keeper_official_client_host
module Session_store = Keeper_official_client_session_store
module Acp = Runtime_acp_client
module Session = Keeper_acp_session
module Muse_log = Runtime_muse_session_log

let config_error = Host.config_error
let internal_error = Host.internal_error
let rollover_threshold = 0.80
let unbounded_start_capacity_bytes = max_int
let idle_ttl_s = 1800.0
let rollover_subdir = "acp-rollover"

let valid_rollover_keeper_id keeper_id =
  keeper_id <> ""
  && keeper_id <> "."
  && keeper_id <> ".."
  && not (String.contains keeper_id '/')
  && not (String.contains keeper_id '\\')
;;

(* Both values are counted or declared, never estimated: the window the agent
   reports ([usage_update.size]) and the operator's declared limit. The
   smaller one is where this session ends. *)
let effective_context_limit_tokens ~context_size ~(input_limit : Llm_provider.Input_budget.t) =
  let limit = Llm_provider.Input_budget.to_int input_limit in
  match context_size with
  | Some size when size > 0 -> min size limit
  | Some _ | None -> limit
;;

(* A session that has used [rollover_threshold] of its window by the agent's
   own count ends after this turn, and the next turn opens a fresh one. *)
type rollover =
  { used_tokens : int
  ; limit_tokens : int
  }

let rollover_of_usage ~context_used ~context_size ~input_limit ~threshold =
  let threshold = Option.value threshold ~default:rollover_threshold in
  let limit_tokens = effective_context_limit_tokens ~context_size ~input_limit in
  match context_used with
  | Some used_tokens
    when used_tokens > 0
         && Float.of_int used_tokens /. Float.of_int limit_tokens >= threshold ->
    Some { used_tokens; limit_tokens }
  | Some _ | None -> None
;;

(* Kimi Code answers [session/prompt] before it sends the turn's
   [usage_update], so a turn can settle without a count and arm no rollover.
   Before the next turn resumes that session, its newest count decides what
   the settlement would have. A Gate continuation stays on its settled
   session. *)
let rollover_before_resume ~is_gate_continuation ~threshold ~input_limit latest =
  match latest with
  | Some { Runtime_acp_client.held_tokens; window_tokens } when not is_gate_continuation ->
    rollover_of_usage
      ~threshold
      ~context_used:(Some held_tokens)
      ~context_size:window_tokens
      ~input_limit
  | Some _ | None -> None
;;

let rollover_dir_for_base_path ~base_path =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path)
       Config_dir_resolver.runtime_dirname)
    rollover_subdir
;;

let rollover_marker_path ~base_path ~keeper_id =
  Filename.concat (rollover_dir_for_base_path ~base_path) (keeper_id ^ ".json")
;;

let record_rollover_marker ~base_path ~keeper_id ~runtime_id ~session_id =
  if valid_rollover_keeper_id keeper_id
  then (
    let dir = rollover_dir_for_base_path ~base_path in
    let path = rollover_marker_path ~base_path ~keeper_id in
    let payload =
      `Assoc [ "runtime_id", `String runtime_id; "session_id", `String session_id ]
      |> Yojson.Safe.to_string
    in
    try
      Fs_compat.mkdir_p dir;
      match Fs_compat.save_file_atomic path payload with
      | Ok () -> ()
      | Error msg ->
        Log.Keeper.warn "record_rollover_marker failed keeper=%s path=%s: %s"
          keeper_id path msg
    with
    | Sys_error msg ->
      Log.Keeper.warn "record_rollover_marker failed keeper=%s path=%s: %s"
        keeper_id path msg
    | Unix.Unix_error (err, fn, _) ->
      Log.Keeper.warn "record_rollover_marker failed keeper=%s path=%s (%s): %s"
        keeper_id path fn (Unix.error_message err))
;;

let rollover_marker_matches ~base_path ~keeper_id ~runtime_id ~session_id =
  if not (valid_rollover_keeper_id keeper_id)
  then false
  else (
    let path = rollover_marker_path ~base_path ~keeper_id in
    if not (Sys.file_exists path)
    then false
    else (
      match Fs_compat.load_file path with
      | raw ->
        (match Yojson.Safe.from_string raw with
         | `Assoc fields ->
           (match List.assoc_opt "runtime_id" fields, List.assoc_opt "session_id" fields with
            | Some (`String rt), Some (`String sid) ->
              String.equal rt runtime_id && String.equal sid session_id
            | _ -> false)
         | _ -> false
         | exception (Yojson.Json_error _ | Failure _) -> false)
      | exception (Sys_error _ | Unix.Unix_error _) -> false))
;;

let clear_rollover_marker ~base_path ~keeper_id =
  if valid_rollover_keeper_id keeper_id
  then (
    let path = rollover_marker_path ~base_path ~keeper_id in
    try if Sys.file_exists path then Unix.unlink path with
    | Sys_error _ | Unix.Unix_error _ -> ())
;;

let prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry =
  planned_fresh_rollover || force_fresh_retry
;;

let is_non_carried_message (m : Agent_core.Types.message) =
  m.role <> Agent_core.Types.System && not (Host.is_carried_on_resume m)
;;

(* The list a Start composes from. The turn's own list, with any canonical
   turns it lacks appended, keeps the turn's message numbers, so it starts at
   the turn's first message. A handoff list comes from the canonical turn
   store, not the checkpoint, and is numbered from 0. *)
type start_list =
  | Start_from_handoff of Agent_core.Types.message list
  | Start_from_turn of Agent_core.Types.message list

let start_list_messages = function
  | Start_from_handoff messages | Start_from_turn messages -> messages
;;

let hydrate_start_list ?(appended_nudges = []) ~keepers_dir ~keeper_id ~prefer_handoff messages =
  if prefer_handoff
  then (
    match
      Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id
      |> Result.map (fun handoff ->
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_canonical_turn_store.handoff_messages handoff))
    with
    | Ok (_ :: _ as handoff_messages) ->
      let carried_system =
        List.filter
          (fun (m : Agent_core.Types.message) ->
             m.role = Agent_core.Types.System || Host.is_carried_on_resume m)
          messages
      in
      let safe_nudges = List.filter is_non_carried_message appended_nudges in
      Start_from_handoff (carried_system @ handoff_messages @ safe_nudges)
    | Ok [] | Error _ ->
      (match
         Keeper_canonical_hydrate.missing_turns
           ~keepers_dir
           ~keeper_id
           ~existing_messages:messages
       with
       | Ok [] -> Start_from_turn messages
       | Ok extra_msgs -> Start_from_turn (messages @ extra_msgs)
       | Error _ -> Start_from_turn messages))
  else (
    match
      Keeper_canonical_hydrate.missing_turns
        ~keepers_dir
        ~keeper_id
        ~existing_messages:messages
    with
    | Ok [] -> Start_from_turn messages
    | Ok extra_msgs -> Start_from_turn (messages @ extra_msgs)
    | Error err ->
      Log.Keeper.warn
        ~keeper_name:keeper_id
        "canonical handoff context load skipped for ACP start: %s"
        (Keeper_canonical_turn_store.store_error_to_string err);
      Start_from_turn messages)
;;

(* One table for a provider refusal, whether the host answered the request with
   a JSON-RPC error or recorded the failure in its own session record. *)
let core_error_of_refusal ~detail ~overflow_message ~unclassified = function
  | Some (Llm_provider.Retry.Signal_context_overflow { limit; _ }) ->
    Agent_core.Error.Api
      (Agent_core.Retry.ContextOverflow { message = overflow_message; limit })
  | Some (Llm_provider.Retry.Signal_request_body_too_large _) ->
    Agent_core.Error.Api
      (Agent_core.Retry.InvalidRequest
         { message = detail
         ; reason = Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
         })
  | Some (Llm_provider.Retry.Signal_hard_quota { retry_after; _ }) ->
    Agent_core.Error.Provider
      (Llm_provider.Error.HardQuota { provider = "acp"; retry_after; detail })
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

let acp_error_to_core_error = function
  | Acp.Invalid_config detail -> config_error ~field:"acp" detail
  | Acp.Login_missing as missing ->
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError
         { provider = "acp"; detail = Acp.error_to_string missing })
  | Acp.Spawn_refused refusal ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "acp"
         ; detail =
             "ACP client spawn refused: " ^ Process_eio.spawn_refusal_to_string refusal
         })
  | Acp.Protocol_error { stage; detail } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ParseError
         { detail = Printf.sprintf "ACP protocol error (%s): %s" stage detail })
  | Acp.Rpc_error { method_name; code; message; refusal; _ } ->
    let detail =
      Printf.sprintf
        "ACP RPC error in %s (code %d): %s"
        method_name
        code
        (host_message_length message)
    in
    core_error_of_refusal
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
  | Acp.Host_turn_failed { code; message; refusal } ->
    let detail =
      Printf.sprintf
        "ACP host recorded the prompt as failed (%s): %s"
        code
        (host_message_length message)
    in
    core_error_of_refusal
      ~detail
      ~overflow_message:detail
      ~unclassified:
        (Agent_core.Error.Provider
           (Llm_provider.Error.ProviderReportedError
              { provider = "acp"; error_type = Some code; detail }))
      refusal
  | Acp.Timeout { seconds; stage = Some stage; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message = Printf.sprintf "ACP timeout in %s after %.1fs" stage seconds
         ; phase = None
         })
  | Acp.Timeout { seconds; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message = Printf.sprintf "ACP timeout after %.1fs" seconds
         ; phase = None
         })
  | Acp.Process_exited _ as exited ->
    (* The rendering carries the agent's last activity, so the blocker summary
       and the turn record say where the agent stopped. *)
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "acp"; detail = Acp.error_to_string exited })
  | Acp.Client_closed ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "acp"; detail = "ACP client closed" })
  (* The host would cut this message (#41906), so the binding refuses the
     turn before sending it.
     [Attempt_rejected] moves the walk to the next candidate, records
     [Rejected_before_dispatch], and rests no account; it is not a size
     refusal, so the same candidate gets no shorter retry. *)
  | Acp.Message_over_client_limit _ as over ->
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = Acp.error_to_string over
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
;;

(* Preserve a healthy persistent ACP child across upstream quota / rate-limit
   RPC refusals so quota exhaustion does not trigger infinite CLI respawn
   storms. Transport, timeout, protocol, and non-quota RPC failures still evict
   the entry to keep session state clean. *)
let should_evict_persistent_child_on_error = function
  | Acp.Rpc_error { refusal; _ } | Acp.Host_turn_failed { refusal; _ } ->
    (match refusal with
     | Some (Llm_provider.Retry.Signal_hard_quota _ | Llm_provider.Retry.Signal_rate_limited _) -> false
     | Some (Llm_provider.Retry.Signal_context_overflow _)
     | Some (Llm_provider.Retry.Signal_request_body_too_large _)
     | Some (Llm_provider.Retry.Signal_auth_error _)
     | Some (Llm_provider.Retry.Signal_authorization_error _)
     | Some (Llm_provider.Retry.Signal_provider_unavailable _)
     | None -> true)
  | Acp.Invalid_config _
  | Acp.Login_missing
  | Acp.Spawn_refused _
  | Acp.Protocol_error _
  | Acp.Timeout _
  | Acp.Process_exited _
  | Acp.Client_closed -> true
  (* Refused before sending: the child and its session saw nothing. *)
  | Acp.Message_over_client_limit _ -> false
;;

let recovery_failure_of_acp_error = function
  | Acp.Invalid_config _ | Acp.Login_missing -> Session_store.Pre_dispatch_failed
  | Acp.Spawn_refused refusal -> Session_store.recovery_failure_of_spawn_refusal refusal
  | Acp.Protocol_error _ -> Session_store.Protocol_failed
  | Acp.Rpc_error { refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ }
  | Acp.Host_turn_failed
      { refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ } ->
    Session_store.Input_rejected Session_store.Bootstrap_floor_exceeded
  | Acp.Host_turn_failed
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
  | Acp.Rpc_error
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
      } -> Session_store.Provider_rejected
  | Acp.Timeout _ -> Session_store.Transport_interrupted
  | Acp.Process_exited _ -> Session_store.Transport_interrupted
  | Acp.Client_closed -> Session_store.Transport_interrupted
  | Acp.Message_over_client_limit _ -> Session_store.Pre_dispatch_failed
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
  =
  let reported detail =
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "acp"; error_type = Some error_type; detail })
  in
  if is_gate_continuation
  then
    ( Session_store.Vendor_session_full
        (if activity_observed
         then Session_store.Activity_observed
         else Session_store.No_activity_observed)
    , reported session_full_detail )
  else if activity_observed
  then Session_store.Input_rejected Session_store.Effect_fenced, reported after_activity_detail
  else Session_store.Input_rejected Session_store.Bootstrap_floor_exceeded, before_activity_error
;;

let classify_prompt_error ~is_gate_continuation ~activity_observed = function
  | ( Acp.Rpc_error {refusal=Some (Llm_provider.Retry.Signal_request_body_too_large _); _}
    | Acp.Host_turn_failed {refusal=Some (Llm_provider.Retry.Signal_request_body_too_large _); _}
    ) as err ->
    (match Keeper_fork_laws.body_decision Provider_413 activity_observed with
     | Refused_body -> recovery_failure_of_acp_error err, acp_error_to_core_error err
     | Fence_response | Fit_locally ->
       Session_store.Input_rejected Session_store.Effect_fenced,
       Agent_core.Error.Provider
         (Llm_provider.Error.ProviderReportedError
            { provider="acp"; error_type=Some "body_refused_after_activity"
            ; detail="ACP returned a body refusal after observed activity" }))
  | Acp.Rpc_error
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
  | Acp.Host_turn_failed
      { code; message; refusal = Some (Llm_provider.Retry.Signal_context_overflow _) } as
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
  | ( Acp.Invalid_config _
    | Acp.Login_missing
    | Acp.Spawn_refused _
    | Acp.Protocol_error _
    | Acp.Rpc_error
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
    | Acp.Host_turn_failed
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
    | Acp.Timeout _
    | Acp.Process_exited _
    | Acp.Client_closed
    | Acp.Message_over_client_limit _ ) as err ->
    recovery_failure_of_acp_error err, acp_error_to_core_error err
;;

let should_evict_on_session_setup_error = function
  | Acp.Timeout _ | Acp.Protocol_error _ | Acp.Process_exited _ | Acp.Client_closed -> true
  | Acp.Invalid_config _
  | Acp.Login_missing
  | Acp.Spawn_refused _
  | Acp.Rpc_error _
  | Acp.Host_turn_failed _
  | Acp.Message_over_client_limit _ -> false
;;

let api_usage_of_acp_usage ~driver (u : Acp.usage) : Agent_core.Types.api_usage =
  let normalized = Acp.normalize_usage driver u in
  { Agent_core.Types.input_tokens = normalized.input_tokens
  ; output_tokens = normalized.output_tokens
  ; cache_creation_input_tokens = normalized.cache_creation_input_tokens
  ; cache_read_input_tokens = normalized.cache_read_input_tokens
  ; cost_usd = None
  }
;;

(* The cache counts as the client reported them, read as
   [api_usage_of_acp_usage] reads them for spend: a count the client left
   out stays unreported. *)
let reported_cache_usage_of_acp_usage (u : Acp.usage) : Agent_core.Types.reported_cache_usage =
  { Agent_core.Types.cache_creation_input_tokens = Option.map (Int.max 0) u.cached_write_tokens
  ; cache_read_input_tokens = Option.map (Int.max 0) u.cached_read_tokens
  }
;;

let usage_is_nonzero (u : Agent_core.Types.api_usage) =
  u.input_tokens > 0
  || u.output_tokens > 0
  || u.cache_creation_input_tokens > 0
  || u.cache_read_input_tokens > 0
;;

(* What the host's counts cover, as the spend ledger reads them. A session's
   running total is a conversation counter: the turn spent its difference from
   the count the turn before it left, not the whole total again. *)
let usage_scope_of_driver driver =
  match (Acp.profile_of_driver driver).usage_count_span with
  | Acp.Counts_per_prompt -> Runtime_usage_scope.Turn_total
  | Acp.Counts_per_session -> Runtime_usage_scope.Conversation_cumulative
;;

(* A host count as the spend ledger's report, or [None] when it carries no
   tokens. The stream's [usage_update] frames and the prompt result both
   report through here. The ledger keys a session's running total by its
   conversation and a prompt's total by its response, so if the two read one
   count under different spans the turn would be settled twice. *)
let client_usage_report
      ~driver
      ~official_turn
      ~response_id
      ~model
      ~conversation_id
      ~position
      ~vendor_total_tokens
      (raw : Acp.usage)
  =
  let usage = api_usage_of_acp_usage ~driver raw in
  if usage_is_nonzero usage
  then
    Some
      { Keeper_client_usage_report.official_turn
      ; response_id
      ; model
      ; conversation_id
      ; position
      ; usage_scope = usage_scope_of_driver driver
      ; count =
          Keeper_client_usage_report.Running_count
            (Keeper_client_usage_report.counts_of_usage
               usage
               ~reported:(reported_cache_usage_of_acp_usage raw))
      ; vendor_total_tokens
      }
  else None
;;

(* A Muse turn's token counts come from the host's session journal. The ledger
   and the response hold the sum of the model requests, the approval reviews
   and the observers' requests; this line is where the three can be told
   apart. An observer still running or linked without a journal adds nothing,
   and the line counts them. A journal that could not be read leaves the turn
   without counts, and the line says why. *)
let log_usage_source ~keeper_name ~turn_id (source : Acp.usage_source) =
  match source with
  | Acp.Usage_from_acp -> ()
  | Acp.Usage_from_muse_journal turn ->
    let main = turn.Muse_log.main
    and review = turn.Muse_log.review
    and observers = turn.Muse_log.observers in
    let observer_counts = observers.Muse_log.counts in
    Log.Keeper.info
      ~keeper_name
      "Muse turn usage turn_id=%s requests=%d input=%d cache_read=%d output=%d reasoning=%d \
       reviews=%d review_input=%d review_cache_read=%d review_output=%d review_reasoning=%d \
       observers=%d observers_running=%d observers_without_journal=%d observer_input=%d \
       observer_cache_read=%d observer_output=%d observer_reasoning=%d"
      turn_id
      turn.Muse_log.main_requests
      main.Muse_log.input_tokens
      main.Muse_log.cache_read_tokens
      main.Muse_log.output_tokens
      main.Muse_log.reasoning_tokens
      turn.Muse_log.reviews
      review.Muse_log.input_tokens
      review.Muse_log.cache_read_tokens
      review.Muse_log.output_tokens
      review.Muse_log.reasoning_tokens
      observers.Muse_log.finished
      observers.Muse_log.running
      observers.Muse_log.without_journal
      observer_counts.Muse_log.input_tokens
      observer_counts.Muse_log.cache_read_tokens
      observer_counts.Muse_log.output_tokens
      observer_counts.Muse_log.reasoning_tokens
  | Acp.Usage_unreadable err ->
    Log.Keeper.warn
      ~keeper_name
      "Muse turn usage unreadable turn_id=%s: %s"
      turn_id
      (Muse_log.error_to_string err)
;;

(* What the session holds after the turn, as the host counted it: ACP's
   [usage_update.used] ("tokens currently in context"), or for Muse the newest
   request's counted input plus output from its journal
   ({!Runtime_acp_client.usage_channel}). The rollover rule, the ledger and the
   gauge all read this count. The turn's [inputTokens] is no size: it sums
   every model request of the turn (and, on Muse, reviews and observers), and
   ACP keeps per-turn token accounting an open question apart from the
   session's context (End-Turn Token Usage RFD, Draft). No count, no rollover. *)
let effective_context_used (u : Acp.usage) =
  match u.context_used with
  | Some used when used > 0 -> Some used
  | Some _ | None -> None
;;

(* The gauge's reading of that count. The window stays the configured one:
   [usage_update.size] is the agent's model window, which can be larger than
   the limit the operator declared for this lane. *)
let held_context_of_usage (u : Acp.usage) : Runtime_observation.request_context option =
  Option.map
    (fun used ->
       { Runtime_observation.input_tokens = used
       ; cache = None
       ; output_tokens = None
       ; provenance = Turn_input_provenance.Agent_held_context
       })
    (effective_context_used u)
;;

let process_config_sha256
      ~(native_posture : Runtime_native_tools.posture)
      ~(skills_dirs : string list)
      ~(agent_compaction : Acp.agent_compaction option)
      (config : Runtime_execution.acp_client)
  =
  let strings xs = `List (List.map (fun s -> `String s) xs) in
  (* A host started with a compaction point is another process. One started
     without keeps the hash it had before the point could be declared. *)
  let compaction =
    match agent_compaction with
    | None -> []
    | Some { Acp.limit_tokens; threshold } ->
      [ ( "agent_compaction"
        , `Assoc [ "limit_tokens", `Int limit_tokens; "threshold", `Float threshold ] )
      ]
  in
  (* The same goes for a host that starts at an effort. One that takes effort
     per session serves them all. *)
  let effort =
    match (Acp.profile_of_driver config.driver).effort_channel, config.effort with
    | Acp.Effort_at_start, Some effort ->
      [ "reasoning_effort", `String (Llm_provider.Reasoning_effort.to_string effort) ]
    | Acp.Effort_at_start, None | Acp.Effort_in_session _, (Some _ | None) -> []
  in
  let payload =
    `Assoc
      ([ "driver", `String (Acp.driver_to_string config.driver)
      ; "cli_path", `String config.cli_path
      ; "args", strings config.args
      ; "strip_env", strings config.strip_env
      ; "skills_dirs", strings skills_dirs
      ; "contributor_mode", `String (Acp.contributor_mode_to_string config.contributor_mode)
      ; "oauth_source_present", `Bool (Option.is_some config.oauth_source)
      ; "oauth_source", `String (Option.value config.oauth_source ~default:"")
      ; "native_posture", `String (Runtime_native_tools.to_string native_posture)
      ]
      @ compaction
      @ effort)
    |> Yojson.Safe.to_string
  in
  Agent_core_sha256.(digest_string payload |> to_hex)
;;

let stop_reason_of_acp_stop_reason : Acp.stop_reason -> Agent_core.Types.stop_reason = function
  | Acp.End_turn -> Agent_core.Types.EndTurn
  | Acp.Max_tokens -> Agent_core.Types.MaxTokens
  | Acp.Refusal -> Agent_core.Types.Refusal
  | Acp.Max_turn_requests -> Agent_core.Types.PauseTurn
  | Acp.Cancelled -> Agent_core.Types.PauseTurn
  | Acp.Other_stop_reason _ -> Agent_core.Types.PauseTurn
;;

let provider_turn_identity ~session_id ~turn_count =
  Printf.sprintf "acp:%s:%d" session_id turn_count
;;

let tool_spec (tool : Host.dynamic_tool) : Yojson.Safe.t =
  `Assoc
    [ "name", `String tool.name
    ; "description", `String tool.description
    ; "inputSchema", tool.input_schema
    ]
;;

let find_tool (tools : Host.dynamic_tool list) name =
  List.find_opt (fun (tool : Host.dynamic_tool) -> String.equal tool.name name) tools
;;

let tool_result (result : Host.dynamic_tool_result) : Runtime_official_client_mcp.tool_result =
  { Runtime_official_client_mcp.success = result.success
  ; content = result.content
  ; content_blocks = result.content_blocks
  }
;;

(* ── Per-Keeper persistent ACP process & MCP bridge pool ──────────────────── *)

type active_turn_binding =
  { client : Acp.t
  ; tools : Host.dynamic_tool list
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  }

(* The owner's switch keeps the ACP child and its MCP bridge alive between turns. *)
type pool_entry =
  { client : Acp.t
  ; bridge : Runtime_official_client_mcp_http.t
  ; mcp_server : Acp.mcp_http_server
  ; acp_cwd : string
  ; turn_slot : active_turn_binding option ref
  ; turn_slot_mutex : Stdlib.Mutex.t
  ; turn_mutex : Eio.Mutex.t
  ; in_flight : bool Atomic.t
  ; mutable last_used_at : float
  ; session : Session.slot
  ; stop_owner : unit -> unit
  }

let pool : pool_entry Keeper_acp_pool.t = Keeper_acp_pool.create ()
let root_switch_mu = Stdlib.Mutex.create ()
let registered_root_switch : Eio.Switch.t option ref = ref None

let close_pool_entry (entry : pool_entry) =
  Eio.Cancel.protect (fun () ->
    Keeper_acp_pool.close_owned_client
      ~close_client:(fun () -> Acp.close_awaiting_reap entry.client)
      ~stop_owner:entry.stop_owner)
;;

(* For a pool path that only frees the slot. The host's own end reaches
   {!observe_host} whoever closed it, and a folder left is logged where its
   removal failed, so only a child that outlived the reap wait is logged
   here. *)
let release_pool_entry (entry : pool_entry) =
  match close_pool_entry entry with
  | Acp.Closed | Acp.Host_folders_left _ -> ()
  | Acp.Child_not_reaped ->
    Log.Keeper.warn
      "persistent ACP host in %s closed; its child was not reaped in time"
      entry.acp_cwd
;;

(* The ACP hosts started under each Keeper name since {!evict_keeper} last
   took them: how many have not ended, and the first folder removal that
   left something among those that ended. A name whose hosts all ended with
   their folders removed has no entry, so the table holds at most one entry
   per name that has a host running or a removal to report. *)
type hosts_of_name =
  { running : int
  ; folders : Acp.host_folders
  }

let hosts_by_name : (string, hosts_of_name) Hashtbl.t = Hashtbl.create 16
let hosts_by_name_mutex = Stdlib.Mutex.create ()

(* Every host a Keeper lane starts reports here, whoever closes it later: a
   turn error, a rollover, a pool slot taken over, a turn switch that ends. *)
let observe_host ~keeper_name (event : Acp.host_event) =
  Stdlib.Mutex.protect hosts_by_name_mutex (fun () ->
    let held =
      match Hashtbl.find_opt hosts_by_name keeper_name with
      | Some held -> held
      | None -> { running = 0; folders = Ok () }
    in
    let next =
      match event, held.folders with
      | Acp.Host_began, (Ok () | Error _) -> { held with running = held.running + 1 }
      | Acp.Host_ended folders, Ok () -> { running = held.running - 1; folders }
      | Acp.Host_ended (Ok () | Error _), Error _ -> { held with running = held.running - 1 }
    in
    match next with
    | { running = 0; folders = Ok () } -> Hashtbl.remove hosts_by_name keeper_name
    | { running = _; folders = Ok () | Error _ } -> Hashtbl.replace hosts_by_name keeper_name next)
;;

(* A host still running may write in its folders, which outweighs a folder
   another host left. That folder stays recorded until a take reports it. *)
let take_hosts ~keeper_name =
  Stdlib.Mutex.protect hosts_by_name_mutex (fun () ->
    match Hashtbl.find_opt hosts_by_name keeper_name with
    | None -> Acp.Closed
    | Some { running = 0; folders } ->
      Hashtbl.remove hosts_by_name keeper_name;
      (match folders with
       | Ok () -> Acp.Closed
       | Error (first, rest) -> Acp.Host_folders_left (first, rest))
    | Some { running = _; folders = Ok () | Error _ } -> Acp.Child_not_reaped)
;;

let with_slot_lock mutex f =
  Stdlib.Mutex.lock mutex;
  match f () with
  | v ->
    Stdlib.Mutex.unlock mutex;
    v
  | exception exn ->
    Stdlib.Mutex.unlock mutex;
    raise exn
;;

let evict_entry_if_same key (target : pool_entry) =
  Keeper_acp_pool.evict_if_same pool ~key ~target ~close:release_pool_entry
;;

(* The host record answers for every host of the name, the evicted one
   included, so this close logs nothing and the caller says what is left. *)
let close_for_eviction (entry : pool_entry) =
  match close_pool_entry entry with
  | Acp.Closed | Acp.Child_not_reaped | Acp.Host_folders_left _ -> ()
;;

let evict_keeper ~keeper_name =
  Keeper_acp_pool.evict_keeper pool ~keeper_name ~close:close_for_eviction;
  take_hosts ~keeper_name
;;

let evict_keeper_for_workspace ~base_path ~keeper_name =
  (match evict_keeper ~keeper_name with
   | Acp.Closed | Acp.Host_folders_left _ -> ()
   | Acp.Child_not_reaped ->
     Log.Keeper.warn ~keeper_name "an ACP host of this Keeper has not ended yet");
  clear_rollover_marker ~base_path ~keeper_id:keeper_name
;;

let evict_all () =
  Keeper_acp_pool.evict_all pool ~close:release_pool_entry
;;

let ensure_root_switch_cleanup root_sw =
  let needs_register =
    Stdlib.Mutex.protect root_switch_mu (fun () ->
      match !registered_root_switch with
      | Some existing when existing == root_sw -> false
      | Some _ | None ->
        registered_root_switch := Some root_sw;
        true)
  in
  if needs_register
  then
    Eio.Switch.on_release root_sw (fun () ->
      Stdlib.Mutex.protect root_switch_mu (fun () ->
        match !registered_root_switch with
        | Some existing when existing == root_sw -> registered_root_switch := None
        | Some _ | None -> ());
      evict_all ())
;;

(* Serialize turns on a pooled entry's [Eio.Mutex.t].
   Because [Eio.Mutex.use_rw] permanently poisons the mutex whenever its body
   raises (including [Eio.Cancel.Cancelled]), the holder MUST evict the pooled
   entry BEFORE unwinding out of [use_rw] so no subsequent turn can inherit a
   poisoned mutex or a half-cancelled vendor session. A waiter cancelled before
   acquiring the mutex unwinds without entering the body and leaves the active
   holder untouched; a waiter observing [Eio.Mutex.Poisoned] from a failing
   holder receives a typed [Client_closed] error rather than an uncaught
   exception. *)
let run_serialized_turn
      ~(mutex : Eio.Mutex.t)
      ~(on_holder_exception : unit -> unit)
      (f : unit -> ('a, Agent_core.Error.t) result)
  : ('a, Agent_core.Error.t) result
  =
  try
    Eio.Mutex.use_rw ~protect:false mutex (fun () ->
      try f ()
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        on_holder_exception ();
        Printexc.raise_with_backtrace exn bt)
  with
  | Eio.Mutex.Poisoned _ -> Error (acp_error_to_core_error Acp.Client_closed)
;;

let inactive_turn_closed_response () : Runtime_official_client_mcp_http.tool_response =
  { Runtime_official_client_mcp_http.outcome =
      { Runtime_official_client_mcp.success = false
      ; content =
          Yojson.Safe.to_string
            (`Assoc
                [ "execution", `String "not_started"
                ; "reason", `String "turn_closed"
                ])
      ; content_blocks = None
      }
  ; stop = None
  ; after_response_sent = ignore
  }
;;

let start_mcp_bridge ~driver ~keeper_name ~sw ~env ~pinned_tool_specs ~turn_slot ~turn_slot_mutex =
  let pinned_tool_names = Hashtbl.create (List.length pinned_tool_specs) in
  List.iter
    (function
      | `Assoc fields ->
        (match List.assoc_opt "name" fields with
         | Some (`String name) -> Hashtbl.replace pinned_tool_names name ()
         | Some
             ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
             | `Assoc _ | `List _ )
         | None -> ())
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ())
    pinned_tool_specs;
  Runtime_official_client_mcp_http.start
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~secure_random:(Eio.Stdenv.secure_random env)
    (* The bridge is named for its Keeper here, once. The policy and the
       stream projection read the name back from the started bridge, never
       from the driver. *)
    ~server_name:(Acp.bridge_server_name driver ~owner:keeper_name)
    (* The pool key pins tool_surface_sha256, so returning the pinned tool schemas
       unconditionally ensures tools/list serves the full MASC tool catalog
       during Acp.start and session/new before any turn_slot is bound. *)
    ~tool_specs:(fun () -> pinned_tool_specs)
    ~tool_execution_mode:(fun ~name ~arguments ->
      let binding = with_slot_lock turn_slot_mutex (fun () -> !turn_slot) in
      match binding with
      | None ->
        if Hashtbl.mem pinned_tool_names name
        then Some Agent_core.Tool_contract.Serial
        else None
      | Some b ->
        find_tool b.tools name
        |> Option.map (fun (tool : Host.dynamic_tool) -> tool.execution_mode arguments))
    ~call_tool:(fun ~name ~call_id ~arguments ->
      let binding = with_slot_lock turn_slot_mutex (fun () -> !turn_slot) in
      match binding with
      | None ->
        if Hashtbl.mem pinned_tool_names name
        then Some (inactive_turn_closed_response ())
        else None
      | Some b ->
        find_tool b.tools name
        |> Option.map (fun (tool : Host.dynamic_tool) ->
          if not (b.on_tool_started ~call_id ~tool_name:name ~arguments)
          then
            { Runtime_official_client_mcp_http.outcome =
                { Runtime_official_client_mcp.success = false
                ; content =
                    "ACP turn has already closed or call_id is already active; tool call was not dispatched"
                ; content_blocks = None
                }
            ; stop = None
            ; after_response_sent = ignore
            }
          else
            Fun.protect
              ~finally:(fun () ->
                Eio.Cancel.protect (fun () -> b.on_tool_finished ~call_id))
              (fun () ->
                Acp.with_external_activity b.client (fun () ->
                  let result = tool.call ~call_id arguments in
                  let on_response_sent =
                    Runtime_official_client_tool.response_observer Mcp result
                  in
                  { Runtime_official_client_mcp_http.outcome = tool_result result
                  ; stop = result.abort_turn
                  ; after_response_sent =
                      (fun () ->
                        Runtime_official_client_tool.notify_response_sent on_response_sent)
                  }))))
    ()
;;

(* The folders a [Native_read] or [Native_full] host gets beside its cwd: the
   ones the operator declared in [skills-dirs]. Vibe takes them as workspace
   roots, so it reads them and, at [Native_full], writes in them without
   asking (RFC-vibe-holds-the-native-posture-with-its-own-tool-allowlist);
   Kimi takes them as [--skills-dir]. base_path holds the operator's own
   skills, so it adds no folder here, as on the Codex path (#39444). Keepers
   get MASC's skill catalog through [keeper_skill] at every posture.
   A declared folder that sits inside [<base-path>/.masc] or the MASC user
   folder, or holds one of them, is refused: the host would read MASC's
   records through it. *)
let declared_skills_dirs ~config_dir ~base_path (config : Runtime_execution.acp_client) =
  let dirs =
    List.filter (fun dir -> String.trim dir <> "" && Sys.file_exists dir) config.skills_dirs
    |> List.sort_uniq String.compare
  in
  let private_folders =
    List.map Fs_compat.realpath_lenient
      (Common.masc_dir_from_base_path ~base_path :: Option.to_list config_dir)
  in
  let overlaps dir =
    let dir = Fs_compat.realpath_lenient dir in
    List.exists
      (fun folder ->
         Runtime_antigravity_policy.path_is_within ~root:folder dir
         || Runtime_antigravity_policy.path_is_within ~root:dir folder)
      private_folders
  in
  match List.filter overlaps dirs with
  | [] -> Ok dirs
  | refused ->
    Error
      (config_error ~field:"acp.skills-dirs"
         (Printf.sprintf
            "a declared skills folder must not hold or sit inside a MASC private folder: %s"
            (String.concat ", " refused)))
;;

(* [Acp.start] waits for the agent's [initialize] answer with no deadline, so
   a stop request must be able to end that wait. Racing the start against
   [stop] cancels it when the stop comes first, and [Acp.start] closes the
   half-started client and reaps its process when it is cancelled. When both
   finish together the started client wins; the caller sees the stop through
   its own flag and closes that client. *)
let start_unless_stopped ~(stop : unit Eio.Promise.t) start =
  Eio.Fiber.first
    ~combine:(fun _stopped started -> started)
    (fun () ->
      Eio.Promise.await stop;
      Error Acp.Client_closed)
    start
;;

(* An [Isolated_per_spawn] cwd is an empty folder made for its host alone, so
   it goes with the host, after its child is reaped. *)
let folders_made_for_host (cwd : Keeper_acp_pool.host_cwd) acp_cwd =
  match cwd with
  | Keeper_acp_pool.Isolated_per_spawn -> [ acp_cwd ]
  | Keeper_acp_pool.Keeper_folder _ -> []
;;

let spawn_persistent_entry
      ~on_initialize_error
      ~root_sw
      ~env
      ~proc_mgr
      ~clock
      ~(key : Keeper_acp_pool.key)
      ~native_posture
      ~skills_dirs
      ~pinned_tool_specs
      ~agent_compaction
      ~git_author_environment
      ~muse_home
      ~(config : Runtime_execution.acp_client)
  : (pool_entry, Acp.error) result
  =
  let ready_promise, resolve_ready = Eio.Promise.create () in
  let shutdown_promise, resolve_shutdown = Eio.Promise.create () in
  let stop_flag = Atomic.make false in
  let stop_owner () =
    if Atomic.compare_and_set stop_flag false true
    then Eio.Promise.resolve resolve_shutdown ()
  in
  let turn_slot = ref None in
  let turn_slot_mutex = Stdlib.Mutex.create () in
  Eio.Fiber.fork_daemon ~sw:root_sw (fun () ->
    (try
       Eio.Switch.run (fun keeper_sw ->
         if Atomic.get stop_flag
         then Eio.Promise.resolve resolve_ready (Error Acp.Client_closed)
         else (
           let acp_cwd_res =
             match key.cwd with
             | Keeper_acp_pool.Isolated_per_spawn ->
               Acp.create_isolated_workspace ~sw:keeper_sw ~prefix:("keeper-" ^ key.keeper_name) ()
             | Keeper_acp_pool.Keeper_folder dir -> Ok dir
           in
           match acp_cwd_res with
           | Error err -> Eio.Promise.resolve resolve_ready (Error err)
           | Ok acp_cwd ->
             let bridge =
               start_mcp_bridge
                 ~driver:config.driver
                 ~keeper_name:key.keeper_name
                 ~sw:keeper_sw
                 ~env
                 ~pinned_tool_specs
                 ~turn_slot
                 ~turn_slot_mutex
             in
             let mcp_server = Acp.mcp_http_server_of_bridge bridge in
             let acp_config : Acp.config =
               { driver = config.driver
               ; cli_path = config.cli_path
               ; args = config.args
               ; strip_env = config.strip_env
               ; skills_dirs
               ; contributor_mode = config.contributor_mode
               ; start_effort = config.effort
               ; cwd = acp_cwd
               ; oauth_source = config.oauth_source
               ; dangerously_skip_permissions = key.dangerously_skip_permissions
               ; agent_compaction
               ; git_author_environment
               }
             in
             match
               start_unless_stopped ~stop:shutdown_promise (fun () ->
                 Acp.start
                   ~on_initialize_error
                   ~sw:keeper_sw
                   ~proc_mgr
                   ~clock
                   ~fs:(Eio.Stdenv.fs env)
                   ~config:acp_config
                   ~mcp_server
                   ~native_posture
                   ?muse_home
                   ~remove_with_host:(folders_made_for_host key.cwd acp_cwd)
                   ~on_host_event:(observe_host ~keeper_name:key.keeper_name)
                   ())
             with
             | Error err -> Eio.Promise.resolve resolve_ready (Error err)
             | Ok client ->
               if Atomic.get stop_flag
               then (
                 Acp.close client;
                 Eio.Promise.resolve resolve_ready (Error Acp.Client_closed))
               else (
                 let entry =
                   { client
                   ; bridge
                   ; mcp_server
                   ; acp_cwd
                   ; turn_slot
                   ; turn_slot_mutex
                   ; turn_mutex = Eio.Mutex.create ()
                   ; in_flight = Atomic.make false
                   ; last_used_at = Time_compat.now ()
                   ; session = Session.create ()
                   ; stop_owner
                   }
                 in
                 Eio.Switch.on_release keeper_sw (fun () ->
                   Keeper_acp_pool.evict_if_same pool ~key ~target:entry ~close:ignore);
                 Eio.Promise.resolve resolve_ready (Ok entry);
                 Eio.Promise.await shutdown_promise)))
     with
     | Eio.Cancel.Cancelled _ as exn ->
       (match Eio.Promise.peek ready_promise with
        | None -> Eio.Promise.resolve resolve_ready (Error Acp.Client_closed)
        | Some _ -> ());
       raise exn
     | exn ->
       (match Eio.Promise.peek ready_promise with
        | None ->
          Eio.Promise.resolve
            resolve_ready
            (Error (Acp.Protocol_error { stage = "persistent_spawn"; detail = Printexc.to_string exn }))
        | Some _ -> ()));
    `Stop_daemon);
  try Eio.Promise.await ready_promise with
  | Eio.Cancel.Cancelled _ as exn ->
    Eio.Cancel.protect (fun () ->
      stop_owner ();
      match Eio.Promise.peek ready_promise with
      | Some (Ok entry) -> release_pool_entry entry
      | Some (Error _) | None -> ());
    raise exn
;;

let acquire_persistent_entry
      ~on_initialize_error
      ~root_sw
      ~env
      ~proc_mgr
      ~clock
      ~(key : Keeper_acp_pool.key)
      ~native_posture
      ~skills_dirs
      ~pinned_tool_specs
      ~agent_compaction
      ~git_author_environment
      ~muse_home
      ~(config : Runtime_execution.acp_client)
  : (pool_entry, Acp.error) result
  =
  ensure_root_switch_cleanup root_sw;
  Keeper_acp_pool.evict_idle
    pool
    ~now:(Time_compat.now ())
    ~idle_ttl_s
    ~last_used_at:(fun entry -> entry.last_used_at)
    ~is_busy:(fun entry -> Atomic.get entry.in_flight)
    ~close:release_pool_entry;
  match Keeper_acp_pool.find_opt pool key with
  | Some entry when Acp.is_alive entry.client -> Ok entry
  | previous ->
    Option.iter (evict_entry_if_same key) previous;
    let* fresh =
      spawn_persistent_entry
        ~on_initialize_error
        ~root_sw
        ~env
        ~proc_mgr
        ~clock
        ~key
        ~native_posture
        ~skills_dirs
        ~pinned_tool_specs
        ~agent_compaction
        ~git_author_environment
        ~muse_home
        ~config
    in
    let winner =
      Keeper_acp_pool.install_for_keeper
        pool
        ~key
        ~fresh
        ~is_alive:(fun entry -> Acp.is_alive entry.client)
        ~close:release_pool_entry
    in
    Ok winner
;;

(* ── SSE stream projection ────────────────────────────────────────────────── *)

let should_fence_tool_call_started
      ?(server_isolation = Acp.Shared_or_multi_server)
      ~native_posture
      ~mcp_server_name
      ~allowed_tool_names
      (identity : Acp.tool_call_identity)
  =
  (* Pinned MASC MCP tools report their own exact effect boundary via
     Host.dynamic_tools, and MASC-managed lazy MCP schema reads are read-only
     metadata lookups. Any foreign/unpinned MCP call, unqualified
     Implicit_mcp_kind call under Shared_or_multi_server isolation, or
     posture-disallowed native CLI tool fences same-turn retry. *)
  match identity with
  | (Acp.Mcp_tool _ | Acp.Managed_mcp_schema_read _) as mcp_or_schema ->
    not
      (Acp.should_allow_tool_call
         ~server_isolation
         ~policy:(Acp.Allow_masc_mcp_only { mcp_server_name; allowed_tool_names })
         mcp_or_schema)
  (* The host's plan list and MCP tool search leave nothing outside the
     session, so a retry after them repeats no effect. *)
  | Acp.Host_session_tool (Acp.Plan_list | Acp.Mcp_tool_search) -> false
  | Acp.Native_tool { kind; _ } ->
    (match native_posture with
     | Runtime_native_tools.Native_full -> true
     | Runtime_native_tools.Native_read -> not (Acp.is_read_only_tool_kind kind)
     | Runtime_native_tools.Native_none -> true)
;;

type stream_projection =
  { on_acp_event : Acp.stream_event -> unit
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  ; finish :
      stop_reason:Agent_core.Types.stop_reason
      -> usage:Agent_core.Types.api_usage option
      -> unit
  ; observed_tool_calls : unit -> Yojson.Safe.t
  }

let completion_of_acp_tool_status
  : Acp.tool_call_status -> Runtime_native_tools.completion option
  = function
  | Acp.Tool_pending | Acp.Tool_in_progress -> None
  | Acp.Tool_completed ->
    Some { Runtime_native_tools.outcome = Completion_reported; exit_code = None }
  | Acp.Tool_failed ->
    Some { Runtime_native_tools.outcome = Error_reported; exit_code = None }
  | Acp.Tool_other_status s ->
    Some { Runtime_native_tools.outcome = Unrecognized_status s; exit_code = None }
;;

let native_observation_of_acp ~tool_call_id ~title ~name : Runtime_native_tools.observation =
  let identity =
    if String.trim tool_call_id <> ""
    then Some (Runtime_native_tools.Call_id tool_call_id)
    else None
  in
  let tool_name =
    match name with
    | Some n when String.trim n <> "" -> Some n
    | Some _ | None ->
      let trimmed = String.trim title in
      if trimmed <> "" then Some trimmed else None
  in
  { Runtime_native_tools.identity; tool_name; origin = Runtime_native_tools.Built_in }
;;

let make_stream_projection
      ~driver
      ~mcp_server_name
      ~server_isolation
      ~keeper_name
      ~raw_trace_run
      ~model
      ~session_id
      ~turn_count
      ~official_turn
      ~position
      ~native_posture
      ~allowed_tool_names
      ~receipts
      ~observe_effect_attempted
      ~observe_activity
      ~on_session_meta_updated
      ~on_native_action
      ~on_native_tool_completion
      ~on_usage_report
      ~on_event
  : stream_projection
  =
  let stream_mu = Stdlib.Mutex.create () in
  let message_started = ref false in
  let finished = ref false in
  let next_index = ref 0 in
  let text_index = ref None in
  let thought_index = ref None in
  let tool_indices : (string, int * bool ref) Hashtbl.t = Hashtbl.create 8 in
  let native_tool_indices : (string, int * Runtime_native_tools.observation) Hashtbl.t =
    Hashtbl.create 8
  in
  let closed_native_tool_ids : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let seen_streamed_tool_media : (string * string * string, unit) Hashtbl.t = Hashtbl.create 4 in
  let anonymous_native_blocks : (int * Runtime_native_tools.observation) list ref = ref [] in
  let emit_queue : Agent_core.Types.sse_event Queue.t = Queue.create () in
  let emit_draining = ref false in
  let drain_waiters : unit Eio.Promise.u list ref = ref [] in
  let tool_calls_rev : Yojson.Safe.t list ref = ref [] in
  let tool_calls_mu = Stdlib.Mutex.create () in
  let turn_id = provider_turn_identity ~session_id ~turn_count in
  let emit event =
    Option.iter
      (fun callback ->
         try callback event with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
         | exn ->
           Llm_provider.Reserved_exn.reraise_if_reserved exn;
           Log.Runtime_agent.warn
             "ACP Keeper stream callback raised (error=%s)"
             (Printexc.to_string exn))
      on_event
  in
  let pop_drain_waiters_locked () =
    let waiters = !drain_waiters in
    drain_waiters := [];
    waiters
  in
  let resolve_drain_waiters waiters =
    List.iter (fun resolver -> Eio.Promise.resolve resolver ()) waiters
  in
  (* Enqueue events while holding [stream_mu] so FIFO order across ACP stdout
     and loopback MCP HTTP fibers is strictly preserved, then drain outside the
     lock so yielding callbacks never hold [stream_mu]. *)
  let enqueue_events_locked events =
    List.iter (fun ev -> Queue.add ev emit_queue) events;
    if Queue.is_empty emit_queue || !emit_draining
    then false
    else (
      emit_draining := true;
      true)
  in
  let drain_events_if_owner should_drain =
    if should_drain
    then (
      let owner_active = ref true in
      let rec drain () =
        let next_ev, waiters =
          Stdlib.Mutex.protect stream_mu (fun () ->
            match Queue.take_opt emit_queue with
            | Some _ as ev -> ev, []
            | None ->
              emit_draining := false;
              owner_active := false;
              None, pop_drain_waiters_locked ())
        in
        resolve_drain_waiters waiters;
        match next_ev with
        | None -> ()
        | Some ev ->
          emit ev;
          drain ()
      in
      Fun.protect
        ~finally:(fun () ->
          let waiters =
            Stdlib.Mutex.protect stream_mu (fun () ->
              if !owner_active
              then (
                emit_draining := false;
                owner_active := false;
                pop_drain_waiters_locked ())
              else [])
          in
          resolve_drain_waiters waiters)
        drain)
  in
  let rec drain_all_remaining () =
    let action =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if Queue.is_empty emit_queue && not !emit_draining
        then `Done
        else if not !emit_draining
        then (
          emit_draining := true;
          `Drain)
        else (
          let promise, resolver = Eio.Promise.create () in
          drain_waiters := resolver :: !drain_waiters;
          `Wait promise))
    in
    match action with
    | `Done -> ()
    | `Drain ->
      drain_events_if_owner true;
      drain_all_remaining ()
    | `Wait promise ->
      (match Fs_compat.execution_context () with
       | Fs_compat.Eio_fiber ->
         Eio.Promise.await promise;
         drain_all_remaining ()
       | Fs_compat.Non_eio -> ())
  in
  let ensure_message_started_locked () =
    if !message_started
    then []
    else (
      message_started := true;
      [ Agent_core.Types.MessageStart { id = turn_id; model; usage = None } ])
  in
  let close_open_text_locked () =
    match !text_index with
    | None -> []
    | Some idx ->
      text_index := None;
      [ Agent_core.Types.ContentBlockStop { index = idx } ]
  in
  let close_open_thought_locked () =
    match !thought_index with
    | None -> []
    | Some idx ->
      thought_index := None;
      [ Agent_core.Types.ContentBlockStop { index = idx } ]
  in
  let alloc_index_locked () =
    let i = !next_index in
    incr next_index;
    i
  in
  let record_tool_call_json entry =
    Stdlib.Mutex.protect tool_calls_mu (fun () -> tool_calls_rev := entry :: !tool_calls_rev)
  in
  let record_native_tool_started ~tool_call_id ~title ~name ~raw_input =
    let observation = native_observation_of_acp ~tool_call_id ~title ~name in
    let opened_anonymous_idx, is_new, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then None, false, false
        else if tool_call_id <> ""
                && (Hashtbl.mem native_tool_indices tool_call_id
                    || Hashtbl.mem closed_native_tool_ids tool_call_id)
        then None, false, false
        else (
          let prefix =
            ensure_message_started_locked ()
            @ close_open_text_locked ()
            @ close_open_thought_locked ()
          in
          let idx = alloc_index_locked () in
          let anon_idx =
            if tool_call_id <> ""
            then (
              Hashtbl.replace native_tool_indices tool_call_id (idx, observation);
              None)
            else (
              anonymous_native_blocks := (idx, observation) :: !anonymous_native_blocks;
              Some idx)
          in
          let drain =
            enqueue_events_locked
              (prefix
               @ [ Agent_core.Types.ContentBlockStart
                     { index = idx
                     ; content_type = Runtime_native_tools.stream_content_type
                     ; tool_id = Runtime_native_tools.call_id observation
                     ; tool_name = observation.tool_name
                     }
                 ])
          in
          anon_idx, true, drain))
    in
    if is_new
    then (
      record_tool_call_json
        (`Assoc
            [ "call_id", `String tool_call_id
            ; "tool_name", `String (Option.value observation.tool_name ~default:title)
            ; "origin", `String "native"
            ; "arguments", Option.value raw_input ~default:(`Assoc [])
            ]);
      Option.iter
        (fun observe ->
           Runtime_native_tools.observe_exact_action
             ~official_turn
             ~observe
             observation)
        on_native_action;
      Host.record_raw_native_tool
        ~keeper_name
        ~raw_trace_run
        ~phase:`Started
        observation);
    drain_events_if_owner should_drain;
    opened_anonymous_idx
  in
  (* Records the end of native runs and tells the completion observers. It runs
     outside [stream_mu], like every callback. *)
  let report_native_ends completion runs =
    List.iter
      (fun (idx, observation) ->
         Host.record_raw_native_tool
           ~keeper_name
           ~raw_trace_run
           ~phase:`Finished
           observation;
         Option.iter
           (fun notify ->
              notify
                ~block_index:idx
                ~tool_call_id:(Runtime_native_tools.call_id observation)
                completion)
           on_native_tool_completion)
      runs
  in
  let rec take_anonymous_block target_idx acc = function
    | [] -> None, List.rev acc
    | ((idx, _) as entry) :: rest when idx = target_idx ->
      Some entry, List.rev_append acc rest
    | entry :: rest -> take_anonymous_block target_idx (entry :: acc) rest
  in
  (* Ends the one native run the client reported as finished. A call that is
     not open here, because it already ended or was never opened, ends
     nothing. For an anonymous call ([tool_call_id = ""]), only the exact block
     opened by the same one-shot terminal native event ([?anonymous_idx]) is
     closed so empty-id MCP or uncorrelated updates never close or guess among
     unrelated open anonymous blocks. *)
  let finish_native_tool ?anonymous_idx ~tool_call_id completion =
    let closed, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then None, false
        else if tool_call_id = ""
        then
          (match anonymous_idx with
           | None -> None, false
           | Some target_idx ->
             (match take_anonymous_block target_idx [] !anonymous_native_blocks with
              | None, _ -> None, false
              | Some (idx, observation), rest ->
                anonymous_native_blocks := rest;
                let drain =
                  enqueue_events_locked [ Agent_core.Types.ContentBlockStop { index = idx } ]
                in
                Some (idx, observation), drain))
        else (
          match Hashtbl.find_opt native_tool_indices tool_call_id with
          | None -> None, false
          | Some (idx, observation) ->
              Hashtbl.remove native_tool_indices tool_call_id;
              Hashtbl.replace closed_native_tool_ids tool_call_id ();
              let drain =
                enqueue_events_locked [ Agent_core.Types.ContentBlockStop { index = idx } ]
              in
              Some (idx, observation), drain))
    in
    report_native_ends completion (Option.to_list closed);
    drain_events_if_owner should_drain
  in
  (* Every native run still open, oldest block first, with the stream stops
     that close them. The caller holds [stream_mu]. *)
  let close_open_native_locked () =
    let runs =
      (Hashtbl.fold
         (fun id (idx, observation) acc -> (id, idx, observation) :: acc)
         native_tool_indices []
       @ List.map (fun (idx, observation) -> "", idx, observation) !anonymous_native_blocks)
      |> List.sort (fun (_, a, _) (_, b, _) -> Int.compare a b)
    in
    Hashtbl.iter
      (fun id _ -> if id <> "" then Hashtbl.replace closed_native_tool_ids id ())
      native_tool_indices;
    Hashtbl.clear native_tool_indices;
    anonymous_native_blocks := [];
    ( List.map (fun (_, idx, observation) -> idx, observation) runs
    , List.map (fun (_, idx, _) -> Agent_core.Types.ContentBlockStop { index = idx }) runs )
  in
  (* The client moved on to its next message, so a native run still open is
     over: an agent cannot stream past a tool call before the result exists.
     Mistral Vibe's search_tool_functions reported no end of its own and stayed
     open until the turn ended while the model was already answering. *)
  let agent_message_is_arriving events_of =
    let ended, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then [], false
        else
          let native_ends, native_stops = close_open_native_locked () in
          let drain = enqueue_events_locked (events_of native_stops) in
          native_ends, drain)
    in
    report_native_ends Runtime_native_tools.end_observed ended;
    drain_events_if_owner should_drain
  in
  let on_acp_event = function
    | Acp.Text_delta { text = delta; message_id = _ } ->
      observe_activity ();
      agent_message_is_arriving (fun native_stops ->
          let prefix = ensure_message_started_locked () @ close_open_thought_locked () in
          let start_ev, idx =
            match !text_index with
            | Some i -> [], i
            | None ->
                let i = alloc_index_locked () in
                text_index := Some i;
                ( [ Agent_core.Types.ContentBlockStart
                      { index = i
                      ; content_type = "text"
                      ; tool_id = None
                      ; tool_name = None
                      }
                  ]
                , i )
          in
          native_stops
          @ prefix
          @ start_ev
          @ [ Agent_core.Types.ContentBlockDelta
                { index = idx; delta = Agent_core.Types.TextDelta delta }
            ])
    | Acp.Thought_delta delta ->
      observe_activity ();
      agent_message_is_arriving (fun native_stops ->
          let prefix = ensure_message_started_locked () @ close_open_text_locked () in
          let start_ev, idx =
            match !thought_index with
            | Some i -> [], i
            | None ->
                let i = alloc_index_locked () in
                thought_index := Some i;
                ( [ Agent_core.Types.ContentBlockStart
                      { index = i
                      ; content_type = "thinking"
                      ; tool_id = None
                      ; tool_name = None
                      }
                  ]
                , i )
          in
          native_stops
          @ prefix
          @ start_ev
          @ [ Agent_core.Types.ContentBlockDelta
                { index = idx; delta = Agent_core.Types.ThinkingDelta delta }
            ])
    | Acp.Media_output media ->
      observe_activity ();
      agent_message_is_arriving (fun native_stops ->
          let prefix =
            ensure_message_started_locked ()
            @ close_open_thought_locked ()
            @ close_open_text_locked ()
          in
          let idx = alloc_index_locked () in
          native_stops
          @ prefix
          @ [ Agent_core.Types.ContentBlockStart
                { index = idx
                ; content_type = "image"
                ; tool_id = None
                ; tool_name = None
                }
            ; Agent_core.Types.ContentBlockDelta
                { index = idx
                ; delta =
                    Agent_core.Types.MediaDelta
                      { media_type = media.mime_type
                      ; source =
                          Llm_provider.Types.Base64
                            (Base64.encode_string media.data_bytes)
                      }
                }
            ; Agent_core.Types.ContentBlockStop { index = idx }
            ])
    | Acp.Usage_updated
        { prompt_tokens
        ; completion_tokens
        ; cached_tokens
        ; cached_write_tokens
        ; thought_tokens
        ; total_tokens
        ; _
        } ->
      (match on_usage_report, prompt_tokens, completion_tokens with
       | Some report, Some raw_input, Some raw_output ->
         let raw : Acp.usage =
           { Acp.empty_usage with
             input_tokens = raw_input
           ; output_tokens = raw_output
           ; cached_read_tokens = cached_tokens
           ; cached_write_tokens
           ; thought_tokens = Option.value thought_tokens ~default:0
           ; total_tokens = Option.value total_tokens ~default:0
           }
         in
         Option.iter
           report
           (client_usage_report
              ~driver
              ~official_turn
              ~response_id:turn_id
              ~model
              ~conversation_id:session_id
              ~position
              ~vendor_total_tokens:total_tokens
              raw)
       | _ -> ())
    | Acp.Tool_call_started { tool_call_id; title; kind = _; status; raw_input; identity } ->
      observe_activity ();
      if should_fence_tool_call_started
           ~server_isolation
           ~native_posture
           ~mcp_server_name
           ~allowed_tool_names
           identity
      then observe_effect_attempted ();
      let anonymous_idx =
        match identity with
        | Acp.Native_tool { name; _ } ->
          record_native_tool_started ~tool_call_id ~title ~name ~raw_input
        | Acp.Host_session_tool tool ->
          record_native_tool_started
            ~tool_call_id
            ~title
            ~name:(Some (Acp.host_session_tool_name tool))
            ~raw_input
        | Acp.Mcp_tool _ | Acp.Managed_mcp_schema_read _ -> None
      in
      (* A fast native tool can arrive in one piece: a single tool_call whose
         status is already terminal, with no tool_call_update behind it. Its
         end is recorded here, or it would stay open until the turn ended. *)
      (match completion_of_acp_tool_status status with
       | None -> ()
       | Some completion ->
         finish_native_tool ?anonymous_idx ~tool_call_id completion)
    | Acp.Tool_call_updated
        { tool_call_id; title; kind = _; status; raw_input; raw_output = _; media_outputs; identity } ->
      observe_activity ();
      (match identity with
       | Some id ->
         if should_fence_tool_call_started
              ~server_isolation
              ~native_posture
              ~mcp_server_name
              ~allowed_tool_names
              id
         then observe_effect_attempted ()
       | None ->
         (* Uncorrelated update (missing toolCallId, unannounced call, or
            tracking-table eviction) fails closed on the same-turn retry fence. *)
         observe_effect_attempted ());
      let anonymous_idx =
        match identity with
        | Some (Acp.Native_tool { name; _ }) ->
          let fallback_title =
            match title, name with
            | Some t, _ when String.trim t <> "" -> t
            | (Some _ | None), Some n when String.trim n <> "" -> n
            | (Some _ | None), (Some _ | None) -> "tool_call"
          in
          record_native_tool_started ~tool_call_id ~title:fallback_title ~name ~raw_input
        | Some (Acp.Host_session_tool tool) ->
          let name = Acp.host_session_tool_name tool in
          let title =
            match title with
            | Some t when String.trim t <> "" -> t
            | Some _ | None -> name
          in
          record_native_tool_started ~tool_call_id ~title ~name:(Some name) ~raw_input
        | Some (Acp.Mcp_tool _ | Acp.Managed_mcp_schema_read _) | None -> None
      in
      List.iter
        (fun (media : Acp.media_output) ->
           let dedupe_key = tool_call_id, media.mime_type, media.data_bytes in
           let is_new =
             Stdlib.Mutex.protect stream_mu (fun () ->
               if Hashtbl.mem seen_streamed_tool_media dedupe_key
               then false
               else (
                 Hashtbl.add seen_streamed_tool_media dedupe_key ();
                 true))
           in
           if is_new then (
             agent_message_is_arriving (fun native_stops ->
               let prefix =
                 ensure_message_started_locked ()
                 @ close_open_thought_locked ()
                 @ close_open_text_locked ()
               in
               let idx = alloc_index_locked () in
               native_stops
               @ prefix
               @ [ Agent_core.Types.ContentBlockStart
                     { index = idx
                     ; content_type = "image"
                     ; tool_id = None
                     ; tool_name = None
                     }
                 ; Agent_core.Types.ContentBlockDelta
                     { index = idx
                     ; delta =
                         Agent_core.Types.MediaDelta
                           { media_type = media.mime_type
                           ; source =
                               Llm_provider.Types.Base64
                                 (Base64.encode_string media.data_bytes)
                           }
                     }
                 ; Agent_core.Types.ContentBlockStop { index = idx }
                 ])))
        media_outputs;
      (match status with
       | None -> ()
       | Some st ->
           (match completion_of_acp_tool_status st with
            | None -> ()
            | Some completion ->
              finish_native_tool ?anonymous_idx ~tool_call_id completion))
    | (Acp.Mode_updated _ | Acp.Config_options_updated _) as meta_ev ->
      on_session_meta_updated meta_ev
  in
  let on_tool_started ~call_id ~tool_name ~arguments =
    observe_activity ();
    let started_opt =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished || Hashtbl.mem tool_indices call_id
        then None
        else (
          let prefix =
            ensure_message_started_locked ()
            @ close_open_text_locked ()
            @ close_open_thought_locked ()
          in
          let idx = alloc_index_locked () in
          let receipt_started = ref false in
          Hashtbl.replace tool_indices call_id (idx, receipt_started);
          let drain =
            enqueue_events_locked
              (prefix
               @ [ Agent_core.Types.ContentBlockStart
                     { index = idx
                     ; content_type = "tool_use"
                     ; tool_id = Some call_id
                     ; tool_name = Some tool_name
                     }
                 ; Agent_core.Types.ContentBlockDelta
                     { index = idx
                     ; delta = Agent_core.Types.InputJsonSnapshot (Yojson.Safe.to_string arguments)
                     }
                 ])
          in
          Some (idx, receipt_started, drain)))
    in
    match started_opt with
    | None -> false
    | Some (idx, receipt_started, should_drain) ->
      let drained = ref false in
      (try
         record_tool_call_json
           (`Assoc
               [ "call_id", `String call_id
               ; "tool_name", `String tool_name
               ; "arguments", arguments
               ]);
         Option.iter
           (fun r ->
              Keeper_official_client_tool_receipts.start r ~call_id ~block_index:idx;
              receipt_started := true)
           receipts;
         drained := true;
         drain_events_if_owner should_drain;
         true
       with
       | exn ->
         let cleanup () =
           let need_drain =
             Stdlib.Mutex.protect stream_mu (fun () ->
               let found = Hashtbl.find_opt tool_indices call_id in
               Hashtbl.remove tool_indices call_id;
               let extra =
                 match found with
                 | Some (i, _) when not !finished ->
                   [ Agent_core.Types.ContentBlockStop { index = i } ]
                 | Some _ | None -> []
               in
               List.iter (fun ev -> Queue.add ev emit_queue) extra;
               if should_drain && not !drained
               then true
               else if Queue.is_empty emit_queue || !emit_draining
               then false
               else (
                 emit_draining := true;
                 true))
           in
           if !receipt_started
           then
             Option.iter
               (fun r -> Keeper_official_client_tool_receipts.finish r ~call_id)
               receipts;
           drain_events_if_owner need_drain
         in
         (match Fs_compat.execution_context () with
          | Fs_compat.Eio_fiber -> Eio.Cancel.protect cleanup
          | Fs_compat.Non_eio -> cleanup ());
         raise exn)
  in
  let on_tool_finished ~call_id =
    let receipt_started_opt, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        let found = Hashtbl.find_opt tool_indices call_id in
        Hashtbl.remove tool_indices call_id;
        match found with
        | Some (idx, receipt_started) when not !finished ->
          let drain =
            enqueue_events_locked [ Agent_core.Types.ContentBlockStop { index = idx } ]
          in
          Some !receipt_started, drain
        | Some (_idx, receipt_started) -> Some !receipt_started, false
        | None -> None, false)
    in
    (match receipt_started_opt with
     | Some true ->
       Option.iter (fun r -> Keeper_official_client_tool_receipts.finish r ~call_id) receipts
     | Some false | None -> ());
    drain_events_if_owner should_drain
  in
  let finish ~stop_reason ~usage =
    let delta_usage = Option.map Agent_core.Types.delta_usage_of_api_usage usage in
    let pending_native, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then [], false
        else (
          finished := true;
          let prefix =
            ensure_message_started_locked ()
            @ close_open_text_locked ()
            @ close_open_thought_locked ()
          in
          let unclosed_mcp =
            Hashtbl.fold (fun _ (idx, _) acc -> idx :: acc) tool_indices []
            |> List.sort Int.compare
          in
          let unclosed_native =
            (Hashtbl.fold (fun _ v acc -> v :: acc) native_tool_indices []
             @ !anonymous_native_blocks)
            |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
          in
          Hashtbl.clear native_tool_indices;
          anonymous_native_blocks := [];
          let open_tool_stops =
            (unclosed_mcp @ List.map fst unclosed_native)
            |> List.sort_uniq Int.compare
            |> List.map (fun idx -> Agent_core.Types.ContentBlockStop { index = idx })
          in
          let drain =
            enqueue_events_locked
              (prefix
               @ open_tool_stops
               @ [ Agent_core.Types.MessageDelta
                     { stop_reason = Some stop_reason; usage = delta_usage }
                 ; Agent_core.Types.MessageStop
                 ])
          in
          unclosed_native, drain))
    in
    List.iter
      (fun (idx, observation) ->
         Host.record_raw_native_tool
           ~keeper_name
           ~raw_trace_run
           ~phase:`Finished
           observation;
         Option.iter
           (fun notify ->
              notify
                ~block_index:idx
                ~tool_call_id:(Runtime_native_tools.call_id observation)
                Runtime_native_tools.end_observed)
           on_native_tool_completion)
      pending_native;
    drain_events_if_owner should_drain;
    drain_all_remaining ()
  in
  let observed_tool_calls () =
    Stdlib.Mutex.protect tool_calls_mu (fun () -> `List (List.rev !tool_calls_rev))
  in
  { on_acp_event; on_tool_started; on_tool_finished; finish; observed_tool_calls }
;;

(* ── Proactive compaction & shrink-retry helpers ─────────────────────────── *)

let default_keep_ratio = 0.25

(* A compaction of the handoff list keeps at least this many of its most
   recent atoms, so it leaves a list of this many atoms or fewer whole. *)
let min_kept_atoms = 2

let without_synthetic_preamble (messages : Agent_core.Types.message list) =
  List.filter
    (fun (m : Agent_core.Types.message) ->
       not (Runtime_model_input_tail_window.is_synthetic_preamble m))
    messages
;;

(* [messages] without synthetic preambles, and how many of its atoms to evict
   from the front. The split is on [Runtime_model_input_tail_window] [Atom]
   boundaries, so pinned entries (System, compaction anchors, working state,
   outside context) are never counted or evicted and [Assistant(tool_use)] +
   [Tool(tool_result)] pairs are never split apart. *)
let split_older_for_rollover ?keep_ratio (messages : Agent_core.Types.message list) =
  let without_preamble = without_synthetic_preamble messages in
  let ratio = Option.value keep_ratio ~default:default_keep_ratio in
  let _, atom_count = Runtime_model_input_tail_window.annotate without_preamble in
  if atom_count <= min_kept_atoms
  then without_preamble, 0
  else (
    let keep_recent =
      max min_kept_atoms (int_of_float (Float.of_int atom_count *. ratio))
    in
    without_preamble, max 1 (atom_count - keep_recent))
;;

(* [messages] without synthetic preambles, and the index of its first atom
   whose turn has one of [rows]. *)
let first_atom_with_row
      ~(rows : Keeper_canonical_turn_store.canonical_turn list)
      (messages : Agent_core.Types.message list)
  =
  let without_preamble = without_synthetic_preamble messages in
  let atoms = Keeper_compaction_atom.atoms_of_messages without_preamble in
  let row_turns : (string, unit) Hashtbl.t = Hashtbl.create (List.length rows) in
  List.iter
    (fun (row : Keeper_canonical_turn_store.canonical_turn) ->
       Hashtbl.replace row_turns (Ids.Turn_id.to_string row.turn_id) ())
    rows;
  let has_row (atom : Keeper_compaction_atom.atom) =
    match atom.name with
    | Keeper_compaction_atom.In_turn { turn; ordinal = _ } ->
      Hashtbl.mem row_turns (Ids.Turn_id.to_string turn)
    | Keeper_compaction_atom.Leading _ -> false
  in
  without_preamble, Array.find_index has_row atoms, Array.length atoms
;;

(* What the fresh session after a rollover or an overflow retry starts from
   decides the list both ACP producers compact. That start sends the handoff
   list when it holds anything, else the run's message history
   ({!hydrate_start_list}). The history is [initial_messages], never a
   projected start window: a boundary covers everything before it, so the
   turns in front of the window would count as archived and the watermark
   would prune their rows. *)
type next_start =
  | Handoff_list of Agent_core.Types.message list
  (* The handoff list, when a summary applies or its rows reach back to the
     history's first atom. The start holds the new summary and the rows past
     its settled turn, so the most recent atoms stay whole. *)
  | History_before_rows of
      { history : Agent_core.Types.message list
      ; before_rows : int
      }
  (* No summary applies yet, the first [before_rows] atoms of [history]
     belong to turns the handoff list does not hold, such as the turns before
     a Fresh state, and the next atom's turn has a row. The summary takes
     those atoms. Its settled turn has no row, so the watermark prunes none,
     and the handoff list, which then holds the summary and every row, is
     compacted next. *)
  | History_without_rows of
      { history : Agent_core.Types.message list
      ; atom_count : int
      }
  (* No summary applies yet, and no turn of [history] has a row: there is no
     row, or every row carries an id the history lacks, such as the current
     turn's ACP turn id. The summary takes every atom, and the start holds it
     and every row. Nothing tells which turns those rows are: the summary may
     hold them under Keeper turn ids, and summarizing them again could make
     an older request the active intent (#55026). So the rows stay whole, and
     when an overflow retry still overflows, a later shrink drops the oldest
     of them from its start window. *)
  | History_list of Agent_core.Types.message list
  (* The canonical turn store cannot be read, and this is the history. The
     start sends it while the store stays unreadable, so the most recent
     atoms stay whole. *)

let next_start_list ~keepers_dir ~keeper_id ~history =
  match Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id with
  | Ok ({ Keeper_canonical_turn_store.anchor = Some _; turns_after_anchor = _ } as handoff) ->
    Ok (Handoff_list (Keeper_canonical_turn_store.handoff_messages handoff))
  | Ok ({ Keeper_canonical_turn_store.anchor = None; turns_after_anchor = rows } as handoff) ->
    (match first_atom_with_row ~rows history with
     | _, Some 0, _ | _, None, 0 ->
       Ok (Handoff_list (Keeper_canonical_turn_store.handoff_messages handoff))
     | history, Some before_rows, _ -> Ok (History_before_rows { history; before_rows })
     | history, None, atom_count -> Ok (History_without_rows { history; atom_count }))
  | Error (Keeper_canonical_turn_store.Compaction_store err) ->
    (* The compaction would fail on the same store. *)
    Error err
  | Error
      ((Keeper_canonical_turn_store.Sqlite_error _
       | Keeper_canonical_turn_store.Corrupt_record _
       | Keeper_canonical_turn_store.Schema_not_current _) as err) ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction uses the message history; handoff list unreadable: %s"
      (Keeper_canonical_turn_store.store_error_to_string err);
    Ok (History_list history)
;;

let compact_prefix ~keepers_dir ~keeper_id ~trigger ~frame ~messages ~prefix =
  if prefix = 0
  then Ok None
  else
    Keeper_compaction.compact_evicted_messages
      ~keepers_dir
      ~keeper_id
      ~trigger
      ~frame
      ~messages
      ~eviction:{ Keeper_compaction_atom.prefix; later = [] }
      ()
;;

let compact_handoff_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger source =
  let messages, prefix = split_older_for_rollover ?keep_ratio source in
  compact_prefix
    ~keepers_dir
    ~keeper_id
    ~trigger
    ~frame:Keeper_compaction_atom.Canonical_turns
    ~messages
    ~prefix
;;

(* What compacting the list the next fresh session starts from did. *)
type start_compaction =
  | Start_compacted
  (* That list is compacted as far as a compaction takes it. *)
  | Nothing_new
  (* No epoch committed: the atoms a compaction would take were too few or
     already archived. *)
  | Rows_kept_whole
  (* The history before the rows was summarized, but no row was compacted
     after it: the handoff list could not be read or compacted. The cause is
     logged where it happened. *)
  | History_cleared
  (* The history before the rows was summarized, and the history was cleared
     before the handoff list was read, so that summary does not apply. This
     run's history is from before the clear. *)

(* Whether an overflow retry counts its run compacted, so that it compacts
   nothing more in that run: when the start's list is compacted as far as it
   goes, and after a clear, since compacting this run's history again would
   put atoms from before the clear into a summary that applies. Otherwise the
   next shrink compacts the list it then starts from. *)
let run_compacted = function
  | Start_compacted | History_cleared -> true
  | Nothing_new | Rows_kept_whole -> false
;;

let compacted_or_nothing_new = function
  | Some (_ : Keeper_compaction.compaction_anchor) -> Start_compacted
  | None -> Nothing_new
;;

(* The second step of a [History_before_rows] compaction, once the summary of
   the history before the rows committed: [handoff] is the handoff list read
   after that commit. *)
let compact_rows_after_summary ?keep_ratio ~keepers_dir ~keeper_id ~trigger handoff =
  let rows_kept detail =
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction summarized the history before the rows but kept every row: %s"
      detail;
    Rows_kept_whole
  in
  match handoff with
  | Ok ({ Keeper_canonical_turn_store.anchor = Some _; turns_after_anchor = _ } as handoff) ->
    (match
       Keeper_canonical_turn_store.handoff_messages handoff
       |> compact_handoff_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger
     with
     | Ok (Some _ | None) -> Start_compacted
     | Error err -> rows_kept (Keeper_compaction.store_error_to_string err))
  | Ok { Keeper_canonical_turn_store.anchor = None; turns_after_anchor = _ } ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction summarized the history before the rows, and the history was \
       cleared after it";
    History_cleared
  | Error err -> rows_kept (Keeper_canonical_turn_store.store_error_to_string err)
;;

(* [Error] only when no epoch committed. *)
let compact_next_start_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger ~history () =
  let* start = next_start_list ~keepers_dir ~keeper_id ~history in
  let compact_history ~messages ~prefix =
    compact_prefix
      ~keepers_dir
      ~keeper_id
      ~trigger
      ~frame:Keeper_compaction_atom.Message_history
      ~messages
      ~prefix
  in
  match start with
  | Handoff_list source ->
    compact_handoff_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger source
    |> Result.map compacted_or_nothing_new
  | History_list source ->
    let messages, prefix = split_older_for_rollover ?keep_ratio source in
    compact_history ~messages ~prefix |> Result.map compacted_or_nothing_new
  | History_without_rows { history; atom_count } ->
    compact_history ~messages:history ~prefix:atom_count
    |> Result.map compacted_or_nothing_new
  | History_before_rows { history; before_rows } ->
    let* summary = compact_history ~messages:history ~prefix:before_rows in
    (match summary with
     | None -> Ok Nothing_new
     | Some (_ : Keeper_compaction.compaction_anchor) ->
       Ok
         (compact_rows_after_summary
            ?keep_ratio
            ~keepers_dir
            ~keeper_id
            ~trigger
            (Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id)))
;;

(* The history a compaction runs over: a tail joined to its messages before
   the base, so the keep ratio and the coverage it writes are the whole
   history's. A tail whose earlier messages cannot be read skips the
   compaction. *)
let whole_history_for_compaction ~keeper_id ~history_front initial_messages =
  match Keeper_turn_history.whole history_front initial_messages with
  | Ok history -> Some history
  | Error error ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction skipped: %s"
      (Keeper_checkpoint_store.before_base_error_to_string error);
    None
;;

let compact_for_rollover
      ?keep_ratio
      ~keepers_dir
      ~keeper_id
      ~history_front
      ~(rollover : rollover)
      ~initial_messages
      ()
  =
  let trigger =
    Keeper_compaction.Provider_counted_window
      { used_tokens = rollover.used_tokens; limit_tokens = rollover.limit_tokens }
  in
  match whole_history_for_compaction ~keeper_id ~history_front initial_messages with
  | None -> ()
  | Some history ->
    (match
       compact_next_start_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger ~history ()
     with
     | Ok (Start_compacted | Nothing_new | Rows_kept_whole | History_cleared) -> ()
     | Error err ->
       Log.Keeper.warn
         ~keeper_name:keeper_id
         "proactive ACP context rollover compaction skipped: %s"
         (Keeper_compaction.store_error_to_string err))
;;

type history_update =
  { keeper_name : string
  ; publish : unit -> unit
  }

let publish_accepted_history ~update = function
  | Error _ -> ()
  | Ok _ ->
    Option.iter
      (fun { keeper_name; publish } ->
         match publish () with
         | () -> ()
         | exception exn ->
           let bt = Printexc.get_raw_backtrace () in
           Llm_provider.Reserved_exn.reraise_if_reserved exn;
           if Keeper_owner_signals.is_owner_cancel_reason exn
           then Printexc.raise_with_backtrace exn bt;
           Log.Keeper.warn
             ~keeper_name
             "ACP accepted history publication failed: %s"
             (Printexc.to_string exn))
      update
;;

let prepare_history_update
      ~keepers_dir
      ~keeper_name
      ~runtime_id
      ~turn_ref
      ~user_input
      ~input_speaker
      ~tool_calls_json
      ~assistant_output
      ~usage_json
      ~created_at
      ~after_append
  =
  let turn_id_text = Ids.Turn_ref.to_string turn_ref in
  let publish () =
    let compaction_epoch_id =
      match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
      | Ok (Some anchor) -> Some anchor.Keeper_compaction.epoch_id
      | Ok None | Error _ -> None
    in
    match
       Keeper_canonical_turn_store.commit_turn
         ~keepers_dir
         ~keeper_id:keeper_name
         ~turn_id:(Ids.Turn_id.of_string turn_id_text)
         ~runtime_kind:Keeper_canonical_turn_store.Acp_cli
         ~runtime_id
         ~user_input
         ~input_speaker
         ~tool_calls_json
         ~assistant_output
         ~usage_json
         ?compaction_epoch_id
         ~created_at
         ()
     with
     | Ok _ -> after_append ()
     | Error err ->
       Log.Keeper.warn
         ~keeper_name
         "canonical turn store commit skipped for ACP turn_id=%s: %s"
         turn_id_text
         (Keeper_canonical_turn_store.store_error_to_string err)
  in
  { keeper_name; publish }
;;

let effective_held_for_resume ~resume_system_notice previously_held =
  match resume_system_notice with
  | None -> previously_held
  | Some _ ->
    List.filter
      (fun (entry : Session_store.held_context) ->
         not
           (List.exists
              (fun block -> entry.context = Session_store.Context_block block)
              Host.standing_system_blocks))
      previously_held
;;

let rec drop_prefix n xs =
  if n <= 0
  then xs
  else (
    match xs with
    | [] -> []
    | _ :: rest -> drop_prefix (n - 1) rest)
;;

let resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id () =
  match
    Session_store.load_reconciled_for_runtime
      ~base_path
      ~keeper_name
      ~client_kind:Acp
      ~runtime_id
      ~current_owner_epoch:(Session_store.process_epoch ())
      ~required_at:(Time_compat.now ())
  with
  | Ok (Some ({ phase = Session_store.Recovery_required { recovery_id; failure; _ }; _ } as expected)) ->
    (match failure with
     | Session_store.Input_rejected Session_store.Bootstrap_floor_exceeded ->
       ignore
         (Session_store.resolve_recovery
            ~base_path
            ~keeper_name
            ~expected
            ~recovery_id
            ~resolution:Session_store.Restart_fresh
            ~resolved_by:"acp_shrink_retry"
            ~resolved_at:(Time_compat.now ()))
     | Session_store.Input_rejected Session_store.Effect_fenced
     | Pre_dispatch_failed | Spawn_resources_busy | Spawn_refused_same_input
     | Spawn_failed_cause_unknown | Owner_stopped_turn | Retryable_turn_failed
     | Transport_interrupted | Protocol_failed | Provider_rejected | Host_hook_failed
     | State_persistence_failed | Process_restarted | Vendor_session_full _ -> ())
  | Ok
      (Some
         { phase =
             ( Session_store.Ready
             | Session_store.Start _
             | Session_store.Active _
             | Session_store.Turn_inflight _
             | Session_store.Settled _ )
         ; _
         })
  | Ok None
  | Error _ -> ()
;;

(* ── Main Keeper ACP turn execution ───────────────────────────────────────── *)

(* A profile masc writes for the host is part of the session's tool surface:
   a Kimi Code session keeps the tools recorded when it was created, even when
   it is loaded with another profile in place. *)
let host_tool_profile ~driver native_posture =
  match driver, native_posture with
  | Acp.Kimi_code, Runtime_native_tools.Native_none ->
    Some Runtime_kimi_agent_profile.surface_revision
  | Acp.Kimi_code, (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full)
  | ( (Acp.Antigravity | Acp.Mistral_vibe | Acp.Muse_code | Acp.Grok_build)
    , ( Runtime_native_tools.Native_none
      | Runtime_native_tools.Native_read
      | Runtime_native_tools.Native_full ) ) -> None
;;

let reconcile_prepared_tools ?account_home ?continuation ~driver ~native_posture ~claim_plan
      (prepared : Host.prepared_turn) =
  let digest = Session_store.tool_surface_sha256 ?account_home ~native_posture prepared.tools in
  let prepared_digest =
    match prepared.tools with
    | [] -> digest
    | _ :: _ ->
        (* Prior ACP sessions hashed the declared tools before hooks. A
           nonempty digest could therefore describe an empty bridge. Old empty
           digests are conclusive: a hook can remove tools but cannot add any. *)
        Agent_core_sha256.(digest_string ("masc.acp.prepared-tools.v1\000" ^ digest) |> to_hex)
  in
  let tool_surface_sha256 =
    match host_tool_profile ~driver native_posture with
    | None -> prepared_digest
    | Some profile ->
      Agent_core_sha256.(
        digest_string ("masc.acp.host-tool-profile.v1\000" ^ profile ^ "\000" ^ prepared_digest)
        |> to_hex)
  in
  match continuation with
  | Some (checkpoint : Keeper_semantic_execution.official_client_checkpoint)
    when not (String.equal checkpoint.tool_surface_sha256 tool_surface_sha256) ->
      Error (Keeper_official_client_session_refusal.core_error
               Keeper_official_client_session_refusal.Gate_continuation_unresumable)
  | Some _ | None ->
      Ok (Session_store.reconcile_tool_surface claim_plan ~tool_surface_sha256, tool_surface_sha256)
;;

(* The start range a fresh session sent, as the host composed it. Kept until
   the prompt answers so the agent's count is written against that very
   range. *)
type sent_start =
  { openings : Runtime_model_input_tail_window.openings
  ; sends_from : int
  }

let ledger_request ~system_prompt ~tools { openings; sends_from } =
  let atom_count = Runtime_model_input_tail_window.openings_atom_count openings in
  (* The host reports where the request starts as a message number
     ({!Runtime_model_input_tail_window.sends_from}) taken on these openings,
     so it falls on the list; the range's first atom is the one that message
     or the next unpinned one opens or joins. *)
  let first_atom =
    match Runtime_model_input_tail_window.atom_at_or_after openings ~message:sends_from with
    | Runtime_model_input_tail_window.Position atom -> atom
    | Runtime_model_input_tail_window.Before_list -> 0
    | Runtime_model_input_tail_window.Past_list -> atom_count
  in
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let ends =
    match digest_at first_atom, digest_at (atom_count - 1) with
    | Some front_digest, Some end_digest when first_atom < atom_count ->
      Keeper_model_input_ledger.Carried_atoms { front_digest; end_digest }
    | (Some _ | None), (Some _ | None) -> Keeper_model_input_ledger.No_atom_carried
  in
  { Keeper_model_input_ledger.prefix_digest =
      Keeper_model_input_ledger.prefix_digest ~system_prompt ~tools
  ; first_atom
  ; atom_count
  ; ends
  ; tail_bytes = 0
  ; turn_context = true
  ; turn_boundary = None
  ; finished_turn = Keeper_model_input_ledger.Carried_whole
  ; demote_before = 0
  ; working_state = None
  }
;;

(* The size signal on this lane (RFC keeper-context-window-in-tokens): the
   ledger holds the agent's own count for the last start range this runtime
   sent. When that count passed the declared limit, the next start opens
   where {!Keeper_turn_driver_try_provider.past_max_context} moves it, ahead
   of the stored seed, as the Agent Core lanes do. *)
let seed_past_max_context
      ~keeper_name
      ~runtime_id
      ~session_id
      ~input_limit
      ~librarian_front
      ~turn_start
      ~openings
      carried_front_seed
  =
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let ledger =
    match
      Keeper_model_input_ledger.Table.lookup_in_history
        ~keeper_name
        ~runtime_id
        ~session_id
        ~openings
    with
    | Keeper_model_input_ledger.Table.Holds ledger -> Some ledger
    | Keeper_model_input_ledger.Table.Dropped_stale | Keeper_model_input_ledger.Table.Absent ->
      None
  in
  match
    Keeper_turn_driver_try_provider.past_max_context
      ~input_limit:(Some input_limit)
      ~finished_turn:Keeper_model_input_ledger.Carried_whole
      ~continuity:librarian_front
      ~history_digest_at:digest_at
      ~turn_boundary:turn_start
      ledger
  with
  | None -> carried_front_seed
  | Some { Keeper_turn_driver_try_provider.moved_to; window_first_atom; peak_tokens; _ } ->
    Log.Keeper.info
      ~keeper_name
      "ACP start range passed max context runtime=%s peak_tokens=%d limit_tokens=%d \
       window_first_atom=%d moved_to_atom=%d"
      runtime_id
      peak_tokens
      (Llm_provider.Input_budget.to_int input_limit)
      window_first_atom
      moved_to.Keeper_carried_front.first_atom;
    Some
      (fun ~runtime_id ~openings ->
        let read =
          match carried_front_seed with
          | Some read -> read ~runtime_id ~openings
          | None -> Keeper_carried_front.no_seed_read
        in
        match read.Keeper_carried_front.seed with
        | Some seed
          when seed.Keeper_carried_front.first_atom
               >= moved_to.Keeper_carried_front.first_atom -> read
        | Some _ | None -> { read with Keeper_carried_front.seed = Some moved_to })
;;

(* Where a Keeper's host runs. A [Native_none] host gets an empty folder each
   time it spawns, except the one a Keeper's own turns run on Muse Code: muse
   refuses to resume a session whose first cwd is gone, so that host has one
   empty folder per Keeper. A host whose posture a program requires, such as a
   Slack guest walk's, may be a throwaway one, and its folder goes with it. A
   [Native_read] or [Native_full] host runs in the Keeper's own folder, by the
   rule Codex follows ({!Keeper_native_cwd}): never base_path. A posture the
   caller required has no Keeper file to read a sandbox from, as on the Codex
   path. *)
let native_cwd_of_posture ~config_dir ~temp_dir ~base_path ~keeper_name ~sandbox_profile
    ~(driver : Acp.driver) ~(posture_source : Runtime_native_tools.posture_source)
    native_posture =
  let keeper_folder resolved =
    resolved
    |> Result.map (fun dir -> Keeper_acp_pool.Keeper_folder dir)
    |> Result.map_error (config_error ~field:"acp.native_workspace")
  in
  match (native_posture : Runtime_native_tools.posture) with
  | Native_none ->
    (match driver, posture_source with
     | Acp.Muse_code, Declared_on_disk ->
       keeper_folder (Keeper_native_cwd.muse_empty_workspace ~temp_dir ~base_path ~keeper_name)
     | Acp.Muse_code, Program_defined _
     | ( (Acp.Antigravity | Acp.Kimi_code | Acp.Mistral_vibe | Acp.Grok_build)
       , (Declared_on_disk | Program_defined _) ) -> Ok Keeper_acp_pool.Isolated_per_spawn)
  | Native_read | Native_full ->
    keeper_folder
      (Keeper_native_cwd.resolve ~config_dir ~base_path ~keeper_name ~sandbox_profile
         Keeper_native_cwd.Acp)
;;

(* A Muse Code Keeper's host starts with the Keeper's own HOME, kept across
   starts so the sessions it resumes are still there ({!Keeper_native_cwd}).
   Other drivers take none. *)
let muse_home_of_driver ~base_path ~keeper_name (driver : Acp.driver) =
  match driver with
  | Acp.Muse_code ->
    Keeper_native_cwd.muse_home
      ~config_dir:(Env_config_core.masc_config_dir_opt ())
      ~base_path
      ~keeper_name
    |> Result.map Option.some
    |> Result.map_error (config_error ~field:"acp.muse_home")
  | Acp.Antigravity | Acp.Kimi_code | Acp.Mistral_vibe | Acp.Grok_build -> Ok None
;;

(* Antigravity advertises built-in host tools whose calls MASC rejects under
   [Native_none] isolation. Carry operator-managed posture guidance through
   [Prompt_registry] (matching [keeper.codex.native_read]) so the model routes
   commands and workspace access through MASC MCP tools instead of treating
   host policy refusals as operator denial. *)
let native_posture_note ~driver = function
  | Runtime_native_tools.Native_none when Acp.equal_driver driver Acp.Antigravity ->
    Prompt_registry.render_prompt_template Prompt_names.keeper_antigravity_native_none []
    |> Result.map (fun note ->
      match String.trim note with
      | "" -> []
      | trimmed -> [ trimmed ])
  | Runtime_native_tools.Native_none
  | Runtime_native_tools.Native_read
  | Runtime_native_tools.Native_full -> Ok []
;;

(* A local framing limit is discovered before the prompt is sent. The
   owner of this attempt can reassemble only after the unsent claim has
   been released and the host mutex has been returned. *)
type local_fit =
  { reduce : unit -> bool
  ; mutable reduced : bool
  ; mutable released : bool
  }

let run_without_lifecycle
      ~local_fit
      ~response_clock
      ~continuation_channel
      ~on_guidance_prepared
      ~on_official_execution_ready
      ~on_input_never_sent
      ~input_started
      ~result_scope
      ~capacity_bytes
      ~unbounded_capacity_bytes
      ~input_limit
      ~force_fresh_retry
      ~input_source
      ~keeper_turn_ref
      ~input_speaker
      ~media_store
      ~argument_source
      ~official_task_reference
      ~composed_context
      ~accepts_image_input
      ~on_session_settled
      ~on_results_ready
      ~on_history_ready
      ~official_client_continuation
      ~retained_results
      ~required_native_posture
      ~runtime_id
      ~host
      ~configured_reasoning_effort
      ~keeper_name
      ~keeper_turn_id
      ~on_model_input_window_observation
      ~carried_front_seed
      ~librarian_front
      ~on_carried_front
      ~turn_start
      ~history_front
      ~pre_tool_rejects
      ~base_path
      ~goal
      ~goal_blocks
      ~system_prompt
      ~tools
      ~loading_plan
      ~initial_messages
      ~model_input_projection
      ~on_transmitted_model_input
      ~hooks
      ~context_injector
      ~context
      ~terminal_effect_state
      ~on_official_client_tool_boundary
      ~on_official_client_result_handoff
      ~on_native_tool_completion
      ~on_native_action
      ~on_usage_report
      ~on_tool_execution
      ~event_bus
      ~raw_trace
      ~on_event
      ~observe_effect_attempted
      ~observe_effect_unavailable
      ~observe_effect_quiet
      ~has_effect_attempted
      ~(config : Runtime_execution.acp_client)
  : (Runtime_agent.run_result, Agent_core.Error.t) result
  =
  (* Each local fit and provider overflow retry comes back through here.
     Recheck the original binding before touching its session or starting
     a child. A refusal after a sent prompt cannot undo that dispatch. *)
  let* () =
    Runtime_account_access.recheck_host host (Acp_client config.driver)
    |> Result.map_error Keeper_turn_account.account_refused
    |> Keeper_official_client_attempt.before_input
         ~input_started:!input_started ~on_input_never_sent
  in
  let native_client = Keeper_native_posture.acp config in
  let runtime_label = Keeper_native_posture.label native_client in
  let profile = Acp.profile_of_driver config.driver in
  let hooks = Option.value hooks ~default:Agent_core.Hooks.empty in
  let receipts =
    Option.map
      (fun notify ->
         Keeper_official_client_tool_receipts.create
           ~delivery:Keeper_official_client_tool_receipts.Immediate
           ~notify)
      on_tool_execution
  in
  let tool_hooks =
    match receipts with
    | None -> hooks
    | Some r -> Keeper_official_client_tool_receipts.hooks r hooks
  in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let* env =
    match Eio_context.get_env_opt () with
    | Some env -> Ok env
    | None -> Error (internal_error "Eio standard environment is not initialized for ACP runtime")
  in
  let* git_author_environment =
    Keeper_id.Keeper_name.of_string keeper_name
    |> Result.map Host.git_author_environment
    |> Result.map_error (config_error ~field:"keeper_name")
  in
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:5.0 in
  let owner_epoch = Session_store.process_epoch () in
  let* stored_session =
    Session_store.load_reconciled_for_runtime
      ~base_path
      ~keeper_name
      ~client_kind:Acp
      ~runtime_id
      ~current_owner_epoch:owner_epoch
      ~required_at:(Time_compat.now ())
  in
  let* claim_plan =
    Session_store.plan_claim ~expected:stored_session ~client_kind:Acp ~runtime_id
    |> Result.map_error Session_store.core_error_of_claim_error
  in
  let posture_source =
    Runtime_native_tools.posture_source_of_required required_native_posture
  in
  let* { Keeper_native_posture.posture = native_posture; sandbox_profile; _ } =
    Keeper_native_posture.resolve ~base_path ~keeper_name ~posture_source native_client
    |> Keeper_official_client_attempt.before_input
         ~input_started:!input_started ~on_input_never_sent
  in
  (* Built-in reads do not pass masc: their writers go on the session
     record before the turn runs (RFC a-turn-that-read-others-text-asks-before-acting-outward §3.5).
     The agent is given masc's server alone, so no declared server runs. *)
  let* () =
    Keeper_tool_entry.record_native_reads ~base_path ~input_source ~declared_servers:false
      native_posture
  in
  (* Before the session claim, so a refusal leaves no claim to settle. *)
  let* native_cwd =
    native_cwd_of_posture ~config_dir:(Env_config_core.masc_config_dir_opt ())
      ~temp_dir:(Filename.get_temp_dir_name ()) ~base_path ~keeper_name ~sandbox_profile
      ~driver:config.driver ~posture_source native_posture
  in
  let* skills_dirs =
    match native_posture with
    | Runtime_native_tools.Native_none -> Ok []
    | Runtime_native_tools.Native_read | Runtime_native_tools.Native_full ->
      declared_skills_dirs ~config_dir:(Env_config_core.masc_config_dir_opt ()) ~base_path
        config
  in
  (* The folders MASC's answer lets a [Native_read] host read. *)
  let* read_roots =
    match native_posture, native_cwd with
    | Runtime_native_tools.Native_read, Keeper_acp_pool.Keeper_folder dir ->
      List.fold_right
        (fun folder roots ->
           let* roots = roots in
           Acp.read_root_of_dir folder
           |> Result.map (fun root -> root :: roots)
           |> Result.map_error (config_error ~field:"acp.native_workspace"))
        (dir :: skills_dirs) (Ok [])
    | Runtime_native_tools.Native_read, Keeper_acp_pool.Isolated_per_spawn
    | ( (Runtime_native_tools.Native_none | Runtime_native_tools.Native_full)
      , (Keeper_acp_pool.Keeper_folder _ | Keeper_acp_pool.Isolated_per_spawn) ) -> Ok []
  in
  let* muse_home = muse_home_of_driver ~base_path ~keeper_name config.driver in
  let* posture_notes =
    native_posture_note ~driver:config.driver native_posture
    |> Result.map_error
         (Keeper_internal_error.guidance_preparation_unavailable
            ~field:Prompt_names.keeper_antigravity_native_none)
  in
  let* () = on_guidance_prepared () in
  let before_send =
    Keeper_request_source.before_fork_write input_source on_guidance_prepared
    |> Option.map (fun check () ->
        check ()
        |> Keeper_official_client_attempt.before_input
             ~input_started:!input_started ~on_input_never_sent) in
  let* () =
    match official_client_continuation with
    | None -> Ok ()
    | Some (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
      (* Refuse a different stored turn before invoking its hooks. The actual
         tool surface can be checked only after before_turn_params. *)
      Session_store.validate_continuation
        ~checkpoint ~expected:stored_session ~client_kind:Acp ~runtime_id
        ~tool_surface_sha256:checkpoint.tool_surface_sha256
      |> Result.map_error (fun (_ : string) ->
          Keeper_official_client_session_refusal.core_error
            Keeper_official_client_session_refusal.Gate_continuation_unresumable)
  in
  let* () =
    match official_task_reference with
    | None -> Ok ()
    | Some _ ->
      Error
        (Keeper_official_client_session_refusal.core_error
           Keeper_official_client_session_refusal.Task_reference_unsupported)
  in
  (* Run hooks once at the planned ordinal. The prepared surface, like the
     canonical context, can still require a fresh vendor session. *)
  let hook_turn_count = claim_plan.turn_count in
  let* goal_text, goal_images =
    match goal_blocks with
    | None -> Ok (goal, [])
    | Some blocks ->
      if accepts_image_input
      then
        Host.text_and_images_of_blocks
          ~media_store
          ~runtime_label
          ~field:"goal_blocks"
          blocks
      else
        Host.text_of_blocks ~runtime_label ~field:"goal_blocks" blocks
        |> Result.map (fun t -> t, [])
  in
  let* () =
    Runtime_official_client_tool.validate_image_inputs goal_images
    |> Result.map_error (config_error ~field:"goal_blocks")
  in
  let* prepared =
    Host.prepare_turn
      ~composed_context
      ~configured_reasoning_effort
      ~runtime_label
      ~keeper_name
      ~turn_count:hook_turn_count
      ~system_prompt
      ~tools
      ~initial_messages
      ~model_input_projection:None
      ~hooks:(Some hooks)
  in
  let* claim_plan, tool_surface_sha256 =
    reconcile_prepared_tools ?account_home:config.oauth_source ?continuation:official_client_continuation
      ~driver:config.driver ~native_posture ~claim_plan prepared
  in
  let initial_non_carried_count =
    List.length (List.filter is_non_carried_message initial_messages)
  in
  let before_turn_nudges =
    prepared.messages
    |> List.filter is_non_carried_message
    |> drop_prefix initial_non_carried_count
  in
  let snapshot_messages =
    List.filter Host.is_canonical_source_snapshot_message prepared.messages
  in
  let system_guard =
    Host.canonical_system_guard
      ~raw_system_prompt:prepared.system_prompt
      ~static_notes:posture_notes
      ~composed_context:prepared.composed_context
  in
  let snapshot_sha256 =
    Keeper_official_client_context_codec.canonical_source_sha256
      ~system_prompt:system_guard.guard_system_prompt
      ~messages:snapshot_messages
      ~rest:system_guard.guard_rest
  in
  let prepared =
    match posture_notes with
    | [] -> prepared
    | notes ->
      let system_prompt =
        (prepared.Host.system_prompt :: notes)
        |> List.filter (fun piece -> String.trim piece <> "")
        |> String.concat "\n\n"
        |> String.trim
      in
      { prepared with Host.system_prompt }
  in
  let* claim_plan =
    match official_client_continuation with
    | Some _ when Option.is_some claim_plan.previous_settlement ->
      Session_store.validate_unchanged_context ~expected:stored_session ~snapshot_sha256
      |> Result.map (fun () -> claim_plan)
      |> Result.map_error (fun reason ->
        Keeper_official_client_session_refusal.core_error
          (Session_store.gate_context_refusal reason))
    | Some _ | None ->
      let reconciled =
        Session_store.reconcile_context claim_plan ~expected:stored_session ~snapshot_sha256
      in
      (match claim_plan.previous_settlement, reconciled.previous_settlement with
       | Some { session_id; _ }, None ->
         Log.Keeper.info
           "acp: keeper=%s vendor session %s did not settle against current canonical history and system prompt; starting a fresh session"
           keeper_name
           session_id
       | Some _, Some _ | None, (Some _ | None) -> ());
      Ok reconciled
  in
  let turn_count = claim_plan.turn_count in
  let* (results : Keeper_acp_prompt.results) =
    retained_results prepared |> Result.map_error internal_error
  in
  let carrier = results.start_carrier in
  let planned_fresh_rollover =
    Option.is_none official_client_continuation
    &&
    match claim_plan.previous_settlement with
    | None -> false
    | Some { session_id; _ } ->
      force_fresh_retry
      || rollover_marker_matches ~base_path ~keeper_id:keeper_name ~runtime_id ~session_id
  in
  let is_resume = Option.is_some claim_plan.previous_settlement && not planned_fresh_rollover in
  let raw_prepared_messages = prepared.messages in
  (* Only history enters the range projection. Each cut reserves the
     results in the form that the same run will append afterwards. *)
  let reserved_bytes () =
    String.length prepared.system_prompt
    + String.length goal_text
    + Option.fold ~none:0 ~some:Host.measure_message_bytes
        (Keeper_client_tool_outbox.carrier_message carrier)
  in
  let finish messages =
    try Host.project_source model_input_projection messages with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error
        (internal_error
           (runtime_label ^ " model input projection raised: " ^ Printexc.to_string exn))
  in
  let sent_start = ref None in
  (* The capacity a start's range is cut to. [history_budget], when given, is
     the history the opening message may carry under the bytes its host keeps
     whole ([Keeper_acp_start_fit]); the window rule's capacity still bounds
     the range. The window reserve stays, so the range holds at most
     [history_budget] bytes under the measure the cut counts in. *)
  let project_start_messages ?history_budget ~prefer_handoff messages =
    let reserved_bytes = reserved_bytes () in
    let start_capacity_bytes =
      match history_budget with
      | None -> capacity_bytes
      | Some budget -> Int.min capacity_bytes (reserved_bytes + budget)
    in
    let start =
      hydrate_start_list
        ~appended_nudges:before_turn_nudges
        ~keepers_dir
        ~keeper_id:keeper_name
        ~prefer_handoff
        messages
    in
    let hydrated = start_list_messages start in
    let first_message =
      match start with
      | Start_from_turn _ -> Keeper_turn_history.front_first_message history_front
      | Start_from_handoff _ -> 0
    in
    (* The same list the host composes from, so atom positions agree. *)
    let source_messages = Runtime_model_input_tail_window.for_compaction_replay hydrated in
    let openings = Runtime_model_input_tail_window.openings_from ~first_message source_messages in
    let carried_front_seed =
      match Keeper_request_source.trace_id input_source with
      | None -> carried_front_seed
      | Some session_id ->
        seed_past_max_context
          ~keeper_name
          ~runtime_id
          ~session_id
          ~input_limit
          ~librarian_front
          ~turn_start
          ~openings
          carried_front_seed
    in
    let on_carried_front front ~transmitted_bytes ~sends_from =
      sent_start := Some { openings; sends_from };
      Option.iter (fun observe -> observe front ~transmitted_bytes ~sends_from) on_carried_front
    in
    Host.start_range_projection
      ~input_source
      ?argument_projection:
        (Option.bind argument_source (fun source ->
           Host.argument_projection source ~tools:prepared.tools ~history_prefix:[]))
      ~capacity_bytes:start_capacity_bytes
      ~unbounded_capacity_bytes
      ~reserved_bytes
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ~on_carried_front
      ~turn_start
      ~first_message
      ~base_path
      ~keeper_name
      ~runtime_id
      ~finish
      hydrated
  in
  let* messages =
    if is_resume
    then finish raw_prepared_messages
    else (
      let prefer_handoff =
        prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry
      in
      project_start_messages ~prefer_handoff raw_prepared_messages)
  in
  let prepared = { prepared with Host.messages } in
  let composed_context = prepared.composed_context in
  let goal_with_handoff =
    if not is_resume
    then goal_text
    else (
      match claim_plan.previous_settlement with
      | None -> goal_text
      | Some { session_id; _ } ->
        Keeper_turn_bridge.prepend_resume_handoff
          ~input_source
          ~base_path
          ~keeper_name
          ~client_kind:Acp
          ~runtime_id
          ~session_id
          ~goal:goal_text)
  in
  (* A resume carries only its delta. A fresh start cannot declare what it
     holds until the host has selected its system channel and the opening
     message has been fitted. Settlement uses the transmitted input below. *)
  let resume_prompt_opt, held_context =
    if is_resume
    then (
      let system_notice = system_guard.resume_system_notice in
      let held =
        Session_store.held_context_for_resume claim_plan ~expected:stored_session
        |> effective_held_for_resume ~resume_system_notice:system_notice
      in
      (* A notice or handoff can make only the resume too large. Keep its
         address decision separate in case the host needs a fresh start. *)
      let delivery =
        Keeper_acp_prompt.resume ~keeper_name ~driver:config.driver ~carrier:results.resume_carrier
          ~held ~system_notice ~goal:goal_with_handoff prepared
      in
      Some delivery.prompt, delivery.held_context)
    else None, []
  in
  let effective_effort =
    Acp.resolve_effective_effort
      ?turn_effort:prepared.reasoning_effort
      ?model_effort:config.effort
      ()
  in
  let effective_mode =
    Acp.resolve_mode_for_posture
      ~driver:config.driver
      ~posture:native_posture
      ~configured_mode:config.mode
  in
  let raw_trace_prompt = Option.value resume_prompt_opt ~default:goal_with_handoff in
  let raw_trace_run =
    Host.start_raw_trace
      ~keeper_name
      ~raw_trace
      ~prompt:raw_trace_prompt
      ~model:(Acp.model_selection_to_string config.model)
      ?reasoning_effort:(Option.map Llm_provider.Reasoning_effort.to_string effective_effort)
      ()
  in
  let terminal_error = ref None in
  let* dynamic_tools, result_producer =
    Host.dynamic_tools
      ~continuation_channel
      ~result_scope:(Some result_scope)
      ~base_path
      ~arrived_stimuli:(Host.arrived_stimuli_of_input_source input_source)
      ~content_transport:Runtime_official_client_tool.Mcp
      ~accepts_image_input
      ~tool_approval:None
      ~runtime_label
      ~keeper_name
      ~turn_count:hook_turn_count
      ~tools:prepared.tools
      ~loading_plan
      ~hooks:tool_hooks
      ~event_bus
      ~context_injector
      ~context
      ~terminal_effect_state
      ~terminal_error
      ~pre_tool_rejects
      ~raw_trace_run
      ?on_tool_boundary:on_official_client_tool_boundary
      ~on_result_handoff:on_official_client_result_handoff
      ()
    |> Result.map_error (fun err ->
      Host.finish_raw_error ~keeper_name raw_trace_run err;
      err)
  in
  let dynamic_tools =
    List.map
      (Keeper_official_client_attempt.fence_effect_capable_call ~observe_effect_attempted)
      dynamic_tools
  in
  let produced_results = ref None in
  let close_delivery_frontier () =
    if Option.is_none !produced_results
    then
      produced_results :=
        Option.map Keeper_client_tool_outbox.close_delivery_frontier result_producer
  in
  let natural_completion = ref false in
  let context_frontier : Session_store.context_frontier =
    { message_count = List.length snapshot_messages
    ; delivery = Session_store.Canonical_source_guard { snapshot_sha256 }
    ; acknowledged_turn = None
    ; held_context
    }
  in
  let* claimed_session =
    match
      Session_store.claim_with_context_frontier
        ~context_frontier:(Some context_frontier)
        ~base_path
        ~keeper_name
        ~expected:stored_session
        ~client_kind:Acp
        ~owner_epoch
        ~runtime_id
        ~tool_surface_sha256
        ~updated_at:(Time_compat.now ())
    with
    | Ok session -> Ok session
    | Error detail ->
      let err = internal_error ("ACP session claim failed: " ^ detail) in
      Host.finish_raw_error ~keeper_name raw_trace_run err;
      Error err
  in
  let session_state = ref claimed_session in
  let recovery_failure = ref Session_store.Transport_interrupted in
  let update_session label transition =
    match transition !session_state with
    | Ok next ->
      session_state := next;
      Ok ()
    | Error detail ->
      recovery_failure := Session_store.State_persistence_failed;
      Error (Printf.sprintf "ACP session %s failed: %s" label detail)
  in
  let settle_failed_claim detail =
    match Session_store.failure_disposition !recovery_failure with
    | Transient ->
      (match !session_state with
       | { phase = (Ready | Settled _ | Recovery_required _); _ } -> Ok ()
       | { phase = (Start _ | Active _ | Turn_inflight _); _ } as expected ->
         Session_store.release_transient
           ~base_path
           ~keeper_name
           ~expected
           ~failure:!recovery_failure
           ~released_at:(Time_compat.now ())
         |> Result.map (fun released -> session_state := released))
    | Ambiguous | Fatal ->
      (match !session_state with
       | { phase = (Ready | Settled _ | Recovery_required _); _ } -> Ok ()
       | { phase = (Start _ | Active _ | Turn_inflight _); _ } as expected ->
         Session_store.require_recovery
           ~base_path
           ~keeper_name
           ~expected
           ~failure:!recovery_failure
           ~detail
           ~required_at:(Time_compat.now ())
         |> Result.map (fun recovery -> session_state := recovery))
  in
  let started_at = Time_compat.now () in
  (* The point at which the host compacts during a turn, against the same limit
     the turn-end rollover reads. *)
  let agent_compaction =
    Option.map
      (fun threshold ->
         { Acp.limit_tokens = Llm_provider.Input_budget.to_int input_limit; threshold })
      (Runtime.agent_compaction_threshold_of_runtime_id runtime_id)
  in
  let key : Keeper_acp_pool.key =
    { keeper_name
    ; runtime_id
    ; tool_surface_sha256
    ; process_config_sha256 =
        process_config_sha256 ~native_posture ~skills_dirs ~agent_compaction config
    ; cwd = native_cwd
    ; dangerously_skip_permissions =
        (native_posture = Runtime_native_tools.Native_full)
    }
  in
  let blocks_of_prompt text =
    Acp.Text_block text
    :: List.map
         (fun (img : Runtime_official_client_tool.image_input) ->
            Acp.Image_block
              { mime_type = img.media_type; base64_data = img.base64_data })
         goal_images
  in
  let reduce_previous () =
    if not local_fit.reduced
       && Keeper_fork_laws.body_decision Local_limit (has_effect_attempted ()) = Fit_locally
       && local_fit.reduce ()
    then (local_fit.reduced <- true; true)
    else false
  in
  let fitted_start ~use_meta_append ~goal ~prefer_handoff ~whole =
    let* messages =
      match whole with
      | Some messages -> Ok messages
      | None -> project_start_messages ~prefer_handoff raw_prepared_messages
    in
    let project_within ~history_budget =
      project_start_messages ~history_budget ~prefer_handoff raw_prepared_messages
      |> Result.map_error (fun error ->
        if reserved_bytes () + history_budget < capacity_bytes
           && Keeper_context_overflow.is_size_refusal error
        then Keeper_acp_start_fit.Budget_refused
        else Keeper_acp_start_fit.Compose_failed error)
    in
    match
      Keeper_acp_prompt.start ~reduce_previous ~keeper_name ~driver:config.driver ~carrier
        ~use_meta_append ~started_at:(Time_compat.now ()) ~goal ~project_within
        { prepared with Host.messages }
    with
    | Ok { prompt; system_prompt_append; messages } -> Ok (prompt, system_prompt_append, messages)
    | Error (Keeper_acp_start_fit.Failed error) -> Error error
    | Error (Keeper_acp_start_fit.Over over) ->
      let err = Acp.Message_over_client_limit over in
      recovery_failure := recovery_failure_of_acp_error err;
      Error (acp_error_to_core_error err)
  in
  let build_fallback_start_prompt ~prefer_handoff ~use_meta_append () =
    (* Resume fallback must run the same canonical hydration + bounded Start
       range projection as a fresh Start, using plain [goal_text] without
       prepending a redundant resume handoff onto the full history. A
       rollover start prefers the handoff list, as a planned one does. *)
    fitted_start ~use_meta_append ~goal:goal_text ~prefer_handoff ~whole:None
  in
  let is_gate_continuation = Option.is_some official_client_continuation in
  let module Response = Keeper_official_client_attempt.Response_clock in
  let execute_with_entry (entry : pool_entry) ~persistent =
    let evict_or_close () =
      if persistent then evict_entry_if_same key entry else Acp.close entry.client
    in
    let setup_failure err =
      Response.record response_clock (Time_compat.now ());
      if should_evict_on_session_setup_error err then evict_or_close ();
      recovery_failure := recovery_failure_of_acp_error err;
      acp_error_to_core_error err
    in
    let close_session_best_effort sid =
      if (Acp.capabilities entry.client).close_session && Acp.is_alive entry.client
      then
        ignore
          (Acp.close_session ~timeout_s:1.5 entry.client ~session_id:sid
           : (unit, Acp.error) result)
    in
    run_serialized_turn
      ~mutex:entry.turn_mutex
      ~on_holder_exception:(fun () ->
        Atomic.set entry.in_flight false;
        evict_or_close ())
      (fun () ->
      Atomic.set entry.in_flight true;
      Fun.protect
        ~finally:(fun () ->
          entry.last_used_at <- Time_compat.now ();
          Atomic.set entry.in_flight false)
        (fun () ->
      let* () =
        if goal_images <> [] && not (Acp.capabilities entry.client).image_prompt
        then (
          recovery_failure := Session_store.Pre_dispatch_failed;
          Error
            (Agent_core.Error.Provider
               (Llm_provider.Error.ProviderReportedError
                  { provider = "acp"
                  ; error_type = Some "image_input_unsupported"
                  ; detail = Acp.image_input_unsupported_detail config.driver
                  })))
        else Ok ()
      in
      let caps = Acp.capabilities entry.client in
      let use_meta_append =
        profile.system_prompt_channel = Acp.Meta_antigravity_append
        && caps.antigravity_system_prompt_append
      in
      let open_fresh_session ~prompt_text:fresh_prompt ~system_prompt_append:sys_append ~msgs =
        let* session =
          Session.start entry.session ~close:close_session_best_effort ~open_session:(fun () ->
            Acp.new_session
              entry.client
              ~cwd:entry.acp_cwd
              ?before_send
              ?system_prompt_append:sys_append
              ~mcp_server:entry.mcp_server
              ~additional_directories:skills_dirs
              ~mode:effective_mode
              ~model:config.model
              ?effort:effective_effort
              ())
          |> Result.map_error setup_failure
        in
        Ok (session, false, fresh_prompt, msgs)
      in
      (* Establish, reconfigure, or resume the ACP session on the persistent child. *)
      let* session, resumed, active_prompt_text, transmitted_messages =
        if not is_resume
        then (
          let* start_prompt_text, sys_append, start_msgs =
            fitted_start ~use_meta_append ~goal:goal_with_handoff
              ~prefer_handoff:(prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry)
              ~whole:(Some prepared.messages)
          in
          open_fresh_session
            ~prompt_text:start_prompt_text
            ~system_prompt_append:sys_append
            ~msgs:start_msgs)
        else (
          let active_resume_prompt =
            Option.value resume_prompt_opt ~default:goal_with_handoff
          in
          match claim_plan.previous_settlement, Session.current entry.session with
          | Some { session_id; _ }, Some session
            when String.equal session_id (Session.info session).session_id ->
            let latest = Acp.latest_session_context entry.client ~session_id in
            Session.observe_latest session latest;
            (match
               rollover_before_resume
                 ~is_gate_continuation
                 ~threshold:(Runtime.context_rollover_threshold_of_runtime_id runtime_id)
                 ~input_limit
                 latest
             with
             | Some rollover ->
               compact_for_rollover
                 ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
                 ~keepers_dir
                 ~keeper_id:keeper_name
                 ~history_front
                 ~rollover
                 ~initial_messages
                 ();
               Log.Keeper.info
                 ~keeper_name
                 "ACP session %s reached the rollover threshold after its last turn \
                  settled (%d/%d tokens); compacted anchor and starting a fresh session"
                 session_id
                 rollover.used_tokens
                 rollover.limit_tokens;
               let* start_prompt, start_sys, start_msgs =
                 build_fallback_start_prompt ~prefer_handoff:true ~use_meta_append ()
               in
               open_fresh_session
                 ~prompt_text:start_prompt
                 ~system_prompt_append:start_sys
                 ~msgs:start_msgs
             | None ->
               let* () =
                 Session.reconfigure
                   entry.client
                   session
                   ~mode:effective_mode
                   ~model:config.model
                   ?effort:effective_effort
                   ()
                 |> Result.map_error setup_failure
               in
               Ok (session, true, active_resume_prompt, prepared.messages))
          | Some { session_id; _ }, _ ->
            Session.close_current entry.session ~close:close_session_best_effort;
            let resume_outcome =
              if caps.resume_session
              then (
                match
                  Acp.resume_session
                    entry.client
                    ~session_id
                    ~cwd:entry.acp_cwd
                    ~mcp_server:entry.mcp_server
                    ~additional_directories:skills_dirs
                    ~mode:effective_mode
                    ~model:config.model
                    ?effort:effective_effort
                    ()
                with
                | Ok info -> `Resumed info
                | Error (Acp.Rpc_error _ | Acp.Protocol_error _)
                  when caps.load_session && Acp.is_alive entry.client ->
                  (match
                     Acp.load_session
                       entry.client
                       ~session_id
                       ~cwd:entry.acp_cwd
                       ~mcp_server:entry.mcp_server
                       ~additional_directories:skills_dirs
                       ~mode:effective_mode
                       ~model:config.model
                       ?effort:effective_effort
                       ()
                   with
                   | Ok info -> `Resumed info
                   | Error err -> `Failed err)
                | Error
                    (( Acp.Invalid_config _
                     | Acp.Login_missing
                     | Acp.Spawn_refused _
                     | Acp.Protocol_error _
                     | Acp.Rpc_error _
                     | Acp.Host_turn_failed _
                     | Acp.Timeout _
                     | Acp.Process_exited _
                     | Acp.Client_closed
                     | Acp.Message_over_client_limit _ ) as err) ->
                  `Failed err)
              else if caps.load_session
              then (
                match
                  Acp.load_session
                    entry.client
                    ~session_id
                    ~cwd:entry.acp_cwd
                    ~mcp_server:entry.mcp_server
                    ~additional_directories:skills_dirs
                    ~mode:effective_mode
                    ~model:config.model
                    ?effort:effective_effort
                    ()
                with
                | Ok info -> `Resumed info
                | Error err -> `Failed err)
              else `Unsupported
            in
            (match resume_outcome with
             | `Resumed info ->
               let session = Session.resume entry.session info in
               Ok (session, true, active_resume_prompt, prepared.messages)
             | `Unsupported ->
               if is_gate_continuation
               then (
                 recovery_failure := Session_store.Pre_dispatch_failed;
                 Error
                   (Keeper_official_client_session_refusal.core_error
                      Keeper_official_client_session_refusal.Gate_continuation_unresumable))
               else (
                 let* fallback_prompt, fallback_sys, fallback_msgs =
                   build_fallback_start_prompt ~prefer_handoff:false ~use_meta_append ()
                 in
                 open_fresh_session
                   ~prompt_text:fallback_prompt
                   ~system_prompt_append:fallback_sys
                   ~msgs:fallback_msgs)
             | `Failed err ->
               let returned_at = Time_compat.now () in
               if should_evict_on_session_setup_error err then evict_or_close ();
               if is_gate_continuation
               then (
                 (* Gate continuation MUST bind strictly to its settled session;
                    never fall back to a fresh session and run effects there. *)
                 recovery_failure := Session_store.Pre_dispatch_failed;
                 Error
                   (Keeper_official_client_session_refusal.core_error
                      Keeper_official_client_session_refusal.Gate_continuation_unresumable))
               else if not (Acp.is_alive entry.client)
               then (
                 (* A resume failure followed by a fresh start is no
                    longer the turn's result. Adopt only the returned one. *)
                 Response.record response_clock returned_at;
                 recovery_failure := recovery_failure_of_acp_error err;
                 Error (acp_error_to_core_error err))
               else (
                 (* Child restarted or prior session gone: open a clean session with
                    bounded hydrated start prompt + system prompt so zero context is lost. *)
                 let* fallback_prompt, fallback_sys, fallback_msgs =
                   build_fallback_start_prompt ~prefer_handoff:false ~use_meta_append ()
                 in
                 open_fresh_session
                   ~prompt_text:fallback_prompt
                   ~system_prompt_append:fallback_sys
                   ~msgs:fallback_msgs))
          | None, _ ->
            let* start_prompt_text, sys_append, start_msgs =
              fitted_start ~use_meta_append ~goal:goal_with_handoff
                ~prefer_handoff:(prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry)
                ~whole:(Some prepared.messages)
            in
            open_fresh_session
              ~prompt_text:start_prompt_text
              ~system_prompt_append:sys_append
              ~msgs:start_msgs)
      in
      let session_info = Session.info session in
      let session_id = session_info.session_id in
      let effective_model =
        match session_info.current_model_id with
        | Some m when String.trim m <> "" -> m
        | Some _ | None -> Acp.model_selection_to_string config.model
      in
      let prompt_blocks = blocks_of_prompt active_prompt_text in
      (* [Acp.prompt] makes the same check, but only after the session is
         marked active and the input recorded as sent. A message the host
         would cut is refused here, before either (#41906). *)
      let* () =
        Acp.check_message_bytes
          config.driver
          ~message_bytes:(Acp.prompt_text_bytes prompt_blocks)
        |> Result.map_error (fun over ->
          ignore (reduce_previous () : bool);
          let err = Acp.Message_over_client_limit over in
          recovery_failure := recovery_failure_of_acp_error err;
          acp_error_to_core_error err)
      in
      let position =
        if resumed then Keeper_usage_resolution.Resumed else Keeper_usage_resolution.Fresh
      in
      let allowed_tool_names =
        List.map (fun (tool : Host.dynamic_tool) -> tool.name) dynamic_tools
      in
      let response_or_tool_activity = Atomic.make false in
      let stream =
        make_stream_projection
          ~driver:config.driver
          ~mcp_server_name:(Runtime_official_client_mcp_http.server_name entry.bridge)
          ~server_isolation:(Acp.mcp_server_isolation entry.client)
          ~keeper_name
          ~raw_trace_run
          ~model:effective_model
          ~session_id
          ~turn_count
          ~official_turn:hook_turn_count
          ~position
          ~native_posture
          ~allowed_tool_names
          ~receipts
          ~observe_effect_attempted
          ~observe_activity:(fun () -> Atomic.set response_or_tool_activity true)
          ~on_session_meta_updated:(Session.observe_metadata ~driver:config.driver session)
          ~on_native_action
          ~on_native_tool_completion
          ~on_usage_report
          ~on_event
      in
      let* () =
        update_session "active transition" (fun expected ->
          Session_store.mark_active
            ~base_path
            ~keeper_name
            ~expected
            ~session_id
            ~updated_at:(Time_compat.now ()))
        |> Result.map_error internal_error
      in
      let* () =
        update_session "turn-starting transition" (fun expected ->
          Session_store.mark_turn_starting
            ~base_path
            ~keeper_name
            ~expected
            ~session_id
            ~updated_at:(Time_compat.now ()))
        |> Result.map_error internal_error
      in
      let transmitted =
        if resumed then Host.Held_by_client_session
        else Host.Whole_input_transmitted transmitted_messages
      in
      let* () =
        match on_official_execution_ready () with
        | Ok () -> Ok ()
        | Error error ->
          if not !input_started then on_input_never_sent ();
          recovery_failure := Session_store.Pre_dispatch_failed;
          Error error
      in
      let record_input () =
        input_started := true;
        results.record_delivery transmitted;
        on_transmitted_model_input transmitted in
      let on_prompt_sent = match before_send with
        | None -> record_input (); None
        | Some _ -> Some record_input in
      (* Under Native_full, built-in CLI tools can perform side effects outside
         MASC's host handlers before a crash or timeout, so fence same-turn
         retry immediately prior to dispatch. *)
      (match native_posture with
       | Runtime_native_tools.Native_full -> observe_effect_unavailable ()
       | Runtime_native_tools.Native_none | Runtime_native_tools.Native_read -> ());
      Runtime_official_client_mcp_http.begin_turn entry.bridge;
      with_slot_lock entry.turn_slot_mutex (fun () ->
        entry.turn_slot :=
          Some
            { client = entry.client
            ; tools = dynamic_tools
            ; on_tool_started = stream.on_tool_started
            ; on_tool_finished = stream.on_tool_finished
            });
      let clear_slot () =
        with_slot_lock entry.turn_slot_mutex (fun () -> entry.turn_slot := None)
      in
      let permission_policy =
        Acp.permission_policy_of_posture
          ~mcp_server_name:(Runtime_official_client_mcp_http.server_name entry.bridge)
          ~allowed_tool_names
          ~read_roots
          native_posture
      in
      let host_stop_ref = ref None in
      let cancel_settled = ref false in
      (* A host stop discards the prompt's result; its compaction still decides
         what the settlement holds, and its count is what a kept session's next
         prompt compares with. *)
      let prompt_compaction = ref None in
      let prompt_context_used = ref None in
      let baseline_at_start = Session.baseline session in
      let is_gate_pause = function
        | Runtime_official_client_tool.Terminal_tool_boundary
            { outcome = Runtime_official_client_tool.Durable_stimulus_deferred; _ } -> true
        | Runtime_official_client_tool.Terminal_tool_boundary
            { outcome =
                ( Runtime_official_client_tool.Terminal_completed
                | Runtime_official_client_tool.Terminal_failed _ )
            ; _
            } -> false
      in
      let outcome =
        Fun.protect
          ~finally:clear_slot
          (fun () ->
            Watched_work.run
              (fun () ->
                let res =
                  Acp.prompt
                    entry.client
                    ?before_send
                    ?on_prompt_sent
                    ~session_id
                    ~blocks:prompt_blocks
                    ~permission_policy
                    ~on_event:(fun ev ->
                      if Option.is_none !host_stop_ref then stream.on_acp_event ev)
                    ?prior_context_used:(Session.prior_context_used baseline_at_start)
                    ()
                in
                let returned_at = Time_compat.now () in
                (match res with
                 | Ok prompt_res ->
                   prompt_compaction := Some prompt_res.Acp.context_compaction;
                   prompt_context_used := effective_context_used prompt_res.Acp.usage;
                   cancel_settled := true
                 | Error (Acp.Rpc_error _ | Acp.Host_turn_failed _) -> cancel_settled := true
                 | Error
                     ( Acp.Invalid_config _
                     | Acp.Login_missing
                     | Acp.Spawn_refused _
                     | Acp.Protocol_error _
                     | Acp.Timeout _
                     | Acp.Process_exited _
                     | Acp.Client_closed
                     | Acp.Message_over_client_limit _ ) -> ());
                `Runtime (returned_at, res))
              ~watcher:(fun () ->
                let stop = Runtime_official_client_mcp_http.await_host_stop entry.bridge in
                host_stop_ref := Some (Time_compat.now (), stop);
                clear_slot ();
                Acp.cancel entry.client ~session_id;
                if persistent && is_gate_pause stop && Acp.is_alive entry.client
                then Eio.Time.sleep clock 1.5;
                `Abort stop))
      in
      let outcome =
        match !host_stop_ref, outcome with
        | Some (stopped_at, stop), _ ->
          Response.record response_clock stopped_at;
          `Abort (stop, !cancel_settled)
        | None, `Abort stop -> `Abort (stop, false)
        | None, `Runtime (returned_at, res) ->
          Response.record response_clock returned_at;
          `Runtime res
      in
      match outcome with
      | `Abort (stop, prompt_settled) ->
        stream.finish ~stop_reason:Agent_core.Types.PauseTurn ~usage:None;
        (* Keep a live persistent child & session intact across a Gate pause
           ([Durable_stimulus_deferred]) only after Turn 1's cancelled
           [session/prompt] RPC actually settled on the wire, so
           [official_client_continuation] can resume the exact vendor session
           and its isolated workspace without in-flight prompt collisions or
           trailing frame bleed; evict on every other host-stop boundary or
           when cancellation does not settle within the grace window. *)
        let preserve_for_gate_continuation =
          persistent
          && prompt_settled
          && is_gate_pause stop
          && Acp.is_alive entry.client
        in
        if preserve_for_gate_continuation
        then Session.stopped session !prompt_context_used
        else evict_or_close ();
        Ok
          (`Stopped
              ( session_id
              , effective_model
              , transmitted
              , stop
              , Session.compaction_reading ~baseline_at_start !prompt_compaction
              , stream.observed_tool_calls () ))
      | `Runtime (Ok prompt_res) ->
        let final_usage = api_usage_of_acp_usage ~driver:config.driver prompt_res.usage in
        let stream_usage = if usage_is_nonzero final_usage then Some final_usage else None in
        stream.finish
          ~stop_reason:(stop_reason_of_acp_stop_reason prompt_res.stop_reason)
          ~usage:stream_usage;
        let cur_used = effective_context_used prompt_res.usage in
        Session.completed session cur_used;
        (* A compaction masc could not rule out counts as one: the session may
           hold the host's summary instead of what was sent, and sending the
           whole World State again is what keeps the next turn whole. *)
        let compacted =
          Session.settlement_clears_held
            ~keeper_name
            ~session_id:prompt_res.Acp.session_id
            (Session.compaction_reading
               ~baseline_at_start
               (Some prompt_res.Acp.context_compaction))
        in
        let rollover =
          rollover_of_usage
            ~threshold:(Runtime.context_rollover_threshold_of_runtime_id runtime_id)
            ~context_used:cur_used
            ~context_size:prompt_res.usage.context_size
            ~input_limit
        in
        (* A fresh session carried a range masc composed: write the agent's
           count for it, so the next start can read the size signal. The count
           is the one the rollover reads ([effective_context_used]): the window
           the agent holds after the turn, the range plus this turn's growth,
           which the next turn's input carries at least. [usage.inputTokens]
           is not used: ACP reports it per turn, summed over every model
           request (and, on Muse, over reviews and observers), so it is no one
           request's input. A resumed
           session sent no range, so its count describes nothing masc chose. *)
        (* No count, no write: an observation without usage would replace the
           count the ledger already holds for this pair. *)
        (match
           ( resumed
           , !sent_start
           , Keeper_request_source.trace_id input_source
           , cur_used )
         with
         | false, Some sent, Some session_id, Some used when used > 0 ->
           let observation =
             Keeper_model_input_ledger.Table.observe
               ~keeper_name
               ~runtime_id
               ~session_id
               ~openings:sent.openings
               ~request:
                 (ledger_request
                    ~system_prompt:prepared.system_prompt
                    ~tools:prepared.tools
                    sent)
               ~usage:
                 (Keeper_model_input_ledger.usage_of_counts
                    ~input_tokens:used
                    ~cache_read_input_tokens:None)
           in
           Log.Keeper.debug
             ~keeper_name
             "ACP model input ledger runtime=%s %s"
             runtime_id
             (Yojson.Safe.to_string
                (Keeper_model_input_ledger.observation_to_json observation))
         | true, (Some _ | None), (Some _ | None), (Some _ | None)
         | false, None, (Some _ | None), (Some _ | None)
         | false, Some _, None, (Some _ | None)
         | false, Some _, Some _, (Some _ | None) -> ());
        if Option.is_some rollover
        then (
          close_session_best_effort session_id;
          evict_or_close ());
        close_delivery_frontier ();
        Ok
          (`Completed
              ( prompt_res
              , effective_model
              , transmitted
              , resumed
              , compacted
              , rollover
              , stream.observed_tool_calls () ))
      | `Runtime (Error err) ->
        if persistent
        then (
          if should_evict_persistent_child_on_error err || not (Acp.is_alive entry.client)
          then evict_entry_if_same key entry)
        else Acp.close entry.client;
        let activity_observed =
          Atomic.get response_or_tool_activity || has_effect_attempted ()
        in
        (* A clean pre-activity context overflow RPC proves the vendor rejected
           the request before running any Native_full built-in effect, so
           [Observation_unavailable] can downgrade cleanly to [No_effect_observed]
           (never clearing [Effect_attempted]). *)
        (match err with
         | Acp.Rpc_error { refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ }
           when not activity_observed ->
           observe_effect_quiet ()
         | Acp.Invalid_config _
         | Acp.Login_missing
         | Acp.Spawn_refused _
         | Acp.Protocol_error _
         | Acp.Rpc_error
             { refusal =
                 ( None
                 | Some
                     ( Llm_provider.Retry.Signal_context_overflow _
                     | Llm_provider.Retry.Signal_request_body_too_large _
                     | Llm_provider.Retry.Signal_hard_quota _
                     | Llm_provider.Retry.Signal_rate_limited _
                     | Llm_provider.Retry.Signal_auth_error _
                     | Llm_provider.Retry.Signal_authorization_error _
                     | Llm_provider.Retry.Signal_provider_unavailable _ ) )
             ; _
             }
         | Acp.Host_turn_failed _
         | Acp.Timeout _
         | Acp.Process_exited _
         | Acp.Client_closed
         | Acp.Message_over_client_limit _ -> ());
        let failure, core_err =
          classify_prompt_error ~is_gate_continuation ~activity_observed err
        in
        recovery_failure := failure;
        Error core_err))
  in
  let pinned_tool_specs = List.map tool_spec dynamic_tools in
  let run_client () =
    (* The persistent start races a stop. Its initialization error is
       observed before reaping, and adopted only if that start wins. *)
    let initialization = Atomic.make None in
    let on_initialize_error error =
      Atomic.set initialization (Some (error, Time_compat.now ())) in
    let start_failure err =
      (match Atomic.get initialization with
       | Some (observed, at) when observed == err -> Response.record response_clock at
       | Some _ | None -> ());
      recovery_failure := recovery_failure_of_acp_error err;
      acp_error_to_core_error err
    in
    match Eio_context.get_root_switch_opt () with
    | Some root_sw when Eio_context.root_switch_on_current_domain () ->
      let* entry =
        acquire_persistent_entry
          ~on_initialize_error
          ~root_sw
          ~env
          ~proc_mgr
          ~clock
          ~key
          ~native_posture
          ~skills_dirs
          ~agent_compaction
          ~pinned_tool_specs
          ~git_author_environment
          ~muse_home
          ~config
        |> Result.map_error start_failure
      in
      execute_with_entry entry ~persistent:true
    | _ ->
      (* Standalone test / non-owner domain fallback: turn-scoped switch. *)
      Eio.Switch.run (fun sw ->
        let* acp_cwd =
          (match key.cwd with
           | Keeper_acp_pool.Isolated_per_spawn ->
             Acp.create_isolated_workspace ~sw ~prefix:("keeper-" ^ keeper_name) ()
           | Keeper_acp_pool.Keeper_folder dir -> Ok dir)
          |> Result.map_error (fun err ->
            recovery_failure := recovery_failure_of_acp_error err;
            acp_error_to_core_error err)
        in
        let turn_slot = ref None in
        let turn_slot_mutex = Stdlib.Mutex.create () in
        let bridge =
          start_mcp_bridge
            ~driver:config.driver
            ~keeper_name
            ~sw
            ~env
            ~pinned_tool_specs
            ~turn_slot
            ~turn_slot_mutex
        in
        let mcp_server = Acp.mcp_http_server_of_bridge bridge in
        let acp_config : Acp.config =
          { driver = config.driver
          ; cli_path = config.cli_path
          ; args = config.args
          ; strip_env = config.strip_env
          ; skills_dirs
          ; contributor_mode = config.contributor_mode
          ; start_effort = config.effort
          ; cwd = acp_cwd
          ; oauth_source = config.oauth_source
          ; dangerously_skip_permissions = key.dangerously_skip_permissions
          ; agent_compaction
          ; git_author_environment
          }
        in
        let* client =
          Acp.start
            ~on_initialize_error
            ~sw
            ~proc_mgr
            ~clock
            ~fs:(Eio.Stdenv.fs env)
            ~config:acp_config
            ~mcp_server
            ~native_posture
            ?muse_home
            ~remove_with_host:(folders_made_for_host key.cwd acp_cwd)
            ~on_host_event:(observe_host ~keeper_name)
            ()
          |> Result.map_error start_failure
        in
        let entry =
          { client
          ; bridge
          ; mcp_server
          ; acp_cwd
          ; turn_slot
          ; turn_slot_mutex
          ; turn_mutex = Eio.Mutex.create ()
          ; in_flight = Atomic.make false
          ; last_used_at = Time_compat.now ()
          ; session = Session.create ()
          ; stop_owner = ignore
          }
        in
        (* A turn-scoped child has no pool owner. Close stdin before
           the switch cancels its process daemon, including on an early
           session refusal. Some terminal paths have already closed it. *)
        Fun.protect
          ~finally:(fun () -> if Acp.is_alive client then Acp.close client)
          (fun () -> execute_with_entry entry ~persistent:false))
  in
  let stage_history ~tool_calls_json ~assistant_output ~usage_json ~after_append =
    match input_source, keeper_turn_ref with
    | Keeper_request_source.Keeper_history _, Some turn_ref ->
      on_history_ready
        (prepare_history_update
           ~keepers_dir
           ~keeper_name
           ~runtime_id
           ~turn_ref
           ~user_input:goal
           ~input_speaker
           ~tool_calls_json
           ~assistant_output
           ~usage_json
           ~created_at:(Time_compat.now ())
           ~after_append)
    | Keeper_request_source.Keeper_history _, None
    | Keeper_request_source.Sessionless _, (Some _ | None) -> ()
  in
  (* The exact range and receipt form sent by a fresh session can differ
     from the planned start or resume. Compaction invalidates either set. *)
  let settle ~session_id ~turn_id ~transmitted ~clear =
    let held_context =
      if clear
      then []
      else (
        match transmitted with
        | Host.Held_by_client_session -> held_context
        | Host.Whole_input_transmitted messages ->
          Host.start_held_context ~turn_observation:prepared.turn_observation
            ?composed_context messages)
    in
    Session_store.settle_holding ~held_context ~base_path ~keeper_name
      ~expected:!session_state ~session_id ~turn_id ~updated_at:(Time_compat.now ())
  in
  let turn_result =
    try
      match run_client () with
      | Error err -> Error err
      | Ok
          (`Stopped
              (session_id, effective_model, transmitted, stop, stopped_compaction, acp_tool_calls_json))
        ->
        let turn_id = provider_turn_identity ~session_id ~turn_count in
        let* () =
          update_session "host-stop turn identity" (fun expected ->
            Session_store.mark_turn_started
              ~base_path
              ~keeper_name
              ~expected
              ~session_id
              ~turn_id
              ~turn_count
              ~updated_at:(Time_compat.now ()))
          |> Result.map_error internal_error
        in
        let latency_ms =
          Int.of_float (Float.max 0.0 ((Time_compat.now () -. started_at) *. 1000.0))
        in
        let projected =
          Host.host_stop_result
            ~keeper_name
            ?keeper_turn_id
            ~runtime_id
            ~model:effective_model
            ~session_id
            ~turn_id
            ~provider_turn_ordinal:hook_turn_count
            ~turns_used:turn_count
            ~latency_ms:(Some latency_ms)
            ~request_context:None
            stop
        in
        let* () =
          match projected with
          | Error _ -> Ok ()
          | Ok result ->
            Host.invoke_turn_completion_hooks
              ~runtime_label
              ~keeper_name
              ~turn_count:hook_turn_count
              ~hooks
              result.response
        in
        recovery_failure := Session_store.State_persistence_failed;
        (* The same rule as a completed turn: a compaction the stopped prompt
           saw, or one masc cannot rule out, clears held_context. *)
        let compacted =
          Session.settlement_clears_held ~keeper_name ~session_id stopped_compaction
        in
        let* settled =
          settle ~session_id ~turn_id ~transmitted ~clear:compacted
          |> Result.map_error (fun detail ->
            internal_error ("ACP host-stop settlement failed: " ^ detail))
        in
        if planned_fresh_rollover || force_fresh_retry
        then clear_rollover_marker ~base_path ~keeper_id:keeper_name;
        session_state := settled;
        on_session_settled settled;
        (* Keep the tools of host-stopped turns in replay once accepted.
           These turns have no visible assistant text. *)
        (match projected with
         | Ok _ ->
           stage_history
             ~tool_calls_json:acp_tool_calls_json
             ~assistant_output:""
             ~usage_json:(`Assoc [])
             ~after_append:(fun () -> ())
         | Error _ -> ());
        projected
      | Ok
          (`Completed
              ( prompt_res
              , effective_model
              , transmitted
              , resumed
              , compacted
              , rollover
              , acp_tool_calls_json )) ->
        natural_completion := true;
        let session_id = prompt_res.session_id in
        let turn_id = provider_turn_identity ~session_id ~turn_count in
        let* () =
          update_session "turn identity transition" (fun expected ->
            Session_store.mark_turn_started
              ~base_path
              ~keeper_name
              ~expected
              ~session_id
              ~turn_id
              ~turn_count
              ~updated_at:(Time_compat.now ()))
          |> Result.map_error internal_error
        in
        recovery_failure := Session_store.Host_hook_failed;
        let* () =
          match !terminal_error with
          | None -> Ok ()
          | Some detail -> Error (internal_error detail)
        in
        let latency_ms =
          Int.of_float (Float.max 0.0 ((Time_compat.now () -. started_at) *. 1000.0))
        in
        let usage = api_usage_of_acp_usage ~driver:config.driver prompt_res.usage in
        (* The cache counts the stream report and the completion hook both
           carry. *)
        let reported_cache = reported_cache_usage_of_acp_usage prompt_res.usage in
        let nonzero_usage = usage_is_nonzero usage in
        log_usage_source ~keeper_name ~turn_id prompt_res.usage_source;
        (match on_usage_report with
         | Some report ->
           Option.iter
             report
             (client_usage_report
                ~driver:config.driver
                ~official_turn:hook_turn_count
                ~response_id:turn_id
                ~model:effective_model
                ~conversation_id:session_id
                ~position:
                  (if resumed
                   then Keeper_usage_resolution.Resumed
                   else Keeper_usage_resolution.Fresh)
                ~vendor_total_tokens:(Some prompt_res.usage.total_tokens)
                prompt_res.usage)
         | None -> ());
        let media_blocks =
          List.map
            (fun (media : Acp.media_output) ->
               Agent_core.Types.Image
                 { media_type = media.mime_type
                 ; source =
                     Llm_provider.Types.Base64
                       (Base64.encode_string media.data_bytes)
                 })
            prompt_res.media_outputs
        in
        let text_blocks =
          if String.equal prompt_res.text "" && media_blocks <> []
          then []
          else [ Agent_core.Types.Text prompt_res.text ]
        in
        let content =
          (if String.trim prompt_res.thought <> ""
           then
             [ Agent_core.Types.Thinking
                 { signature = None; content = prompt_res.thought }
             ]
           else [])
          @ text_blocks
          @ media_blocks
        in
        let response : Agent_core.Types.api_response =
          { id = turn_id
          ; model = effective_model
          ; unreadable_tool_uses = []
          ; stop_reason = stop_reason_of_acp_stop_reason prompt_res.stop_reason
          ; content
          ; usage = if nonzero_usage then Some usage else None
          ; telemetry =
              Some
                { Agent_core.Types.default_inference_telemetry with
                  request_latency_ms = Some latency_ms
                ; canonical_model_id = Some effective_model
                ; reported_cache_usage =
                    if nonzero_usage then Some reported_cache else None
                }
          }
        in
        let* () =
          Host.invoke_turn_completion_hooks
            ~runtime_label
            ~keeper_name
            ~turn_count:hook_turn_count
            ~hooks
            response
        in
        recovery_failure := Session_store.State_persistence_failed;
        let* settled =
          settle ~session_id ~turn_id ~transmitted ~clear:(compacted || Option.is_some rollover)
          |> Result.map_error (fun detail ->
            internal_error ("ACP session settlement failed: " ^ detail))
        in
        session_state := settled;
        on_session_settled settled;
        (* The host can still refuse the response after the vendor settled.
           Its resolution owns publication of this row and its compaction. *)
        (let usage_json =
           if nonzero_usage
           then
             `Assoc
               [ "input_tokens", `Int usage.Agent_core.Types.input_tokens
               ; "output_tokens", `Int usage.Agent_core.Types.output_tokens
               ; "cache_creation_input_tokens", `Int usage.Agent_core.Types.cache_creation_input_tokens
               ; "cache_read_input_tokens", `Int usage.Agent_core.Types.cache_read_input_tokens
               ; "total_tokens", `Int prompt_res.usage.total_tokens
               ]
           else `Assoc []
         in
         let after_append () =
           Option.iter
             (fun rollover ->
                compact_for_rollover
                  ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
                  ~keepers_dir
                  ~keeper_id:keeper_name
                  ~history_front
                  ~rollover
                  ~initial_messages
                  ())
             rollover
         in
         stage_history
           ~tool_calls_json:acp_tool_calls_json
           ~assistant_output:prompt_res.text
           ~usage_json
           ~after_append);
        (match rollover with
         | Some rollover ->
          record_rollover_marker ~base_path ~keeper_id:keeper_name ~runtime_id ~session_id;
          Log.Keeper.info
            ~keeper_name
            "ACP context occupancy reached the rollover threshold (%d/%d tokens); armed fresh session rollover"
            rollover.used_tokens
            rollover.limit_tokens
         | None ->
          if planned_fresh_rollover || force_fresh_retry
          then clear_rollover_marker ~base_path ~keeper_id:keeper_name);
        let capture =
          Runtime_observation.create_attempt_capture
            ~runtime_id ~keeper_name ?turn_id:keeper_turn_id ()
        in
        Runtime_observation.record_attempt_terminal
          capture
          ~model_id:effective_model
          ~latency_ms:(Some latency_ms)
          ~error:None;
        let runtime_observation =
          Runtime_observation.runtime_observation_of_capture
            ~selected_model:(Some effective_model)
            ~capture
            ~attempt_details_source:("acp_" ^ Acp.driver_to_string config.driver)
            ~agent_core_internal_runtime_allowed:false
            ~usage_scope:(usage_scope_of_driver config.driver)
            ?request_context:
              (held_context_of_usage prompt_res.usage)
            ()
        in
        Ok
          { Runtime_agent.response
          ; checkpoint = None
          ; session_id
          ; session_resumed = Some resumed
          ; turns = turn_count
          ; trace_ref = None
          ; run_validation = None
          ; runtime_observation = Some runtime_observation
          ; cooperative_boundary = None
          ; stop_reason = Completed { provider_turn_ordinal = hook_turn_count }
          }
    with
    | Eio.Cancel.Cancelled _ as exn ->
      let bt = Printexc.get_raw_backtrace () in
      recovery_failure :=
        (if Keeper_owner_signals.is_owner_cancel_reason exn
         then Session_store.Owner_stopped_turn
         else Session_store.Transport_interrupted);
      ignore (Eio.Cancel.protect (fun () -> settle_failed_claim "ACP turn cancelled"));
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error "ACP turn cancelled"));
      Printexc.raise_with_backtrace exn bt
    | exn when Keeper_owner_signals.is_owner_cancel_reason exn ->
      let bt = Printexc.get_raw_backtrace () in
      recovery_failure := Session_store.Owner_stopped_turn;
      ignore (Eio.Cancel.protect (fun () -> settle_failed_claim "ACP turn stopped by owner"));
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error "ACP turn stopped by owner"));
      Printexc.raise_with_backtrace exn bt
    | exn ->
      let bt = Printexc.get_raw_backtrace () in
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      let detail = "ACP turn raised unexpected exception: " ^ Printexc.to_string exn in
      recovery_failure := Session_store.Transport_interrupted;
      ignore (Eio.Cancel.protect (fun () -> settle_failed_claim detail));
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error detail));
      Printexc.raise_with_backtrace exn bt
  in
  let turn_result =
    let* result = turn_result in
    let produced = if !natural_completion then Option.to_list !produced_results else [] in
    on_results_ready
      (Some (Keeper_client_tool_outbox.pending_consumption (results.snapshot :: produced)));
    Ok result
  in
  match turn_result with
  | Ok result -> Ok (Host.finish_raw_success ~keeper_name raw_trace_run result)
  | Error original_error ->
    let original_detail = Agent_core.Error.to_string original_error in
    let final_error =
      match Eio.Cancel.protect (fun () -> settle_failed_claim original_detail) with
      | Ok () ->
        if local_fit.reduced && !recovery_failure = Session_store.Pre_dispatch_failed
        then local_fit.released <- true;
        original_error
      | Error recovery_detail ->
        internal_error
          (Printf.sprintf
             "ACP turn failed and recovery persistence also failed: original=%s recovery=%s"
             original_detail
             recovery_detail)
    in
    Eio.Cancel.protect (fun () ->
      Host.finish_raw_error ~keeper_name raw_trace_run final_error);
    Error final_error
;;

(* Named by what the refused attempt sent. A resumed session sent no range,
   and an uncapped start was refused by the agent alone: both are the
   provider's overflow against the declared limit. Only a start masc capped
   carries bytes it measured, and those bytes, never the cap, are what was
   observed. *)
let overflow_trigger ~input_limit ~previous_capacity ~refused_sent_bytes ~capacity =
  match refused_sent_bytes with
  | Some observed_bytes when previous_capacity <> unbounded_start_capacity_bytes ->
    Keeper_compaction.Explicit_hard_limit { capacity_bytes = capacity; observed_bytes }
  | Some _ | None ->
    Keeper_compaction.Provider_context_overflow
      { provider_limit_tokens = Some (Llm_provider.Input_budget.to_int input_limit) }
;;

let compact_once_for_overflow_with
      ?keep_ratio
      ~already_compacted
      ~keepers_dir
      ~keeper_id
      ~history_front
      ~input_limit
      ~previous_capacity
      ~refused_sent_bytes
      ~capacity
      ~initial_messages
      ()
  =
  if not !already_compacted
  then (
    (* The retry starts a fresh session ([force_fresh_retry]), so this shrinks
       the same list a rollover does. *)
    let trigger =
      overflow_trigger ~input_limit ~previous_capacity ~refused_sent_bytes ~capacity
    in
    match whole_history_for_compaction ~keeper_id ~history_front initial_messages with
    | None -> ()
    | Some history ->
      (match
         compact_next_start_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger ~history ()
       with
       | Ok outcome -> if run_compacted outcome then already_compacted := true
       | Error err ->
         Log.Keeper.warn
           ~keeper_name:keeper_id
           "ACP context overflow compaction skipped: %s"
           (Keeper_compaction.store_error_to_string err)))
;;

let compact_once_for_overflow
      ~already_compacted
      ~keepers_dir
      ~keeper_id
      ~input_limit
      ~previous_capacity
      ~refused_sent_bytes
      ~capacity
      ~initial_messages
  =
  compact_once_for_overflow_with
    ~already_compacted
    ~keepers_dir
    ~keeper_id
    ~history_front:Keeper_turn_history.starts_whole
    ~input_limit
    ~previous_capacity
    ~refused_sent_bytes
    ~capacity
    ~initial_messages
    ()
;;

let run
      ?continuation_channel
      ?(on_guidance_prepared = fun () -> Ok ())
      ?(on_official_execution_ready = fun () -> Ok ())
      ~input_limit
      ~input_source
      ~keeper_turn_ref
      ~input_speaker
      ~on_history_ready
      ~media_store
      ?argument_source
      ?on_memory_capacity_refusal
      ?fork_history
      ?official_task_reference
      ?composed_context
      ~accepts_image_input
      ?required_native_posture
      ?official_client_continuation
      ~runtime_id
      ~host
      ~configured_reasoning_effort
      ~keeper_name
      ?keeper_turn_id
      ~pre_tool_rejects
      ~base_path
      ~outbox_viewer
      ~read_retained_media
      ~goal
      ~goal_blocks
      ~system_prompt
      ~tools
      ?(loading_plan = Host.All_on_demand)
      ~initial_messages
      ~model_input_projection
      ~on_transmitted_model_input
      ~hooks
      ~context_injector
      ~context
      ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ?on_carried_front
      ~turn_start
      ~history_front
      ?on_official_client_tool_boundary
      ?(on_official_client_result_handoff = fun ~invocation:_ ~content:_ -> ())
      ?on_native_tool_completion
      ?on_native_action
      ?on_usage_report
      ?on_tool_execution
      ~event_bus
      ~raw_trace
      ~on_event
      ~config
      ()
  =
  (* Bytes of the start range the current attempt sent, measured by the host
     projection. A typed overflow halves what was really sent, not a size
     converted from tokens. [None] when the attempt resumed and sent no range. *)
  let sent_start_bytes = ref None in
  let on_carried_front front ~transmitted_bytes ~sends_from =
    sent_start_bytes := Some transmitted_bytes;
    Option.iter (fun observe -> observe front ~transmitted_bytes ~sends_from) on_carried_front
  in
  let min_reserve_bytes = String.length system_prompt + String.length goal in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let force_fresh_retry = ref false in
  let compacted_for_overflow = ref false in
  let retained_results =
    Keeper_acp_prompt.results_for_run ~base_path ~keeper_name
      ~viewer:outbox_viewer ~read_media:read_retained_media
  in
  Keeper_official_client_attempt.run
    ~event_bus
    ~keeper_name
    (fun ~result_scope
         { Keeper_official_client_attempt.on_session_settled
         ; on_results_ready
         ; response_clock
         ; effect_cell
         ; on_input_never_sent
         ; _
         } ->
       (* Spans local-fit and provider capacity retries of this candidate. *)
       let input_started = ref false in
       let observe_effect_attempted () =
         Keeper_official_client_attempt.Effect_cell.attempted effect_cell
       in
       let observe_effect_unavailable () =
         Keeper_official_client_attempt.Effect_cell.unobserved effect_cell
       in
       let observe_effect_quiet () =
         Keeper_official_client_attempt.Effect_cell.quiet effect_cell
       in
       let has_effect_attempted () =
         Keeper_official_client_attempt.Effect_cell.read effect_cell
         = Keeper_provider_attempt_effect.Effect_attempted
       in
       let same_run_retry_authorized () =
           if Option.is_some official_client_continuation
           then false
           else (
             match input_source with
             | Keeper_request_source.Sessionless _ -> false
             | Keeper_request_source.Keeper_history _ ->
               Keeper_official_client_attempt.Effect_cell.read effect_cell
               = Keeper_provider_attempt_effect.No_effect_observed)
       in
       Keeper_context_overflow.retry
         ?on_memory_capacity_refusal
         ~on_memory_retry:(fun () ->
           resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id ())
         ~starting_capacity:unbounded_start_capacity_bytes
         ~shrink_capacity:(fun ~capacity ~default_capacity ->
           match !sent_start_bytes with
           | Some sent when sent < capacity ->
             Keeper_context_overflow.default_shrink_capacity
               ~capacity:sent
           | Some _ | None -> default_capacity)
         ~same_run_retry_authorized
         ~shrink_admits_history:(fun ~capacity -> capacity > min_reserve_bytes)
         ~on_shrink_retry:
           (fun ~shrink_attempt ~previous_capacity ~capacity ->
              resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id ();
              evict_keeper_for_workspace ~base_path ~keeper_name;
              force_fresh_retry := true;
              compact_once_for_overflow_with
                ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
                ~already_compacted:compacted_for_overflow
                ~keepers_dir
                ~keeper_id:keeper_name
                ~history_front
                ~input_limit
                ~previous_capacity
                ~refused_sent_bytes:!sent_start_bytes
                ~capacity
                ~initial_messages
                ();
              Log.Keeper.warn
                ~keeper_name
                "ACP typed context overflow; shrinking start history on fresh session: attempt=%d previous_capacity_bytes=%d capacity_bytes=%d"
                shrink_attempt
                previous_capacity
                capacity)
         ~attempt:(fun ~capacity:capacity_bytes ->
           let send local_fit =
             sent_start_bytes := None;
             Keeper_official_client_attempt.Response_clock.restart response_clock;
             run_without_lifecycle
             ~local_fit
             ~response_clock
             ~continuation_channel
             ~on_guidance_prepared
             ~on_official_execution_ready
             ~on_input_never_sent
             ~input_started
             ~result_scope
             ~capacity_bytes
             ~unbounded_capacity_bytes:unbounded_start_capacity_bytes
             ~input_limit
             ~force_fresh_retry:!force_fresh_retry
             ~input_source
             ~keeper_turn_ref
             ~input_speaker
             ~media_store
             ~argument_source
             ~official_task_reference
             ~composed_context
             ~accepts_image_input
             ~on_session_settled
             ~on_results_ready
             ~on_history_ready
             ~official_client_continuation
             ~retained_results
             ~required_native_posture
             ~runtime_id
             ~host
             ~configured_reasoning_effort
             ~keeper_name
             ~keeper_turn_id
             ~on_model_input_window_observation
             ~carried_front_seed
             ~librarian_front
             ~on_carried_front:(Some on_carried_front)
             ~turn_start
             ~history_front
             ~pre_tool_rejects
             ~base_path
             ~goal
             ~goal_blocks
             ~system_prompt
             ~tools
             ~loading_plan
             ~initial_messages
             ~model_input_projection
             ~on_transmitted_model_input
             ~hooks
             ~context_injector
             ~context
             ~terminal_effect_state
             ~on_official_client_tool_boundary
             ~on_official_client_result_handoff
             ~on_native_tool_completion
             ~on_native_action
             ~on_usage_report
             ~on_tool_execution
             ~event_bus
             ~raw_trace
             ~on_event
             ~observe_effect_attempted
             ~observe_effect_unavailable
             ~observe_effect_quiet
             ~has_effect_attempted
             ~config
           in
           let reduce () =
             same_run_retry_authorized ()
             && Option.exists Keeper_request_tool_access.omit_previous fork_history
           in
           let fit = {reduce; reduced=false; released=false} in
           match send fit with
           | Error _ when Keeper_fork_laws.local_retry
               (same_run_retry_authorized ()) fit.reduced fit.released ->
             send {reduce=(fun () -> false); reduced=false; released=false}
           | (Ok _ | Error _) as outcome -> outcome)
         ())
;;

module For_testing = struct
  let observe_host = observe_host
  let prepare_history_update = prepare_history_update
  let acp_error_to_core_error = acp_error_to_core_error
  let should_evict_persistent_child_on_error = should_evict_persistent_child_on_error
  let native_cwd_of_posture = native_cwd_of_posture
  let declared_skills_dirs = declared_skills_dirs
  let recovery_failure_of_acp_error = recovery_failure_of_acp_error
  let classify_prompt_error = classify_prompt_error
  let api_usage_of_acp_usage = api_usage_of_acp_usage
  let usage_is_nonzero = usage_is_nonzero
  let effective_context_used = effective_context_used
  let held_context_of_usage = held_context_of_usage
  let stop_reason_of_acp_stop_reason = stop_reason_of_acp_stop_reason
  let effective_context_limit_tokens = effective_context_limit_tokens
  let rollover_of_usage ~context_used ~context_size ~input_limit ~threshold =
    Option.map
      (fun { used_tokens; limit_tokens } -> used_tokens, limit_tokens)
      (rollover_of_usage ~context_used ~context_size ~input_limit ~threshold)
  ;;

  let should_fence_tool_call_started = should_fence_tool_call_started
  let process_config_sha256 = process_config_sha256
  let rollover_threshold = rollover_threshold

  let rollover_before_resume ~is_gate_continuation ~threshold ~input_limit latest =
    Option.map
      (fun { used_tokens; limit_tokens } -> used_tokens, limit_tokens)
      (rollover_before_resume ~is_gate_continuation ~threshold ~input_limit latest)
  ;;
  let default_keep_ratio = default_keep_ratio
  let record_rollover_marker = record_rollover_marker
  let rollover_marker_matches = rollover_marker_matches
  let clear_rollover_marker = clear_rollover_marker
  let split_older_for_rollover = split_older_for_rollover

  type nonrec next_start = next_start

  let next_start_list = next_start_list

  type nonrec start_compaction = start_compaction =
    | Start_compacted
    | Nothing_new
    | Rows_kept_whole
    | History_cleared

  let run_compacted = run_compacted
  let compact_rows_after_summary = compact_rows_after_summary

  let compact_for_rollover ~keepers_dir ~keeper_id ~used_tokens ~limit_tokens ~initial_messages =
    compact_for_rollover
      ~keepers_dir
      ~keeper_id
      ~history_front:Keeper_turn_history.starts_whole
      ~rollover:{ used_tokens; limit_tokens }
      ~initial_messages
      ()
  ;;
  let prefer_handoff_for_start = prefer_handoff_for_start
  let start_unless_stopped = start_unless_stopped
  let hydrate_start_messages ?appended_nudges ~keepers_dir ~keeper_id ~prefer_handoff messages =
    start_list_messages
      (hydrate_start_list ?appended_nudges ~keepers_dir ~keeper_id ~prefer_handoff messages)
  ;;
  let compact_once_for_overflow = compact_once_for_overflow
  let overflow_trigger = overflow_trigger

  let project_stream_for_testing
        ?(server_isolation = Acp.Shared_or_multi_server)
        ?official_turn
        ?(position = Keeper_usage_resolution.Fresh)
        ?on_effect_attempted
        ?on_native_action
        ?on_native_tool_completion
        ?on_usage_report
        ?on_tool_execution
        ?on_event
        ~driver
        ~mcp_server_name
        ~model
        ~session_id
        ~turn_count
        ~native_posture
        ~allowed_tool_names
        ()
    =
    let receipts =
      Option.map
        (fun notify ->
           Keeper_official_client_tool_receipts.create
             ~delivery:Keeper_official_client_tool_receipts.Immediate
             ~notify)
        on_tool_execution
    in
    let stream =
      make_stream_projection
        ~driver
        ~mcp_server_name
        ~server_isolation
        ~keeper_name:"test-keeper"
        ~raw_trace_run:None
        ~model
        ~session_id
        ~turn_count
        ~official_turn:(Option.value official_turn ~default:turn_count)
        ~position
        ~native_posture
        ~allowed_tool_names
        ~receipts
        ~observe_effect_attempted:(Option.value on_effect_attempted ~default:ignore)
        ~observe_activity:ignore
        ~on_session_meta_updated:ignore
        ~on_native_action
        ~on_native_tool_completion
        ~on_usage_report
        ~on_event
    in
    ( stream.on_acp_event
    , stream.on_tool_started
    , stream.on_tool_finished
    , stream.finish
    , stream.observed_tool_calls )
  ;;

  let reconcile_prepared_tools = reconcile_prepared_tools

  let start_mcp_bridge_for_specs ~driver ~keeper_name ~sw ~env ~pinned_tool_specs =
    let turn_slot = ref None in
    let turn_slot_mutex = Stdlib.Mutex.create () in
    start_mcp_bridge ~driver ~keeper_name ~sw ~env ~pinned_tool_specs ~turn_slot ~turn_slot_mutex
  ;;

  let native_posture_note = native_posture_note

  let run_serialized_turn = run_serialized_turn

end
