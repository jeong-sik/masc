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

type verdict =
  | Answers
  | Silent  (** No account that is on takes the step. *)
  | Refused of Refusal.step_fault list  (** Nobody can call it, here or elsewhere. *)
  | Unfit of Refusal.unfit  (** It does not do the work of this place. *)

type judged =
  { place : step_place
  ; index : int
  ; step : order_step
  ; asked_for : string list  (** The runtimes the step makes. *)
  ; verdict : verdict
  }

let refusals_of { place; index; step; verdict; asked_for = _ } =
  let refused fault = Refusal.Step_refused { place; index; step; fault } in
  match verdict with
  | Answers | Silent -> []
  | Refused faults -> List.map refused faults
  | Unfit unfit -> [ refused (Refusal.Unfit unfit) ]
;;

let knows ~snapshot (config : config) service =
  Catalog.knows snapshot service
  || List.exists
       (fun provider -> Runtime_service.equal (service_of_provider provider) service)
       config.providers
;;

let knows_service config service =
  knows ~snapshot:(Llm_provider.Catalog_snapshot.current ()) config service
;;

let judge ~snapshot (config : config) (runtimes : Runtime_instance.t list) =
  let knows = knows ~snapshot config in
  let services = config.orders.services in
  let described (step : order_step) =
    List.find_opt (fun (service : service) -> Runtime_service.equal service.name step.service) services
    |> Fun.flip Option.bind (fun service -> described_model service step.model)
  in
  let of_step place index ({ step; calls; start = _ } : answered_step) =
    let asked_for = List.map (fun (call : step_call) -> call.runtime_id) calls in
    let made =
      List.filter (fun (runtime : Runtime_instance.t) -> List.mem runtime.id asked_for) runtimes
    in
    let verdict =
      match step_faults ~snapshot ~knows ~described:(described step) ~made step, made with
      | (_ :: _ as faults), ([] | _ :: _) -> Refused faults
      | [], [] -> Silent
      | [], _ :: _ ->
        (match List.find_map (Runtime_step_fitness.unfit place) made with
         | Some unfit -> Unfit unfit
         | None -> Answers)
    in
    { place; index; step; asked_for; verdict }
  in
  List.concat_map
    (fun (place, steps) -> List.mapi (of_step place) steps)
    (steps_by_place config)
;;

type faults =
  { tables : Runtime_service.t list  (** The service tables nobody reads. *)
  ; unanswered : exact_output_lane_decl list
  ; steps : judged list  (** The ones that do not answer. *)
  }

let no_faults = { tables = []; unanswered = []; steps = [] }

let faults (config : config) runtimes =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let unread (service : service) =
    if knows ~snapshot config service.name then None else Some service.name
  in
  { tables = List.filter_map unread config.orders.services
  ; unanswered = Runtime_toml_orders.unanswered_jobs config
  ; steps =
      List.filter
        (fun { verdict; _ } ->
           match verdict with
           | Answers -> false
           | Silent | Refused _ | Unfit _ -> true)
        (judge ~snapshot config runtimes)
  }
;;

let refusals { tables; unanswered; steps } =
  List.map (fun service -> Refusal.Service_table_unknown service) tables
  @ List.map (fun job -> Refusal.Job_unanswered job) unanswered
  @ List.concat_map refusals_of steps
;;

let check config runtimes =
  match refusals (faults config runtimes) with
  | [] -> Ok ()
  | _ :: _ as refusals -> Error refusals
;;

type passed =
  { refusals : Refusal.order_refusal list
  ; runtime_ids : string list
  ; jobs : exact_output_lane_decl list
  }

(* Nobody chose the runtimes of the default order for a job that follows it. The
   ones that do not do its work are left out, and that is no fault of the file. *)
let without_unable runtimes (job : exact_output_lane_decl) =
  match job.steps with
  | Own (_ : answered_step list) -> job
  | Follows_default (_ : order) ->
    let is_unable id =
      List.exists
        (fun (runtime : Runtime_instance.t) ->
           String.equal runtime.id id
           && Option.is_some (Runtime_step_fitness.unfit (Job job.owner) runtime))
        runtimes
    in
    { job with slot_ids = List.filter (fun id -> not (is_unable id)) job.slot_ids }
;;

let jobs_of (config : config) runtimes =
  List.map (without_unable runtimes) config.exact_output_lane_decls
;;

let nothing_passed config runtimes =
  { refusals = []; runtime_ids = []; jobs = jobs_of config runtimes }
;;

let is_at place judged = equal_step_place judged.place place

(* What does not do the work of a job goes on answering the other places that
   call it. *)
let without_unfit steps (job : exact_output_lane_decl) =
  let unfit =
    List.concat_map
      (fun { verdict; asked_for; _ } ->
         match verdict with
         | Unfit (_ : Refusal.unfit) -> asked_for
         | Answers | Silent | Refused _ -> [])
      (List.filter (is_at (Job job.owner)) steps)
  in
  { job with slot_ids = List.filter (fun id -> not (List.mem id unfit)) job.slot_ids }
;;

let pass_over (config : config) (runtimes : Runtime_instance.t list) =
  let ({ steps; _ } as faults) = faults config runtimes in
  let refused =
    List.filter
      (fun { verdict; _ } ->
         match verdict with
         | Refused _ -> true
         | Answers | Silent | Unfit _ -> false)
      steps
  in
  let runtime_ids = List.concat_map (fun { asked_for; _ } -> asked_for) refused in
  let runs ({ runtime_id; account = _ } : step_call) =
    (not (List.mem runtime_id runtime_ids))
    && List.exists (fun (r : Runtime_instance.t) -> String.equal r.id runtime_id) runtimes
  in
  let calls_nobody (order : order) =
    not (List.exists (fun (step : answered_step) -> List.exists runs step.calls) order.steps)
  in
  (* A job or a seat left with nobody to call is unavailable by itself, as a job
     whose slots are all turned off is. *)
  let emptied (order : order) =
    match List.filter (is_at (Order order.id)) refused with
    | _ :: _ as refused when calls_nobody order ->
      Some (order.id, List.concat_map refusals_of refused)
    | [] | _ :: _ -> None
  in
  match List.filter_map emptied config.orders.declared with
  | [] ->
    Ok
      { refusals = refusals { faults with unanswered = [] }
      ; runtime_ids
      ; jobs = List.map (without_unfit steps) (jobs_of config runtimes)
      }
  | _ :: _ as emptied -> Error emptied
;;

let pair ~alike known items =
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
;;

let unmatched ~here ~alike known items =
  let known, items = pair ~alike:(fun item one -> here item one && alike item one) known items in
  snd (pair ~alike known items)
;;

(* A step that did not answer where it stands keeps no other change out,
   whatever is found wrong with it now. The accounts it states say who answers
   it, not what it asks. An order may have another name by now, so a step of one
   may stand in another. *)
let added ~before now =
  let here left right = equal_step_place left.place right.place in
  let may_be left right =
    match left.place, right.place with
    | Order _, Order _ -> true
    | (Order _ | Job _ | Seat _), (Order _ | Job _ | Seat _) -> here left right
  in
  let alike left right = may_be left right && same_question left.step right.step in
  let is_known equal known one = List.exists (equal one) known in
  let is_refused judged = not (List.is_empty (refusals_of judged)) in
  { tables =
      List.filter
        (fun service -> not (is_known Runtime_service.equal before.tables service))
        now.tables
  ; unanswered =
      List.filter
        (fun job ->
           let is_of (left : exact_output_lane_decl) (right : exact_output_lane_decl) =
             equal_exact_lane_owner left.owner right.owner
           in
           not (is_known is_of before.unanswered job))
        now.unanswered
  ; steps = unmatched ~here ~alike before.steps (List.filter is_refused now.steps)
  }
;;

type stop =
  | More_faults of Refusal.order_refusal list
  | Orders_emptied of (string * Refusal.order_refusal list) list

let stop_refusals = function
  | More_faults refusals -> refusals
  | Orders_emptied orders -> List.concat_map snd orders
;;

let check_change ~on_disk config runtimes =
  let now = faults config runtimes in
  match refusals now with
  | [] -> Ok (nothing_passed config runtimes)
  | _ :: _ ->
    (match refusals (added ~before:(on_disk ()) now) with
     | [] -> Result.map_error (fun orders -> Orders_emptied orders) (pass_over config runtimes)
     | _ :: _ as added -> Error (More_faults added))
;;
