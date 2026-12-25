module Schema = Runtime_schema

open Result.Syntax

type error =
  | Template_not_declared of string
  | Refused of string
  | Not_materialized of string

let error_to_string = function
  | Template_not_declared template -> Printf.sprintf "The service %s is not set up on this server." template
  | Refused reason -> reason
  | Not_materialized diagnostic -> "the runtime of the account does not load: " ^ diagnostic
;;

type question =
  { template : Schema.provider
  ; binding : Schema.binding
  }

(* A load tells the operator which key of runtime.toml to change. A person has
   no such file: what they can change is the model and how hard it thinks. *)
let thinking_refused service model =
  Printf.sprintf
    "%s cannot be asked to think this way with %S. Choose another effort, or leave it to the \
     service."
    (Runtime_service.name service)
    model
;;

let words_of_fault (step : Schema.order_step) (fault : Runtime_config_error.step_fault) =
  match fault with
  | Unknown_service ->
    Printf.sprintf "This server does not know the service %s." (Runtime_service.name step.service)
  | Unknown_window ->
    Printf.sprintf
      "This server does not know how much %S can read at once, so it cannot call it. Choose \
       another model."
      step.model
  | Effort_not_taken [] ->
    Printf.sprintf "%S takes no reasoning effort. Leave the effort to the service." step.model
  | Effort_not_taken (_ :: _ as takes) ->
    Printf.sprintf
      "%S does not take this reasoning effort. It takes %s."
      step.model
      (String.concat ", " (List.map Llm_provider.Reasoning_effort.to_string takes))
  | Window_below_client_floor { window; floor } ->
    Printf.sprintf
      "%S can read %d tokens at once on this server, and %s needs %d or more. Choose another model."
      step.model
      window
      (Runtime_service.name step.service)
      floor
  | Request_refused (_ : string) -> thinking_refused step.service step.model
  | Account_unbuildable { account = _; reason } -> reason
  | Unfit
      ( Answer_form_unstated (_ : string list)
      | Service_does_no_jobs
      | Cannot_judge (_ : string)
      | Reads_no_images
      | Makes_no_images ) -> Printf.sprintf "%S does not do this work." step.model
;;

(* What a load would refuse of the step. The template stands for the account,
   since the id of an account does not say which service it is of. *)
let judged config template binding step =
  let* call =
    Runtime_config_validation.call_of_binding
      (Llm_provider.Catalog_snapshot.current ())
      template
      binding
    |> Result.map_error (fun reason -> Refused reason)
  in
  match Runtime_order_admission.faults_at_account config template call step with
  | [] -> Ok ()
  | _ :: _ as faults -> Error (Refused (String.concat " " (List.map (words_of_fault step) faults)))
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
    let* binding =
      Runtime_toml_orders.ask_account
        ~orders:config.orders
        ~service
        { template with id = provider_id }
        ~model
        ~effort
        ~thinking
      (* A person states no other value of a step, so all this can refuse is how
         the model is asked to think. *)
      |> Result.map_error (fun (_ : Runtime_toml_base.parse_error list) ->
        Refused (thinking_refused service model))
    in
    let* () =
      judged
        config
        template
        binding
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
    (match Llm_provider.Catalog_snapshot.(find (current ()) catalog_id) with
     | Some entry ->
       Llm_provider.Catalog_snapshot.requires_api_key entry.authentication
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
