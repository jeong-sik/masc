open Server_auth
module Http = Http_server_eio
let path = "/api/v1/play/room"
let response ~viewer = function
  | Ok snapshot -> `OK, Play_room.snapshot_json ~viewer snapshot
  | Error error ->
    let code = match error with
      | Play_room.Invalid_request _ -> Server_refusal.Code.(Play Invalid_room_request)
      | Conflict _ -> Server_refusal.Code.(Play Room_message_conflict)
      | Unavailable _ -> Server_refusal.Code.(Play Room_unavailable) in
    Server_refusal.to_status_and_json (Server_refusal.make code (Play_room.error_message error))
let respond ~viewer request reqd result =
  let status, json = response ~viewer result in
  respond_json_value_with_cors ~status request reqd json
let before request =
  match Uri.query (Uri.of_string request.Httpun.Request.target) with
  | [] -> Ok None
  | ["before", [value]] -> (match int_of_string_opt value with
      | Some n when n > 0 -> Ok (Some n)
      | None | Some _ -> Error (Play_room.Invalid_request "before must be a positive message id"))
  | _ -> Error (Play_room.Invalid_request "only one before query parameter is accepted")
let read ~base_path request =
  Result.bind (before request) (fun before ->
    Play_room.read ~base_path ~now:(Time_compat.now ()) ~before)
let perform ~base_path ~who ~role ?(narrowing = Auth.Unnarrowed) body =
  let action =
    try Play_room.parse_action (Yojson.Safe.from_string body)
    with Yojson.Json_error _ -> Error (Play_room.Invalid_request "body must be JSON")
  in
  Result.bind
    action
    (Server_play_room_events.perform_http ~base_path ~agent_name:who ~role ~narrowing)

let role_of_caller () =
  match request_credential_standing () with
  | Operator_credential -> Masc_domain.Admin
  | Agent_credential -> Masc_domain.Worker
  | Player_credential | No_credential -> Masc_domain.Player

let narrowing_of_caller () =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; _ } -> caller.Auth_gate.narrowing
  | None -> Auth.Unnarrowed

let perform_bound ~config ~who ~role ?(narrowing = Auth.Unnarrowed) body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ ->
    response ~viewer:who (Error (Play_room.Invalid_request "body must be JSON"))
  | json ->
    match Workspace.validate_expected_workspace ~config json with
    | Error error -> Server_refusal.expected_workspace_error error
    | Ok args ->
        perform ~base_path:config.Workspace.base_path ~who ~role ~narrowing (Yojson.Safe.to_string args)
        |> response ~viewer:who
let add_routes router =
  router
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanPlayMachine) path (fun state name request reqd ->
      let config = Mcp_server.workspace_config state in
      respond ~viewer:name request reqd (read ~base_path:config.base_path request))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanPlayMachine) path (fun state name request reqd ->
      let config = Mcp_server.workspace_config state in
      let role = role_of_caller () in
      let narrowing = narrowing_of_caller () in
      Http.Request.read_body_async reqd (fun body ->
        let status, json = perform_bound ~config ~who:name ~role ~narrowing body in
        respond_json_value_with_cors ~status request reqd json))
