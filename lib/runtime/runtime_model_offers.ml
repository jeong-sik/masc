module Capabilities = Llm_provider.Capabilities
module Catalog = Runtime_service_catalog
module Client = Runtime_client_models
module Models = Llm_provider.Model_catalog
module Snapshot = Llm_provider.Catalog_snapshot
module Thinking = Runtime_model_thinking

type t =
  { model : string
  ; window : int option
  ; efforts : Thinking.levels
  ; unverified_efforts : Llm_provider.Reasoning_effort.t list option
  ; thinking_switch : bool
  ; takes_tools : bool
  ; takes_images : bool option
  ; makes_images : bool option
  ; described : bool
  }

type service =
  { models : t list
  ; unknown_model_efforts : Thinking.levels
  }

let of_client snapshot ~thinking ~window (service : Runtime_service.t) client =
  match Client.models_for_snapshot client snapshot with
  | Error detail ->
    Log.Runtime.warn "no model to offer for %s: %s" (Runtime_service.name service) detail;
    []
  | Ok models ->
    (* A model has a suggestion for each of its levels. *)
    List.fold_left
      (fun offers ({ api_name = model; supports_image_input; _ } : Client.model) ->
         if List.exists (fun offer -> String.equal offer.model model) offers
         then offers
         else (
           let { Thinking.efforts; switch } = thinking ~model in
           { model
           ; window = window ~model
           ; efforts
           ; unverified_efforts = None
           ; thinking_switch = switch
           ; takes_tools = true
           ; takes_images = supports_image_input
           ; makes_images = None
           ; described = false
           }
           :: offers))
      []
      models
    |> List.rev
;;

let of_acp_client ~window (service : Runtime_service.t) =
  List.map
    (fun ({ id = model; efforts; max_context = _; quota_pool = _ } :
            Runtime_model_services.client_model) ->
       { model
       ; window = window ~model
       ; efforts = Thinking.levels_of_list efforts
       ; unverified_efforts = None
       ; thinking_switch = false
       ; takes_tools = true
       ; takes_images =
           Option.map
             (fun (row : Capabilities.capabilities) -> row.supports_image_input)
             (Catalog.client_row service ~model)
       ; makes_images = None
       ; described = false
       })
    (Catalog.client_models service)
;;

(* What the catalog says of its provider's models, before any account is asked.
   A model made only for speech, transcription, images or video takes no turn. *)
let of_provider snapshot ~thinking name =
  let provider = Models.Declared_provider name in
  match Snapshot.find snapshot name, Snapshot.model_catalog_for_provider snapshot provider with
  | Some { kind; _ }, Some catalog when Catalog.knows snapshot (Http name) ->
    List.filter_map
      (fun (row : Models.model_entry) ->
         let model = Llm_provider.Model_identifiers.Model_id.to_string row.model_id in
         let takes =
           Capabilities.resolve_snapshot_request_policy
             ~snapshot
             ~wire:kind
             ~provider_id:name
             ~model_id:model
           |> Capabilities.request_policy_capabilities
         in
         match takes with
         | Some ({ task = None; _ } as takes : Capabilities.capabilities) ->
           let { Thinking.efforts; switch } = thinking ~model in
           Some
             { model
             ; window =
                 (match row.max_context_tokens with
                  | Some window when window > 0 -> Some window
                  | Some _ | None -> None)
             ; efforts
             ; unverified_efforts = None
             ; thinking_switch = switch
             ; takes_tools = takes.supports_tools
             ; takes_images =
                 Capabilities.declared_image_input_for_provider_model
                   ~catalog
                   ~wire:kind
                   ~provider
                   ~model_id:row.model_id
             ; makes_images = Some (Capabilities.supports_image_output takes)
             ; described = false
             }
         | Some { task = Some (_ : Capabilities.task); _ } | None -> None)
      (Models.model_entries_for_provider catalog ~provider)
  | (Some _ | None), Some _ -> []
  | (Some _ | None), None ->
    Log.Runtime.warn "no model to offer for %s: the server admitted no model catalog" name;
    []
;;

let describe
      ~unverified
      ~thinking
      ~window
      (service : Runtime_schema.service)
      listed
      (model : Runtime_schema.service_model)
  =
  let spec = model.spec in
  let stated read = Option.bind spec.capabilities read in
  let or_listed own of_listed =
    match own with
    | Some _ -> own
    | None -> Option.bind listed of_listed
  in
  let { Thinking.efforts; switch } = thinking ~model:spec.api_name in
  { model = spec.api_name
  ; window =
      (match or_listed spec.max_context (fun offer -> offer.window) with
       | Some _ as known -> known
       | None -> window ~model:spec.api_name)
  ; efforts =
      (match efforts, listed with
       | Unsaid, Some offer -> offer.efforts
       | Unsaid, None | (Takes _ | Unasked _), (Some _ | None) -> efforts)
  ; unverified_efforts = unverified ~model:spec.api_name
  ; thinking_switch = switch
    (* An official client hands its tools to the model itself, and an HTTP turn
       reads the catalog's row of a model that has one. *)
  ; takes_tools =
      (match service.name, listed with
       | (Claude_code | Codex | Acp _), (Some _ | None) -> true
       | Http _, Some offer -> offer.takes_tools
       | Http _, None -> spec.tools_support)
  ; takes_images =
      or_listed (stated (fun capabilities -> capabilities.supports_image_input)) (fun offer ->
        offer.takes_images)
  ; makes_images =
      or_listed (stated (fun capabilities -> capabilities.supports_image_output)) (fun offer ->
        offer.makes_images)
  ; described = true
  }
;;

let of_service snapshot (config : Runtime_schema.config) name =
  let service =
    List.find_opt
      (fun (service : Runtime_schema.service) -> Runtime_service.equal service.name name)
      config.orders.services
    |> Option.value
         ~default:{ Runtime_schema.name; accounts = Nobody; start = Fixed; models = [] }
  in
  let accounts = config.providers in
  let thinking = Thinking.at_service snapshot config service.name in
  let unverified = Thinking.unverified_efforts snapshot config service.name in
  let window ~model = Catalog.max_context snapshot ~accounts service.name ~model in
  let listed =
    match service.name with
    | Claude_code -> of_client snapshot ~thinking ~window service.name Client.Claude_code
    | Codex -> of_client snapshot ~thinking ~window service.name Client.Codex
    | Http name ->
      of_provider snapshot ~thinking (Catalog.provider_of_service snapshot ~accounts name)
    | Acp _ -> of_acp_client ~window service.name
  in
  let offer_of (model : Runtime_schema.service_model) =
    List.find_opt (fun offer -> String.equal offer.model model.spec.api_name) listed
  in
  let models =
    List.map
      (fun offer ->
         match Runtime_schema.described_model service offer.model with
         | Some model -> describe ~unverified ~thinking ~window service (Some offer) model
         | None -> offer)
      listed
    @ List.filter_map
        (fun model ->
           if Option.is_some (offer_of model)
           then None
           else Some (describe ~unverified ~thinking ~window service None model))
        service.models
  in
  { models
  ; unknown_model_efforts = Thinking.efforts_of_unknown_model snapshot config service.name
  }
;;
