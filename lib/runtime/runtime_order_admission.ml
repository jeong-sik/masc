open Runtime_schema
module Catalog = Runtime_service_catalog
module Services = Runtime_toml_services
module Effort = Llm_provider.Reasoning_effort
module Refusal = Runtime_config_error

let window_fault made : Refusal.step_fault option =
  List.find_map
    (fun runtime ->
       Option.map
         (fun window ->
            Refusal.Window_below_client_floor
              { window; floor = Runtime_claude_code.autocompact_window_floor_tokens })
         (Runtime_config_validation.window_below_client_floor runtime))
    made
;;

(* What the step says about thinking, first against the efforts the model is
   known to take and then as the request it comes to. A step that says nothing
   leaves the service to its own default. A step that only turns reasoning off
   has no level, so only the request can say whether the wire has a switch. *)
let thinking_fault ~takes ~made (step : order_step) : Refusal.step_fault option =
  let table = Services.model_path step.service step.model in
  let capability reason key =
    Printf.sprintf
      "%s; leave it out of the step, or state %s in [%s.%s]"
      reason
      key
      table
      Runtime_number_key.capabilities_table
  in
  match reasoning_of_step step, takes with
  | (Some level, (Some _ | None)), Some takes when not (List.exists (Effort.equal level) takes) ->
    Some (Refusal.Effort_not_taken takes)
  | (None, None), (Some _ | None) -> None
  | ((Some _, (Some _ | None)) | (None, Some _)), (Some _ | None) ->
    List.find_map Runtime_config_validation.request_refusal made
    |> Option.map (fun refusal ->
      Refusal.Request_refused
        (match refusal with
         | Runtime_config_validation.Reasoning_unsaid ->
           Printf.sprintf
             "nothing says whether %S reasons; state its %s in [%s]"
             step.model
             Services.thinking_support_key
             table
         | Levels_unsaid reason ->
           capability reason Runtime_toml_models.accepted_reasoning_efforts_key
         | Control_unsaid reason ->
           capability reason Runtime_toml_models.thinking_control_format_key
         | Not_taken reason -> reason ^ "; leave it out of the step"))
;;

let step_faults ~snapshot ~knows ~described ~made (step : order_step) : Refusal.step_fault list =
  let stated read = Option.bind described (fun (model : service_model) -> read model.spec) in
  if not (knows step.service)
  then [ Unknown_service ]
  else (
    match
      ( stated (fun spec -> spec.max_context)
      , Catalog.max_context snapshot step.service ~model:step.model )
    with
    | None, None -> [ Unknown_window ]
    | Some _, (Some _ | None) | None, Some _ ->
      let takes =
        Catalog.efforts
          snapshot
          step.service
          ~model:step.model
          ~stated:
            (stated (fun spec ->
               Option.bind spec.capabilities (fun capabilities ->
                 capabilities.accepted_reasoning_efforts)))
      in
      List.filter_map Fun.id [ window_fault made; thinking_fault ~takes ~made step ])
;;

type refused_step =
  { refusal : Refusal.order_refusal
  ; asked_for : string list  (** The runtimes the step makes. *)
  }

let knows ~snapshot (config : config) service =
  Catalog.knows snapshot service
  || List.exists
       (fun provider -> Runtime_service.equal (service_of_provider provider) service)
       config.providers
;;

let knows_service config service =
  knows ~snapshot:(Llm_provider.Catalog_snapshot.current ()) config service
;;

(* The service tables nobody reads, and each order with the steps it cannot
   run. *)
let judge (config : config) (runtimes : Runtime_instance.t list) =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let knows = knows ~snapshot config in
  let { declared; services; context_cap = _ } = config.orders in
  let described (step : order_step) =
    List.find_opt (fun (service : service) -> Runtime_service.equal service.name step.service) services
    |> Fun.flip Option.bind (fun service -> described_model service step.model)
  in
  let of_step (order : order) index { step; calls; start = _ } =
    let made =
      List.filter
        (fun (runtime : Runtime_instance.t) ->
           List.exists (fun call -> String.equal call.runtime_id runtime.id) calls)
        runtimes
    in
    let asked_for = List.map (fun (call : step_call) -> call.runtime_id) calls in
    step_faults ~snapshot ~knows ~described:(described step) ~made step
    |> List.map (fun fault ->
      { refusal = Refusal.Step_refused { order = order.id; index; step; fault }; asked_for })
  in
  ( List.filter_map
      (fun (service : service) ->
         if knows service.name then None else Some (Refusal.Service_table_unknown service.name))
      services
  , List.map (fun order -> order, List.concat (List.mapi (of_step order) order.steps)) declared )
;;

let refusals_of refused = List.map (fun { refusal; asked_for = _ } -> refusal) refused

let check config runtimes =
  let tables, orders = judge config runtimes in
  match tables @ List.concat_map (fun (_, refused) -> refusals_of refused) orders with
  | [] -> Ok ()
  | _ :: _ as refusals -> Error refusals
;;

type passed =
  { refusals : Refusal.order_refusal list
  ; runtime_ids : string list
  }

let nothing_passed = { refusals = []; runtime_ids = [] }

let pass_over config (runtimes : Runtime_instance.t list) =
  let tables, orders = judge config runtimes in
  let refused = List.concat_map snd orders in
  let runtime_ids = List.concat_map (fun { asked_for; refusal = _ } -> asked_for) refused in
  let runs ({ runtime_id; account = _ } : step_call) =
    (not (List.mem runtime_id runtime_ids))
    && List.exists (fun (r : Runtime_instance.t) -> String.equal r.id runtime_id) runtimes
  in
  let emptied ((order : order), refused) =
    match refused with
    | _ :: _ when not (List.exists (fun step -> List.exists runs step.calls) order.steps) ->
      Some (order.id, refusals_of refused)
    | [] | _ :: _ -> None
  in
  match List.filter_map emptied orders with
  | [] -> Ok { refusals = tables @ refusals_of refused; runtime_ids }
  | _ :: _ as emptied -> Error emptied
;;

(* The step may stand elsewhere by now, and its order may have another name. *)
let same_fault (left : Refusal.order_refusal) (right : Refusal.order_refusal) =
  match left, right with
  | Service_table_unknown left, Service_table_unknown right -> Runtime_service.equal left right
  | Step_refused left, Step_refused right ->
    equal_order_step left.step right.step && left.fault = right.fault
  | Service_table_unknown _, Step_refused _ | Step_refused _, Service_table_unknown _ -> false
;;

let in_the_same_order (left : Refusal.order_refusal) (right : Refusal.order_refusal) =
  match left, right with
  | Step_refused left, Step_refused right -> String.equal left.order right.order
  | Service_table_unknown _, Service_table_unknown _ -> true
  | Service_table_unknown _, Step_refused _ | Step_refused _, Service_table_unknown _ -> false
;;

let unmatched ~alike known items =
  let pair (known, items) alike =
    let known, more =
      List.fold_left
        (fun (known, more) item ->
           match List.partition (alike item) known with
           | _ :: same, others -> same @ others, more
           | [], _ -> known, item :: more)
        (known, [])
        items
    in
    known, List.rev more
  in
  snd (List.fold_left pair (known, items) alike)
;;

let beyond known refusals =
  unmatched
    ~alike:[ (fun refusal known -> in_the_same_order refusal known && same_fault refusal known); same_fault ]
    known
    refusals
;;

type stop =
  | More_faults of Refusal.order_refusal list
  | Orders_emptied of (string * Refusal.order_refusal list) list

let stop_refusals = function
  | More_faults refusals -> refusals
  | Orders_emptied orders -> List.concat_map snd orders
;;

let check_change ~on_disk config runtimes =
  match check config runtimes with
  | Ok () -> Ok nothing_passed
  | Error refusals ->
    (match beyond (on_disk ()) refusals with
     | [] -> Result.map_error (fun orders -> Orders_emptied orders) (pass_over config runtimes)
     | _ :: _ as added -> Error (More_faults added))
;;
