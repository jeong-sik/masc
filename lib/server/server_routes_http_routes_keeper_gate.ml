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

type lane =
  | Workspace_calls
  | External_services

type mode_refusal =
  | Auto_judge_unavailable of string
  | Mode_not_saved of string
  | Another_mode_in_force

let set_lane_mode = function
  | Workspace_calls -> Keeper_gate_mode.set
  | External_services -> Keeper_gate_mode.set_external
;;

let set_lane_mode_if_current = function
  | Workspace_calls -> Keeper_gate_mode.set_if_current
  | External_services -> Keeper_gate_mode.set_external_if_current
;;

let lane_event = function
  | Workspace_calls -> "gate_mode_changed"
  | External_services -> "gate_external_mode_changed"
;;

let recover_after ~(config : Workspace.config) ~actor (change : Keeper_gate_mode.change) =
  match change.current with
  | Keeper_gate_mode.Manual -> Recovery_not_requested
  | Keeper_gate_mode.Auto_judge | Keeper_gate_mode.Always_allow ->
    (match Keeper_gate.request_operator_auto_judge_recovery ~base_path:config.base_path with
     | Ok report -> Recovery_completed report
     | Error detail ->
       Log.Dashboard.emit
         Log.Warn
         ~details:
           (`Assoc
               [ "event", `String "gate_mode_recovery_failed"
               ; "base_path", `String config.base_path
               ; "actor", `String actor
               ; "mode", `String (Keeper_gate_mode.to_string change.current)
               ; "changed_at", `String change.changed_at
               ; "error", `String detail
               ])
         "Gate mode was saved, but Auto Judge recovery failed";
       Recovery_failed detail)
;;

let save_mode ?expected ~(config : Workspace.config) ~actor lane mode =
  let ( let* ) = Result.bind in
  let* () =
    match mode with
    | Keeper_gate_mode.Auto_judge ->
      Hitl_summary_worker.snapshot_topology_readiness ()
      |> Result.map_error (fun detail -> Auto_judge_unavailable detail)
    | Keeper_gate_mode.Manual | Keeper_gate_mode.Always_allow -> Ok ()
  in
  let* (change : Keeper_gate_mode.change) =
    match expected with
    | None ->
      set_lane_mode lane config ~actor mode
      |> Result.map_error (fun detail -> Mode_not_saved detail)
    | Some expected ->
      (match set_lane_mode_if_current lane config ~actor ~expected mode with
       | Ok (Some change) -> Ok change
       | Ok None -> Error Another_mode_in_force
       | Error detail -> Error (Mode_not_saved detail))
  in
  Server_dashboard_http.invalidate_gate_snapshots ~base_path:config.base_path;
  Sse.broadcast
    ~about:Sse_about.Workspace
    (`Assoc
        [ "type", `String (lane_event lane)
        ; "mode", `String (Keeper_gate_mode.to_string mode)
        ; ( "previous_mode"
          , match change.previous with
            | Some previous -> `String (Keeper_gate_mode.to_string previous)
            | None -> `Null )
        ; "actor", `String actor
        ; "changed_at", `String change.changed_at
        ]);
  Ok (change, recover_after ~config ~actor change)
;;

let handle_gate_mode_body_for_lane lane state operator_name request reqd body_str =
  let refuse status message =
    respond_json_value_with_cors ~status request reqd (operator_error_json message)
  in
  match Yojson.Safe.from_string body_str with
  | exception Yojson.Json_error message ->
    refuse `Bad_request (Printf.sprintf "invalid json: %s" message)
  | args ->
    let mode_json =
      match args with
      | `Assoc fields -> List.assoc_opt "mode" fields
      | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None
    in
    (match Option.map Keeper_gate_mode.parse_json mode_json with
     | None -> refuse `Bad_request "mode is required"
     | Some (Error message) -> refuse `Bad_request message
     | Some (Ok mode) ->
       (match
          save_mode ~config:(Mcp_server.workspace_config state) ~actor:operator_name lane mode
        with
        | Error (Auto_judge_unavailable detail) ->
          refuse `Service_unavailable ("Auto Judge unavailable: " ^ detail)
        | Error (Mode_not_saved message) -> refuse `Bad_request message
        | Error Another_mode_in_force ->
          refuse `Conflict "another approval mode is in force"
        | Ok (change, recovery) ->
          respond_json_value_with_cors request reqd (gate_mode_change_json change recovery)))
;;

let handle_gate_mode_body = handle_gate_mode_body_for_lane Workspace_calls
let handle_gate_external_mode_body = handle_gate_mode_body_for_lane External_services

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
    let decides keeper = Option.is_some (Keeper_access.gate_decider ~state:authz ~caller ~keeper) in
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
        (fun () -> `OK, scoped_gate_http_json request ~base_path ~keepers
            ~decides:(if can_resolve then Some decides else None) ~principal)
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
       let decided_keepers =
         List.filter decides (Access.visible_keeper_names ~state:authz caller)
       in
       Server_cached_read_http.respond ~request reqd
         (dashboard_gate_http_payload request ~base_path ~decided_keepers)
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
