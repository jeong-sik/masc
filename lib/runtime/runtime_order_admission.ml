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

(* The service tables nobody reads, and each list of steps with the ones that
   cannot run. *)
let judge (config : config) (runtimes : Runtime_instance.t list) =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let knows = knows ~snapshot config in
  let services = config.orders.services in
  let described (step : order_step) =
    List.find_opt (fun (service : service) -> Runtime_service.equal service.name step.service) services
    |> Fun.flip Option.bind (fun service -> described_model service step.model)
  in
  let of_step place index { step; calls; start = _ } =
    let made =
      List.filter
        (fun (runtime : Runtime_instance.t) ->
           List.exists (fun call -> String.equal call.runtime_id runtime.id) calls)
        runtimes
    in
    let asked_for = List.map (fun (call : step_call) -> call.runtime_id) calls in
    let refused fault =
      { refusal = Refusal.Step_refused { place; index; step; fault }; asked_for }
    in
    match step_faults ~snapshot ~knows ~described:(described step) ~made step with
    | _ :: _ as faults -> List.map refused faults
    | [] ->
      List.find_map (Runtime_step_fitness.unfit place) made
      |> Option.map (fun unfit -> refused (Refusal.Unfit unfit))
      |> Option.to_list
  in
  ( List.filter_map
      (fun (service : service) ->
         if knows service.name then None else Some (Refusal.Service_table_unknown service.name))
      services
  , List.map
      (fun (place, steps) -> place, steps, List.concat (List.mapi (of_step place) steps))
      (steps_by_place config) )
;;

let refusals_of refused = List.map (fun { refusal; asked_for = _ } -> refusal) refused

let check config runtimes =
  let tables, places = judge config runtimes in
  let unanswered =
    List.map (fun job -> Refusal.Job_unanswered job) (Runtime_toml_orders.unanswered_jobs config)
  in
  match
    tables @ unanswered @ List.concat_map (fun (_, _, refused) -> refusals_of refused) places
  with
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

(* The place whose work the step does not do, which leaves its runtimes to the
   other places that call them. *)
let unfit_at { refusal; asked_for = _ } =
  match refusal with
  | Step_refused { place; fault = Unfit _; index = _; step = _ } -> Some place
  | Step_refused
      { fault =
          ( Unknown_service | Unknown_window | Effort_not_taken _ | Window_below_client_floor _
          | Request_refused _ )
      ; place = _
      ; index = _
      ; step = _
      }
  | Service_table_unknown _ | Job_unanswered _ -> None
;;

let asked_for refused = List.concat_map (fun { asked_for; refusal = _ } -> asked_for) refused

let without_unfit refused (job : exact_output_lane_decl) =
  let is_its_own one = Option.equal equal_step_place (unfit_at one) (Some (Job job.owner)) in
  let unfit = asked_for (List.filter is_its_own refused) in
  { job with slot_ids = List.filter (fun id -> not (List.mem id unfit)) job.slot_ids }
;;

let pass_over (config : config) (runtimes : Runtime_instance.t list) =
  let tables, places = judge config runtimes in
  let refused = List.concat_map (fun (_, _, refused) -> refused) places in
  let runtime_ids = asked_for (List.filter (fun one -> Option.is_none (unfit_at one)) refused) in
  let runs ({ runtime_id; account = _ } : step_call) =
    (not (List.mem runtime_id runtime_ids))
    && List.exists (fun (r : Runtime_instance.t) -> String.equal r.id runtime_id) runtimes
  in
  let calls_nobody steps = not (List.exists (fun step -> List.exists runs step.calls) steps) in
  (* A job or a seat left with nobody to call is unavailable by itself, as a job
     whose slots are all turned off is. *)
  let emptied (place, steps, refused) =
    match place, refused with
    | Order id, _ :: _ when calls_nobody steps -> Some (id, refusals_of refused)
    | (Order _ | Seat _ | Job _), ([] | _ :: _) -> None
  in
  match List.filter_map emptied places with
  | [] ->
    Ok
      { refusals = tables @ refusals_of refused
      ; runtime_ids
      ; jobs = List.map (without_unfit refused) (jobs_of config runtimes)
      }
  | _ :: _ as emptied -> Error emptied
;;

(* The step may stand elsewhere by now, and its order may have another name. *)
let same_fault (left : Refusal.order_refusal) (right : Refusal.order_refusal) =
  match left, right with
  | Service_table_unknown left, Service_table_unknown right -> Runtime_service.equal left right
  | Job_unanswered left, Job_unanswered right -> equal_exact_lane_owner left.owner right.owner
  | Step_refused left, Step_refused right ->
    equal_order_step left.step right.step && left.fault = right.fault
  | ( (Service_table_unknown _ | Job_unanswered _ | Step_refused _)
    , (Service_table_unknown _ | Job_unanswered _ | Step_refused _) ) -> false
;;

let place_of : Refusal.order_refusal -> step_place option = function
  | Step_refused { place; index = _; step = _; fault = _ } -> Some place
  | Job_unanswered job -> Some (Job job.owner)
  | Service_table_unknown _ -> None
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

let beyond known refusals =
  unmatched
    ~here:(fun left right -> Option.equal equal_step_place (place_of left) (place_of right))
    ~alike:same_fault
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
  | Ok () -> Ok (nothing_passed config runtimes)
  | Error refusals ->
    (match beyond (on_disk ()) refusals with
     | [] -> Result.map_error (fun orders -> Orders_emptied orders) (pass_over config runtimes)
     | _ :: _ as added -> Error (More_faults added))
;;
