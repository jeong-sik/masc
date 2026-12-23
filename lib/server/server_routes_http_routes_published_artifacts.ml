open Server_utils
open Server_auth
module Http = Http_server_eio
module Store = Published_artifact_store
module Share = Published_artifact_share
type response = { status : Httpun.Status.t; json : Yojson.Safe.t }
type read_result = Private | Response of response

let refusal_pair refusal =
  let status, body = Server_refusal.to_status_and_json refusal in
  body, status

let error_response error =
  let code, fields = match error with
    | Store.Invalid _ -> Server_refusal.Code.(Artifact Invalid_artifact_request), []
    | Store.Missing -> Server_refusal.Code.(Artifact Artifact_not_found), []
    | Store.Conflict { expected; actual } ->
      Server_refusal.Code.(Artifact Artifact_revision_conflict),
      ["expected_revision", `Int expected; "current_revision", `Int actual]
    | Store.Unavailable _ -> Server_refusal.Code.(Artifact Artifact_unavailable), []
    | Store.Commit_uncertain { id; revision; message = _ } ->
      Server_refusal.Code.(Artifact Artifact_commit_uncertain),
      ["id", `String id; "revision", `Int revision;
       "url", `String (Published_artifact.url ~revision id);
       "recovery", `String "Read this artifact before retrying publication."] in
  refusal_pair (Server_refusal.make ~fields code (Store.error_message error))

let share_error_response error =
  let code, fields = match error with
    | Store.Share_invalid _ -> Server_refusal.Code.(Artifact Invalid_artifact_share), []
    | Store.Share_missing -> Server_refusal.Code.(Artifact Artifact_not_found), []
    | Store.Share_operation_reused ->
      Server_refusal.Code.(Artifact Artifact_share_operation_reused), []
    | Store.Share_unavailable _ -> Server_refusal.Code.(Artifact Artifact_share_unavailable), []
    | Store.Share_commit_uncertain receipt ->
      Server_refusal.Code.(Artifact Artifact_share_commit_uncertain),
      ["attempted_receipt", Share.receipt_to_json receipt;
       "recovery", `String "Retry the identical operation for its settled result."] in
  refusal_pair (Server_refusal.make ~fields code (Store.share_error_message error))

let validate_body_workspace ~config json =
  match Workspace.validate_expected_workspace ~config json with
  | Ok json -> Ok json
  | Error error ->
    let status, body = Server_refusal.expected_workspace_error error in
    Error (body, status)

let decode_publication_request ~config ~body =
  let open Result.Syntax in
  let* json = match Yojson.Safe.from_string body with
    | json -> Ok json
    | exception Yojson.Json_error _ -> Error (error_response (Store.Invalid "invalid JSON body")) in
  let* json = validate_body_workspace ~config json in
  Published_artifact.request_of_json json
  |> Result.map_error (fun message -> error_response (Store.Invalid message))

let decode_share_request ~config ~body =
  let open Result.Syntax in
  let* json = match Yojson.Safe.from_string body with
    | json -> Ok json
    | exception Yojson.Json_error _ ->
      Error (error_response (Store.Invalid "invalid JSON body")) in
  let* () = match json with
    | `Assoc fields when List.length (List.filter (fun (name, _) -> String.equal name "expected_workspace") fields) = 1 -> Ok ()
    | _ -> Error (refusal_pair (Server_refusal.make
        Server_refusal.Code.(Workspace Invalid_workspace_precondition)
        "expected_workspace is required for a share change")) in
  let* json = validate_body_workspace ~config json in
  match json with
  | `Assoc fields ->
    if List.sort String.compare (List.map fst fields) <>
       ["expected_artifact_revision"; "expected_artifact_sha256"; "expected_version"; "id"; "operation_id"; "shared"]
    then Error (error_response (Store.Invalid "expected artifact identity, publication and share version, and operation id"))
    else
      (match List.assoc "id" fields, List.assoc "shared" fields,
             List.assoc "operation_id" fields, List.assoc "expected_version" fields,
             List.assoc "expected_artifact_revision" fields, List.assoc "expected_artifact_sha256" fields with
       | `String id, `Bool requested, `String operation_id, `Int expected_version,
         `Int expected_artifact_revision, `String expected_artifact_sha256
         when Published_artifact.valid_id id && Share.valid_operation_id operation_id && Share.valid_version expected_version
           && Share.valid_version expected_artifact_revision && expected_artifact_revision > 0
           && String_util.is_lowercase_sha256_hex expected_artifact_sha256 ->
         Ok (id, { Share.operation_id; expected_version; requested; expected_artifact_revision; expected_artifact_sha256 })
       | _ -> Error (error_response (Store.Invalid "invalid artifact share operation")))
  | _ -> Error (error_response (Store.Invalid "expected a JSON object"))


type host_detail = Shown | Withheld

(* A shared artifact reads without a token and a private one only with the admin
   token. The route is registered [Ready_read_signed_in]; this checks the token when the
   request carries one. *)
let capability_read handler state request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | Some _ ->
    (match Server_auth_context.current () with
     | None -> handler state ~host_detail:Withheld None request reqd
     | Some { Server_auth_context.caller; _ } ->
       (match caller.Auth_gate.principal, caller.Auth_gate.role with
        | Authz_types.Principal.Human (_ : Authz_types.User_id.t), (Masc_domain.Admin | Masc_domain.Worker) ->
          let host_detail =
            if Server_auth_context.is_admin_session caller then Shown else Withheld
          in
          handler
            state
            ~host_detail
            (Some (Server_auth_context.actor_of_principal caller.Auth_gate.principal))
            request
            reqd
        | Authz_types.Principal.Human (_ : Authz_types.User_id.t), Masc_domain.Player
        | Authz_types.Principal.Service (_ : Authz_types.Service_id.t),
          (Masc_domain.Admin | Masc_domain.Worker | Masc_domain.Player) ->
          Server_auth_gate_wrappers.respond_forbidden
            reqd
            "service and player credentials do not read member artifacts"))
  | None -> Server_auth_gate_wrappers.respond_engine_starting reqd

let parse_revision = function
  | None -> Ok None
  | Some text ->
    match int_of_string_opt text with
    | Some n when n > 0 -> Ok (Some n)
    | Some _ | None -> Error (Store.Invalid "revision must be a positive integer")

let revision_param request = parse_revision (query_param request "revision")

let response_of_pair (json, status) = { status; json }
let ok json = { status = `OK; json }
let artifact_error error = response_of_pair (error_response error)

(* A store failure names files of the host. A reader who is not shown them
   still learns which kind of failure it was. *)
let withheld_message = "artifact store unavailable"

let error_for host_detail (error : Store.error) =
  match host_detail with
  | Shown -> error
  | Withheld ->
    (match error with
     | Store.Unavailable _ -> Store.Unavailable withheld_message
     | Store.Commit_uncertain { id; revision; message = _ } ->
       Store.Commit_uncertain { id; revision; message = withheld_message }
     | Store.Invalid _ | Store.Missing | Store.Conflict _ -> error)

let public_error_response error = error_response (error_for Withheld error)

let share_error_for host_detail (error : Store.share_error) =
  match host_detail with
  | Shown -> error
  | Withheld ->
    (match error with
     | Store.Share_unavailable _ -> Store.Share_unavailable withheld_message
     | Store.Share_invalid _ | Store.Share_missing | Store.Share_operation_reused
     | Store.Share_commit_uncertain _ -> error)

(* A listing diagnostic names a file in the store and says why it could not be
   read. Both are host detail. *)
let withheld_file = "withheld"

let diagnostic_for host_detail (file, message) =
  match host_detail with
  | Shown -> file, message
  | Withheld -> withheld_file, withheld_message

let check_error_response error =
  let module Checks = Published_artifact_check_store in
  let response ?(fields = []) code =
    refusal_pair (Server_refusal.make ~fields code (Checks.error_message error)) in
  match error with
  | Checks.Artifact_error error -> public_error_response error
  | Checks.Invalid _ -> response Server_refusal.Code.(Artifact Invalid_artifact_check)
  | Conflict current ->
    response
      ~fields:["current_check", Option.fold ~none:`Null
        ~some:Published_artifact_check.to_json current]
      Server_refusal.Code.(Artifact Artifact_check_conflict)
  | Unavailable _ -> response Server_refusal.Code.(Artifact Artifact_check_unavailable)
  | Commit_uncertain check ->
    response
      ~fields:["attempted_check", Published_artifact_check.to_json check;
               "recovery", `String "Refresh artifact checks before retrying."]
      Server_refusal.Code.(Artifact Artifact_check_commit_uncertain)

let decode_check_request ~config ~body =
  let open Result.Syntax in
  let* json = match Yojson.Safe.from_string body with
    | json -> Ok json
    | exception Yojson.Json_error _ ->
      Error (check_error_response (Published_artifact_check_store.Invalid "invalid JSON body")) in
  let* json = validate_body_workspace ~config json in
  Result.map_error (fun message ->
    check_error_response (Published_artifact_check_store.Invalid message))
    (Published_artifact_check.request_of_json json)

let check_error error = response_of_pair (check_error_response error)

let list ~host_detail ~base_path =
  match Systhread_host.run ~label:__FUNCTION__ (fun () -> Store.list ~base_path) with
  | Error error -> artifact_error (error_for host_detail error)
  | Ok listing -> ok (`Assoc
      ["artifacts", `List listing.artifacts;
       "diagnostics", `List (List.map (fun diagnostic ->
         let id, error = diagnostic_for host_detail diagnostic in
         `Assoc ["id", `String id; "error", `String error])
         listing.diagnostics)])

let read_document ~prefix ~host_detail ~base_path ~allow_private request =
  match extract_path_param ~prefix (Http.Request.path request), revision_param request with
  | None, _ -> Error (artifact_error (Store.Invalid "artifact id required"))
  | Some _, Error error -> Error (artifact_error error)
  | Some id, Ok revision ->
    match Systhread_host.run ~label:__FUNCTION__ (fun () ->
      Store.read_with_share ~base_path ~id ~revision ~allow_private) with
    | Error (`Share error) when not allow_private && error = Store.Share_missing ->
      Ok `Private
    | Error (`Share error) ->
      Error (response_of_pair (share_error_response (share_error_for host_detail error)))
    | Error (`Artifact error) -> Error (artifact_error (error_for host_detail error))
    | Ok result -> Ok result

let read ~host_detail ~base_path ~actor ~request =
  match read_document ~prefix:"/api/v1/published-artifacts/" ~host_detail ~base_path
          ~allow_private:(Option.is_some actor) request with
  | Error response -> Response response
  | Ok `Private -> Private
  | Ok (`Allowed (snapshot, artifact, selected, content)) ->
      let media_refs =
        Published_artifact.extract_media_refs selected.Published_artifact.format content
      in
      Response (ok (`Assoc
        ["artifact", Published_artifact.summary_to_json ~id:artifact.id selected;
         "content", `String content;
         "media_refs", `List (List.map (fun s -> `String s) media_refs);
         "revisions", `List (List.map Published_artifact.revision_to_json artifact.revisions);
         "shared", `Bool snapshot.shared; "share_version", `Int snapshot.version]))

let publish ~config ~actor ~body =
  match decode_publication_request ~config ~body with
  | Error response -> response_of_pair response
  | Ok publication ->
    match
      Systhread_host.run ~label:__FUNCTION__ (fun () ->
        match Store.publish ~base_path:config.base_path ~author:actor publication with
        | Error _ as err -> err
        | Ok (artifact, revision) ->
          let media_refs =
            Published_artifact.extract_media_refs
              publication.Published_artifact.format
              publication.Published_artifact.content
          in
          let missing_media_refs =
            Workspace_media.known_missing ~base_path:config.base_path media_refs
          in
          Ok (artifact, revision, media_refs, missing_media_refs))
    with
    | Error error -> response_of_pair (public_error_response error)
    | Ok (artifact, revision, media_refs, missing_media_refs) ->
      { status = `Created
      ; json =
          (* The dashboard that sent this opens the link on its own origin. *)
          Published_artifact.publication_to_json
            ~media_refs ~missing_media_refs ~public_base:None ~id:artifact.id revision
      }

let list_checks ~base_path =
  match Systhread_host.run ~label:__FUNCTION__ (fun () -> Published_artifact_check_store.list ~base_path) with
  | Error error -> check_error error
  | Ok listing -> ok (`Assoc
      ["checks", `List (List.map Published_artifact_check.to_json listing.checks);
       "diagnostics", `List (List.map (fun (file, message) ->
         `Assoc ["file", `String file; "error", `String message]) listing.diagnostics)])

let set_check ~config ~actor ~body =
  match decode_check_request ~config ~body with
  | Error response -> response_of_pair response
  | Ok change ->
    match Systhread_host.run ~label:__FUNCTION__ (fun () ->
      Published_artifact_check_store.set ~base_path:config.base_path ~actor change) with
    | Error error -> check_error error
    | Ok check -> ok (`Assoc ["check", Published_artifact_check.to_json check])

let set_share ~config ~body =
  match decode_share_request ~config ~body with
  | Error response -> response_of_pair response
  | Ok (id, change) ->
    match Systhread_host.run ~label:__FUNCTION__ (fun () ->
      let open Result.Syntax in
      let* receipt = Store.change_share ~base_path:config.base_path ~id change in
      let* current = Store.read_share ~base_path:config.base_path ~id in
      Ok (receipt, current)) with
    | Error error -> response_of_pair (share_error_response error)
    | Ok (receipt, current) ->
      let status = match receipt.Share.outcome with Share.Applied _ -> `OK | Share.Conflict _ -> `Conflict in
      { status; json = `Assoc ["id", `String id;
          "receipt", Share.receipt_to_json receipt; "current", Share.snapshot_to_json current] }

let respond_operation ?cors request reqd response =
  respond_no_store_json_value ?cors ~status:response.status request reqd response.json

let respond_private request reqd =
  respond_auth_error request reqd
    (Masc_domain.Auth
       (Masc_domain.Auth_error.Unauthorized
          { reason = Missing_token
          ; message = "Authentication required unless external sharing is enabled for this artifact."
          }))

let shared_view_prefix = Published_artifact.shared_view_prefix

let shared_view_headers =
  [ "content-security-policy",
    "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:; \
     base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
  ; "x-content-type-options", "nosniff"
  ; "referrer-policy", "no-referrer"
  ; "cache-control", "no-store"
  ]

let shared_markdown_renderer =
  let module R = Cmarkit_renderer in
  let inline context = function
    | Cmarkit.Inline.Raw_html (lines, _) ->
      let text = List.map (fun (_, (line, _)) -> line) lines |> String.concat "\n" in
      Cmarkit_html.html_escaped_string context text;
      true
    | _ -> false
  in
  let block context = function
    | Cmarkit.Block.Html_block (lines, _) ->
      R.Context.string context "<pre>";
      List.iter (fun (line, _) ->
        Cmarkit_html.html_escaped_string context line;
        R.Context.byte context '\n') lines;
      R.Context.string context "</pre>\n";
      true
    | _ -> false
  in
  R.compose (Cmarkit_html.renderer ~safe:true ()) (R.make ~inline ~block ())

let render_document (selected : Published_artifact.revision) content =
  match selected.format with
  | Html -> Server_artifact_foundation.inject content
  | Markdown ->
    let title = Buffer.create (String.length selected.title) in
    Cmarkit_html.buffer_add_html_escaped_string title selected.title;
    let body =
      Cmarkit.Doc.of_string ~strict:false content
      |> Cmarkit_renderer.doc_to_string shared_markdown_renderer
    in
    (* The rendered Markdown is plain prose, so it takes the themed foundation:
       one .masc-section gives running-text spacing and .masc-doc the reading
       width, as in an HTML artifact. *)
    Server_artifact_foundation.inject
      ("<!doctype html><html data-masc-foundation=\"on\"><meta charset=\"utf-8\">\n"
       ^ "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
       ^ "<title>" ^ Buffer.contents title ^ "</title>"
       ^ "<main class=\"masc-doc\"><article class=\"masc-section\">\n"
       ^ body ^ "</article></main>")

let view_shared state request reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  match read_document ~prefix:shared_view_prefix ~host_detail:Withheld ~base_path
          ~allow_private:false request with
  | Error response -> respond_operation request reqd response
  | Ok `Private -> respond_private request reqd
  | Ok (`Allowed (_, _, selected, content)) ->
    Http.Response.html ~headers:shared_view_headers
      (render_document selected content) reqd

let add_routes router =
  router
  |> Server_route.get Server_route.Read_auth "/api/v1/published-artifacts" (fun state request reqd ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    Server_auth_gate_wrappers.with_human_member
      reqd
      ~on_member:(fun caller (_ : Authz_state.t) ->
        let host_detail =
          if Server_auth_context.is_admin_session caller then Shown else Withheld
        in
        respond_operation request reqd (list ~host_detail ~base_path)))
  (* A capability-addressed link: the 128-bit random artifact-<32hex> id is the
     capability, so any caller reads it and [capability_read]
     takes an optional credential. A private artifact still answers 401 for
     anonymous callers, while authenticated Human members may read private
     artifacts with non-Admin host details withheld. *)
  |> Server_route.prefix_get Server_route.Ready_read_anyone "/api/v1/published-artifacts/" (capability_read (fun state ~host_detail actor request reqd ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    match read ~host_detail ~base_path ~actor ~request with
    | Response response -> respond_operation request reqd response
    | Private -> respond_private request reqd))
  |> Server_route.prefix_get Server_route.Ready_read_anyone shared_view_prefix view_shared
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/published-artifacts" (fun state actor request reqd ->
    let config = Mcp_server.workspace_config state in
    let cors = public_read_cors_headers request in
    Http.Request.read_body_async reqd (fun body ->
      respond_operation ~cors request reqd (publish ~config ~actor ~body)))
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/published-artifact-checks" (fun state _actor request reqd ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    respond_operation request reqd (list_checks ~base_path))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/published-artifact-checks" (fun state actor request reqd ->
    let config = Mcp_server.workspace_config state in
    let cors = public_read_cors_headers request in
    Http.Request.read_body_async reqd (fun body ->
      respond_operation ~cors request reqd (set_check ~config ~actor ~body)))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/published-artifact-shares" (fun state _actor request reqd ->
    let config = Mcp_server.workspace_config state in
    let cors = public_read_cors_headers request in
    Http.Request.read_body_async reqd (fun body ->
      respond_operation ~cors request reqd (set_share ~config ~body)))
