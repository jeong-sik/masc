(* server_runtime_config_editor — what the routes that write runtime.toml
   share.

   The operation a write was, the audit row each write leaves, the JSON the
   editor gets back after a read or a commit, and the commit answer that
   applies the commit to the Skill snapshot. *)

module Http = Http_server_eio

let runtime_editor_protocol_json (protocol : Runtime_toml.editor_protocol) =
  let transport =
    match protocol.transport with
    | Runtime_toml.Endpoint -> "endpoint"
    | Runtime_toml.Command -> "command"
  in
  let semantics =
    match protocol.semantics with
    | Runtime_toml.Http_provider -> "http_provider"
    | Runtime_toml.Official_client -> "official_client"
  in
  let credential_policy =
    match protocol.credential_policy with
    | Runtime_toml.Credentials_optional -> "optional"
    | Runtime_toml.Credentials_forbidden -> "forbidden"
  in
  `Assoc
    [ "protocol", `String protocol.protocol
    ; "transport", `String transport
    ; "semantics", `String semantics
    ; "credential_policy", `String credential_policy
    ; "provider_fields", Json_encode.string_list protocol.provider_fields
    ; ( "required_provider_fields"
      , Json_encode.string_list protocol.required_provider_fields )
    ]
;;

let keeper_setting_payload keeper_document =
  match keeper_document with
  | Error detail ->
    ( `Assoc
        [ "valid", `Bool false
        ; "parse_error", `String detail
        ; "issues", `List []
        ]
    , `List []
    , `Assoc
        [ "status", `String "invalid"
        ; "configured_count", `Int 0
        ; "requires_restart", `Bool false
        ; "pending_keys", `List []
        ; "applied_keys", `List []
        ; "preempted_keys", `List []
        ; "applied_at", `Null
        ] )
  | Ok doc ->
    ( Keeper_runtime_config.validation_report_to_yojson
        (Keeper_runtime_config.validate_doc doc)
    , Keeper_runtime_config.settings_projection_to_yojson doc
    , Keeper_runtime_config.overlay_application_to_yojson doc )
;;

let skill_application_json = function
  | Error _ -> `Assoc [ "state", `String "invalid_workspace" ]
  | Ok (Server_skill_snapshot_runtime.Superseded { commit_order; applied_order }) ->
    `Assoc
      [ "state", `String "superseded"
      ; ( "commit_order"
        , `String (Runtime_config_projection.config_commit_order_to_string commit_order) )
      ; ( "applied_order"
        , `String (Runtime_config_projection.config_commit_order_to_string applied_order) )
      ]
  | Ok (Server_skill_snapshot_runtime.Applied { input_source_revision; publication }) ->
    let input_revision =
      `String (Runtime_config_projection.config_source_revision_to_string input_source_revision)
    in
    let ready state snapshot =
      `Assoc
        [ "state", `String state
        ; "input_source_revision", input_revision
        ; ( "snapshot_revision"
          , `String
              (Skill_catalog_snapshot.snapshot_revision snapshot
               |> Skill_catalog_snapshot.snapshot_revision_to_string) )
        ; ( "catalog_revision"
          , `String
              (Skill_catalog_snapshot.catalog_revision snapshot
               |> Skill_catalog_snapshot.catalog_revision_to_string) )
        ; ( "config_state"
          , `String
              (Skill_catalog_snapshot.config_state snapshot
               |> Skill_catalog_snapshot.config_state_to_string) )
        ]
    in
    (match publication with
     | Published snapshot -> ready "published" snapshot
     | Unchanged snapshot -> ready "unchanged" snapshot)
;;

let runtime_config_application_json
      ?skill_application
      ?exact_output_registry
      ~operation
      ~routing_applied_at
      overlay
  =
  `Assoc
    ([ "operation", `String operation
    ; ( "routing"
      , `Assoc
          [ "status", `String (if Option.is_some routing_applied_at then "applied" else "active")
          ; "requires_restart", `Bool false
          ; ( "applied_at"
            , match routing_applied_at with
              | Some value -> `String value
              | None -> `Null )
          ] )
    ; "keeper_overlay", overlay
    ]
     @ (match skill_application with
        | None -> []
        | Some application -> [ "skills", skill_application_json application ])
     @ match exact_output_registry with
       | None -> []
       | Some outcome ->
         [ "exact_output_registry", Runtime_config_projection.exact_output_registry_application_to_yojson outcome ])
;;

let runtime_config_raw_json
      ?commit
      ?skill_application
      ~source_revision
      ~path
      ~source_text
      ~operation
      ~routing_applied_at
      ()
  =
  (* The overlay reads the environment, so this is an IO preparation job and
     not a pure CPU decoder. The auth check and response writer remain on the
     HTTP fiber. *)
  Eio_guard.with_named_switch "runtime-config-response" (fun () ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let validation, keeper_settings, overlay =
        keeper_setting_payload (Keeper_toml_loader.parse_toml source_text)
      in
      `Assoc
        ([ ("ok", `Bool true)
        ; ( "source_revision"
          , `String (Runtime_config_projection.config_source_revision_to_string source_revision) )
        ; ("path", `String path)
        ; ("file_name", `String Config_dir_resolver.runtime_toml_filename)
        ; ("source_text", `String source_text)
        ; ( "application"
          , runtime_config_application_json
              ?skill_application
              ?exact_output_registry:
                (Option.map
                   (fun (receipt : Runtime_config_projection.config_commit_receipt) ->
                      receipt.exact_output_registry)
                   commit)
              ~operation
              ~routing_applied_at
              overlay )
        ; "validation", validation
        ; "keeper_setting_schema", Keeper_runtime_config.setting_schema_to_yojson ()
        ; "keeper_settings", keeper_settings
        ; ( "provider_protocols"
          , `List (List.map runtime_editor_protocol_json Runtime_toml.editor_protocols) )
        ]
         @ match commit with
           | None -> []
           | Some receipt ->
             [ "state", `String "committed"
             ; "commit", Runtime_config_projection.config_commit_receipt_to_yojson receipt
             ])))

let runtime_config_line_count = Server_skill_write_audit.line_count

type runtime_config_write_operation =
  | Runtime_config_raw_save
  | Runtime_config_models of
      { accounts : string list
      ; changes : Runtime_models_edit.change list
      }
  | Runtime_config_tui_preference of Tui_preference.change
  | Runtime_config_marketplace of string

let runtime_config_write_operation_details = function
  | Runtime_config_marketplace id ->
    [ "operation", `String "skill_marketplace"; "marketplace", `String id ]
  | Runtime_config_raw_save -> [ ("operation", `String "raw_save") ]
  | Runtime_config_models { accounts; changes } ->
    [ "operation", `String "models"
    ; "accounts", `List (List.map (fun account -> `String account) accounts)
    ; "changes", `List (List.map Runtime_models_wire.change_to_yojson changes)
    ]
  | Runtime_config_tui_preference change ->
    [ ("operation", `String "tui_preference"); ("change", Tui_preference.change_to_yojson change) ]

let runtime_config_write_operation_label = function
  | Runtime_config_marketplace _ -> "skill_marketplace"
  | Runtime_config_raw_save -> "raw_save"
  | Runtime_config_models _ -> "models"
  | Runtime_config_tui_preference _ -> "tui_preference"
;;

let audit_runtime_config_write
      state
      agent_name
      ?path
      ?receipt
      ?skill_application
      ~operation
      ~text
      ~outcome
      ()
  =
  try
    Audit_log.log_action
      (Mcp_server.workspace_config state)
      ~agent_id:agent_name
      ~action:Audit_log.RuntimeConfigWrite
      ~details:
        (`Assoc
           ((match path with
             | Some p -> [ ("path", `String p) ]
             | None -> [])
            @ runtime_config_write_operation_details operation
            @ [ ("bytes", `Int (String.length text))
              ; ("lines", `Int (runtime_config_line_count text))
              ]
            @ (match receipt with
               | None -> []
               | Some (commit : Runtime_config_projection.config_commit_receipt) ->
                 [ "commit", Runtime_config_projection.config_commit_receipt_to_yojson commit
                 ; ( "exact_output_registry"
                   , Runtime_config_projection.exact_output_registry_application_to_yojson commit.exact_output_registry )
                 ])
            @ (match skill_application with
               | None -> []
               | Some application ->
                 [ "skills", skill_application_json application ])))
      ~outcome
      ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Dashboard.warn
      "runtime.toml audit log failed: %s"
      (Printexc.to_string exn)

let respond_runtime_config_commit
      state
      agent_name
      ~operation
      ~receipt
      request
      reqd
  =
  let observation = receipt.Runtime_config_projection.observation in
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let response_json =
    Eio.Cancel.protect (fun () ->
      let skill_application =
        Server_skill_snapshot_runtime.apply_commit ~base_path receipt
      in
      audit_runtime_config_write state agent_name ~path:observation.path
        ~receipt ~skill_application ~operation ~text:observation.source_text
        ~outcome:Audit_log.Success ();
      runtime_config_raw_json
        ~commit:receipt
        ~skill_application
        ~source_revision:observation.source_revision
        ~path:observation.path
        ~source_text:observation.source_text
        ~operation:(runtime_config_write_operation_label operation)
        ~routing_applied_at:(Some (Masc_domain.now_iso ()))
        ())
  in
  Http.Response.json_value ~compress:true ~request
    response_json
    reqd
