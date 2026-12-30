module Http = Http_server_eio
module Answer = Server_model_answer
module Check = Server_model_check
module Connection = Server_model_connection
module Editor = Server_runtime_config_editor
module Fields = Json_decode_fields
module Refusal = Server_refusal
module Wire = Runtime_models_wire
open Result.Syntax

let request_of_body body =
  let* fields = Server_json_object_body.fields body in
  let request = `Assoc fields in
  let* _ =
    Fields.object_fields ~context:"the request" ~required:[ "expected_revision"; "changes" ] request
  in
  let* revision = Connection.expected_revision request in
  let* changes = Fields.required_member request "changes" in
  let+ changes = Wire.changes_of_yojson changes in
  revision, changes
;;

(* --- A save that landed --- *)

let saved state agent_name ~operation (edit : Runtime_models_commit.models_edit) =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let receipt = edit.receipt in
  let observation = receipt.observation in
  (* The file is replaced: a client that leaves now must not stop the Skill
     snapshot or the audit row from following it. *)
  let skills =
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
  let warnings =
    match skills with
    | Ok (Server_skill_snapshot_runtime.Applied _ | Superseded _) -> []
    | Error _ -> [ "The Skill settings of the file were not applied." ]
  in
  Answer.saved ~warnings edit
;;

(* --- Routes --- *)

let respond request reqd = function
  | Ok fields -> Http.Response.json_value ~request (`Assoc fields) reqd
  | Error refusal ->
    let status, json = Refusal.to_status_and_json refusal in
    Http.Response.json_value ~status ~request json reqd
;;

let refused state agent_name ~operation ~body (refusal : Refusal.t) =
  Editor.audit_runtime_config_write
    state
    agent_name
    ~operation
    ~text:body
    ~outcome:(Audit_log.Failure refusal.message)
    ();
  refusal
;;

let save state agent_name body =
  let* expected_source_revision, changes =
    Result.map_error Answer.unread (request_of_body body)
  in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let operation = Editor.Runtime_config_models { accounts = []; changes } in
  Runtime_models_commit.edit_models
    ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
    ~expected_source_revision
    changes
  |> Result.map (saved state agent_name ~operation)
  |> Result.map_error (fun error ->
    refused state agent_name ~operation ~body (Answer.not_saved error))
;;

let connect state agent_name body =
  let* request = Result.map_error Answer.unread (Connection.request_of_body body) in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let wanted, changes = Connection.accounts_and_changes request.wanted in
  let connecting accounts = Editor.Runtime_config_models { accounts; changes } in
  match Connection.connect ~base_path ~actor:(Some agent_name) request with
  | Ok (edit, made) ->
    let id ({ account; models = _ } : Connection.connected) = account.id in
    Ok
      (saved state agent_name ~operation:(connecting (List.map id made)) edit
       @ Answer.connected request.wanted edit made)
  | Error failure ->
    let name ({ target; call = _ } : Connection.account) = Connection.name_of_target target in
    (* The body can hold a key, and only its size is written down. *)
    Error
      (refused
         state
         agent_name
         ~operation:(connecting (List.map name wanted))
         ~body
         (Answer.not_connected failure))
;;

let remove_login state agent_name body =
  let* { Connection.client; service; account_id } =
    Result.map_error Answer.unread (Connection.kept_login_of_body body)
  in
  Server_setup_unused_accounts.remove_login state ~actor:agent_name client ~account_id
  |> Result.map (fun () ->
    [ "ok", `Bool true
    ; "removed", `String "account_home"
    ; "service", `String (Runtime_service.name service)
    ; "kept_login", `String account_id
    ])
  |> Result.map_error (fun (status, message) -> Refusal.message_only ~status message)
;;

let models_listed state _agent_name body =
  let* account = Result.map_error Answer.unread (Connection.account_of_body body) in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  Connection.listed ~base_path account
  |> Result.map (fun models -> [ "models", Answer.listed_by_account models ])
  |> Result.map_error (fun refusal -> Answer.not_connected (Refused refusal))
;;

(* One event for each step. The stream ends when each has one, and a window that
   closes ends it earlier: the response then cancels what still runs. *)
let check ~sw ~clock state request reqd body =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let unavailable = Refusal.make Refusal.Code.Service_unavailable in
  let ready =
    let* wanted = Result.map_error Answer.unread (Check.request_of_body body) in
    let* settings = Result.map_error unavailable (Check.settings ~base_path) in
    let* prepared = Check.prepare settings wanted |> Option.to_result ~none:Answer.revision_conflict in
    let+ env =
      Eio_context.get_env_opt ()
      |> Option.to_result ~none:(unavailable "The environment of this server is not up yet.")
    in
    prepared, env
  in
  match ready with
  | Error refusal -> respond request reqd (Error refusal)
  | Ok (prepared, env) ->
    let headers =
      Httpun.Headers.of_list (Http.Response.scoped_headers () @ Server_sse_headers.stream No_store)
    in
    let stream =
      Server_sse_response.respond
        ~sw
        ~clock
        ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
        ~flush_headers_immediately:true
        reqd
        (Httpun.Response.create ~headers `OK)
    in
    Server_sse_response.serve ~sw stream (fun () ->
      Check.run ~env prepared ~say:(fun answer ->
        match
          Server_sse_response.send stream (Sse_wire.format_event_yojson ~event_type:"step" answer)
        with
        | Written | Closed | Stalled -> ()))
;;

let models_path = "/api/v1/runtime/models"
let accounts_path = "/api/v1/runtime/models/accounts"
let listed_path = "/api/v1/runtime/models/listed"
let check_path = "/api/v1/runtime/models/check"

let add_routes ~sw ~clock router =
  let post path answer =
    Server_route.post
      (Server_route.Token_permission Masc_domain.CanAdmin)
      path
      (fun state agent_name request reqd ->
         Http.Request.read_body_async reqd (fun body ->
           respond request reqd (answer state agent_name body)))
  in
  router
  |> post models_path save
  |> post accounts_path connect
  |> post "/api/v1/runtime/models/logins/remove" remove_login
  |> post listed_path models_listed
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       check_path
       (fun state _agent_name request reqd ->
          Http.Request.read_body_async reqd (check ~sw ~clock state request reqd))
;;
