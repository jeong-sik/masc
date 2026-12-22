module Schema = Runtime_schema

let ( let* ) = Result.bind

type error =
  | Template_not_declared of string
  | Refused of string
  | Not_materialized of string

let error_to_string = function
  | Template_not_declared template -> Printf.sprintf "no provider %s is declared" template
  | Refused reason -> reason
  | Not_materialized diagnostic -> "the runtime of the account does not load: " ^ diagnostic
;;

type question =
  { template : Schema.provider
  ; answered : Schema.answered_step
  ; binding : Schema.binding
  }

(* Only the messages: a path names a place in runtime.toml, where this step has
   none. *)
let refused messages = Refused (String.concat "; " messages)

(* Stands where a load names a file or an order, and an account has neither. *)
let label = "the runtime of one account"

(* What a load says of the step. The template stands for the account, since the
   id of an account does not say which service it is of. *)
let admitted config { template; answered; binding } runtimes =
  let order : Schema.order = { id = label; steps = [ answered ]; max_context = None } in
  Runtime_order_admission.check (Schema.alone config template binding order) runtimes
  |> Result.map_error (fun refusals ->
    refused
      (List.map
         (fun refusal ->
            let ({ message; path = _ } : Runtime_toml.parse_error) =
              Runtime_config_error.error_of_order_refusal refusal
            in
            message)
         refusals))
;;

let question
      (config : Schema.config)
      ~template
      ~provider_id
      ({ model; effort; thinking } : Authz_runtime_event.asked)
  =
  match Schema.provider_of_id config template with
  | None -> Error (Template_not_declared template)
  | Some template ->
    let* answered, binding =
      Runtime_toml_orders.ask_account
        ~orders:config.orders
        ~service:(Schema.service_of_provider template)
        { template with id = provider_id }
        ~model
        ~effort
        ~thinking
      |> Result.map_error (fun errors ->
        refused
          (List.map (fun ({ message; path = _ } : Runtime_toml_base.parse_error) -> message) errors))
    in
    let question = { template; answered; binding } in
    let* () = admitted config question [] in
    Ok question
;;

let checked config question made =
  let* runtime =
    Result.map_error
      (fun reason -> Not_materialized (Runtime_config_error.string_of_drop_reason reason))
      made
  in
  let* () = admitted config question [ runtime ] in
  let* () =
    (let* () = Runtime_config_validation.validate_runtime_max_context [ runtime ] in
     Runtime_config_validation.validate_runtime_thinking_requests [ runtime ])
    |> Result.map_error (fun failure ->
      Not_materialized (Runtime_config_error.to_diagnostic_text ~config_path:label failure))
  in
  Ok runtime
;;

let http_provider_takes_key (provider : Runtime_schema.provider) =
  match provider.transport, provider.api_format with
  | ( Runtime_schema.Http (_ : string)
    , ( Runtime_schema.Messages_api
      | Runtime_schema.Chat_completions_api
      | Runtime_schema.Ollama_api
      | Runtime_schema.Gemini_api ) ) ->
    let catalog_id = Runtime_schema.catalog_provider_id provider in
    (match Agent_core.Provider_runtime_binding.find catalog_id with
     | Some binding ->
       binding.Agent_core.Provider_runtime_binding.requires_api_key
       || Option.is_some provider.credentials
     | None -> Option.is_some provider.credentials)
  | ( Runtime_schema.Http (_ : string)
    , ( Runtime_schema.Vertex_gemini_api
      | Runtime_schema.Codex_app_server_runtime
      | Runtime_schema.Claude_code_runtime
      | Runtime_schema.Acp_runtime ) )
  | Runtime_schema.Cli (_ : string), _ -> false
;;

let catalog_provider_of_template (provider : Runtime_schema.provider) ~provider_id =
  match provider.transport with
  | Runtime_schema.Cli (_ : string) -> provider.catalog_provider
  | Runtime_schema.Http (_ : string) ->
    (match provider.catalog_provider, provider.wire_kind with
     | Some _ as explicit, _ -> explicit
     | None, Some _ -> None
     | None, None ->
       (match Llm_provider.Catalog_snapshot.(find (current ()) provider.id) with
        | Some entry when not (String.equal entry.id provider_id) -> Some entry.id
        | Some _ | None -> None))
;;

let materialize_person_binding
      (config : Schema.config)
      question
      ~provider_account_id
      ~integration_id
      ~account_home
  =
  let { template; binding; answered = _ } = question in
  let provider_id = Authz_types.Provider_account_id.to_string provider_account_id in
  let account =
    { template with
      id = provider_id
    ; catalog_provider = catalog_provider_of_template template ~provider_id
    ; account_home
    ; credentials = None
    ; headers = None
    ; enabled = true
    }
  in
  Runtime_instance.of_person_binding
    ~provider_account_id
    ~integration_id
    ~account_home
    { config with providers = [ account ] }
    binding
  |> checked config question
;;

let of_person_template
      config
      ~template
      ~provider_account_id
      ~integration_id
      ~account_home
      ~runtime_id
      asked
  =
  let provider_id = Authz_types.Provider_account_id.to_string provider_account_id in
  let* question = question config ~template ~provider_id asked in
  let* runtime =
    materialize_person_binding config question ~provider_account_id ~integration_id ~account_home
  in
  Ok { runtime with id = Authz_types.Runtime_id.to_string runtime_id }
;;
