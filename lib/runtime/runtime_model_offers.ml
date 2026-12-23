module Catalog = Runtime_service_catalog
module Client = Runtime_client_models
module Effort = Llm_provider.Reasoning_effort
module Thinking = Runtime_model_thinking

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

type service =
  { models : t list
  ; unknown_model_efforts : Effort.t list option
  }

let of_client snapshot ~thinking (service : Runtime_service.t) client =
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
           ; window = Catalog.max_context snapshot service ~model
           ; efforts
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

let of_provider snapshot ~thinking (service : Runtime_service.t) name =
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
           let { Thinking.efforts; switch } = thinking ~model:row.id in
           { model = row.id
           ; window = Some row.max_context
           ; efforts
           ; thinking_switch = switch
           ; takes_tools = row.supports_tools
           ; takes_images = row.supports_image_input
           ; makes_images = Some row.supports_image_output
           ; described = false
           })
        rows)
;;

let describe
      snapshot
      ~thinking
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
  ; efforts = or_listed efforts (fun offer -> offer.efforts)
  ; thinking_switch = switch
    (* An official client hands its tools to the model itself. *)
  ; takes_tools = (not is_http) || spec.tools_support
  ; takes_images =
      or_listed (stated (fun capabilities -> capabilities.supports_image_input)) (fun offer ->
        offer.takes_images)
  ; makes_images =
      or_listed (stated (fun capabilities -> capabilities.supports_image_output)) (fun offer ->
        offer.makes_images)
  ; described = true
  }
;;

let work_out snapshot (config : Runtime_schema.config) name =
  let service =
    List.find_opt
      (fun (service : Runtime_schema.service) -> Runtime_service.equal service.name name)
      config.orders.services
    |> Option.value
         ~default:{ Runtime_schema.name; accounts = Nobody; start = Fixed; models = [] }
  in
  let thinking = Thinking.at_service snapshot config service.name in
  let listed =
    match service.name with
    | Claude_code -> of_client snapshot ~thinking service.name Client.Claude_code
    | Codex -> of_client snapshot ~thinking service.name Client.Codex
    | Http name -> of_provider snapshot ~thinking service.name name
    | Acp _ -> of_acp_client snapshot service.name
  in
  let offer_of (model : Runtime_schema.service_model) =
    List.find_opt (fun offer -> String.equal offer.model model.spec.api_name) listed
  in
  let models =
    List.map
      (fun offer ->
         match Runtime_schema.described_model service offer.model with
         | Some model -> describe snapshot ~thinking service (Some offer) model
         | None -> offer)
      listed
    @ List.filter_map
        (fun model ->
           if Option.is_some (offer_of model)
           then None
           else Some (describe snapshot ~thinking service None model))
        service.models
  in
  { models
  ; unknown_model_efforts = Thinking.efforts_of_unknown_model snapshot config service.name
  }
;;

(* To ask what every account would send takes tens of milliseconds, and a screen
   reads the settings again whenever the usage of an account moves. The catalog
   and one reading of runtime.toml are values that do not change, so what came of
   the two asked about last is kept. *)
type worked_out =
  { snapshot : Llm_provider.Catalog_snapshot.t
  ; config : Runtime_schema.config
  ; services : (Runtime_service.t * service) list
  }

let latest : worked_out option Atomic.t = Atomic.make None

(* Readers that come at once may each work it out, to the same answer. *)
let of_service snapshot config name =
  let services =
    match Atomic.get latest with
    | Some kept when kept.snapshot == snapshot && kept.config == config -> kept.services
    | Some _ | None -> []
  in
  match
    List.find_opt (fun (known, (_ : service)) -> Runtime_service.equal known name) services
  with
  | Some (_, service) -> service
  | None ->
    let service = work_out snapshot config name in
    Atomic.set latest (Some { snapshot; config; services = (name, service) :: services });
    service
;;
