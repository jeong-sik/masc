(** HTTP routes for invites to the shared machine.

    - [POST /api/v1/play/invites] [{name, hours}] issues a [Player]
      credential and answers [{name, hours, expires_at, link}]. The link carries the
      raw token after [#]; this answer is its only copy.
    - [GET /api/v1/play/invites] lists them, and says once who holds the DOS
      controller, including when no machine is loaded or it cannot be asked.
    - [DELETE /api/v1/play/invites/<name>] deletes the credential and frees the
      controller the name still holds. Asked again for a name with no
      credential and no keeper, it frees a controller the name took back.

    All three need [CanAdmin] from a bearer, and name the operator who acted.
    A field of the wrong type is a 400 naming the field, never a default. *)

open Server_auth
module Http = Http_server_eio

let invites_path = "/api/v1/play/invites"
let invite_prefix = invites_path ^ "/"

let decode_issue body =
  let open Result.Syntax in
  let* json =
    try Ok (Yojson.Safe.from_string body) with
    | Yojson.Json_error message -> Error ("body is not JSON: " ^ message)
  in
  let field name =
    match json with
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> None
  in
  let* name =
    match field "name" with
    | Some (`String raw) -> Play_invite.Name.of_string raw
    | None -> Error "name is required"
    | Some (`Int _ | `Intlit _ | `Float _ | `Bool _ | `Null | `List _ | `Assoc _) ->
      Error "name must be a string"
  in
  let* hours =
    match field "hours" with
    | Some (`Int hours) -> Ok hours
    | None -> Error "hours is required: an invite always expires"
    | Some (`Intlit _ | `Float _ | `String _ | `Bool _ | `Null | `List _ | `Assoc _) ->
      Error "hours must be an integer"
  in
  Ok (name, hours)

let workspace_precondition ~config json =
  match Workspace.validate_expected_workspace ~config json with
  | Ok args -> Ok args
  | Error error -> Error (Server_refusal.expected_workspace_error error)

let refuse ?status ?fields code message =
  Server_refusal.to_status_and_json (Server_refusal.make ?status ?fields code message)

(* Listing and revoking name the workspace in query fields: both or neither. *)
let query_workspace_precondition ~config request =
  let fields = Uri.query (Uri.of_string request.Httpun.Request.target) in
  let expected = List.filter (fun (key, _) ->
      key = "expected_base_path" || key = "expected_masc_root") fields in
  match expected with
  | [] -> workspace_precondition ~config (`Assoc [])
  | _ ->
    match List.assoc_opt "expected_base_path" expected, List.assoc_opt "expected_masc_root" expected with
    | Some [base], Some [root] when List.length expected = 2 ->
      workspace_precondition ~config (`Assoc ["expected_workspace",
        `Assoc ["base_path", `String base; "masc_root", `String root]])
    | _ -> Error (refuse Server_refusal.Code.(Workspace Invalid_workspace_precondition)
        "expected_base_path and expected_masc_root must each occur once")

(* Who holds the shared DOS controller, read once for the whole invite list.
   No loaded program is a known answer: nobody holds it. [Unobserved] is left
   for a machine that could not be asked, and the invites, which are
   credentials, stay listed either way. *)
type controller_observation =
  | Held_by of string
  | Free
  | No_machine
  | Unobserved of string

let current_controller ~config =
  match Machine_addon_host.call_shared ~config ~principal:Lane_addon_call_context.Anonymous
      ~name:Machine_lane.(screen_tool_name Dos) ~arguments:(`Assoc ["include_frame", `Bool false]) with
  | Ok result when result.Mcp_protocol.Mcp_types.is_error <> Some true ->
      (match result.structured_content with
       | Some (`Assoc fields) -> (match List.assoc_opt "controller" fields with
           | Some (`String name) -> Held_by name
           | Some `Null -> Free
           | _ -> Unobserved "worker controller observation is malformed")
       | _ -> Unobserved "worker controller observation is unavailable")
  | Ok result ->
      (match Machine_controller_contract.screen_error_of_meta result._meta with
       | Some Machine_controller_contract.Screen_no_machine -> No_machine
       | Some (Machine_controller_contract.Screen_capture_failed
              | Machine_controller_contract.Screen_encode_failed) | None ->
           Unobserved (Agent_core.Mcp.text_of_tool_result result))
  | Error (Lane_addon_exports.Unavailable message | Lane_addon_exports.Outcome_unknown message
      | Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected message | Unavailable message
        | Activity_disabled message | Activity_unobserved message)) -> Unobserved message

let controller_json = function
  | Held_by name -> `Assoc [ ("state", `String "held"); ("name", `String name) ]
  | Free -> `Assoc [ ("state", `String "free") ]
  | No_machine -> `Assoc [ ("state", `String "no_machine") ]
  | Unobserved reason -> `Assoc [ ("state", `String "unobserved"); ("reason", `String reason) ]

type release =
  | Released
  | Not_held
  | Release_failed of string

let release_controller ~config ~events ~holder ~by =
  match Machine_addon_host.release_shared_controller ~events ~config ~holder ~by
      ~reason:Machine_controller_contract.No_credential with
  | Error (Lane_addon_exports.Unavailable message | Lane_addon_exports.Outcome_unknown message
      | Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected message | Unavailable message | Activity_disabled message | Activity_unobserved message)) ->
      Release_failed message
  | Ok None -> Not_held
  | Ok (Some result) ->
      if result.Mcp_protocol.Mcp_types.is_error = Some true then
        Release_failed (Agent_core.Mcp.text_of_tool_result result)
      else match result.structured_content with
        | Some (`Assoc [("released", `Bool true)]) -> Released
        | Some (`Assoc [("released", `Bool false)]) -> Not_held
        | _ -> Release_failed "invalid worker controller-release result"

let release_fields = function
  | Released -> [ ("released_controller", `Bool true) ]
  | Not_held -> [ ("released_controller", `Bool false) ]
  | Release_failed message ->
    [ ("released_controller", `Bool false); ("release_error", `String message) ]

(* One issue or revoke runs at a time, so two requests for one name cannot
   both find it free and both be issued. *)
let invites_lock = Eio.Mutex.create ()
let one_at_a_time f = Eio.Mutex.use_ro invites_lock f

let iso8601_of_ms ms =
  let s = float_of_int ms /. 1000.0 in
  match Ptime.of_float_s s with
  | Some t -> Ptime.to_rfc3339 ~tz_offset_s:0 t
  | None -> ""
;;

let play_origin () =
  match Env_config_core.masc_http_base_url_opt () with
  | Some base -> Ok base.Public_base_url.text
  | None ->
    (match Server_request_authority.current () with
     | Some authority ->
       Ok
         (Printf.sprintf
            "%s://%s"
            (Server_request_authority.scheme_to_string (Server_request_authority.scheme authority))
            (Server_request_authority.rendered authority))
     | None -> Error Play_invite.No_public_base_url)
;;

let issue_multi_account ~zone ~now_ms ~author ~config ~body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error detail ->
    refuse Server_refusal.Code.Invalid_request detail
  | json ->
    (match workspace_precondition ~config json with
     | Error refusal -> refusal
     | Ok args ->
       (match decode_issue (Yojson.Safe.to_string args) with
        | Error message -> refuse Server_refusal.Code.Invalid_request message
        | Ok (name, hours) ->
          if hours < Masc_domain.min_token_expiry_hours || hours > Masc_domain.max_token_expiry_hours
          then
            refuse
              Server_refusal.Code.Invalid_request
              (Printf.sprintf
                 "hours must be between %d and %d, got %d"
                 Masc_domain.min_token_expiry_hours
                 Masc_domain.max_token_expiry_hours
                 hours)
          else (
            match play_origin () with
            | Error gap ->
              refuse
                ~status:`Conflict
                ~fields:
                  [ "missing", `List [ `String (Play_invite.readiness_gap_to_string gap) ] ]
                Server_refusal.Code.Not_ready
                "transport.http_base_url must be an http(s) origin to build a Play invite link"
            | Ok origin ->
              let raw_name = Play_invite.Name.to_string name in
              (match Play_seat.keeper_names config with
               | Error detail ->
                 refuse Server_refusal.Code.(Play Keepers_unreadable) detail
               | Ok keepers when Play_invite.is_keeper_name ~keepers name ->
                 refuse
                   ~fields:[ "taken_by", `String "keeper" ]
                   Server_refusal.Code.(Play Name_taken)
                   "another participant already has this name"
               | Ok _ ->
                 (match Authz_types.Player_name.of_string raw_name with
                  | Error err ->
                    refuse Server_refusal.Code.Invalid_request (Authz_id.error_to_string err)
                  | Ok player_name ->
                    (match Authz_zone.read zone with
                     | Error uncertain ->
                       refuse
                         Server_refusal.Code.(Play Credentials_unreadable)
                         (Authz_zone.uncertain_to_string uncertain)
                     | Ok trusted ->
                       let now = now_ms () in
                       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
                       if
                         Authz_player_credential_state.active_for_name
                           state.Authz_state.player_credentials
                           ~now_ms:now
                           player_name
                         <> []
                       then
                         refuse
                           ~fields:[ "taken_by", `String "invite" ]
                           Server_refusal.Code.(Play Name_taken)
                           "another participant already has this name"
                       else (
                         let expires_at_ms = now + (hours * 3_600_000) in
                         match
                           Authz_player_credential.issue
                             zone
                             ~author
                             ~player_name
                             ~expires_at_ms
                             ~draw:Auth.generate_token
                         with
                         | Error err ->
                           refuse
                             Server_refusal.Code.(Play Not_saved)
                             (Authz_write.error_to_string err)
                         | Ok token ->
                           let raw_tok =
                             Authz_credential_token.Player_credential.to_string token
                           in
                           let link = Printf.sprintf "%s%s#%s" origin Server_auth.play_page_path raw_tok in
                           ( `Created
                           , `Assoc
                               [ "name", `String raw_name
                               ; "hours", `Int hours
                               ; "expires_at", `String (iso8601_of_ms expires_at_ms)
                               ; "link", `String link
                               ] ))))))))
;;

module By_name = Map.Make (String)

let open_credentials (state : Authz_state.t) =
  Authz_player_credential_state.bindings state.player_credentials
  |> List.filter (fun (_, (cred : Authz_player_credential_state.credential)) ->
       match cred.status with
       | Open -> true
       | Revoked -> false)

(* The route addresses every open invitation of one name, even expired
   ones. Two successive invitations can have the same name and expiry.
   Use the log's unique IDs in binding order, never the secret or link. *)
let invite_revision = function
  | [] -> "none"
  | ids ->
    List.map Authz_types.Player_credential_id.to_string ids
    |> Json_encode.string_list |> Yojson.Safe.to_string
    |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

let expected_invite_revision request =
  let fields = Uri.query (Uri.of_string request.Httpun.Request.target) in
  match List.filter (fun (key, _) -> String.equal key "expected_revision") fields with
  | [] -> Ok None
  | [ _, [ "none" ] ] -> Ok (Some "none")
  | [ _, [ revision ] ] when Result.is_ok (Agent_core_sha256.of_hex revision) ->
    Ok (Some revision)
  | _ -> Error (refuse Server_refusal.Code.Invalid_request
      "expected_revision must occur once and name an invite list or none")

let list_multi_account ~zone ~now_ms ~config =
  match Authz_zone.read zone with
  | Error uncertain ->
    refuse
      Server_refusal.Code.(Play Credentials_unreadable)
      (Authz_zone.uncertain_to_string uncertain)
  | Ok trusted ->
    let now = now_ms () in
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    let entries = open_credentials state in
    let revisions =
      List.fold_left (fun acc (id, (cred : Authz_player_credential_state.credential)) ->
          By_name.update (Authz_types.Player_name.to_string cred.player_name)
            (fun ids -> Some (id :: Option.value ~default:[] ids)) acc)
        By_name.empty entries
      |> By_name.map (fun ids -> invite_revision (List.rev ids))
    in
    let invites =
      List.map (fun (_, (cred : Authz_player_credential_state.credential)) ->
        let name = Authz_types.Player_name.to_string cred.player_name in
        `Assoc
          [ "name", `String name
          ; "revision", `String (By_name.find name revisions)
          ; "expires_at", `String (iso8601_of_ms cred.expires_at_ms)
          ; "expired", `Bool (cred.expires_at_ms <= now)
          ]) entries
    in
    let controller = current_controller ~config in
    (match controller with
     | Unobserved reason ->
       Log.DosLog.warn "play invites listed without a controller observation: %s" reason
     | Held_by _ | Free | No_machine -> ());
    `OK, `Assoc [ "invites", `List invites; "controller", controller_json controller ]
;;

let revoke_multi_account ~zone ~author ~config ~by ~raw_name ~expected_revision =
  match Play_invite.Name.of_string raw_name with
  | Error message -> refuse Server_refusal.Code.Invalid_request message
  | Ok name ->
    let holder = Play_invite.Name.to_string name in
    (match Authz_types.Player_name.of_string holder with
     | Error err ->
       refuse Server_refusal.Code.Invalid_request (Authz_id.error_to_string err)
     | Ok player_name ->
       (match Authz_zone.read zone with
        | Error uncertain ->
          refuse
            Server_refusal.Code.(Play Credentials_unreadable)
            (Authz_zone.uncertain_to_string uncertain)
        | Ok trusted ->
          let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          let matching =
            open_credentials state
            |> List.filter_map (fun (cred_id, (cred : Authz_player_credential_state.credential)) ->
              if Authz_types.Player_name.equal cred.player_name player_name then Some cred_id else None)
          in
          let revision = invite_revision matching in
          if Option.exists (fun seen -> not (String.equal seen revision)) expected_revision then
            refuse Server_refusal.Code.Revision_conflict "The invitations for this name changed. Read them again."
          else
          let target = [ "name", `String holder; "revision", `String revision ] in
          let events = Machine_addon_host.dos_event_batch ~author:by in
          let no_such_invite () =
            refuse ~fields:target Server_refusal.Code.(Play No_such_invite) ("no invite is named " ^ raw_name)
          in
          let response =
            Fun.protect
              ~finally:(fun () -> Machine_addon_events.ready events)
              (fun () ->
                 match matching with
                 | [] ->
                   (match Play_seat.keeper_names config with
                    | Error detail ->
                      refuse Server_refusal.Code.(Play Keepers_unreadable) detail
                    | Ok keepers when Play_invite.is_keeper_name ~keepers name -> no_such_invite ()
                    | Ok _ ->
                      (match release_controller ~config ~events ~holder ~by with
                       | Released ->
                         ( `OK
                         , `Assoc
                             (target @ (("revoked", `Bool false) :: release_fields Released)) )
                       | Not_held -> no_such_invite ()
                       | Release_failed message as failed ->
                         refuse
                           ~fields:(target @ release_fields failed)
                           Server_refusal.Code.(Play Release_failed)
                           (Printf.sprintf
                              "%s holds the DOS controller and it could not be released: %s"
                              holder
                              message)))
                 | _ :: _ ->
                   let rec revoke_all = function
                     | [] -> Ok ()
                     | cred_id :: rest ->
                       (match Authz_player_credential.revoke zone ~author cred_id with
                        | Ok () -> revoke_all rest
                        | Error err -> Error err)
                   in
                   (match revoke_all matching with
                    | Error err ->
                      refuse
                        Server_refusal.Code.(Play Not_deleted)
                        (Authz_write.error_to_string err)
                    | Ok () ->
                      ( `OK
                      , `Assoc
                          (target @ (("revoked", `Bool true)
                             :: release_fields (release_controller ~config ~events ~holder ~by))) )))
          in
          Machine_addon_events.drain ();
          response))
;;

let add_routes router =
  let server_starting =
    refuse Server_refusal.Code.(Workspace Server_booting) "the server is still starting"
  in
  router
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) invites_path (fun state _by request reqd ->
           let config = Mcp_server.workspace_config state in
           Http.Request.read_body_async reqd (fun body ->
             let status, json =
               one_at_a_time (fun () ->
                 match Runtime_account_access.current_multi_account_zone (), Server_auth_context.current () with
                 | Some (zone, now_ms), Some { Server_auth_context.caller; _ } ->
                   issue_multi_account
                     ~zone
                     ~now_ms
                     ~author:(Authz_records.Author.Authenticated caller.Auth_gate.principal)
                     ~config
                     ~body
                 | None, (Some _ | None) | Some _, None -> server_starting)
             in
             respond_json_value_with_cors ~status request reqd json))
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) invites_path (fun state _by request reqd ->
           let config = Mcp_server.workspace_config state in
           let status, json = match query_workspace_precondition ~config request with
             | Error refusal -> refusal
             | Ok _ ->
               (match Runtime_account_access.current_multi_account_zone () with
                | Some (zone, now_ms) -> list_multi_account ~zone ~now_ms ~config
                | None -> server_starting) in
           respond_json_value_with_cors ~status request reqd json)
  |> Server_route.prefix_delete (Server_route.Token_permission Masc_domain.CanAdmin) invite_prefix (fun state by request reqd ->
           let status, json =
             match Server_utils.extract_path_param ~prefix:invite_prefix (Http.Request.path request) with
             | None -> refuse Server_refusal.Code.Invalid_request "an invite name is required"
             | Some raw_name ->
               one_at_a_time (fun () ->
                 let config = Mcp_server.workspace_config state in
                 match query_workspace_precondition ~config request, expected_invite_revision request with
                 | Error refusal, _ | Ok _, Error refusal -> refusal
                 | Ok _, Ok expected_revision ->
                   (match Runtime_account_access.current_multi_account_zone (), Server_auth_context.current () with
                    | Some (zone, _), Some { Server_auth_context.caller; _ } ->
                      revoke_multi_account
                        ~zone
                        ~author:(Authz_records.Author.Authenticated caller.Auth_gate.principal)
                        ~config
                        ~by
                        ~raw_name
                        ~expected_revision
                    | None, (Some _ | None) | Some _, None -> server_starting))
           in
           respond_json_value_with_cors ~status request reqd json)
