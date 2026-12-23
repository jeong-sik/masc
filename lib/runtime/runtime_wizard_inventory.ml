module Index = Runtime_declaration_index
module Catalog_binding = Agent_core.Provider_runtime_binding

type setup_support = Existing_binding | New_connection | Unsupported

type integration_origin = Runtime_config | Agent_core_catalog | Masc_integration

type credential_kind = Credential_env | Credential_file | Credential_inline | Credential_none

let credential_kind_of = function
  | Some (Runtime_schema.Env _) -> Credential_env
  | Some (Runtime_schema.File _) -> Credential_file
  | Some (Runtime_schema.Inline _) -> Credential_inline
  | None -> Credential_none
;;

type host_login = Add_account | Sign_in | Unavailable [@@deriving enumerate]

type integration =
  { id : string
  ; display_name : string
  ; protocol : string option
  ; choice : Runtime_setup_spec.choice option
  ; official_login : bool
  ; host_login : host_login
  ; origin : integration_origin
  ; configured_runtime_ids : string list
  ; setup_support : setup_support
  ; enabled : bool option
  ; credential_kind : credential_kind option
  ; api_key_writable : bool
  ; http_catalog_models_available : bool
  }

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

let make_integration bindings ~id ~display_name ~protocol ~origin ~supported
    ~api_key_writable ~http_catalog_models_available ~declared ~choice =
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
  ; official_login
  ; host_login
  ; origin
  ; configured_runtime_ids = configured
  ; setup_support
  ; enabled = Option.map (fun (p : Runtime_schema.provider) -> p.enabled) declared
  ; credential_kind = Option.map (fun (p : Runtime_schema.provider) ->
        credential_kind_of p.credentials) declared
  ; api_key_writable
  ; http_catalog_models_available
  }
;;

let api_key_binding declarations provider_id =
  match Catalog_binding.find_in_declarations declarations provider_id with
  | Some entry when String.equal entry.id provider_id && Runtime_setup_catalog.accepts_api_key entry ->
    Some entry
  | Some _ | None -> None
;;

let integrations_from declarations (config : Runtime_schema.config) =
  let bindings = bindings_by_provider config in
  let catalog = Catalog_binding.all_from_declarations declarations in
  let configured =
    List.map (fun (provider : Runtime_schema.provider) ->
      (* [supported]: [Runtime_setup_spec.choice_of_provider] names a setup
         choice for the provider. A login is narrower: only a choice with an
         official client logs in. *)
      let choice = Runtime_setup_spec.choice_of_provider provider in
      let supported = Option.is_some choice in
      let http_catalog_models_available =
        match api_key_binding declarations provider.id with
        | Some binding -> Runtime_setup_catalog.matches_http provider binding
        | None -> false
      in
      make_integration bindings ~id:provider.id ~display_name:provider.display_name
        ~protocol:(Some provider.protocol) ~origin:Runtime_config ~supported
        ~api_key_writable:(Runtime_setup_credentials.accepts_api_key provider)
        ~http_catalog_models_available ~declared:(Some provider) ~choice) config.providers
  in
  let occupied = Hashtbl.create (List.length configured + List.length catalog) in
  let reserve (row : integration) = Hashtbl.replace occupied row.id row in
  List.iter reserve configured;
  let prototypes =
    catalog |> List.filter_map (fun (entry : Catalog_binding.t) ->
      if Hashtbl.mem occupied entry.id then None else
      let choice = Runtime_setup_catalog.choice_of_catalog_kind entry.kind in
      let protocol = Some (Runtime_setup_spec.protocol choice) in
      let supported = Runtime_setup_catalog.supports_chat entry in
      Some (make_integration bindings ~id:entry.id ~display_name:entry.id ~protocol
        ~origin:Agent_core_catalog ~supported ~api_key_writable:false
        ~http_catalog_models_available:(supported && entry.requires_api_key)
        ~declared:None ~choice:None))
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
          ~origin:Masc_integration ~supported:true ~api_key_writable:false
          ~http_catalog_models_available:false ~declared:None ~choice in
        reserve row;
        row)
        (product_id id choice command))
  in
  configured @ prototypes @ clients
;;

let integrations config = integrations_from (Llm_provider.Catalog_snapshot.current ()) config
;;
