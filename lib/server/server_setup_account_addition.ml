module Http = Http_server_eio
module Receipt = Runtime_setup_login_receipt
module Addition = Runtime_account_addition
module Setup_actions = Server_runtime_setup_actions

open Result.Syntax

let models_prefix = "/api/v1/setup/host-accounts/models/"

let respond ~status ~request reqd message =
  Http.Response.json_value ~status ~request ~extra_headers:[ "cache-control", "no-store" ]
    (Server_refusal.json message) reqd

(* An addition is refused only before runtime.toml is replaced:
   [Runtime.edit_config_text] fails before its rename, and a refusal raised in
   the edit stops it before the commit. *)
let refuse ~status ~request reqd message =
  Http.Response.json_value ~status ~request ~extra_headers:[ "cache-control", "no-store" ]
    (Server_refusal.json
       ~code:(Server_refusal.Code.Runtime_config Server_refusal.Code.Runtime_config_not_written)
       message)
    reqd

let setup_error error =
  let status = match error with
    | Setup_actions.Executable_path_unavailable (_ : Runtime_official_cli_install.path_error) ->
      `Service_unavailable
    | Setup_actions.Configuration_unavailable _ -> `Service_unavailable
    | Setup_actions.Invalid_request | Setup_actions.Unsupported_connection -> `Bad_request in
  status, Setup_actions.error_message error

let not_a_home_client =
  "Only a Codex or Claude Code account has an account home to add here."

(* The client of a row, when it keeps its sign-in in an account home. *)
let client_of_row config ~integration_id =
  let* target = Setup_actions.login_target_of_config config ~integration_id
    |> Result.map_error setup_error in
  match target.client with
  | Runtime_setup_login_client.Claude -> Ok (Runtime_client_models.Claude_code, target)
  | Codex -> Ok (Runtime_client_models.Codex, target)
  | Mistral_vibe | Kimi_code | Antigravity_acp -> Error (`Bad_request, not_a_home_client)

let catalog_models client =
  Llm_provider.Model_catalog.load_default ()
  |> Result.map (Runtime_client_models.models client)
  |> Result.map_error (fun detail ->
       Log.Server.warn "The model catalog could not be read: %s" detail;
       `Service_unavailable, "The model catalog of this server could not be read.")

let model_json (model : Runtime_client_models.model) =
  `Assoc
    [ "id", `String model.id
    ; "api_name", `String model.api_name
    ; ( "reasoning_effort"
      , match model.reasoning_effort with
        | Some effort -> `String (Llm_provider.Reasoning_effort.to_string effort)
        | None -> `Null )
    ; "max_context", `Int model.max_context
    ; ( "supports_image_input"
      , match model.supports_image_input with
        | Some value -> `Bool value
        | None -> `Null )
    ]

let models ~base_path request reqd =
  let path = Uri.path (Uri.of_string request.Httpun.Request.target) in
  let answer =
    let* integration_id = match Server_utils.extract_path_param ~prefix:models_prefix path with
      | Some id when String.trim id <> "" -> Ok id
      | Some _ | None -> Error (`Not_found, "Name the row of the setup inventory.") in
    let* config = Setup_actions.config ~base_path |> Result.map_error setup_error in
    let* client, (_ : Setup_actions.login_target) = client_of_row config ~integration_id in
    let* models = catalog_models client in
    Ok
      (`Assoc
         [ "integration_id", `String integration_id
         ; "account_availability_verified", `Bool false
         ; "models", `List (List.map model_json models)
         ])
  in
  match answer with
  | Ok json ->
    Http.Response.json_value ~request ~extra_headers:[ "cache-control", "no-store" ] json reqd
  | Error (status, message) -> respond ~status ~request reqd message

let parse body =
  let expected = "Expected exactly login_id and models, a list of model ids." in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error expected
  | `Assoc fields
    when List.sort String.compare (List.map fst fields) = [ "login_id"; "models" ] ->
    (match List.assoc_opt "login_id" fields, List.assoc_opt "models" fields with
     | Some (`String login_id), Some (`List models) when String.trim login_id <> "" ->
       List.fold_right (fun model acc ->
           let* ids = acc in
           match model with
           | `String id -> Ok (id :: ids)
           | _ -> Error expected)
         models (Ok [])
       |> Result.map (fun ids -> login_id, ids)
     | _ -> Error expected)
  | _ -> Error expected

(* The account home of a login that signed in. A Codex or Claude Code login
   completes only when the client reported the account authenticated, and
   the registry holds the home it signed in to. *)
let signed_in_reference (receipt : Receipt.t) =
  let unfinished = `Conflict, "This login has not signed in. Sign in first, then add the account." in
  match receipt.status, receipt.account with
  | Receipt.Complete Runtime_setup_login_client.Authenticated, Receipt.Published reference ->
    Ok reference
  | Receipt.Complete Runtime_setup_login_client.Authenticated,
    (Receipt.Unselected | Receipt.Linked | Receipt.Keyring_host) ->
    Error (`Bad_request, not_a_home_client)
  | Receipt.Complete Runtime_setup_login_client.Login_completed, (_ : Receipt.account)
  | (Receipt.Running | Receipt.Failed | Receipt.Cancelled | Receipt.Interrupted), (_ : Receipt.account) ->
    Error unfinished

let addition_status : Addition.error -> Httpun.Status.t = function
  | Addition.No_models | Addition.Repeated_model _ | Addition.Unknown_model _
  | Addition.Invalid_selection _ -> `Bad_request
  | Addition.Already_declared _ | Addition.Model_declared _ -> `Conflict
  | Addition.Unparsable_configuration _ -> `Service_unavailable

type refusal =
  | Addition_refused of Addition.error
  | Home_gone
      (** The account home was removed between the request and the lock: an
          unused home's removal takes the same lock. *)

(* Raised inside [Runtime.edit_config_text]'s edit, which cannot answer an
   error of its own, and turned back into the error around the call -- the
   shape [Runtime_account_removal_setup.remove] uses. *)
exception Refused of refusal

let refusal_answer = function
  | Addition_refused error -> addition_status error, Addition.error_message error
  | Home_gone ->
    `Conflict, "The account home is no longer on disk. Sign in through a client row to make a new one."

(* The home is read under the config write lock, where a removal of an unused
   home cannot run, so a home seen here is still there when the rows land. *)
let home_present account_home =
  Eio_guard.run_in_systhread ~label:"account-addition-home" (fun () ->
    match Runtime_account_home_folder.directory ~private_:true account_home with
    | Ok () -> true
    | Error (_ : string) -> false
    | exception Unix.Unix_error ((_ : Unix.error), (_ : string), (_ : string)) -> false)

(* What the edit does under the config write lock. A home some provider
   declares is named as declared before its folder is looked at. *)
let append_present ~account_home addition text =
  match Addition.append addition text with
  | Error error -> Error (Addition_refused error)
  | Ok appended -> if home_present account_home then Ok appended else Error Home_gone

let prepare client ~account_home requested =
  let* catalog = catalog_models client in
  Addition.make ~client ~account_home ~catalog requested
  |> Result.map_error (fun error -> addition_status error, Addition.error_message error)

let commit state ~actor ~body ~account_home addition request reqd =
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    let operation =
      Server_runtime_config_editor.Runtime_config_account_added (Addition.provider_id addition) in
    let audit_failure message =
      Server_runtime_config_editor.audit_runtime_config_write state actor ~operation ~text:body
        ~outcome:(Audit_log.Failure message) () in
    let edit text = match append_present ~account_home addition text with
      | Ok text -> text
      | Error refusal -> raise (Refused refusal) in
    (match Runtime.edit_config_text ~runtime_config_path:(Setup_actions.config_path ~base_path) edit with
     | exception Refused refusal ->
       let status, message = refusal_answer refusal in
       audit_failure message;
       refuse ~status ~request reqd message
     | Error message ->
       audit_failure message;
       refuse ~status:`Bad_request ~request reqd message
     | Ok receipt ->
       let observation = receipt.Runtime.observation in
       Eio.Cancel.protect (fun () ->
         let skill_application = Server_skill_snapshot_runtime.apply_commit ~base_path receipt in
         Server_runtime_config_editor.audit_runtime_config_write state actor ~path:observation.path
           ~receipt ~skill_application ~operation ~text:observation.source_text
           ~outcome:Audit_log.Success ());
       Http.Response.json_value ~request ~extra_headers:[ "cache-control", "no-store" ]
         (`Assoc
            [ "ok", `Bool true
            ; "provider_id", `String (Addition.provider_id addition)
            ; "runtime_ids", `List (List.map (fun id -> `String id) (Addition.runtime_ids addition))
            ; "commit", Runtime.config_commit_receipt_to_yojson receipt
            ])
         reqd)

let add state ~actor ~body request reqd =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let prepared =
    let* login_id, requested = parse body |> Result.map_error (fun message -> `Bad_request, message) in
    let* receipt =
      Receipt.load ~workspace:base_path ~actor:(Runtime_setup_login_session.Agent actor) ~login_id
      |> Result.map_error (function
        | Receipt.Not_found -> `Not_found, "This login is not available in this workspace."
        | Receipt.Unavailable -> `Service_unavailable, "The login receipt could not be read.") in
    let* reference = signed_in_reference receipt in
    let* config = Setup_actions.config ~base_path |> Result.map_error setup_error in
    let* client, target = client_of_row config ~integration_id:receipt.integration_id in
    let* (Runtime_setup_accounts.Native_home { account_home }) =
      Runtime_setup_accounts.resolve ~workspace:base_path ~integration_id:receipt.integration_id
        ~cli_path:target.cli_path reference
      |> Result.map_error (fun error ->
           `Conflict, Runtime_setup_accounts.error_message error) in
    let* addition = prepare client ~account_home requested in
    Ok (account_home, addition)
  in
  match prepared with
  | Error (status, message) -> refuse ~status ~request reqd message
  | Ok (account_home, addition) -> commit state ~actor ~body ~account_home addition request reqd

module For_testing = struct
  let signed_in_reference = signed_in_reference

  let append_present ~account_home addition text =
    append_present ~account_home addition text |> Result.map_error refusal_answer
end
