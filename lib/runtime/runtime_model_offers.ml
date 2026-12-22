module Catalog = Runtime_service_catalog
module Client = Runtime_client_models
module Effort = Llm_provider.Reasoning_effort

type t =
  { model : string
  ; window : int option
  ; efforts : Effort.t list option
  ; thinking_switch : bool
  ; takes_tools : bool
  ; takes_images : bool option
  ; makes_images : bool option
  ; described : bool
  }

let toggles (format : Llm_provider.Capabilities.thinking_control_format) =
  match format with
  | No_thinking_control | Reasoning_effort | Reasoning_effort_default_on -> false
  | Thinking_object
  | Thinking_object_adaptive
  | Thinking_object_only
  | Chat_template_kwargs
  | Chat_template_token _
  | Ollama_think
  | Reasoning_enabled -> true
;;

(* A model with levels is asked by its levels, [none] among them where the wire
   takes it. *)
let switch_of ~format = function
  | Some (_ :: _) -> false
  | Some [] | None -> toggles format
;;

let of_client snapshot (service : Runtime_service.t) client =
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
         else
           { model
           ; window = Catalog.max_context snapshot service ~model
           ; efforts = Catalog.efforts snapshot service ~model ~stated:None
           ; thinking_switch = false
           ; takes_tools = true
           ; takes_images = supports_image_input
           ; makes_images = None
           ; described = false
           }
           :: offers)
      []
      models
    |> List.rev
;;

let of_acp_client snapshot (service : Runtime_service.t) =
  List.map
    (fun ({ id = model; efforts; max_context = _; quota_pool = _ } :
            Runtime_model_services.client_model) ->
       { model
       ; window = Catalog.max_context snapshot service ~model
       ; efforts
       ; thinking_switch = false
       ; takes_tools = true
       ; takes_images =
           Option.map
             (fun (row : Llm_provider.Capabilities.capabilities) -> row.supports_image_input)
             (Catalog.client_row service ~model)
       ; makes_images = None
       ; described = false
       })
    (Catalog.client_models service)
;;

let of_provider snapshot (service : Runtime_service.t) name =
  if not (Catalog.knows snapshot service)
  then []
  else (
    match Runtime_setup_catalog.rows ~declarations:snapshot name with
    | Error detail ->
      Log.Runtime.warn "no model to offer for %s: %s" name detail;
      []
    | Ok rows ->
      List.map
        (fun (row : Runtime_setup_catalog.row) ->
           let efforts = Catalog.efforts snapshot service ~model:row.id ~stated:None in
           { model = row.id
           ; window = Some row.max_context
           ; efforts
           ; thinking_switch = switch_of ~format:row.thinking_control_format efforts
           ; takes_tools = row.supports_tools
           ; takes_images = row.supports_image_input
           ; makes_images = Some row.supports_image_output
           ; described = false
           })
        rows)
;;

let describe
      snapshot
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
  let efforts =
    or_listed
      (Catalog.efforts
         snapshot
         service.name
         ~model:spec.api_name
         ~stated:(stated (fun capabilities -> capabilities.accepted_reasoning_efforts)))
      (fun offer -> offer.efforts)
  in
  let is_http =
    match service.name with
    | Http _ -> true
    | Claude_code | Codex | Acp _ -> false
  in
  { model = spec.api_name
  ; window =
      (match or_listed spec.max_context (fun offer -> offer.window) with
       | Some _ as window -> window
       | None -> Catalog.max_context snapshot service.name ~model:spec.api_name)
  ; efforts
  ; thinking_switch =
      (match stated (fun capabilities -> capabilities.declared_thinking_control_format), listed with
       | Some format, _ -> is_http && switch_of ~format efforts
       | None, Some offer -> offer.thinking_switch
       | None, None -> false)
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

(* Over an API a level goes out only when someone said that the model takes it,
   so a model nobody said it of has none to offer. A client judges for itself. *)
let with_levels_sent (service : Runtime_service.t) offer =
  match service with
  | Http _ -> { offer with efforts = Some (Option.value offer.efforts ~default:[]) }
  | Claude_code | Codex | Acp _ -> offer
;;

let of_service snapshot (service : Runtime_schema.service) =
  let listed =
    match service.name with
    | Claude_code -> of_client snapshot service.name Client.Claude_code
    | Codex -> of_client snapshot service.name Client.Codex
    | Http name -> of_provider snapshot service.name name
    | Acp _ -> of_acp_client snapshot service.name
  in
  let offer_of (model : Runtime_schema.service_model) =
    List.find_opt (fun offer -> String.equal offer.model model.spec.api_name) listed
  in
  List.map
    (fun offer ->
       match Runtime_schema.described_model service offer.model with
       | Some model -> describe snapshot service (Some offer) model
       | None -> offer)
    listed
  @ List.filter_map
      (fun model ->
         if Option.is_some (offer_of model)
         then None
         else Some (describe snapshot service None model))
      service.models
  |> List.map (with_levels_sent service.name)
;;
