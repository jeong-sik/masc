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
  ; binding : Schema.binding
  }

(* Only the messages: a path names a place in runtime.toml, where this step has
   none. *)
let refused messages = Refused (String.concat "; " messages)

(* What a load says of the step. The template stands for the account, since the
   id of an account does not say which service it is of. *)
let judged config template binding spec step =
  let* call =
    Runtime_config_validation.call_of_binding
      (Llm_provider.Catalog_snapshot.current ())
      template
      binding
      spec
    |> Result.map_error (fun reason -> Refused reason)
  in
  match Runtime_order_admission.faults_at_account config template call step with
  | [] -> Ok ()
  | _ :: _ as faults ->
    let message fault =
      (* The order only names the place of the step, and an account has none. *)
      let ({ message; path = _ } : Runtime_toml.parse_error) =
        Runtime_config_error.error_of_order_refusal
          (Step_refused { place = Order ""; index = 0; step; fault })
      in
      message
    in
    Error (refused (List.map message faults))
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
    let service = Schema.service_of_provider template in
    let* binding, spec =
      Runtime_toml_orders.ask_account
        ~orders:config.orders
        ~service
        { template with id = provider_id }
        ~model
        ~effort
        ~thinking
      |> Result.map_error (fun errors ->
        refused
          (List.map (fun ({ message; path = _ } : Runtime_toml_base.parse_error) -> message) errors))
    in
    let* () =
      judged
        config
        template
        binding
        spec
        { service; model; effort; thinking; accounts = None; request = [] }
    in
    Ok { template; binding }
;;

let made runtime =
  Result.map_error
    (fun reason -> Not_materialized (Runtime_config_error.string_of_drop_reason reason))
    runtime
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
  let { template; binding } = question in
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
  |> made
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
