module Index = Runtime_declaration_index
module Catalog_binding = Agent_core.Provider_runtime_binding

let http_fields provider = match Runtime_adapter.http_protocol_metadata provider with
  | Error _ -> []
  | Ok (kind, path) -> ["provider_kind", `String (Llm_provider.Provider_config.string_of_provider_kind kind);
                        "request_path", `String path]

type setup_support = Existing_binding | New_connection | Unsupported

let setup_support_name = function
  | Existing_binding -> "existing_binding"
  | New_connection -> "new_connection"
  | Unsupported -> "unsupported"
;;

let setup_support_json support = `String (setup_support_name support)

type integration_origin = Runtime_config | Agent_core_catalog | Masc_integration

let integration_origin_name = function
  | Runtime_config -> "runtime_config"
  | Agent_core_catalog -> "agent_core_catalog"
  | Masc_integration -> "masc_integration"
;;

type credential_kind = Credential_env | Credential_file | Credential_inline | Credential_none

let credential_kind_of = function
  | Some (Runtime_schema.Env _) -> Credential_env
  | Some (Runtime_schema.File _) -> Credential_file
  | Some (Runtime_schema.Inline _) -> Credential_inline
  | None -> Credential_none
;;

let credential_kind_name = function
  | Credential_env -> "env"
  | Credential_file -> "file"
  | Credential_inline -> "inline"
  | Credential_none -> "none"
;;

type host_login = Add_account | Sign_in | Unavailable [@@deriving enumerate]

(* One row of [integrations]. The typed fields are what a typed reader (the
   GraphQL [setupInventory] field) selects; [detail] is the transport,
   credential-location and prototype fields only the JSON projection sends. *)
type integration =
  { id : string
  ; display_name : string
  ; protocol : string option
  ; choice : Runtime_setup_spec.choice option
  ; command : string option
  ; official_login : bool
  ; host_login : host_login
  ; origin : integration_origin
  ; configured_runtime_ids : string list
  ; setup_support : setup_support
  ; verification_supported : bool
  ; enabled : bool option
  ; credential_kind : credential_kind option
  ; api_key_writable : bool
  ; http_catalog_models_available : bool
  ; detail : (string * Yojson.Safe.t) list
  }

let endpoint_fields endpoint =
  let uri = Uri.of_string endpoint in
  if Uri.userinfo uri <> None || Uri.query uri <> [] || Uri.fragment uri <> None
  then [ "endpoint_redacted", `Bool true ]
  else [ "endpoint", `String endpoint ]
;;

let bindings_by_provider (config : Runtime_schema.config) =
  Index.make ~key:(fun (b : Runtime_schema.binding) -> b.provider_id) config.bindings
;;

let login_options ~declared choice =
  let module Login = Runtime_setup_login_client in
  match Option.bind choice Login.of_choice with
  | None -> false, Unavailable
  | Some client ->
    match Login.operator_account ~declared client with
    | Ok New_home -> true, Add_account
    | Ok (Declared_home _ | Host_store) -> true, Sign_in
    | Error Inherited_home -> true, Unavailable
    | Error Unsupported_connection -> false, Unavailable
;;

let make_integration bindings ~id ~display_name ~protocol ~origin ~supported ~verification_supported
    ~api_key_writable ~http_catalog_models_available ?declared ?choice ?command detail =
  let official_login, host_login = login_options ~declared choice in
  let configured = List.map Runtime_schema.binding_key (Index.matching bindings id) in
  let setup_support =
    if not supported then Unsupported
    else if configured = [] then New_connection else Existing_binding
  in
  { id
  ; display_name
  ; protocol
  ; choice
  ; command
  ; official_login
  ; host_login
  ; origin
  ; configured_runtime_ids = configured
  ; setup_support
  ; verification_supported
  ; enabled = Option.map (fun (p : Runtime_schema.provider) -> p.enabled) declared
  ; credential_kind = Option.map (fun (p : Runtime_schema.provider) ->
        credential_kind_of p.credentials) declared
  ; api_key_writable
  ; http_catalog_models_available
  ; detail
  }
;;

(* An explicitly unsupported driver stays unsupported even if its
   command or the operator's account name resembles another client. *)
let setup_choice choice =
  "setup_choice",
  match choice with
  | Some c -> `String (Runtime_setup_spec.choice_name c)
  | None -> `Null
;;

let integration_to_json (row : integration) =
  `Assoc
    ([ "id", `String row.id
     ; "display_name", `String row.display_name
     ; "protocol", (match row.protocol with Some value -> `String value | None -> `Null)
     ; "official_login", `Bool row.official_login
     ; "origin", `String (integration_origin_name row.origin)
     ; "configured_runtime_ids", `List (List.map (fun id -> `String id) row.configured_runtime_ids)
     ; "setup_support", setup_support_json row.setup_support
     ; "verification_support", `String (if row.verification_supported then "response_tool" else "unsupported")
     ; "account_availability_verified", `Bool false
     ; "api_key_writable", `Bool row.api_key_writable
     ; "http_catalog_models_available", `Bool row.http_catalog_models_available
     ]
     @ (match row.credential_kind with
        | Some kind -> [ "credential_kind", `String (credential_kind_name kind) ]
        | None -> [])
     @ (match row.enabled with Some enabled -> [ "enabled", `Bool enabled ] | None -> [])
     @ (match row.choice, row.origin with
        | None, (Agent_core_catalog | Masc_integration) -> []
        | None, Runtime_config | Some _, (Runtime_config | Agent_core_catalog | Masc_integration) ->
          [setup_choice row.choice])
     @ (match row.command with Some command -> ["command", `String command] | None -> [])
     @ row.detail)
;;

let protocol_of_catalog_kind = function
  | Llm_provider.Provider_config.Anthropic | Kimi -> Some "messages-http"
  | OpenAI_compat | Glm -> Some "openai-compatible-http"
  | Ollama -> Some "ollama-http"
  | Gemini -> Some "gemini-http"
;;

let catalog_entry_task (entry : Catalog_binding.t) =
  match entry.default_model with
  | None ->
    Option.bind entry.capabilities (fun capabilities ->
      capabilities.Llm_provider.Capabilities.task)
  | Some model_id ->
    (match
       Llm_provider.Capabilities.resolve_snapshot_request_policy
         ~snapshot:entry.declarations
         ~wire:entry.kind
         ~provider_id:entry.id
         ~model_id
       |> Llm_provider.Capabilities.request_policy_capabilities
     with
     | None ->
       Option.bind entry.capabilities (fun capabilities ->
         capabilities.Llm_provider.Capabilities.task)
     | Some capabilities -> capabilities.task)
;;

let catalog_api_key_http_binding provider_id =
  match Catalog_binding.find provider_id with
  | None -> None
  | Some entry ->
    if String.equal entry.id provider_id
       && entry.requires_api_key
       && Option.is_none (catalog_entry_task entry)
       && Option.is_some (protocol_of_catalog_kind entry.kind)
    then Some entry
    else None
;;

let declared_provider_matches_catalog_http (provider : Runtime_schema.provider)
    (binding : Catalog_binding.t) =
  if (not provider.enabled) || not (Runtime_setup_credentials.accepts_api_key provider)
  then false
  else (
    match Runtime_adapter.http_protocol_metadata provider with
    | Error _ -> false
    | Ok (configured_kind, configured_path) ->
      let endpoint =
        match provider.transport with
        | Runtime_schema.Http url -> url
        | Runtime_schema.Cli _ -> binding.base_url
      in
      let expected_path =
        Runtime_adapter.normalize_http_request_path
          ~kind:binding.kind
          ~base_url:endpoint
          ~request_path:binding.request_path
      in
      configured_kind = binding.kind && String.equal configured_path expected_path)
;;

let credential_detail_fields ~include_credential_references = function
  | Some (Runtime_schema.Env name) -> [ "api_key_env", `String name ]
  | Some (Runtime_schema.File path) ->
    if include_credential_references then [ "credential_file", `String path ] else []
  | Some (Runtime_schema.Inline _) | None -> []

let credential_fields ~include_credential_references credentials =
  ("credential_kind", `String (credential_kind_name (credential_kind_of credentials)))
  :: credential_detail_fields ~include_credential_references credentials

let account_fields ~include_credential_references account_home =
  ["account_configured", `Bool (Option.is_some account_home)]
  @ (match account_home with
     | Some home when include_credential_references -> ["account_home", `String home]
     | Some _ | None -> [])

let integrations ~include_credential_references (config : Runtime_schema.config) =
  let bindings = bindings_by_provider config in
  let catalog = Catalog_binding.all () in
  let configured =
    List.map (fun (provider : Runtime_schema.provider) ->
      (* [supported]: [Runtime_setup_spec.choice_of_provider] names a setup
         choice for the provider. A login is narrower: only a choice with an
         official client logs in. *)
      let choice = Runtime_setup_spec.choice_of_provider provider in
      let supported = Option.is_some choice in
      let command, fields =
        match provider.transport with
        | Runtime_schema.Http endpoint -> None, endpoint_fields endpoint
        | Cli command -> Some command, []
      in
      let credential = credential_detail_fields ~include_credential_references provider.credentials in
      let http_catalog_models_available =
        match catalog_api_key_http_binding provider.id with
        | Some binding -> declared_provider_matches_catalog_http provider binding
        | None -> false
      in
      make_integration bindings ~id:provider.id ~display_name:provider.display_name
        ~protocol:(Some provider.protocol) ~origin:Runtime_config ~supported
        ~verification_supported:true
        ~api_key_writable:(Runtime_setup_credentials.accepts_api_key provider)
        ~http_catalog_models_available
        ~declared:provider
        ?choice ?command (fields @ credential @ account_fields ~include_credential_references provider.account_home @ http_fields provider)) config.providers
  in
  let occupied = Hashtbl.create (List.length configured + List.length catalog) in
  let reserve (row : integration) = Hashtbl.replace occupied row.id row in
  List.iter reserve configured;
  let prototypes =
    catalog |> List.filter_map (fun (entry : Catalog_binding.t) ->
      if Hashtbl.mem occupied entry.id then None else
      let protocol = protocol_of_catalog_kind entry.kind in
      let task = catalog_entry_task entry in
      let supported = protocol <> None && task = None in
      Some (make_integration bindings ~id:entry.id ~display_name:entry.id ~protocol
        ~origin:Agent_core_catalog ~supported ~verification_supported:supported
        ~api_key_writable:false
        ~http_catalog_models_available:(supported && entry.requires_api_key)
        (endpoint_fields entry.base_url
         @ [ "request_path", `String entry.request_path
           ; "requires_api_key", `Bool entry.requires_api_key
           ; "provider_kind", `String (Llm_provider.Provider_config.string_of_provider_kind entry.kind)
           ])))
  in
  List.iter reserve prototypes;
  (* Product integration identities declare transport only. Actual server model
     identity, capabilities and running context still come from discovery. *)
  let client id label choice =
    let command = Option.map Runtime_official_cli_install.name
        (Runtime_setup_spec.official_client choice) in
    id, label, Runtime_setup_spec.protocol choice, Some choice, command
  in
  let local id label =
    id, label, Runtime_setup_spec.protocol Openai_compatible, None, None
  in
  (* Native account creation needs an undeclared row even when the
     operator named an account after its own client. Dotted ids separate
     launchers from runtime providers, but catalogs can also occupy them. *)
  let fresh_id selected =
    let base = "client." ^ Runtime_setup_spec.choice_name selected in
    let rec next candidate suffix =
      if Hashtbl.mem occupied candidate then
        next (base ^ "." ^ string_of_int suffix) (succ suffix)
      else candidate
    in
    next base 2
  in
  let product_id id choice command =
    match Hashtbl.find_opt occupied id, choice, command with
    | None, _, _ -> Some id
    | Some row, Some selected, Some _
      when not row.official_login || row.choice <> choice || selected = Codex || selected = Claude_code ->
      Some (fresh_id selected)
    | Some _, _, _ -> None
  in
  let clients =
    [ client "codex" "Codex" Codex
    ; client "claude-code" "Claude Code" Claude_code
    ; client "vibe_acp" "Mistral Vibe" Mistral_vibe
    ; client "kimi_acp" "Kimi Code ACP" Kimi_acp
    ; client "antigravity_acp" "Antigravity ACP" Antigravity_acp
    ; client "vertex_gemini" "Vertex AI Gemini" Vertex_gemini
    ; local "vllm" "vLLM"
    ; local "rapid-mlx" "RapidMLX"
    ; local "llama-cpp" "llama.cpp"
    ; local "unsloth" "Unsloth served weights"
    ]
    |> List.filter_map (fun (id, display_name, protocol, choice, command) ->
      Option.map (fun id ->
        let row = make_integration bindings ~id ~display_name ~protocol:(Some protocol)
          ?choice ?command ~origin:Masc_integration ~supported:true ~verification_supported:true
          ~api_key_writable:false ~http_catalog_models_available:false [] in
        reserve row;
        row)
        (product_id id choice command))
  in
  configured @ prototypes @ clients
;;

let integrations_json ~include_credential_references (config : Runtime_schema.config) =
  `List (List.map integration_to_json (integrations ~include_credential_references config))
;;

(* Reuse the runtime's selected credential location, never a display name or
   email. This groups connections; it does not identify the provider account
   currently authenticated at that location. *)
let account_scope (provider : Runtime_schema.provider) =
  let native home scope = Option.bind home (fun home ->
    match Runtime_account_home.of_string home with
    | Ok home -> Some (scope home) | Error _ -> None) in
  match provider.api_format with
  | Codex_app_server_runtime ->
      native (Runtime_official_account.resolve_home ~client:Codex ~declaration:provider.account_home
        |> Result.to_option)
        (fun home -> Runtime_quota_window.scope_of_codex_home (Some home))
  | Claude_code_runtime ->
      let key_file =
        match provider.credentials with
        | Some (Runtime_schema.File path) -> Some path
        | None | Some (Runtime_schema.Env _ | Runtime_schema.Inline _) -> None
      in
      native (Runtime_official_account.resolve_home ~client:Claude_code ~declaration:provider.account_home
        |> Result.to_option)
        (fun home -> Runtime_account_access.claude_quota_scope_of_location ~home ~key_file)
  | Acp_runtime ->
      (match provider.credentials with
       | Some (Runtime_schema.File _) ->
           Some (Runtime_quota_window.scope_of_credential ~provider_id:provider.id provider.credentials)
       | Some (Env _ | Inline _) | None ->
           Some
             (match provider.acp with
              | Some opts ->
                Runtime_quota_window.scope_of_acp_driver ~driver:opts.driver
              | None ->
                Runtime_quota_window.scope_of_provider_row ~provider_id:provider.id))
  | Chat_completions_api | Messages_api | Ollama_api | Gemini_api | Vertex_gemini_api -> None
;;

let account_groups_json (config : Runtime_schema.config) =
  let module Scopes = Runtime_quota_window.Scope_table in
  let memberships =
    List.filter_map
      (fun (provider : Runtime_schema.provider) ->
        Option.map (fun scope -> provider.id, scope) (account_scope provider))
      config.providers
  in
  let by_provider = Index.make ~key:fst memberships in
  let groups = List.length memberships in
  let providers = Scopes.create groups and runtimes = Scopes.create groups in
  (* Group by the quota key itself. Its public id is only for display.
     Preserve both declaration orders independently, even when bindings
     of providers sharing a scope are interleaved. *)
  List.iter (fun (id, scope) -> Scopes.add providers scope (`String id))
    (List.rev memberships);
  List.iter
    (fun (b : Runtime_schema.binding) ->
      let add (_, scope) =
        Scopes.add runtimes scope (`String (Runtime_schema.binding_key b))
      in
      match Index.matching by_provider b.provider_id with
      | [] -> ()
      | [ membership ] -> add membership
      | rows ->
        (* A caller can also supply a config assembled in memory. *)
        Index.first_per_scope ~scope:snd ~select:Option.some rows |> List.iter add)
    (List.rev config.bindings);
  let group (_, scope) =
    Some (`Assoc
      [ "id", `String (Runtime_quota_window.scope_id scope)
      ; "integration_ids", `List (Scopes.find_all providers scope)
      ; "runtime_ids", `List (Scopes.find_all runtimes scope)
      ])
  in
  `List (Index.first_per_scope ~scope:snd ~select:group memberships)
;;

let to_json ?(include_credential_references=false) (config : Runtime_schema.config) =
  let providers =
    List.filter (fun (p : Runtime_schema.provider) -> p.enabled) config.providers
    |> Index.make ~key:(fun (p : Runtime_schema.provider) -> p.id)
  in
  let models = Index.make ~key:(fun (m : Runtime_schema.model_spec) -> m.id) config.models in
  let runtimes =
    List.filter_map
      (fun (binding : Runtime_schema.binding) ->
         if not binding.enabled
         then None
         else (
           match Index.find providers binding.provider_id, Index.find models binding.model_id with
           | Some provider, Some model ->
             let transport =
               match provider.transport with
               | Runtime_schema.Cli command -> [ "command", `String command ]
               | Runtime_schema.Http endpoint -> endpoint_fields endpoint
             in
             (* Setup edits declarations, not a credential-probing runtime.
                Preserve the most specific configured window in its form. *)
             let declared_context =
               Runtime_context_window.declared ~binding ~provider ~model
               |> Option.map (fun (scope, tokens) -> tokens, Runtime_context_laws.origin scope false)
             in
             let credential = credential_fields ~include_credential_references provider.credentials in
             let choice = Runtime_setup_spec.choice_of_provider provider in
             let official_login, _ = login_options ~declared:(Some provider) choice in
             Some
               (`Assoc
                   ([ "id", `String (Runtime_schema.binding_key binding)
                    ; "provider_id", `String provider.id
                    ; "display_name", `String provider.display_name
                    ; "protocol", `String provider.protocol
                    ; setup_choice choice
                    ; "official_login", `Bool official_login
                    ; "model", `String model.api_name
                    ; ( "max_context"
                      , match declared_context with
                        | None -> `Null
                        | Some (tokens, _) -> `Int tokens )
                    ; ( "max_context_source"
                      , match declared_context with
                        | None -> `Null
                        | Some (_, source) -> `String (Runtime_context_window.source_name source) )
                    ; "tools", `Bool model.tools_support
                    ; "streaming", `Bool model.streaming
                    ]
                    @ transport
                    @ account_fields ~include_credential_references provider.account_home
                    @ http_fields provider
                    @ credential))
           | _ -> None))
      config.bindings
  in
  `Assoc
    [ ( "default_runtime_id"
      , match config.default_runtime_id with
        | None -> `Null
        | Some id -> `String id )
    ; ( "default_runtime_selection"
      , `List (List.map (fun id -> `String id)
          (match config.default_runtime_id with
           | None -> []
           | Some primary ->
             match List.find_opt
               (fun (lane : Runtime_schema.lane_decl) -> String.equal lane.id primary)
               config.lane_decls with
               | None -> [primary] | Some lane -> lane.candidate_ids)))
    ; "model_release_catalog", Model_release_evidence.default_catalog_json ()
    ; "runtimes", `List runtimes
    ; "integrations", integrations_json ~include_credential_references config
    ; "account_groups", account_groups_json config
    ]
;;


let binding_for_provider (cfg : Runtime_schema.config)
    (provider : Runtime_schema.provider) =
  let bindings =
    List.filter
      (fun (binding : Runtime_schema.binding) ->
         binding.enabled && String.equal binding.provider_id provider.id)
      cfg.bindings
  in
  match bindings with
  | [] -> Error (Printf.sprintf "provider %s has no concrete runtime binding" provider.id)
  | _ ->
      (match List.filter (fun (binding : Runtime_schema.binding) -> binding.wizard_default) bindings with
       | [ binding ] -> Ok binding
       (* One enabled binding is the default by arithmetic: there is nothing
          else the wizard could install, so requiring the operator to say so
          rejects a config the server boots from (#27991, live glm-coding).
          Two or more without a flag stays an error -- that one is a real
          choice and guessing it would install a model nobody picked. *)
       | [] ->
           (match bindings with
            | [ binding ] ->
                (* One binding is the default by arithmetic: there is nothing
                   else the wizard could install, so requiring the operator to
                   say so rejects a config the server boots from (#27991, live
                   glm-coding). *)
                Ok binding
            | bindings ->
                (* Prefer the binding the config already runs by default: that
                   is the operator's own pick, not a guess, so a live config
                   with several bindings and one [runtime].default no longer
                   fails the wizard. Only when this provider does not own the
                   default runtime is the choice genuinely ambiguous, and then
                   it stays an error the caller skips rather than guessing a
                   model nobody picked. *)
                (match
                   (match cfg.default_runtime_id with
                    | None -> None
                    | Some runtime_id ->
                        List.find_opt
                          (fun (binding : Runtime_schema.binding) ->
                             String.equal
                               (Runtime_schema.binding_key binding)
                               runtime_id)
                          bindings)
                 with
                 | Some binding -> Ok binding
                 | None ->
                     Error
                       (Printf.sprintf
                          "provider %s has %d enabled bindings and no install wizard default; set wizard-default = true on exactly one [%s.<model>] binding"
                          provider.id (List.length bindings) provider.id)))
       | defaults ->
           Error
             (Printf.sprintf
                "provider %s has %d install wizard default bindings; set wizard-default = true on exactly one [%s.<model>] binding"
                provider.id
                (List.length defaults)
                provider.id))
;;

(* Rows the setup wizard can offer for one named catalog provider. The entries
   come from the provider's scoped rows and its permitted bare rows; capabilities are
   resolved against the provider's own wire kind, so a row that only inherits
   from the provider base still reports the capabilities it will actually run
   with. A row without a positive declared context is not wizard-offerable —
   the wizard writes a runtime entry that needs a context — and stays out of
   the list. Entries and capabilities use the same explicitly admitted
   embedded snapshot; a concurrent global replacement cannot mix their facts. *)
let provider_model_rows (provider_id : string) : (Yojson.Safe.t, string) result =
  let open Result.Syntax in
  let* catalog = Llm_provider.Model_catalog.load_default () in
  let* snapshot = Llm_provider.Catalog_snapshot.of_catalogs
      ~models:(Some catalog) ~providers:None
    |> Result.map_error Llm_provider.Catalog_snapshot.error_to_string in
    let providers = Catalog_binding.all_from_declarations snapshot in
    let provider =
      providers
      |> List.find_opt (fun (entry : Catalog_binding.t) -> String.equal entry.id provider_id)
    in
    (match provider with
     | None ->
       let available =
         providers
         |> List.map (fun (entry : Catalog_binding.t) -> entry.id)
         |> List.sort_uniq String.compare
       in
       Error
         (Printf.sprintf "unknown provider %S; installed catalog providers: %s"
            provider_id (String.concat ", " available))
     | Some provider ->
       let rows =
         Llm_provider.Model_catalog.model_entries_for_provider catalog
           ~provider:(Llm_provider.Model_catalog.Declared_provider provider.id)
         |> List.filter_map (fun (entry : Llm_provider.Model_catalog.model_entry) ->
              match entry.max_context_tokens with
              | Some context when context > 0 ->
                (match
                   Llm_provider.Capabilities.resolve_snapshot_request_policy
                     ~snapshot ~wire:provider.kind ~provider_id:provider.id
                     ~model_id:
                       (Llm_provider.Model_identifiers.Model_id.to_string
                          entry.model_id)
                   |> Llm_provider.Capabilities.request_policy_capabilities
                 with
                 | None -> None
                 | Some capabilities ->
                   (* "high" is the effort the seed rows pin. When a row's
                      accepted ladder does not carry it, take the strongest
                      rung that still reasons -- "none" is the disable, not a
                      default -- and a ladder of only "none" takes "none",
                      because that is all the row can encode. *)
                   let default_effort =
                     match entry.accepted_reasoning_efforts with
                     | None | Some [] -> `Null
                     | Some rungs ->
                       (* An always-on thinking row ([Reasoning_effort_default_on])
                          whose only ladder rung is "none" cannot encode an effort:
                          thinking stays on and no effort is sent. The wizard default
                          is then null so setup omits the thinking-support /
                          reasoning-effort lines instead of silently writing "none". *)
                       let always_on =
                         entry.thinking_control_format
                         = Some Llm_provider.Capability_vocab.Reasoning_effort_default_on
                       in
                       if always_on && List.for_all (String.equal "none") rungs then `Null
                       else (
                         let chosen =
                           if List.exists (String.equal "high") rungs
                           then "high"
                           else
                             (match
                                List.rev (List.filter (fun rung -> not (String.equal "none" rung)) rungs)
                              with
                              | top :: _ -> top
                              | [] -> "none")
                         in
                         `String chosen)
                   in
                   Some
                     (`Assoc
                        [ ( "id"
                          , `String
                              (Llm_provider.Model_identifiers.Model_id.to_string
                                 entry.model_id) )
                        ; ( "label"
                          , `String
                              (match entry.base_label with
                               Some preset -> Llm_provider.Capability_preset.to_string preset
                               | None ->
                                 Llm_provider.Model_identifiers.Model_id.to_string
                                   entry.model_id) )
                        ; ("max_context", `Int context)
                        ; ( "accepted_reasoning_efforts"
                          , (match entry.accepted_reasoning_efforts with
                             | None -> `Null
                             | Some rungs -> `List (List.map (fun rung -> `String rung) rungs)) )
                        ; ("default_reasoning_effort", default_effort)
                        ; ("supports_tools", `Bool capabilities.supports_tools)
                        ; ( "supports_image_input"
                          , (match Llm_provider.Capabilities.declared_image_input_for_provider_model
                              ~catalog ~wire:(Some provider.kind)
                              ~provider:(Llm_provider.Model_catalog.Declared_provider provider.id)
                              ~model_id:entry.model_id with
                             | Some declared -> `Bool declared
                             | None -> `Null) )
                        ; ("supports_streaming", `Bool capabilities.supports_native_streaming)
                        ]))
              | _ -> None)
       in
       Ok (`List rows))
;;
