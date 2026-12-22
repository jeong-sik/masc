module Http = Http_server_eio
module Editor = Server_runtime_config_editor
module Fields = Json_decode_fields
module Wire = Runtime_models_wire
module Code = Server_refusal.Code
open Result.Syntax

let request_of_body body =
  let* fields = Server_json_object_body.fields body in
  let request = `Assoc fields in
  let* () =
    Fields.require_exact_object_fields "the request" [ "expected_revision"; "changes" ] request
  in
  let* revision = Fields.required_nonempty_string_field request "expected_revision" in
  let* changes = Fields.required_member request "changes" in
  let+ changes = Wire.changes_of_yojson changes in
  revision, changes
;;

(* What the save left behind the file. The write itself has landed. *)
let warnings (receipt : Runtime.config_commit_receipt) skills =
  let disk =
    match receipt.durability with
    | Durable -> []
    | Durability_unconfirmed { detail } -> [ "The disk did not confirm the write: " ^ detail ]
  in
  let locks =
    List.map
      (function
        | Runtime.Config_lock_release_unconfirmed detail ->
          "The lock on the file may still be held: " ^ detail)
      receipt.lock_warnings
  in
  let registry =
    match receipt.exact_output_registry with
    | Exact_output_registry_replaced _ -> []
    | (Exact_output_registry_unpublished | Exact_output_registry_kept _) as application ->
      [ "Exact-output registry " ^ Runtime.exact_output_registry_application_to_string application ]
  in
  let skills =
    match skills with
    | Ok (Server_skill_snapshot_runtime.Applied _ | Superseded _) -> []
    | Error _ -> [ "The Skill settings of the file were not applied." ]
  in
  disk @ locks @ registry @ skills
;;

let handle_post state agent_name request reqd body =
  let answer ?status value = Http.Response.json_value ?status ~request value reqd in
  match request_of_body body with
  | Error message ->
    answer ~status:`Bad_request (Server_refusal.json ~code:Code.Invalid_request message)
  | Ok (expected_source_revision, changes) ->
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    let operation = Editor.Runtime_config_models changes in
    let refused ~status ?code ?fields message =
      Editor.audit_runtime_config_write
        state
        agent_name
        ~operation
        ~text:body
        ~outcome:(Audit_log.Failure message)
        ();
      answer ~status (Server_refusal.json ?code ?fields message)
    in
    (match
       Runtime.edit_models
         ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
         ~expected_source_revision
         changes
     with
     | Error (Models_refused refusals) ->
       refused
         ~status:`Bad_request
         ~code:(Code.Runtime_config Model_settings_refused)
         ~fields:[ "refusals", `List (List.map Wire.refusal_to_yojson refusals) ]
         (String.concat "; " (List.map Wire.refusal_text refusals))
     | Error (Models_source_conflict _) ->
       refused
         ~status:`Conflict
         ~code:Code.Revision_conflict
         "runtime.toml changed since it was read; read the model settings again"
     | Error (Models_edit_failed detail) -> refused ~status:`Bad_request detail
     | Ok { receipt; undo } ->
       let observation = receipt.observation in
       (* The file is replaced: a client that leaves now must not stop the
          Skill snapshot or the audit row from following it. *)
       let skill_application =
         Eio.Cancel.protect (fun () ->
           let skill_application = Server_skill_snapshot_runtime.apply_commit ~base_path receipt in
           Editor.audit_runtime_config_write
             state
             agent_name
             ~path:observation.path
             ~receipt
             ~skill_application
             ~operation
             ~text:observation.source_text
             ~outcome:Audit_log.Success
             ();
           skill_application)
       in
       answer
         (`Assoc
            [ "ok", `Bool true
            ; ( "revision"
              , `String (Runtime.config_source_revision_to_string observation.source_revision) )
            ; ( "undo"
              , Option.fold
                  ~none:`Null
                  ~some:(fun changes -> `List (List.map Wire.change_to_yojson changes))
                  undo )
            ; ( "warnings"
              , `List
                  (List.map (fun warning -> `String warning) (warnings receipt skill_application))
              )
            ]))
;;

let add_routes router =
  router
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/runtime/models"
       (fun state agent_name request reqd ->
          Http.Request.read_body_async reqd (handle_post state agent_name request reqd))
;;

module For_testing = struct
  let handle_post = handle_post
end
