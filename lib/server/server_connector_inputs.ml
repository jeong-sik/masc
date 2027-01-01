(** One live operator input. A request id is a lookup key, never authority.
    Validate the browser session again after reading the body and obtain
    the principal from the same snapshot that authorized this Keeper. *)

module Gate = Server_auth_gate_wrappers
module Pending = Keeper_mcp_pending

let reply request reqd status json = Server_no_store.json request reqd ~status json

let with_session reqd f =
  Gate.with_human_member reqd ~on_member:(fun caller _ ->
    match caller.Auth_gate.binding with
    | Auth_gate.Session _ ->
      (* The HTTP handler's request has already had its cookies stripped.
         Use the admission bound by the gate for every subsequent check. *)
      (match Server_keeper_event_readers.current () with
       | None -> Gate.respond_request_authority_missing reqd
       | Some admission ->
         f ~authorize:(Server_keeper_event_readers.private_mutation_subject admission))
    | Pat _ | Service_credential _ | Player_credential _ ->
      Gate.respond_forbidden reqd "a browser session is required for connector input")

let list state request reqd =
  with_session reqd (fun ~authorize ->
    let config = Mcp_server.workspace_config state in
    let pending = Pending.visible ~base_path:config.base_path ~authorize in
    reply request reqd `OK (`Assoc ["pending", `List pending]))

let decision_json = function
  | Pending.Stop -> `String "stop"
  | Pending.Resume -> `String "resume"
  | Pending.Actions actions ->
    `List (List.map Mcp_protocol.Mcp_types.elicitation_action_to_yojson actions)

let answer state actor request reqd =
  with_session reqd (fun ~authorize ->
    let config = Mcp_server.workspace_config state in
    let invalid () =
      reply request reqd `Bad_request (Server_refusal.json "invalid connector input response") in
    Http_server_eio.Request.read_body_async reqd (fun body ->
      match Server_json_object_body.fields body with
      | Error _ -> invalid ()
      | Ok fields ->
        (match Workspace.validate_expected_workspace ~config (`Assoc fields) with
         | Error error ->
           let status, json = Server_refusal.expected_workspace_error error in
           reply request reqd status json
         | Ok (`Assoc (["id", `String id; "response", response]
                     | ["response", response; "id", `String id])) ->
           (match Pending.answer ~base_path:config.base_path ~authorize ~id ~response with
            | Recorded decision ->
              Log.Keeper.info "connector input recorded id=%s actor=%s" id actor;
              reply request reqd `OK (`Assoc [
                "id", `String id; "state", `String "recorded"; "decision", decision_json decision ])
            | Invalid -> invalid ()
            | Unavailable ->
              reply request reqd `Conflict (Server_refusal.json "this input request is no longer available"))
         | Ok _ -> invalid ())))

let add_routes router =
  let path = "/api/v1/connector-inputs" in
  router
  |> Server_route.get Server_route.Read_auth path list
  |> Server_route.post (Server_route.Self_authenticated Route_access.Subpath_dispatch) path
       (Gate.with_keeper_body_mutation_auth answer)
