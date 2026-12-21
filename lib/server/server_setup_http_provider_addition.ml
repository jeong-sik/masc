module Http = Http_server_eio
module Addition = Runtime_http_provider_addition
module Setup_actions = Server_runtime_setup_actions

open Result.Syntax

let models_prefix = "/api/v1/setup/host-providers/models/"

let respond ~status ~request reqd message =
  Http.Response.json_value
    ~status
    ~request
    ~extra_headers:[ "cache-control", "no-store" ]
    (Server_refusal.json message)
    reqd
;;

let addition_status : Addition.error -> Httpun.Status.t = function
  | Addition.Unknown_provider _
  | Addition.Provider_takes_no_api_key _
  | Addition.No_models
  | Addition.Repeated_model _
  | Addition.Unknown_model _
  | Addition.Model_slug_collision _
  | Addition.Invalid_selection _
  | Addition.Provider_not_http _ -> `Bad_request
  | Addition.Catalog_changed _
  | Addition.Provider_already_declared _
  | Addition.Provider_not_declared _
  | Addition.Provider_disabled _
  | Addition.Provider_surface_mismatch _
  | Addition.Model_already_declared _
  | Addition.Binding_already_declared _ -> `Conflict
  | Addition.Catalog_unavailable _
  | Addition.Unparsable_configuration _ -> `Service_unavailable
;;

let credential_status : Runtime_setup_credentials.error -> Httpun.Status.t = function
  | Runtime_setup_credentials.Invalid_secret
  | Runtime_setup_credentials.Provider_not_http
  | Runtime_setup_credentials.Configuration_rejected -> `Bad_request
  | Runtime_setup_credentials.Configuration_changed
  | Runtime_setup_credentials.Account_scope_changed -> `Conflict
  | Runtime_setup_credentials.Private_storage_unavailable -> `Service_unavailable
;;

let model_json (model : Addition.model) =
  `Assoc
    [ "id", `String model.id
    ; "label", `String model.label
    ; "max_context", `Int model.max_context
    ; ( "default_reasoning_effort"
      , match model.default_reasoning_effort with
        | Some effort -> `String effort
        | None -> `Null )
    ; ( "supports_image_input"
      , match model.supports_image_input with
        | Some value -> `Bool value
        | None -> `Null )
    ]
;;

let models ~base_path request reqd =
  let path = Uri.path (Uri.of_string request.Httpun.Request.target) in
  let answer =
    let* provider_id =
      match Server_utils.extract_path_param ~prefix:models_prefix path with
      | Some id when String.trim id <> "" -> Ok id
      | Some _ | None -> Error (`Not_found, "Name a catalog HTTP provider.")
    in
    let* config =
      Setup_actions.config ~base_path
      |> Result.map_error Server_setup_account_addition.setup_error
    in
    let* display_name, catalog =
      Addition.catalog_models ~provider_id
      |> Result.map_error (fun error -> addition_status error, Addition.error_message error)
    in
    let declared =
      List.exists
        (fun (provider : Runtime_schema.provider) -> String.equal provider.id provider_id)
        config.providers
    in
    let declared_models = Addition.declared_model_api_names config ~provider_id in
    Ok
      (`Assoc
         [ "provider_id", `String provider_id
         ; "display_name", `String display_name
         ; "declared", `Bool declared
         ; "declared_models", `List (List.map (fun id -> `String id) declared_models)
         ; "account_availability_verified", `Bool false
         ; "models", `List (List.map model_json (Addition.models catalog))
         ])
  in
  match answer with
  | Ok json ->
    Http.Response.json_value ~request ~extra_headers:[ "cache-control", "no-store" ] json reqd
  | Error (status, message) -> respond ~status ~request reqd message
;;

let parse_string_list expected = function
  | `List items ->
    List.fold_right
      (fun item acc ->
        let* ids = acc in
        match item with
        | `String id -> Ok (id :: ids)
        | _ -> Error expected)
      items
      (Ok [])
  | _ -> Error expected
;;

let parse_string_field ~expected fields key =
  let* raw = Option.to_result ~none:expected (List.assoc_opt key fields) in
  match raw with
  | `String value when String.trim value <> "" -> Ok (String.trim value)
  | _ -> Error expected
;;

let parse_raw_string_field ~expected fields key =
  let* raw = Option.to_result ~none:expected (List.assoc_opt key fields) in
  match raw with
  | `String value -> Ok value
  | _ -> Error expected
;;

let parse_add_body body =
  let expected = "Expected exactly provider_id, secret, and models (a list of model ids)." in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error expected
  | `Assoc fields
    when List.sort String.compare (List.map fst fields) = [ "models"; "provider_id"; "secret" ] ->
    let* provider_id = parse_string_field ~expected fields "provider_id" in
    let* secret = parse_raw_string_field ~expected fields "secret" in
    let* models_json = Option.to_result ~none:expected (List.assoc_opt "models" fields) in
    let* ids = parse_string_list expected models_json in
    Ok (provider_id, secret, ids)
  | _ -> Error expected
;;

let parse_models_body body =
  let expected = "Expected exactly provider_id and models (a list of model ids)." in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error expected
  | `Assoc fields
    when List.sort String.compare (List.map fst fields) = [ "models"; "provider_id" ] ->
    let* provider_id = parse_string_field ~expected fields "provider_id" in
    let* models_json = Option.to_result ~none:expected (List.assoc_opt "models" fields) in
    let* ids = parse_string_list expected models_json in
    Ok (provider_id, ids)
  | _ -> Error expected
;;

exception Refused of Addition.error

let commit ~state ~actor ~addition ~on_committed request reqd =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let provider_id = Addition.provider_id addition in
  let operation = Server_runtime_config_editor.Runtime_config_account_added provider_id in
  (* Never pass raw HTTP request bodies here: /add bodies contain secrets. *)
  let audit_failure message =
    Server_runtime_config_editor.audit_runtime_config_write
      state
      actor
      ~operation
      ~text:""
      ~outcome:(Audit_log.Failure message)
      ()
  in
  let runtime_ids = ref [] in
  let edit text =
    match Addition.append addition text with
    | Ok (updated, ids) ->
      runtime_ids := ids;
      updated
    | Error error -> raise (Refused error)
  in
  match
    Runtime.edit_config_text ~runtime_config_path:(Setup_actions.config_path ~base_path) edit
  with
  | exception Refused error ->
    let message = Addition.error_message error in
    audit_failure message;
    Server_setup_account_addition.refuse ~status:(addition_status error) ~request reqd message
  | Error detail ->
    let status, message =
      match Addition.check_catalog addition with
      | Ok () -> `Bad_request, detail
      | Error error -> addition_status error, Addition.error_message error
    in
    audit_failure message;
    Server_setup_account_addition.refuse ~status ~request reqd message
  | Ok receipt ->
    let observation = receipt.Runtime.observation in
    Eio.Cancel.protect (fun () ->
      on_committed ();
      let skill_application = Server_skill_snapshot_runtime.apply_commit ~base_path receipt in
      Server_runtime_config_editor.audit_runtime_config_write
        state
        actor
        ~path:observation.path
        ~receipt
        ~skill_application
        ~operation
        ~text:observation.source_text
        ~outcome:Audit_log.Success
        ());
    Http.Response.json_value
      ~request
      ~extra_headers:[ "cache-control", "no-store" ]
      (`Assoc
         [ "ok", `Bool true
         ; "provider_id", `String provider_id
         ; "runtime_ids", `List (List.map (fun id -> `String id) !runtime_ids)
         ; "commit", Runtime.config_commit_receipt_to_yojson receipt
         ])
      reqd
;;

let add state ~actor ~body request reqd =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let prepared =
    let* provider_id, secret, requested =
      parse_add_body body |> Result.map_error (fun message -> `Bad_request, message)
    in
    let* _display_name, catalog =
      Addition.catalog_models ~provider_id
      |> Result.map_error (fun error -> addition_status error, Addition.error_message error)
    in
    let* config =
      Setup_actions.config ~base_path
      |> Result.map_error Server_setup_account_addition.setup_error
    in
    let* () =
      if List.exists
           (fun (provider : Runtime_schema.provider) -> String.equal provider.id provider_id)
           config.providers
      then
        let error = Addition.Provider_already_declared provider_id in
        Error (addition_status error, Addition.error_message error)
      else Ok ()
    in
    let* () =
      Addition.validate_selection ~catalog requested
      |> Result.map_error (fun error -> addition_status error, Addition.error_message error)
    in
    Ok (secret, requested, catalog)
  in
  match prepared with
  | Error (status, message) ->
    Server_setup_account_addition.refuse ~status ~request reqd message
  | Ok (secret, requested, catalog) ->
    (match Runtime_setup_credentials.save ~secret () with
     | Error error ->
       Server_setup_account_addition.refuse
         ~status:(credential_status error)
         ~request
         reqd
         (Runtime_setup_credentials.error_message error)
     | Ok pending ->
       Eio.Switch.run (fun sw ->
         Eio.Switch.on_release sw (fun () -> Runtime_setup_credentials.remove_uncommitted pending);
         match
           Addition.make_new_provider
             ~credential_path:(Runtime_setup_credentials.reference_path pending)
             ~catalog
             requested
         with
         | Error error ->
           Server_setup_account_addition.refuse
             ~status:(addition_status error)
             ~request
             reqd
             (Addition.error_message error)
         | Ok addition ->
           commit
             ~state
             ~actor
             ~addition
             ~on_committed:(fun () -> Runtime_setup_credentials.retain pending)
             request
             reqd))
;;

let add_models state ~actor ~body request reqd =
  let prepared =
    let* provider_id, requested =
      parse_models_body body |> Result.map_error (fun message -> `Bad_request, message)
    in
    let* _display_name, catalog =
      Addition.catalog_models ~provider_id
      |> Result.map_error (fun error -> addition_status error, Addition.error_message error)
    in
    Addition.make_additional_models ~catalog requested
    |> Result.map_error (fun error -> addition_status error, Addition.error_message error)
  in
  match prepared with
  | Error (status, message) ->
    Server_setup_account_addition.refuse ~status ~request reqd message
  | Ok addition ->
    commit ~state ~actor ~addition ~on_committed:(fun () -> ()) request reqd
;;
