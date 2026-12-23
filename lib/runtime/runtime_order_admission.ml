open Runtime_schema
module Catalog = Runtime_service_catalog
module Services = Runtime_toml_services
module Effort = Llm_provider.Reasoning_effort
module Refusal = Runtime_config_error
module Validation = Runtime_config_validation

(* The accounts that call the model of a step, and how. *)
type calls = (provider * Validation.call) list

let window_fault (calls : calls) : Refusal.step_fault option =
  List.find_map (fun (_, call) -> Validation.window_below_client_floor call) calls
  |> Option.map (fun window ->
    Refusal.Window_below_client_floor
      { window; floor = Runtime_claude_command.autocompact_window_floor_tokens })
;;

(* What the step says about thinking, first against the efforts the model is
   known to take and then as the request it comes to. A step that says nothing
   leaves the service to its own default. A step that only turns reasoning off
   has no level, so only the request can say whether the wire has a switch. *)
let thinking_fault ~snapshot config (calls : calls) (step : order_step)
  : Refusal.step_fault option
  =
  let table = Services.model_path step.service step.model in
  let capability reason key =
    Printf.sprintf
      "%s; leave it out of the step, or state %s in [%s.%s]"
      reason
      key
      table
      Runtime_number_key.capabilities_table
  in
  let request_fault () =
    List.find_map (fun (_, call) -> Validation.request_refusal call) calls
    |> Option.map (fun refusal ->
      Refusal.Request_refused
        (match refusal with
         | Validation.Reasoning_unsaid ->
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
  in
  match reasoning_of_step step with
  | None, None -> None
  | None, Some (_ : bool) -> request_fault ()
  | Some level, (Some (_ : bool) | None) ->
    (match
       Runtime_model_thinking.levels_of_step snapshot config step ~answered_by:(List.map fst calls)
     with
     | Takes levels when not (List.exists (Effort.equal level) levels) ->
       Some (Refusal.Effort_not_taken levels)
     | Unasked reason ->
       Some
         (Refusal.Request_refused
            (Printf.sprintf
               "no request for %S can be made at %s: %s"
               step.model
               (Runtime_service.name step.service)
               reason))
     | Takes (_ : Effort.t list) | Unsaid -> request_fault ())
;;

let described (config : config) (step : order_step) =
  List.find_opt
    (fun (service : service) -> Runtime_service.equal service.name step.service)
    config.orders.services
  |> Fun.flip Option.bind (fun service -> described_model service step.model)
;;

let step_faults ~snapshot config ~knows calls (step : order_step) : Refusal.step_fault list =
  if not (knows step.service)
  then [ Unknown_service ]
  else (
    match
      ( Option.bind (described config step) (fun (model : service_model) -> model.spec.max_context)
      , Catalog.max_context snapshot step.service ~model:step.model )
    with
    | None, None -> [ Unknown_window ]
    | Some _, (Some _ | None) | None, Some _ ->
      List.filter_map Fun.id [ window_fault calls; thinking_fault ~snapshot config calls step ])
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

(* The catalog says the window of a model by its other names too. The account
   asks for it by the one name, so its call can still come to no window. *)
let faults_at_account config provider (call : Validation.call) step =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let faults = step_faults ~snapshot config ~knows:(knows ~snapshot config) [ provider, call ] step in
  match faults, call.window with
  | [], None -> [ Refusal.Unknown_window ]
  | [], Some (_ : int) | _ :: _, (Some _ | None) -> faults
;;

let judged_steps ~snapshot (config : config) (runtimes : Runtime_instance.t list) =
  let knows = knows ~snapshot config in
  let of_step place index ({ step; calls; start = _ } : answered_step) =
    let asked_for = List.map (fun (call : step_call) -> call.runtime_id) calls in
    let made =
      List.filter (fun (runtime : Runtime_instance.t) -> List.mem runtime.id asked_for) runtimes
    in
    let calls =
      List.map
        (fun (runtime : Runtime_instance.t) -> runtime.provider, Validation.call_of_runtime runtime)
        made
    in
    let verdict =
      match step_faults ~snapshot config ~knows calls step, made with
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

let answers { verdict; _ } =
  match verdict with
  | Answers -> true
  | Silent | Refused _ | Unfit _ -> false
;;

let is_at_fault judged = not (List.is_empty (refusals_of judged))
let is_at place judged = equal_step_place judged.place place
let is_of (job : exact_output_lane_decl) = is_at (Job job.owner)

type judgement =
  { tables : Runtime_service.t list  (** The service tables nobody reads. *)
  ; stopped : exact_output_lane_decl list
    (** The jobs that are on and have steps, none of which answers. *)
  ; steps : judged list
  }

let nothing = { tables = []; stopped = []; steps = [] }

let judge (config : config) runtimes =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let unread (service : service) =
    if knows ~snapshot config service.name then None else Some service.name
  in
  let steps = judged_steps ~snapshot config runtimes in
  let is_stopped (job : exact_output_lane_decl) =
    match List.filter (is_of job) steps with
    | [] -> false
    | _ :: _ as own -> job.enabled && not (List.exists answers own)
  in
  { tables = List.filter_map unread config.orders.services
  ; stopped = List.filter is_stopped config.exact_output_lane_decls
  ; steps
  }
;;

let pair ~alike known items =
  let pairs, known, more =
    List.fold_left
      (fun (pairs, known, more) item ->
         match List.partition (alike item) known with
         | one :: same, others -> (item, one) :: pairs, same @ others, more
         | [], _ -> pairs, known, item :: more)
      ([], known, [])
      items
  in
  List.rev pairs, known, List.rev more
;;

(* The pairs the first rule finds, then those the next one finds in what is
   left. *)
let pair_in_turn rules known items =
  let pairs, _, more =
    List.fold_left
      (fun (pairs, known, items) alike ->
         let found, known, items = pair ~alike known items in
         pairs @ found, known, items)
      ([], known, items)
      rules
  in
  pairs, more
;;

let unmatched ~here ~alike known items =
  let in_place item one = here item one && alike item one in
  snd (pair_in_turn [ in_place; alike ] known items)
;;

let under_names names judgement =
  let named judged =
    match judged.place with
    | Order id ->
      Option.map (fun name -> { judged with place = Order name }) (List.assoc_opt id names)
    | Job _ | Seat _ -> Some judged
  in
  { judgement with steps = List.filter_map named judgement.steps }
;;

(* The steps of [now] that are at fault and did not wait in [before]: one that
   was not there, and one that answered. The accounts a step states say who
   answers it, not what it asks. *)
let newly_at_fault ~before now =
  let here now was = equal_step_place now.place was.place in
  let pairs, _ =
    pair_in_turn
      [ (fun now was -> here now was && equal_order_step now.step was.step)
      ; (fun now was -> here now was && same_question now.step was.step)
      ]
      before
      now
  in
  let is_answered steps { place; step; _ } =
    List.exists
      (fun other -> answers other && is_at place other && same_question step other.step)
      steps
  in
  (* Nobody can answer a silent step, or a step before it calls its accounts
     already. The second one waits for nothing while that other one answers. *)
  let waited (step, was) =
    match was.verdict with
    | Answers -> false
    | Refused _ | Unfit _ -> true
    | Silent -> is_answered now step || not (is_answered before was)
  in
  let excused = List.map fst (List.filter waited pairs) in
  List.filter (fun judged -> is_at_fault judged && not (List.memq judged excused)) now
;;

let added ~before now =
  let steps = newly_at_fault ~before:before.steps now.steps in
  let is_new equal known one = not (List.exists (equal one) known) in
  let same_job (left : exact_output_lane_decl) (right : exact_output_lane_decl) =
    equal_exact_lane_owner left.owner right.owner
  in
  (* A silent step beside one at fault that asks the same waits for no account:
     the other one has called it. *)
  let waits_for own { step; verdict; _ } =
    match verdict with
    | Silent ->
      let is_said other = is_at_fault other && same_question step other.step in
      if List.exists is_said own then None else Some step.service
    | Answers | Refused _ | Unfit _ -> None
  in
  (* A step this change breaks says itself why nobody does its job. *)
  let of_job (job : exact_output_lane_decl) =
    if List.exists (is_of job) steps
    then []
    else (
      let own = List.filter (is_of job) now.steps in
      let refused = List.concat_map refusals_of own in
      match List.filter_map (waits_for own) own with
      | [] -> refused
      | _ :: _ as waiting -> Refusal.Job_unanswered { owner = job.owner; waiting } :: refused)
  in
  List.map
    (fun service -> Refusal.Service_table_unknown service)
    (List.filter (is_new Runtime_service.equal before.tables) now.tables)
  @ List.concat_map of_job (List.filter (is_new same_job before.stopped) now.stopped)
  @ List.concat_map refusals_of steps
;;

let refusals = added ~before:nothing

let check config runtimes =
  match refusals (judge config runtimes) with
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

(* What does not do the work of a job goes on answering the other places that
   call it. *)
let without_unfit steps (job : exact_output_lane_decl) =
  let unfit =
    List.concat_map
      (fun { verdict; asked_for; _ } ->
         match verdict with
         | Unfit (_ : Refusal.unfit) -> asked_for
         | Answers | Silent | Refused _ -> [])
      (List.filter (is_of job) steps)
  in
  { job with slot_ids = List.filter (fun id -> not (List.mem id unfit)) job.slot_ids }
;;

let pass_over (config : config) (runtimes : Runtime_instance.t list) =
  let { tables; steps; stopped = _ } = judge config runtimes in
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
      { refusals =
          List.map (fun service -> Refusal.Service_table_unknown service) tables
          @ List.concat_map refusals_of steps
      ; runtime_ids
      ; jobs = List.map (without_unfit steps) (jobs_of config runtimes)
      }
  | _ :: _ as emptied -> Error emptied
;;

type stop =
  | More_faults of Refusal.order_refusal list
  | Orders_emptied of (string * Refusal.order_refusal list) list

let stop_refusals = function
  | More_faults refusals -> refusals
  | Orders_emptied orders -> List.concat_map snd orders
;;

let check_change ~on_disk config runtimes =
  let now = judge config runtimes in
  match refusals now with
  | [] -> Ok (nothing_passed config runtimes)
  | _ :: _ ->
    (match added ~before:(on_disk ()) now with
     | [] -> Result.map_error (fun orders -> Orders_emptied orders) (pass_over config runtimes)
     | _ :: _ as added -> Error (More_faults added))
;;
