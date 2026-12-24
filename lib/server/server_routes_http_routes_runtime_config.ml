(* server_routes_http_routes_runtime_config — HTTP routes that edit runtime.toml
   as text.

   The raw source (read, preview, save) and the [tui] preferences. The models,
   accounts and orders are edited through Server_routes_http_routes_runtime_models.
   Server_routes_http_routes_dashboard.add_routes registers this group in the
   middle of its own pipeline. *)

open Server_runtime_config_editor

module Http = Http_server_eio
module Keeper_api_types = Server_dashboard_http_keeper_api_types

let runtime_config_source_text fields =
  match List.filter (fun (key, _) -> String.equal key "source_text") fields with
  | [_, `String source_text] -> Ok source_text
  | [_] -> Error "source_text must be a string"
  | [] -> Error "source_text required"
  | _ -> Error "source_text must occur exactly once"

let parse_runtime_config_raw_body body_str =
  Result.bind (Server_json_object_body.fields body_str) runtime_config_source_text

let parse_runtime_config_raw_save_body body_str =
  let open Result.Syntax in
  let* fields = Server_json_object_body.fields body_str in
  let* source_text = runtime_config_source_text fields in
  (* Require one revision: duplicate revision fields cannot identify an editor base. *)
  let* revision = match List.filter (fun (key, _) -> String.equal key "expected_source_revision") fields with
   | [_, `String revision] when String_util.is_lowercase_sha256_hex revision -> Ok revision
   | [] -> Error "expected_source_revision required"
   | [_] -> Error "expected_source_revision must be lowercase SHA-256 hex"
   | _ -> Error "expected_source_revision must occur exactly once" in
  let* path = match List.filter (fun (key, _) -> String.equal key "expected_source_path") fields with
   | [_, `String path] when path <> "" && not (String.contains path '\000') -> Ok path
   | [] -> Error "expected_source_path required"
   | [_] -> Error "expected_source_path must be a nonempty path without NUL"
   | _ -> Error "expected_source_path must occur exactly once" in
  Ok (source_text, revision, path)
;;

let runtime_config_path_error_status message =
  if String.equal message Runtime.runtime_config_path_missing_message
  then `Not_found
  else `Internal_server_error

let keeper_validation_error_message report =
  match
    List.find_opt
      (fun issue -> issue.Keeper_runtime_config.severity = Keeper_runtime_config.Error)
      report.Keeper_runtime_config.issues
  with
  | Some issue -> Printf.sprintf "%s: %s" issue.key issue.detail
  | None -> "Keeper runtime setting validation failed"
;;

let respond_keeper_validation_error ~request reqd report =
  Http.Response.json_value
    ~status:`Bad_request
    ~request
    (`Assoc
      [ "ok", `Bool false
      ; "error", `String (keeper_validation_error_message report)
      ; "validation", Keeper_runtime_config.validation_report_to_yojson report
      ; "keeper_setting_schema", Keeper_runtime_config.setting_schema_to_yojson ()
      ])
    reqd
;;

let handle_runtime_config_raw_post state agent_name req reqd body_str =
  match parse_runtime_config_raw_save_body body_str with
  | Error msg ->
    Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd msg
  | Ok (source_text, expected_source_revision, expected_source_path) ->
    (* Audit metadata excludes the source, which can contain provider secrets. *)
    (match Keeper_runtime_config.validate_source_text source_text with
     | Error msg ->
       audit_runtime_config_write state agent_name
         ~operation:Runtime_config_raw_save ~text:source_text
         ~outcome:(Audit_log.Failure msg) ();
       Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd
         ("runtime config parse failed: " ^ msg)
     | Ok report when not (Keeper_runtime_config.validation_report_is_valid report) ->
       let detail = keeper_validation_error_message report in
       audit_runtime_config_write state agent_name
         ~operation:Runtime_config_raw_save ~text:source_text
         ~outcome:(Audit_log.Failure detail) ();
       respond_keeper_validation_error ~request:req reqd report
     | Ok _ ->
       (match Runtime.save_config_text_if_current ~expected_source_path ~expected_source_revision source_text with
        | Error (Runtime.Config_edit_failed msg) ->
          audit_runtime_config_write state agent_name
            ~operation:Runtime_config_raw_save ~text:source_text
            ~outcome:(Audit_log.Failure msg) ();
          Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd msg
        | Error (Runtime.Config_source_conflict current) ->
          Http.Response.json_value ~status:`Conflict ~request:req
            (Server_refusal.json
               ~code:Server_refusal.Code.Revision_conflict
               ~fields:
                 [ ( "current"
                   , `Assoc
                       [ "source_path", `String current.path
                       ; "source_text", `String current.source_text
                       ; ( "source_revision"
                         , `String
                             (Runtime.config_source_revision_to_string
                                current.source_revision) )
                       ] )
                 ]
               "runtime configuration changed; reload before saving")
            reqd
        | Ok receipt ->
          respond_runtime_config_commit state agent_name
            ~operation:Runtime_config_raw_save ~receipt req reqd))
;;

(* GET /api/v1/tui/preferences, after authentication: the [tui] settings of
   the runtime.toml this server writes. *)
let handle_tui_preferences_get state req reqd =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  Http.Response.json_value ~request:req
    (Tui_preference.settings_to_yojson
       (Tui_preference.read_settings
          ~path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)))
    reqd

(* POST /api/v1/tui/preferences, after authentication: one change to the
   [tui] table of runtime.toml, parsed at the door (RFC-0482 §3.1). The edit
   goes through Runtime's config write lock and commit, so the commit
   announces runtime_config_changed like every other save. A change that
   leaves the text as it is -- a second visit to the same chat, a hint
   already retired -- writes, audits and announces nothing. The [tui] keys
   are not read by the Skill catalog, so, as when the terminal wrote them
   itself, the commit does not republish it. The answer carries the commit
   receipt and not the file: the reader already holds its choice. *)
let handle_tui_preference_post state agent_name req reqd body_str =
  match
    match Yojson.Safe.from_string body_str with
    | json -> Tui_preference.change_of_yojson json
    | exception Yojson.Json_error detail -> Error ("invalid JSON: " ^ detail)
  with
  | Error msg -> Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd msg
  | Ok change ->
    let operation = Runtime_config_tui_preference change in
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    (match
       Runtime.edit_config_text_if_changed
         ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
         (fun content ->
            Tui_preference.edit change content
            |> Result.map_error Toml_line_editor.refusal_message)
     with
     | Error msg ->
       audit_runtime_config_write state agent_name ~operation ~text:body_str
         ~outcome:(Audit_log.Failure msg) ();
       Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd msg
     | Ok (Runtime.Config_text_unchanged { observation; lock_warnings }) ->
       Http.Response.json_value ~request:req
         (`Assoc
            [ "ok", `Bool true
            ; "state", `String "unchanged"
            ; "change", Tui_preference.change_to_yojson change
            ; ( "source_revision"
              , `String (Runtime.config_source_revision_to_string observation.source_revision) )
            ; "warnings", `List (List.map Runtime.config_lock_warning_to_yojson lock_warnings)
            ])
         reqd
     | Ok (Runtime.Config_text_committed receipt) ->
       let observation = receipt.Runtime.observation in
       Eio.Cancel.protect (fun () ->
         audit_runtime_config_write state agent_name ~path:observation.path ~receipt ~operation
           ~text:observation.source_text ~outcome:Audit_log.Success ());
       Http.Response.json_value ~request:req
         (`Assoc
            [ "ok", `Bool true
            ; "state", `String "committed"
            ; "change", Tui_preference.change_to_yojson change
            ; "commit", Runtime.config_commit_receipt_to_yojson receipt
            ])
         reqd)

let add_routes router =
  router
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/config/raw" (fun _state _agent_name req reqd ->
           match Runtime.load_config_observation () with
           | Ok observation ->
             Http.Response.json_value ~compress:true ~request:req
               (runtime_config_raw_json
                  ~source_revision:observation.source_revision
                  ~path:observation.path
                  ~source_text:observation.source_text
                  ~operation:"read"
                  ~routing_applied_at:None
                  ())
               reqd
           | Error msg ->
             Keeper_api_types.respond_error
               ~status:(runtime_config_path_error_status msg)
               ~request:req reqd msg)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/config/raw/preview" (fun _state _agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             match parse_runtime_config_raw_body body_str with
             | Error msg ->
               Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd msg
             | Ok source_text ->
               (match Keeper_runtime_config.validate_source_text source_text with
                | Error msg ->
                  Keeper_api_types.respond_error
                    ~status:`Bad_request
                    ~request:req
                    reqd
                    ("runtime config parse failed: " ^ msg)
                | Ok report ->
                  let schema_ok =
                    Keeper_runtime_config.validation_report_is_valid report
                  in
                  (* The raw-save path (Runtime.save_config_text) rejects text
                     that parses and passes the keeper schema but fails the
                     runtime parser. Run that same precondition here so can_save
                     cannot advertise a save guaranteed to fail. Mirror the save
                     order: the runtime check only runs once the schema is
                     valid. *)
                  let runtime_error, exact_output_warnings =
                    if schema_ok
                    then (
                      match Runtime.preview_config_text source_text with
                      | Ok warnings -> None, warnings
                      | Error msg -> Some msg, [])
                    else None, []
                  in
                  let can_save = schema_ok && Option.is_none runtime_error in
                  Http.Response.json_value
                    ~compress:true
                    ~request:req
                    (`Assoc
                      [ "ok", `Bool true
                      ; "can_save", `Bool can_save
                      ; "validation", Keeper_runtime_config.validation_report_to_yojson report
                      ; ( "runtime_validation"
                        , match runtime_error with
                          | None -> `Null
                          | Some msg -> `String msg )
                      ; ( "exact_output_warnings"
                        , `List (List.map (fun warning -> `String warning) exact_output_warnings) )
                      ; "keeper_setting_schema", Keeper_runtime_config.setting_schema_to_yojson ()
                      ])
                    reqd)))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/config/raw" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             handle_runtime_config_raw_post state agent_name req reqd body_str))
  (* RFC-0482 §3.1: a terminal reader starts from the [tui] table the server
     writes, not from whichever runtime.toml its own environment finds. Only
     the settings are sent; the file carries provider configuration. *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState) "/api/v1/tui/preferences" (fun state _agent_name req reqd ->
         handle_tui_preferences_get state req reqd)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/tui/preferences" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             handle_tui_preference_post state agent_name req reqd body_str))

module For_testing = struct
  let handle_runtime_config_raw_post = handle_runtime_config_raw_post
  let handle_tui_preference_post = handle_tui_preference_post
  let handle_tui_preferences_get = handle_tui_preferences_get
end
