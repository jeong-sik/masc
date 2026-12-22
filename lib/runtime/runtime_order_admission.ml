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
   has no level, so only the request can say whether the wire has a switch. A
   model nobody says reasons has nothing to switch, so one that reasons all the
   same would go on without a word: [reasons] is whether somebody says. *)
let thinking_fault ~takes ~reasons ~made (step : order_step) : Refusal.step_fault option =
  let level, switch = reasoning_of_step step in
  let table = Services.model_path step.service step.model in
  match level, takes with
  | Some level, Some takes when not (List.exists (Effort.equal level) takes) ->
    Some (Refusal.Effort_not_taken takes)
  | Some _, (Some _ | None) | None, (Some _ | None) ->
    (match level, switch with
     | None, None -> None
     | (Some _ | None), Some _ when not reasons ->
       Some
         (Refusal.Request_refused
            (Printf.sprintf
               "nothing says whether %S reasons; state its %s in [%s]"
               step.model
               Services.thinking_support_key
               table))
     | Some _, (Some _ | None) | None, Some _ ->
       List.find_map Runtime_config_validation.request_refusal made
       |> Option.map (fun reason ->
         Refusal.Request_refused
           (Printf.sprintf
              "%s; leave it out of the step, or state how the service switches it: %s in [%s.%s]"
              reason
              Runtime_toml_models.thinking_control_format_key
              table
              Runtime_number_key.capabilities_table)))
;;

let step_faults ~snapshot ~knows ~described ~made (step : order_step) : Refusal.step_fault list =
  let stated read = Option.bind described (fun (model : service_model) -> read model.spec) in
  if not (knows step.service)
  then [ Unknown_service ]
  else (
    let listed = Catalog.max_context snapshot step.service ~model:step.model in
    match stated (fun spec -> spec.max_context), listed with
    | None, None -> [ Unknown_window ]
    | Some _, (Some _ | None) | None, Some _ ->
      let reasons =
        Option.is_some listed || Option.is_some (stated (fun spec -> spec.thinking_support))
      in
      let takes =
        match
          stated (fun spec ->
            Option.bind spec.capabilities (fun capabilities -> capabilities.accepted_reasoning_efforts))
        with
        | Some _ as own -> own
        | None -> Catalog.efforts snapshot step.service ~model:step.model
      in
      List.filter_map Fun.id [ window_fault made; thinking_fault ~takes ~reasons ~made step ])
;;

let check (config : config) (runtimes : Runtime_instance.t list) =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let knows service =
    Catalog.knows snapshot service
    || List.exists
         (fun provider -> Runtime_service.equal (service_of_provider provider) service)
         config.providers
  in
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
    step_faults ~snapshot ~knows ~described:(described step) ~made step
    |> List.map (fun fault -> Refusal.Step_refused { order = order.id; index; step; fault })
  in
  let refusals =
    List.filter_map
      (fun (service : service) ->
         if knows service.name then None else Some (Refusal.Service_table_unknown service.name))
      services
    @ List.concat_map (fun order -> List.concat (List.mapi (of_step order) order.steps)) declared
  in
  match refusals with
  | [] -> Ok ()
  | _ :: _ -> Error refusals
;;
