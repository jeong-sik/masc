module Http = Http_server_eio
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
  let* () =
    Fields.require_exact_object_fields "the request" [ "expected_revision"; "changes" ] request
  in
  let* revision = Fields.required_nonempty_string_field request "expected_revision" in
  let* changes = Fields.required_member request "changes" in
  let+ changes = Wire.changes_of_yojson changes in
  revision, changes
;;

(* --- A save that landed --- *)

(* The folder of the key files serves every workspace of the computer, and
   another one may use the key: its file stays, and the answer says so. *)
let keys_left ~before ~after =
  let files (config : Runtime_schema.config) =
    List.filter_map
      (fun (account : Runtime_schema.provider) ->
         match account.transport, account.credentials with
         | Http _, Some (File path) -> Some (path, account.display_name)
         | Http _, (Some (Env _ | Inline _) | None) | Cli _, (Some _ | None) -> None)
      config.providers
  in
  let kept = files after in
  List.filter (fun (path, _) -> not (List.mem_assoc path kept)) (files before) |> List.map snd
;;

(* What the save left behind the file. The write itself has landed. *)
let warnings
      ({ receipt; unapplied; comments_lost; before; after; undo = _ } : Runtime.models_edit)
      skills
  =
  let comments =
    if comments_lost
    then
      [ "Comments inside the settings that were rewritten are gone from the file. Taking the \
         change back does not bring them back."
      ]
    else []
  in
  let keys =
    List.map
      (fun label ->
         Printf.sprintf
           "The key of %s is still on this computer. If nothing else uses it, revoke it where \
            it was made."
           label)
      (keys_left ~before ~after)
  in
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
  let skills =
    match skills with
    | Ok (Server_skill_snapshot_runtime.Applied _ | Superseded _) -> []
    | Error _ -> [ "The Skill settings of the file were not applied." ]
  in
  comments @ keys @ disk @ locks @ unapplied @ skills
;;

let saved state agent_name ~operation (edit : Runtime.models_edit) =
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
  [ "ok", `Bool true
  ; "revision", `String (Runtime.config_source_revision_to_string observation.source_revision)
  ; ( "undo"
    , Option.fold
        ~none:`Null
        ~some:(fun changes -> `List (List.map Wire.change_to_yojson changes))
        edit.undo )
  ; "warnings", `List (List.map (fun warning -> `String warning) (warnings edit skills))
  ]
;;

(* --- A save that did not --- *)

let settings_refused refusals message =
  Refusal.make
    ~fields:[ "refusals", `List refusals ]
    (Refusal.Code.Runtime_config Model_settings_refused)
    message
;;

let not_saved : Runtime.models_edit_error -> Refusal.t = function
  | Models_refused refusals ->
    settings_refused
      (List.map Wire.refusal_to_yojson refusals)
      (String.concat "; " (List.map Wire.refusal_text refusals))
  | Models_source_conflict _ ->
    Refusal.make
      ~status:`Conflict
      Refusal.Code.Revision_conflict
      "runtime.toml changed since it was read; read the model settings again"
  | Models_edit_failed detail -> Refusal.message_only ~status:`Bad_request detail
;;

let not_connected : Connection.failure -> Refusal.t = function
  | Not_saved error -> not_saved error
  | Refused refusal ->
    let because ?(fields = []) code message =
      settings_refused [ `Assoc (("code", `String code) :: fields) ] message
    in
    (match refusal with
     | Login_not_finished -> because "login_not_finished" "the login has not signed anybody in"
     | Not_on_this_computer what ->
       because
         "not_on_this_computer"
         ~fields:[ "missing", `String what ]
         (Printf.sprintf "%s is not on this computer" what)
     | Not_a_key -> because "not_a_key" "a key is one line of text"
     | Key_refused -> because "key_refused" "the server asks for a key, or does not take this one"
     | Not_a_model_server detail ->
       because "not_a_model_server" ~fields:[ "detail", `String detail ] detail
     | Unfit detail -> Refusal.make Refusal.Code.Invalid_request detail
     | Unavailable detail -> Refusal.make Refusal.Code.Service_unavailable detail)
;;

(* --- Routes --- *)

let respond request reqd = function
  | Ok fields -> Http.Response.json_value ~request (`Assoc fields) reqd
  | Error refusal ->
    let status, json = Refusal.to_status_and_json refusal in
    Http.Response.json_value ~status ~request json reqd
;;

let unread message = Refusal.make Refusal.Code.Invalid_request message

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
  let* expected_source_revision, changes = Result.map_error unread (request_of_body body) in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let operation = Editor.Runtime_config_models changes in
  Runtime.edit_models
    ~runtime_config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
    ~expected_source_revision
    changes
  |> Result.map (saved state agent_name ~operation)
  |> Result.map_error (fun error ->
    refused state agent_name ~operation ~body (not_saved error))
;;

let places_calling account config =
  let calls_it ({ calls; step = _; start = _ } : Runtime_schema.answered_step) =
    List.exists
      (fun (call : Runtime_schema.step_call) -> String.equal call.account account)
      calls
  in
  List.filter_map
    (fun (place, steps) -> if List.exists calls_it steps then Some place else None)
    (Runtime_schema.steps_by_place config)
;;

let connect state agent_name body =
  let* request = Result.map_error unread (Connection.request_of_body body) in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  match Connection.connect ~base_path ~actor:agent_name request with
  | Ok (edit, account) ->
    let operation = Editor.Runtime_config_account_added account.id in
    Ok
      (saved state agent_name ~operation edit
       @ (("account", `String account.id)
          :: Wire.places_fields (places_calling account.id edit.after)))
  | Error failure ->
    let operation = Editor.Runtime_config_account_added (Connection.name_of_target request.target) in
    (* The body can hold a key, and only its size is written down. *)
    Error (refused state agent_name ~operation ~body (not_connected failure))
;;

let remove_login state agent_name body =
  let* client, account_id = Result.map_error unread (Connection.kept_login_of_body body) in
  Server_setup_unused_accounts.remove_login state ~actor:agent_name client ~account_id
  |> Result.map (fun () -> [ "ok", `Bool true ])
  |> Result.map_error (fun (status, message) -> Refusal.message_only ~status message)
;;

let models_listed state _agent_name body =
  let* account =
    Result.map_error unread
      (let* fields = Server_json_object_body.fields body in
       let request = `Assoc fields in
       let* () = Fields.require_exact_object_fields "the request" [ "account" ] request in
       Fields.required_nonempty_string_field request "account")
  in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let model ({ id; context; tools; _ } : Runtime_model_discovery.model) : Yojson.Safe.t =
    `Assoc
      [ "model", `String id
      ; "window", Option.fold ~none:`Null ~some:(fun tokens -> `Int tokens) context
      ; "takes_tools", Option.fold ~none:`Null ~some:(fun takes -> `Bool takes) tools
      ]
  in
  Connection.listed ~base_path account
  |> Result.map (fun models -> [ "models", `List (List.map model models) ])
  |> Result.map_error (fun refusal -> not_connected (Refused refusal))
;;

(* One event for each step. The stream ends when each has one, and a window that
   closes ends it earlier: the response then cancels what still runs. *)
let check ~sw ~clock state request reqd body =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let unavailable = Refusal.make Refusal.Code.Service_unavailable in
  let ready =
    let* steps = Result.map_error unread (Check.steps_of_body body) in
    let* settings = Result.map_error unavailable (Check.settings ~base_path) in
    let+ env =
      Eio_context.get_env_opt ()
      |> Option.to_result ~none:(unavailable "The environment of this server is not up yet.")
    in
    steps, settings, env
  in
  match ready with
  | Error refusal -> respond request reqd (Error refusal)
  | Ok (steps, settings, env) ->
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
      Check.run ~env settings steps ~say:(fun answer ->
        match
          Server_sse_response.send stream (Sse_wire.format_event_yojson ~event_type:"step" answer)
        with
        | Written | Closed | Stalled -> ()))
;;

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
  |> post "/api/v1/runtime/models" save
  |> post "/api/v1/runtime/models/accounts" connect
  |> post "/api/v1/runtime/models/logins/remove" remove_login
  |> post "/api/v1/runtime/models/listed" models_listed
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/runtime/models/check"
       (fun state _agent_name request reqd ->
          Http.Request.read_body_async reqd (check ~sw ~clock state request reqd))
;;
