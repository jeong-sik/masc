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
  | Withheld -> Store.withhold ~message:withheld_message error

let public_error_response error = error_response (error_for Withheld error)

let share_error_for host_detail (error : Store.share_error) =
  match host_detail with
  | Shown -> error
  | Withheld -> Store.withhold_share ~message:withheld_message error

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
         "media_refs", Json_encode.string_list (List.map Agent_core_sha256.to_hex media_refs);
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
      (* Replaying an operation can return an old receipt after a revocation.
         Only the current observation determines the link. *)
      let current_share_url =
        match Published_artifact.configured_share_url ~shared:current.Share.shared id with
        | None -> `Null
        | Some url -> `String url
      in
      { status; json = `Assoc ["id", `String id;
          "receipt", Share.receipt_to_json receipt; "current", Share.snapshot_to_json current;
          "current_share_url", current_share_url] }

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
     font-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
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
  | Html | Html_with_scripts -> Artifact_foundation.inject content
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
    Artifact_foundation.inject
      ("<!doctype html><html data-masc-foundation=\"on\"><meta charset=\"utf-8\">\n"
       ^ "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
       ^ "<title>" ^ Buffer.contents title ^ "</title>"
       ^ "<main class=\"masc-doc\"><article class=\"masc-section\">\n"
       ^ body ^ "</article></main>")

(* A page without charts is answered as it is, and so is one with charts when
   this server has no drawing: the reader gets the numbers in their tables. *)
let drawing_for content =
  Systhread_host.run ~label:__FUNCTION__ (fun () ->
    if not (Artifact_foundation.may_have_charts content) then None
    else
      match Server_shared_chart_page.drawing () with
      | Ok drawing -> Some drawing
      | Error reason ->
        Log.Misc.warn "a shared page shows tables in place of its charts: %s" reason;
        None)

let view_shared state request reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  match read_document ~prefix:shared_view_prefix ~host_detail:Withheld ~base_path
          ~allow_private:false request with
  | Error response -> respond_operation request reqd response
  | Ok `Private -> respond_private request reqd
  | Ok (`Allowed (_, _, selected, content)) ->
    let page = render_document selected content in
    let title = selected.Published_artifact.title in
    let as_it_is () = Http.Response.html ~headers:shared_view_headers page reqd in
    (match selected.Published_artifact.format with
     | Html_with_scripts -> Server_shared_scripted_page.respond ~title ~page reqd
     | Markdown -> as_it_is ()
     | Html ->
       (match drawing_for content with
        | None -> as_it_is ()
        | Some drawing -> Server_shared_chart_page.respond ~drawing ~title ~page reqd))

let export_prefix = "/api/v1/published-artifact-exports/"

type exported = { filename : string; content_type : string; bytes : string }
type export_result = Export_private | Export_refused of response | Exported of exported

let refusal_response refusal = response_of_pair (refusal_pair refusal)

let export_error_response (error : Server_published_artifact_export.error) =
  match error with
  | No_table ->
    refusal_response
      (Server_refusal.make Server_refusal.Code.(Draft No_table)
         "artifact contains no tables to export as xlsx")
  | Input_too_large ->
    refusal_response
      (Server_refusal.make Server_refusal.Code.(Attachment Payload_too_large)
         (Printf.sprintf "the page and its pictures exceed %d bytes"
            Document_renderer.page_input_max_bytes))
  | Input_unavailable ->
    refusal_response
      (Server_refusal.make Server_refusal.Code.(Artifact Artifact_unavailable) withheld_message)
  | Refused refusal ->
    refusal_response (Server_document_renderer_refusal.refused refusal)
  | Unavailable reason ->
    refusal_response (Server_document_renderer_refusal.unavailable reason)

let export_format_param request =
  match query_param request "format" with
  | None -> Error (Store.Invalid "format is required")
  | Some raw ->
    Option.to_result (Page_export_format.of_string raw)
      ~none:(Store.Invalid
        ("format must be one of "
         ^ String.concat ", " (List.map Page_export_format.to_string Page_export_format.all)))

(* The renderer keeps a page's scripts in the HTML it answers with, and a saved
   file has no frame to hold them. *)
let saves_live_scripts (written : Published_artifact.format) (asked : Page_export_format.t) =
  match written, asked with
  | Published_artifact.Html_with_scripts, Page_export_format.Html -> true
  | Published_artifact.Html_with_scripts, Page_export_format.(Markdown | Document _)
  | ( Published_artifact.(Markdown | Html)
    , Page_export_format.(Html | Markdown | Document _) ) -> false

let exporting_mu = Stdlib.Mutex.create ()
let exporting : (string, unit) Hashtbl.t = Hashtbl.create 16

(* One conversion runs at a time for the whole server. With one export per
   reader, no more requests wait than there are readers, and nobody fills the
   line alone. *)
let as_only_export ~actor export =
  let admitted =
    Stdlib.Mutex.protect exporting_mu (fun () ->
      if Hashtbl.mem exporting actor
      then false
      else (
        Hashtbl.add exporting actor ();
        true))
  in
  if not admitted
  then
    Export_refused
      (refusal_response
         (Server_refusal.make Server_refusal.Code.(Artifact Artifact_export_in_progress)
            "your previous export has not finished; ask again when it has"))
  else
    Fun.protect export ~finally:(fun () ->
      Stdlib.Mutex.protect exporting_mu (fun () -> Hashtbl.remove exporting actor))

(* A conversion runs a container, so the anonymous reader of a shared link does
   not start one. *)
let export ?runner ~host_detail ~base_path ~actor ~request () =
  match actor, export_format_param request with
  | None, _ -> Export_private
  | Some _, Error error -> Export_refused (artifact_error error)
  | Some actor, Ok format ->
    match read_document ~prefix:export_prefix ~host_detail ~base_path ~allow_private:true request with
    | Error response -> Export_refused response
    | Ok `Private -> Export_private
    | Ok (`Allowed (_, _, selected, _))
      when saves_live_scripts selected.Published_artifact.format format ->
      Export_refused
        (artifact_error
           (Store.Invalid "a page that carries scripts is not exported as html"))
    | Ok (`Allowed (_, artifact, selected, _)) ->
      (* The request may wait for others, so the body is read again in its turn. *)
      let page () =
        Systhread_host.run ~label:__FUNCTION__ (fun () ->
          match
            Store.read ~base_path ~id:artifact.Published_artifact.id
              ~revision:(Some selected.Published_artifact.revision)
          with
          | Error error ->
            Error (Server_published_artifact_export.input_unavailable (Store.error_message error))
          | Ok (_, revision, content) ->
            Ok
              { Server_published_artifact_export.html = render_document revision content
              ; media_refs =
                  Published_artifact.extract_media_refs revision.Published_artifact.format content
              })
      in
      let may_read store meta =
        Server_routes_http_routes_attachments.authorize_http_read_meta ~store ~meta in
      as_only_export ~actor @@ fun () ->
      match
        Server_published_artifact_export.export ?runner ~may_read ~base_path ~format ~page ()
      with
      | Error error -> Export_refused (export_error_response error)
      | Ok bytes ->
        Exported
          { bytes
          ; content_type = Page_export_format.content_type format
          ; filename =
              Server_published_artifact_export.filename ~title:selected.title
                ~id:artifact.Published_artifact.id ~revision:selected.revision format
          }

let respond_exported { filename; content_type; bytes } request reqd =
  let disposition =
    Server_routes_http_routes_attachments.format_content_disposition
      ~download:true ~fallback_name:"artifact" filename in
  Http.Response.bytes ~content_type
    ~headers:
      ([ "content-disposition", disposition
       ; "x-content-type-options", "nosniff"
       ; "content-security-policy", "default-src 'none'; sandbox"
       ; "cache-control", "no-store"
       ]
       @ public_read_cors_headers request)
    bytes reqd

let add_routes router =
  router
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
  |> Server_route.get Server_route.Always_public Server_page_frame.shared_path
       (fun _ reqd -> Server_page_frame.respond_shared reqd)
  |> Server_route.prefix_get Server_route.Ready_read_signed_in export_prefix (capability_read (fun state ~host_detail actor request reqd ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    match export ~host_detail ~base_path ~actor ~request () with
    | Exported exported -> respond_exported exported request reqd
    | Export_refused response -> respond_operation request reqd response
    | Export_private -> respond_private request reqd))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/published-artifacts" (fun state actor request reqd ->
    let config = Mcp_server.workspace_config state in
    let cors = public_read_cors_headers request in
    Http.Request.read_body_async reqd (fun body ->
      respond_operation ~cors request reqd (publish ~config ~actor ~body)))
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
