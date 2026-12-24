(** Server_dashboard_http — Dashboard HTTP handlers (facade). *)

include Server_dashboard_http_runtime_info
open Server_utils

(** Read the resolved-history page bounds. [?limit=<rows>] caps the returned
    decisions and [?window=<minutes>] caps how far back they may be dated.
    Both are clamped by the approval queue, which owns the bounds; the clamp
    here only keeps a hostile query from allocating before that. [offset] and
    [status_filter] used to be parsed and cache-keyed here while the projection
    discarded them, which fragmented the cache across keys that computed
    identical payloads — they are gone rather than silently ignored. *)
let gate_page_bounds request =
  let limit =
    int_query_param
      request
      "limit"
      ~default:Keeper_approval.Audit.recent_resolved_history_limit
    |> clamp ~min_v:1 ~max_v:Keeper_approval.Audit.recent_resolved_max_limit
  in
  let window_minutes =
    int_query_param
      request
      "window"
      ~default:Keeper_approval.Audit.recent_resolved_default_window_minutes
    |> clamp
         ~min_v:Keeper_approval.Audit.recent_resolved_min_window_minutes
         ~max_v:Keeper_approval.Audit.recent_resolved_max_window_minutes
  in
  limit, window_minutes
;;

let scoped_gate_http_json request ~base_path ~keepers ~decides ~principal =
  let limit, window_minutes = gate_page_bounds request in
  Dashboard_gate.scoped_json ~base_path ~keepers ~decides ~principal ~limit ~window_minutes
;;

(* Both the HTTP/1 router and the H2 gateway serve this projection, and the H2
   registration carries a comment requiring the two to stay identical. Caching
   at each call site would have been two copies of the policy and the first
   chance for them to drift, so the cache lives with the projection and both
   routes call this.

   The route was offloaded but uncached, so every dashboard read re-ran the
   schedule scan every time: measured 272 ms cold and 204 ms warm for a 96 KB
   response, the second pass no cheaper than the first. Its sibling
   (tool-quality) already pairs the offload with the cache;
   this one only ever had half the pair.

   [live_cache_ttl_s] is the 30 s tier documented for "frequently-changing data
   such as active keeper state" — schedule state belongs there rather than in
   the 120 s projection tier. The key is base_path and [active_only]: the fleet
   list and the active-only list the Dashboard calendar reads are each one
   entry per workspace. Target-scoped pages, cursor pages and exact lookups
   bypass this cache below. [name] is the pool work's label: the two lists
   differ in rows built (20 against up to 200), so each keeps its own. *)
let scheduled_automation_cached_payload ~name ~active_only ~(config : Workspace.config) :
  Dashboard_cache.cached_payload
  =
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    (Server_dashboard_http_core_cache.scheduled_automation_cache_key
       ~base_path:config.base_path
       ~active_only)
    ~ttl:Server_dashboard_http_core_cache.live_cache_ttl_s
    (Pool_work.cpu ~name (fun () ->
      Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
        ~active_only
        config))
;;

let dashboard_scheduled_automation_http_json ~config =
  (scheduled_automation_cached_payload ~name:__FUNCTION__ ~active_only:false ~config).json
;;

type scheduled_automation_http_response =
  | Scheduled_automation_payload of Dashboard_cache.cached_payload
  | Scheduled_automation_json of Yojson.Safe.t

let dashboard_scheduled_automation_query_http_response
  ~(config : Workspace.config)
  (request : Httpun.Request.t)
  : scheduled_automation_http_response
  =
  match Server_utils.query_param request "schedule_id" with
  | None ->
    let active_only =
      Server_utils.bool_query_param request "active_only" ~default:false
    in
    (* A target selector and a cursor bypass the shared cache the same way the
       exact lookup does: a client-controlled value in a cache key is a key per
       caller. [active_only] has two values, so both of its lists are cached. *)
    (match Server_utils.query_param request "payload_target",
           Server_utils.query_param request "cursor" with
     | None, None ->
       Scheduled_automation_payload
         (scheduled_automation_cached_payload
            ~name:(if active_only then "dashboard_active_schedules_http_json" else "dashboard_scheduled_automation_http_json")
            ~active_only
            ~config)
     | payload_target, cursor ->
       Scheduled_automation_json
         (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
              ?payload_target ~active_only ?cursor
              config)))
  | Some schedule_id ->
    Scheduled_automation_json
      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         Server_dashboard_schedule_projection.scheduled_automation_exact_lookup_json
           config
           (* NDT-OK: the request boundary is where wall-clock enters, so the
              projection stays a pure function of (state, now). *)
           ~now:(Unix.gettimeofday ())
           ~schedule_id))
;;

let dashboard_scheduled_automation_query_http_json
  ~(config : Workspace.config)
  (request : Httpun.Request.t)
  : Yojson.Safe.t
  =
  match dashboard_scheduled_automation_query_http_response ~config request with
  | Scheduled_automation_payload payload -> payload.json
  | Scheduled_automation_json json -> json
;;

type approval_resolve_http_error =
  | Bad_request of string
  | Gone of Keeper_approval_queue.resolve_error
  | Unavailable of Keeper_approval_queue.resolve_error

let approval_resolve_decision_field = "decision"
let approval_resolve_reason_field = "reason"
let approval_resolve_approve_name = "approve"
let approval_resolve_reject_name = "reject"
let approval_resolve_decision_required_message = "decision is required"
let approval_resolve_decision_invalid_message = "decision must be 'approve' or 'reject'"
let approval_resolve_reject_reason_required_message =
  "reason is required when decision is 'reject'"

type approval_resolve_decision =
  | Approval_resolve_approve
  | Approval_resolve_reject of string

let approval_resolve_decision_name = function
  | Approval_resolve_approve -> approval_resolve_approve_name
  | Approval_resolve_reject _ -> approval_resolve_reject_name
;;

let approval_resolve_decision_to_queue_decision = function
  | Approval_resolve_approve -> Keeper_approval_queue_rules_types.Decision.Approve
  | Approval_resolve_reject reason -> Keeper_approval_queue_rules_types.Decision.Reject reason
;;

let approval_resolve_decision_of_json args =
  match Safe_ops.json_string_opt approval_resolve_decision_field args with
  | None -> Error (Bad_request approval_resolve_decision_required_message)
  | Some raw ->
    (match raw |> String.trim |> String.lowercase_ascii with
     | name when String.equal name approval_resolve_approve_name ->
       Ok Approval_resolve_approve
     | name when String.equal name approval_resolve_reject_name ->
       (* A refusal the keeper cannot read is a refusal it cannot answer:
          polisher spent 20+ turns re-sending echo ok against the constant
          "dashboard rejected approval" because nothing said what was
          missing. An absent reason is a bad request, not a default. *)
       (match
          Safe_ops.json_string_opt approval_resolve_reason_field args
          |> Option.map String.trim
        with
        | None | Some "" ->
          Error (Bad_request approval_resolve_reject_reason_required_message)
        | Some reason -> Ok (Approval_resolve_reject reason))
     | _ -> Error (Bad_request approval_resolve_decision_invalid_message))
;;

let approval_resolve_http_error_to_string = function
  | Bad_request msg -> msg
  | Gone err -> Keeper_approval_queue.resolve_error_to_string err
  | Unavailable err -> Keeper_approval_queue.resolve_error_to_string err
;;

let dashboard_gate_resolve_http_json ?workspace_config ~base_path ~reviewer ~(args : Yojson.Safe.t) ()
  : (Yojson.Safe.t, approval_resolve_http_error) result
  =
  let admitted =
    match workspace_config with
    | None ->
      (match args with
       | `Assoc fields when List.mem_assoc "expected_workspace" fields ->
         Error (Bad_request "workspace precondition cannot be verified")
       | _ -> Ok args)
    | Some config ->
      (match Workspace.validate_expected_workspace ~config args with
       | Ok args -> Ok args
       | Error error ->
         Error (Bad_request (Workspace.expected_workspace_error_message error)))
  in
  match admitted with
  | Error _ as error -> error
  | Ok args ->
  match Safe_ops.json_string_opt "id" args with
  | None -> Error (Bad_request "id is required")
  | Some id ->
    let remember_rule =
      Safe_ops.json_bool_opt "remember_rule" args |> Option.value ~default:false
    in
    let rule_expires_at =
      if not remember_rule then Ok None
      else
        match Yojson.Safe.Util.member "rule_expires_at" args with
        | `Null -> Ok None
        | (`Int _ | `Float _) ->
          (match Safe_ops.json_float_opt "rule_expires_at" args with
           | Some value when Float.is_finite value -> Ok (Some value)
           | Some _ | None ->
             Error (Bad_request "rule_expires_at must be a finite number or null"))
        | `Intlit raw ->
          (match float_of_string_opt raw with
           | Some value when Float.is_finite value -> Ok (Some value)
           | Some _ | None ->
             Error (Bad_request "rule_expires_at must be a finite number or null"))
        | `Bool _ | `String _ | `Assoc _ | `List _ ->
          Error (Bad_request "rule_expires_at must be a finite number or null")
    in
    (* A missing [decision] field must not default to approve — this
       resolves a pending HITL approval, so an omitted/malformed decision is a
       bad request, not a silent grant. Mirrors the [id]-required check above. *)
    (* Carry the canonical name alongside the decision so the success response
       echoes what was applied without re-matching [approval_decision] (whose
       [Edit] arm is never produced here). *)
    match rule_expires_at with
    | Error _ as error -> error
    | Ok rule_expires_at ->
    (match approval_resolve_decision_of_json args with
     | Error _ as err -> err
     | Ok decision ->
       let decision_name = approval_resolve_decision_name decision in
       let decision = approval_resolve_decision_to_queue_decision decision in
       (match
          Keeper_approval_queue.resolve_as_reviewer
            ~base_path
            ~id
            ~decision
            ~reviewer
            ~remember_rule
            ?rule_expires_at
            ()
        with
        | Ok result ->
          Ok
            (`Assoc
                [ "ok", `Bool true
                ; "id", `String id
                ; "decision", `String decision_name
                ; ( "rule_id"
                  , match result.remembered_rule with
                    | Some rule -> `String rule.id
                    | None -> `Null )
                ; ( "rule_expires_at"
                  , match result.remembered_rule with
                    | Some { expires_at = Some expires_at; _ } -> `Float expires_at
                    | Some { expires_at = None; _ } | None -> `Null )
                ; ( "audit_receipts"
                  , `List
                      (List.map
                         Keeper_approval.Audit.receipt_to_yojson
                         result.audit_receipts) )
                ])
        | Error (Keeper_approval_queue.Human_resolution_required _ as err) ->
          Error (Bad_request (Keeper_approval_queue.resolve_error_to_string err))
        | Error (Keeper_approval_queue.Delivery_failed _ as err) ->
          Error (Unavailable err)
        | Error (Keeper_approval_queue.Persistence_failed _ as err) ->
          Error (Unavailable err)
        | Error
            (( Keeper_approval_queue.Not_found _
             | Keeper_approval_queue.Already_resolved _ ) as err) ->
          Error (Gone err)))
;;

let dashboard_gate_retry_http_json ~workspace_config ~base_path ~requested_by ~(args : Yojson.Safe.t) =
  let open Result.Syntax in
  let* args =
    match Workspace.validate_expected_workspace ~config:workspace_config args with
    | Ok args -> Ok args
    | Error error -> Error (Workspace.expected_workspace_error_message error)
  in
  let* fields =
    match args with
    | `Assoc fields -> Ok fields
    | _ -> Error "retry request must be an object"
  in
  let allowed =
    [ "id"
    ; "input_hash"
    ; "sequence"
    ; "exact_attempt"
    ; "summary_attempt_disposition"
    ]
  in
  let rec duplicate seen = function
    | [] -> None
    | (key, _) :: rest ->
      if List.mem key seen then Some key else duplicate (key :: seen) rest
  in
  let* () =
    match duplicate [] fields with
    | Some field -> Error ("retry request contains duplicate field " ^ field)
    | None ->
      (match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
       | Some (field, _) ->
         Error ("retry request contains unsupported field " ^ field)
       | None -> Ok ())
  in
  let required field =
    match List.assoc_opt field fields with
    | Some value -> Ok value
    | None -> Error ("retry request." ^ field ^ " is required")
  in
  let* id_json = required "id" in
  let* id =
    match id_json with
    | `String value when String.trim value <> "" -> Ok value
    | _ -> Error "retry request.id must be a non-blank string"
  in
  let* input_hash_json = required "input_hash" in
  let* expected_input_hash =
    match input_hash_json with
    | `String value when Keeper_approval_queue_rules_types.is_lowercase_sha256 value ->
      Ok value
    | _ -> Error "retry request.input_hash must be a lowercase SHA-256"
  in
  let* sequence_json = required "sequence" in
  let* expected_sequence =
    match sequence_json with
    | `Int value when value > 0 -> Ok value
    | _ -> Error "retry request.sequence must be a positive integer"
  in
  let* exact_attempt_json = required "exact_attempt" in
  let* expected_exact_attempt =
    Keeper_approval_queue_rules_types.exact_attempt_state_of_yojson_with_error
      exact_attempt_json
  in
  let* disposition_json = required "summary_attempt_disposition" in
  let* expected_disposition =
    Keeper_approval_queue_rules_types.summary_attempt_disposition_of_yojson_with_error
      disposition_json
  in
  let* () =
    match expected_disposition with
    | Keeper_approval_queue_rules_types.Summary_attempt_identity_unbound
    | Keeper_approval_queue_rules_types.Summary_attempt_persistence_uncertain ->
      Ok ()
    | Keeper_approval_queue_rules_types.Summary_attempt_pre_worker_unavailable _ ->
      Ok ()
    | Keeper_approval_queue_rules_types.Summary_attempt_ready
    | Keeper_approval_queue_rules_types.Summary_attempt_in_flight
    | Keeper_approval_queue_rules_types.Summary_attempt_settled -> Error "retry request disposition is not operator-rearmable"
  in
  match
    Keeper_gate.retry_blocked_auto_judge
      ~base_path
      ~requested_by
      ~expected_input_hash
      ~expected_sequence
      ~expected_exact_attempt
      ~expected_disposition
      id
  with
  | Error _ as error -> error
  | Ok () -> Ok (`Assoc [ "ok", `Bool true; "id", `String id ])
;;

let dashboard_gate_rule_delete_http_json
      ~base_path
      ~deleted_by
      ~(args : Yojson.Safe.t)
  : (Yojson.Safe.t, string) result
  =
  match Safe_ops.json_string_opt "id" args with
  | None -> Error "id is required"
  | Some id ->
    (match Keeper_approval_queue_rules.delete_rule ~base_path ~id () with
     | Ok deleted ->
         let audit_receipt =
           Keeper_approval.Audit.record_rule_deleted
             ~base_path
             ~deleted_by
             deleted
         in
         Ok
           (`Assoc
               [ "ok", `Bool true
               ; "id", `String deleted.id
               ; "audit", Keeper_approval.Audit.receipt_to_yojson audit_receipt
               ])
       | Error error ->
         Error (Keeper_approval_queue_rules_types.rule_store_error_to_string error))
;;

let dashboard_schedule_prune_http_json
      ~config
      ~operator_name
  : (Yojson.Safe.t, string) result
  =
  Server_dashboard_http_schedule_actions.prune_http_json
    ~config
    ~operator_name
;;

let install_goal_projection_observer () =
  Atomic.set Workspace_hooks.on_goal_projection_mutation_fn (fun ~base_path ->
    Server_dashboard_http_core_cache.invalidate_planning_projections ~base_path ();
    Goal_projection_broadcast.changed ();
    (* The Dashboard's planning read, the goals awaiting confirmation among
       them, follows this dataset. Like [changed], it reaches the observer
       sessions only: this runs under the writer's lock. *)
    Workspace_dataset_event.announce_to_observer_sessions
      Workspace_dataset_event.Goals)
;;

(* Composite keeper JSON, goal collect_* helpers, and error taxonomy are
   extracted to [Server_dashboard_http_composite_enrich] (godfile decomp). *)
include Server_dashboard_http_composite_enrich

let explicit_operator_actor ~authorized_actor request =
  match Server_auth_context.current () with
  | Some (_ : Server_auth_context.caller_context) -> Ok authorized_actor
  | None ->
    (match
       Server_auth.auth_token_from_request request,
       Server_auth.request_actor_hint request
     with
     | None, None -> Error "operator request actor is required"
     | None, Some _
     | Some _, None
     | Some _, Some _ -> Ok authorized_actor)
;;

let legacy_operator_keeper_caller () =
  match
    Runtime_account_access.keeper_access_environment (),
    Server_auth.request_credential_standing ()
  with
  | Runtime_account_access.Test_operator_access, Server_auth.Operator_credential ->
    Keeper_access.Operator_keeper_turn
  | ( ( Runtime_account_access.Test_operator_access
      | Runtime_account_access.Multi_account_zone _
      | Runtime_account_access.No_keeper_access )
    , ( Server_auth.Operator_credential
      | Server_auth.Agent_credential
      | Server_auth.Player_credential
      | Server_auth.No_credential ) ) ->
    Keeper_access.Unresolved_turn
;;

let operator_control_context ~keeper_caller ~state ~sw ~clock ~config ~agent_name
    : _ Operator_control.context
  =
  { config
  ; agent_name
  ; sw
  ; clock
  ; proc_mgr = state.Mcp_server.proc_mgr
  ; net = state.Mcp_server.net
  ; delegated_dispatch =
      Some
        (Keeper_tool_boundary.delegated_dispatch
           ~keeper_caller
           ~config
           ~agent_name
           ~sw
           ~clock
           ~proc_mgr:state.Mcp_server.proc_mgr
           ~net:state.Mcp_server.net
           ~publication_recovery_provider:
             (Mcp_server.publication_recovery_availability_provider state)
           ())
  ; mcp_session_id = None
  }
;;

let operator_digest_http_json ~state ~clock ~actor =
  let config = (Mcp_server.workspace_scope state).config in
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       Eio.Switch.run (fun sw ->
         let context : _ Operator_control.context =
           { config
           ; agent_name = Option.value ~default:"dashboard" actor
           ; sw
           ; clock
           ; proc_mgr = state.Mcp_server.proc_mgr
           ; net = None
           ; delegated_dispatch = None
           ; mcp_session_id = None
           }
         in
         Operator_control.digest_json ?actor context)))
;;

let operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor =
  let agent_name =
    match actor with
    | Operator_control.Actor_name name | Operator_control.Browser_operator name -> name
  in
  let workspace_scope = Mcp_server.workspace_scope state in
  operator_control_context
    ~keeper_caller ~state ~sw ~clock ~config:workspace_scope.config ~agent_name
;;

let operator_actor_of_caller (caller : Auth_gate.authenticated) =
  match caller.principal with
  | Authz_types.Principal.Human id ->
    let name = Authz_types.User_id.to_string id in
    (match caller.binding with
     | Auth_gate.Session _ ->
       (match caller.role with
        | Masc_domain.Admin -> Operator_control.Browser_operator name
        | Masc_domain.Worker | Masc_domain.Player ->
          Operator_control.Actor_name name)
     | Auth_gate.Pat _ | Auth_gate.Service_credential _ | Auth_gate.Player_credential _ ->
       Operator_control.Actor_name name)
  | Authz_types.Principal.Service id ->
    Operator_control.Actor_name (Authz_types.Service_id.to_string id)
;;

let operator_action_for_caller_http_json ~state ~sw ~clock ~caller ~args =
  let actor = operator_actor_of_caller caller in
  let keeper_caller = Keeper_access.Caller caller in
  let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
  Operator_control.action_json ~actor ctx args
;;

let operator_action_http_json ?keeper_caller ~state ~sw ~clock ~authorized_actor request ~args =
  match explicit_operator_actor ~authorized_actor request with
  | Error _ as error -> error
  | Ok name ->
    let actor = Operator_control.Actor_name name in
    let keeper_caller =
      match keeper_caller with
      | Some c -> c
      | None -> legacy_operator_keeper_caller ()
    in
    let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
    Operator_control.action_json ~actor ctx args
;;

let operator_confirm_for_caller_http_json ~state ~sw ~clock ~caller ~args =
  let actor = operator_actor_of_caller caller in
  let keeper_caller = Keeper_access.Caller caller in
  let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
  Operator_control.confirm_json ~actor ~keeper_caller ctx args
;;

let operator_confirm_http_json ?keeper_caller ~state ~sw ~clock ~authorized_actor request ~args =
  match explicit_operator_actor ~authorized_actor request with
  | Error message -> Error (Operator_control.Request_rejected message)
  | Ok name ->
    let actor = Operator_control.Actor_name name in
    let keeper_caller =
      match keeper_caller with
      | Some c -> c
      | None -> legacy_operator_keeper_caller ()
    in
    let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
    Operator_control.confirm_json ~actor ~keeper_caller ctx args
;;

let operator_error_json message =
  Tool_args.error_assoc [ "message", `String message ]
;;
