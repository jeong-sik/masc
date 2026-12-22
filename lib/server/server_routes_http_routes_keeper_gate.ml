(* server_routes_http_routes_keeper_gate — HTTP routes for the Keeper Gate
   dashboard surface.

   The gate projection reads, the gate mode settings (workspace and
   external), and the resolve, retry and rule-delete actions.
   Server_routes_http_routes_dashboard.add_routes registers this group in the
   middle of its own pipeline. *)

open Server_auth
open Server_dashboard_http

module Http = Http_server_eio

type gate_mode_recovery =
  | Recovery_completed of Keeper_gate.operator_recovery_report
  | Recovery_failed of string
  | Recovery_not_requested

let gate_mode_change_json change recovery =
  let ( recovery_status
      , recovery_error
      , started
      , queued
      , recovery_failures
      , recovery_blockers )
    =
    match recovery with
    | Recovery_completed report ->
      ( (if report.failures = [] then "completed" else "partial")
      , `Null
      , List.length report.started_ids
      , report.queued
      , report.failures
      , report.blockers )
    | Recovery_failed detail -> "failed", `String detail, 0, 0, [], []
    | Recovery_not_requested -> "not_requested", `Null, 0, 0, [], []
  in
  (* The typed drain blocker is rendered only here, at the wire boundary:
     a closed [kind], the approval ids it names, and the start-failure
     reason when there is one. *)
  let recovery_blockers_json =
    `List
      (List.map
         (fun (owner_blocker : Keeper_gate.auto_judge_owner_blocker) ->
            let kind, approval_ids, reason =
              match owner_blocker.blocker with
              | Keeper_gate.Drain_owner_at_capacity active_ids ->
                "owner_at_capacity", active_ids, `Null
              | Keeper_gate.Drain_entry_changed approval_id ->
                "entry_changed", [ approval_id ], `Null
              | Keeper_gate.Drain_entry_missing approval_id ->
                "entry_missing", [ approval_id ], `Null
              | Keeper_gate.Drain_start_failed (approval_id, detail) ->
                "start_failed", [ approval_id ], `String detail
              | Keeper_gate.Drain_mode_manual -> "mode_manual", [], `Null
              | Keeper_gate.Drain_mode_always_allow ->
                "mode_always_allow", [], `Null
            in
            `Assoc
              [ "keeper_name", `String owner_blocker.keeper_name
              ; "kind", `String kind
              ; ( "approval_ids"
                , `List (List.map (fun id -> `String id) approval_ids) )
              ; "reason", reason
              ])
         recovery_blockers)
  in
  let recovery_failures_json =
    `List
      (List.map
         (fun (failure : Keeper_gate.auto_judge_owner_failure) ->
            `Assoc
              [ "keeper_name", `String failure.keeper_name
              ; ( "approval_id"
                , match failure.approval_id with
                  | Some approval_id -> `String approval_id
                  | None -> `Null )
              ; "operator_detail", `String failure.operator_detail
              ])
         recovery_failures)
  in
  let `Assoc fields = Keeper_gate_mode.change_json change in
  `Assoc
    (("recovery_status", `String recovery_status)
     :: ("recovery_error", recovery_error)
     :: ("started", `Int started)
     :: ("queued", `Int queued)
     :: ("recovery_failure_count", `Int (List.length recovery_failures))
     :: ("recovery_failures", recovery_failures_json)
     :: ("recovery_blockers", recovery_blockers_json)
     :: fields)
;;

let handle_gate_mode_body_for_lane
      ~set_mode
      ~sse_type
      state
      operator_name
      request
      reqd
      body_str
  =
  try
    let args = Yojson.Safe.from_string body_str in
    let mode_json =
      match args with
      | `Assoc fields -> List.assoc_opt "mode" fields
      | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
        None
    in
    match mode_json with
    | None ->
      respond_json_value_with_cors
        ~status:`Bad_request
        request
        reqd
        (operator_error_json "mode is required")
    | Some mode_json ->
      (match Keeper_gate_mode.parse_json mode_json with
       | Error message ->
         respond_json_value_with_cors
           ~status:`Bad_request
           request
           reqd
           (operator_error_json message)
       | Ok mode ->
         let config = Mcp_server.workspace_config state in
         let readiness =
           match mode with
           | Keeper_gate_mode.Auto_judge ->
             Hitl_summary_worker.snapshot_topology_readiness ()
           | Keeper_gate_mode.Manual | Keeper_gate_mode.Always_allow -> Ok ()
         in
         (match readiness with
          | Error detail ->
            respond_json_value_with_cors
              ~status:`Service_unavailable
              request
              reqd
              (operator_error_json ("Auto Judge unavailable: " ^ detail))
          | Ok () ->
         (match set_mode config ~actor:operator_name mode with
          | Error message ->
            respond_json_value_with_cors
              ~status:`Bad_request
              request
              reqd
              (operator_error_json message)
          | Ok (change : Keeper_gate_mode.change) ->
            Server_dashboard_http.invalidate_gate_snapshots ~base_path:config.base_path;
            Sse.broadcast ~about:Sse_about.Workspace
              (`Assoc
                 [ "type", `String sse_type
                 ; "mode", `String (Keeper_gate_mode.to_string mode)
                 ; ( "previous_mode"
                   , match change.previous with
                     | Some previous -> `String (Keeper_gate_mode.to_string previous)
                     | None -> `Null )
                 ; "actor", `String operator_name
                 ; "changed_at", `String change.changed_at
                 ]);
            let recovery =
              match mode with
              | Keeper_gate_mode.Auto_judge ->
                (match
                   Keeper_gate.request_operator_auto_judge_recovery
                     ~base_path:config.base_path
                 with
                 | Ok report -> Recovery_completed report
                 | Error detail ->
                   Log.Dashboard.emit
                     Log.Warn
                     ~details:
                       (`Assoc
                          [ "event", `String "gate_mode_recovery_failed"
                          ; "base_path", `String config.base_path
                          ; "actor", `String operator_name
                          ; "mode", `String (Keeper_gate_mode.to_string mode)
                          ; "changed_at", `String change.changed_at
                          ; "error", `String detail
                          ])
                     "Gate mode was saved, but Auto Judge recovery failed";
                   Recovery_failed detail)
              | Keeper_gate_mode.Manual | Keeper_gate_mode.Always_allow ->
                Recovery_not_requested
            in
            respond_json_value_with_cors
              request
              reqd
              (gate_mode_change_json change recovery))))
  with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | Yojson.Json_error message ->
    respond_json_value_with_cors
      ~status:`Bad_request
      request
      reqd
      (operator_error_json (Printf.sprintf "invalid json: %s" message))
;;

let handle_gate_mode_body state operator_name request reqd body_str =
  handle_gate_mode_body_for_lane
    ~set_mode:Keeper_gate_mode.set
    ~sse_type:"gate_mode_changed"
    state
    operator_name
    request
    reqd
    body_str
;;

let handle_gate_external_mode_body state operator_name request reqd body_str =
  handle_gate_mode_body_for_lane
    ~set_mode:Keeper_gate_mode.set_external
    ~sse_type:"gate_external_mode_changed"
    state
    operator_name
    request
    reqd
    body_str
;;

let handle_gate_resolve_body state reviewer request reqd body_str =
  try
    let args = Yojson.Safe.from_string body_str in
    let workspace_config = Mcp_server.workspace_config state in
    let base_path = workspace_config.Workspace.base_path in
    match dashboard_gate_resolve_http_json ~workspace_config ~base_path ~reviewer ~args () with
    | Ok json -> respond_json_value_with_cors request reqd json
    | Error (Gone _ as error) ->
      respond_json_value_with_cors
        ~status:`Not_found
        request
        reqd
        (operator_error_json (approval_resolve_http_error_to_string error))
    | Error (Unavailable _ as error) ->
      respond_json_value_with_cors
        ~status:`Service_unavailable
        request
        reqd
        (operator_error_json (approval_resolve_http_error_to_string error))
    | Error (Bad_request _ as error) ->
      respond_json_value_with_cors
        ~status:`Bad_request
        request
        reqd
        (operator_error_json (approval_resolve_http_error_to_string error))
  with
  | Yojson.Json_error message ->
    respond_json_value_with_cors
      ~status:`Bad_request
      request
      reqd
      (operator_error_json (Printf.sprintf "invalid json: %s" message))
;;

let handle_gate_retry_body state operator_name request reqd body_str =
  try
    let args = Yojson.Safe.from_string body_str in
    let workspace_config = Mcp_server.workspace_config state in
    let base_path = workspace_config.Workspace.base_path in
    match dashboard_gate_retry_http_json ~workspace_config ~base_path ~requested_by:operator_name ~args with
    | Ok json -> respond_json_value_with_cors request reqd json
    | Error message ->
      respond_json_value_with_cors
        ~status:`Bad_request
        request
        reqd
        (operator_error_json message)
  with
  | Yojson.Json_error message ->
    respond_json_value_with_cors
      ~status:`Bad_request
      request
      reqd
      (operator_error_json (Printf.sprintf "invalid json: %s" message))
;;

let handle_gate_rule_delete_body state operator_name request reqd body_str =
  try
    let args = Yojson.Safe.from_string body_str in
    let base_path = (Mcp_server.workspace_config state).base_path in
    match
      dashboard_gate_rule_delete_http_json
        ~base_path
        ~deleted_by:operator_name
        ~args
    with
    | Ok json -> respond_json_value_with_cors request reqd json
    | Error message ->
      respond_json_value_with_cors
        ~status:`Bad_request
        request
        reqd
        (operator_error_json message)
  with
  | Yojson.Json_error message ->
    respond_json_value_with_cors
      ~status:`Bad_request
      request
      reqd
      (operator_error_json (Printf.sprintf "invalid json: %s" message))
;;

type gate_view = Dashboard | Operators | Personal

let read_gate view state request reqd =
  let module Access = Server_auth_context in
  let refuse status message =
    respond_no_store_json_value ~cors:(admitted_cors_headers request)
      ~status request reqd (Server_refusal.json message)
  in
  let denied () = refuse `Forbidden "Gate scope unavailable" in
  match Access.current () with
  | None -> denied ()
  | Some { caller; state = authz } ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let can_resolve =
      Access.is_admin_session caller && Result.is_ok (Auth_gate.holds caller Masc_domain.CanAdmin)
    in
    let scoped names =
      (* Resolve the reader before crossing into the executor. The workspace
         cache and its validators are not authority for a personal response. *)
      let keepers =
        List.filter (fun keeper -> Access.can_read_keeper_private ~state:authz caller ~keeper) names
      in
      let principal = match view with
        | Dashboard -> None
        | Personal | Operators -> Some (Keeper_connection_subject.subject_in ~state:authz)
      in
      Http.Response.json_value_from_cpu ~name:__FUNCTION__ ~request
        ~extra_headers:(("cache-control", "private, no-store") :: admitted_cors_headers request)
        (fun () -> `OK, scoped_gate_http_json request ~base_path ~keepers ~include_input:can_resolve ~principal)
        reqd
    in
    let owned () = scoped (Access.owned_keeper_names ~state:authz caller) in
    let timeline read =
      match Uri.query (Uri.of_string request.Httpun.Request.target) with
      | [] | [ "force", [ "1" ] ] -> read ()
      | _ -> refuse `Bad_request "Unsupported Gate timeline query"
    in
    (match view, caller.binding with
     | Dashboard, _ when can_resolve ->
       Server_cached_read_http.respond ~request reqd (dashboard_gate_http_payload request ~base_path)
     | Dashboard, _ when Auth_gate.is_human_member caller -> owned ()
     | Personal, Auth_gate.Session _ when Auth_gate.is_human_member caller -> timeline owned
     | Operators, Session _ when can_resolve ->
       timeline (fun () -> scoped (Access.visible_keeper_names ~state:authz caller))
     | (Dashboard | Personal | Operators), (Session _ | Pat _ | Service_credential _ | Player_credential _) ->
       denied ())
;;

let add_routes router =
  router
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/gate"
       (read_gate Dashboard)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine/gate" (fun state _actor -> read_gate Personal state)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity/gate" (fun state _actor -> read_gate Operators state)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/gate/mode" (fun state operator_name request reqd ->
           Http.Request.read_body_async reqd
             (handle_gate_mode_body state operator_name request reqd))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/gate/external-mode" (fun state operator_name request reqd ->
           Http.Request.read_body_async reqd
             (handle_gate_external_mode_body state operator_name request reqd))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/gate/resolve" (fun state _actor request reqd ->
           let admission = Server_keeper_event_readers.current () in
           let reviewer ~keeper =
             Option.bind admission (fun admitted ->
               Server_keeper_event_readers.gate_reviewer admitted ~keeper)
           in
           Http.Request.read_body_async reqd
             (handle_gate_resolve_body state reviewer request reqd))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/gate/retry" (fun state operator_name request reqd ->
           Http.Request.read_body_async reqd
             (handle_gate_retry_body state operator_name request reqd))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/gate/rules/delete" (fun state operator_name request reqd ->
           Http.Request.read_body_async reqd
             (handle_gate_rule_delete_body state operator_name request reqd))

module For_testing = struct
  type nonrec gate_mode_recovery = gate_mode_recovery =
    | Recovery_completed of Keeper_gate.operator_recovery_report
    | Recovery_failed of string
    | Recovery_not_requested

  let gate_mode_change_json = gate_mode_change_json
end
