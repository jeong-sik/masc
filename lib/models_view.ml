open Result.Syntax
module Standing = Runtime_standing
module Laws = Runtime_standing_laws

type position =
  { step : int
  ; account : string
  ; runtime_id : string
  }

type call =
  { account : string
  ; runtime_id : string
  ; enabled : bool
  ; standing : Standing.standing option
  ; last_answered_at : float option
  ; failed_attempt : Runtime_candidate_backpressure.failed_attempt option
  }

type step =
  { asks : Runtime_schema.order_step
  ; window : int option
  ; calls : call list
  ; refusal : string option
  }

type order =
  { name : string
  ; context_limit : int option
  ; window : int option
  ; steps : step list
  ; answers_now : position option
  ; resumes_at : float option
  ; fusion_seats : string list
  ; spare_unreached : int list
  }

type place =
  { order : string
  ; position : position
  }

type skip =
  { place : place
  ; standing : Standing.standing
  }

type answerer =
  { service : Runtime_service.t
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  ; account : string
  }

type answer =
  { runtime_id : string
  ; at : float
  ; by : answerer option
  }

type turn_start =
  { order : string
  ; next : place option
  ; resumes_at : float option
  ; skipped : skip list
  }

type keeper =
  { name : string
  ; follows_default : bool
  ; start : turn_start option
  ; last_answered : answer option
  }

type t =
  { revision : Runtime.config_source_revision
  ; changed_revision : Runtime.config_source_revision option
  ; context_cap : int option
  ; default_order : string option
  ; spare_order : string option
  ; orders : order list
  ; services : Models_account_view.t list
  ; keepers : keeper list
  }

(* What a walk that comes to a path does. It waits only for a time the provider
   stated. A rest MASC chose puts a path last and no more
   (RFC-provider-path-rest, K1 and K4). *)
type path =
  | Callable
  | Held_until of float
  | Needs_a_person
    (** It is called and refused, until someone gives the account a key, logs it
        in or pays for it. The walk goes on to the next one. *)
  | Ends_the_walk
    (** The account needs a key and the file does not say where one is. The turn
        ends there and says what to write, so nobody behind it is called. *)

(* The walk's own rule says which missing key it goes past. *)
let without_a_key (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Claude_code _ | Codex_app_server _ | Acp _ -> Needs_a_person
  | Agent_core sealed ->
    let provider_config = Runtime_account_access.api_declaration sealed in
    (match Runtime_instance.validate_dispatch_credential ~provider_config runtime with
     | Ok () -> Needs_a_person
     | Error refusal ->
       if
         Keeper_turn_driver_try_runtime.candidate_access_should_try_next
           (Runtime_instance.dispatch_credential_error_to_core_error refusal)
       then Needs_a_person
       else Ends_the_walk)
;;

let path_of ~now (runtime : Runtime_instance.t) (standing : Standing.standing) =
  match standing.st_state, standing.st_cause with
  | Laws.Blocked_account, Some Laws.Cause_key_missing -> without_a_key runtime
  | Blocked_account, Some (Cause_credential | Cause_payment | Cause_request) -> Needs_a_person
  | ( Blocked_account
    , (Some (Cause_rate | Cause_window | Cause_provider | Cause_connection) | None) )
  | (Verified | Unverified | Blocked | Deferred), (Some _ | None) ->
    Runtime_candidate_standing.stated_until
      ~now
      ~quota_scope_of:(fun runtime -> Some (Runtime_instance.quota_scope_of_runtime runtime))
      ~candidate_backpressure_of:(fun (runtime : Runtime_instance.t) ->
        Some runtime.candidate_backpressure)
      runtime
    |> Option.fold ~none:Callable ~some:(fun until -> Held_until until)
;;

(* What the runtimes answer now, by their ids, read once for the whole view. *)
type reading =
  { runtime : Runtime_instance.t
  ; now : Standing.runtime_reading
  ; path : path
  ; window : int option
  }

let read_runtimes ~now runtimes =
  let read = Standing.reader ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec in
  let readings = Hashtbl.create (List.length runtimes) in
  List.iter
    (fun (runtime : Runtime_instance.t) ->
       let key_missing =
         Runtime_credential_state.(key_missing (of_runtime runtime))
       in
       let reading =
         read
           ~key_missing
           ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
           runtime.candidate_backpressure
       in
       Hashtbl.replace
         readings
         runtime.id
         { runtime
         ; now = reading
         ; path = path_of ~now runtime reading.Standing.standing
         ; window = Option.map fst (Runtime_instance.resolve_max_context_of_runtime runtime)
         })
    runtimes;
  readings
;;

let standing_of readings id =
  Option.map (fun reading -> reading.now.Standing.standing) (Hashtbl.find_opt readings id)
;;

(* A stated time that has passed by [now] holds nobody back. *)
let paths ~now readings ids =
  let by_now = function
    | Held_until until when until <= now -> Callable
    | (Held_until _ | Callable | Needs_a_person | Ends_the_walk) as path -> path
  in
  List.filter_map
    (fun id -> Option.map (fun { path; _ } -> id, by_now path) (Hashtbl.find_opt readings id))
    ids
;;

let walk_from_the_first ~now readings ids =
  List.filter_map (Hashtbl.find_opt readings) ids
  |> Runtime_candidate_standing.order
       ~now
       ~policy:
         (Keeper_walk
            { start = Every_mark_demotes; rest_sec = Keeper_turn_driver.rate_limit_rest_sec })
       ~quota_scope_of:(fun { runtime; _ } -> Some (Runtime_instance.quota_scope_of_runtime runtime))
       ~candidate_backpressure_of:(fun { runtime; _ } -> Some runtime.candidate_backpressure)
  |> List.map (fun { runtime; _ } -> runtime.id)
;;

(* The one of [ids] that answers a walk that takes them in this order. An
   account that refuses the walk makes it put the rest in order again, and then
   every mark sends its account back, the Keeper's own too. An account it waits
   for is not called, so it changes nothing. *)
let rec answering ~now readings ids =
  match paths ~now readings ids with
  | [] | (_, Ends_the_walk) :: _ -> None
  | (id, Callable) :: _ -> Some id
  | (_, Held_until _) :: rest -> answering ~now readings (List.map fst rest)
  | (_, Needs_a_person) :: rest ->
    answering ~now readings (walk_from_the_first ~now readings (List.map fst rest))
;;

(* Who answers a turn that starts now, or else the first of the stated times at
   which one is answered. [walk] is the order a turn that starts then takes. *)
let answered ~now readings walk =
  let at now = answering ~now readings (walk ~now) in
  match at now with
  | Some id -> Some id, None
  | None ->
    let stated =
      List.filter_map
        (function
          | _, Held_until until -> Some until
          | _, (Callable | Needs_a_person | Ends_the_walk) -> None)
        (paths ~now readings (walk ~now))
      |> List.sort_uniq Float.compare
    in
    None, List.find_opt (fun until -> Option.is_some (at until)) stated
;;

let refusal_in refusals ~order ~step =
  List.find_map
    (fun (refusal : Runtime_config_error.order_refusal) ->
       match refusal with
       | Step_refused { order = refused; index; step = _; fault = _ }
         when String.equal refused order && Int.equal index step ->
         Some (Runtime_config_error.error_of_order_refusal refusal).message
       | Step_refused _ | Service_table_unknown _ -> None)
    refusals
;;

(* The steps of [places] none of whose runtimes is in [walked]. One that has no
   runtime loaded is not passed over for its window. *)
let unreached readings ~walked places =
  let loaded =
    List.filter (fun (place : position) -> Hashtbl.mem readings place.runtime_id) places
  in
  let is_walked step (place : position) =
    Int.equal place.step step && List.exists (String.equal place.runtime_id) walked
  in
  List.map (fun (place : position) -> place.step) loaded
  |> List.sort_uniq Int.compare
  |> List.filter (fun step -> not (List.exists (is_walked step) loaded))
;;

let order_view ~now ~is_on ~fusion_seats_of ~refusals readings (order : Runtime_schema.order) =
  let step index ({ step = asks; calls; start = _ } : Runtime_schema.answered_step) =
    let calls =
      List.map
        (fun ({ account; runtime_id } : Runtime_schema.step_call) ->
           let reading = Hashtbl.find_opt readings runtime_id in
           { account
           ; runtime_id
           ; enabled = is_on account
           ; standing = Option.map (fun reading -> reading.now.Standing.standing) reading
           ; last_answered_at =
               Option.bind reading (fun reading ->
                 Option.map
                   (fun (answered : Runtime_candidate_backpressure.answered) -> answered.at)
                   reading.now.last_answered)
           ; failed_attempt = Option.bind reading (fun reading -> reading.now.failed_attempt)
           })
        calls
    in
    let window =
      List.filter_map
        (fun (call : call) ->
           Option.bind (Hashtbl.find_opt readings call.runtime_id) (fun reading -> reading.window))
        calls
      |> function
      | [] -> None
      | first :: rest -> Some (List.fold_left Int.min first rest)
    in
    { asks; window; calls; refusal = refusal_in refusals ~order:order.id ~step:index }
  in
  let steps = List.mapi step order.steps in
  let positions =
    List.concat
      (List.mapi
         (fun index ({ calls; _ } : step) ->
            List.map
              (fun ({ account; runtime_id; _ } : call) -> { step = index; account; runtime_id })
              calls)
         steps)
  in
  let ids = List.map (fun (position : position) -> position.runtime_id) positions in
  let answers, resumes_at =
    answered ~now readings (fun ~now -> walk_from_the_first ~now readings ids)
  in
  ( { name = order.id
    ; context_limit = order.max_context
    ; window =
        (match List.filter_map (fun ({ window; _ } : step) -> window) steps with
         | [] -> None
         | first :: rest -> Some (List.fold_left Int.min first rest))
    ; steps
    ; answers_now =
        Option.bind answers (fun id ->
          List.find_opt
            (fun (position : position) -> String.equal position.runtime_id id)
            positions)
    ; resumes_at
    ; fusion_seats = fusion_seats_of order.id
    ; spare_unreached = []
    }
  , positions )
;;

let last_answer ~readings ~base_path ~keeper_name =
  Option.bind (Keeper_turn_pulse.get ~base_path ~keeper_name) (fun pulse -> pulse.last_answer)
  |> Option.map (fun ({ at; runtime_id } : Keeper_turn_pulse.answer) ->
    { runtime_id
    ; at
    ; by =
        Option.map
          (fun { runtime; _ } ->
             { service = Runtime_schema.service_of_provider runtime.provider
             ; model = runtime.model.api_name
             ; effort = runtime.model.reasoning_effort
             ; account = runtime.provider.id
             })
          (Hashtbl.find_opt readings runtime_id)
    })
;;

(* The place a Keeper on [order] calls a runtime from: that order's, or else the
   spare order's. *)
let place_in positions ~order ~spare id =
  List.find_map
    (fun order ->
       Option.bind (List.assoc_opt order positions) (fun places ->
         List.find_opt (fun (position : position) -> String.equal position.runtime_id id) places
         |> Option.map (fun position -> { order; position })))
    (order :: Option.to_list spare)
;;

let turn_start ~now ~snapshot ~spare ~readings ~positions ~keeper_name order =
  let spill = Runtime.spill_of_keeper ~keeper_name in
  let place = place_in positions ~order ~spare in
  let walk ~now =
    match
      Keeper_turn_driver.assignment_walk_order
        ~now
        ~walk:(Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name))
        ~spill
        order
    with
    | Error (Assignment_missing | Catalog_unavailable _) -> [], []
    | Ok walk ->
      ( walk.order
      , (match snapshot.Runtime.rs_resolve_assignment order with
         | `Lane lane -> Runtime_lane.walk_ids (Runtime.lane_walk ~keeper_name ~spill lane)
         | `Unavailable _ | `Missing -> walk.declared) )
  in
  let _, declared = walk ~now in
  let next, resumes_at = answered ~now readings (fun ~now -> fst (walk ~now)) in
  let ends_the_walk id =
    match Hashtbl.find_opt readings id with
    | Some { path = Ends_the_walk; _ } -> true
    | Some { path = Callable | Held_until _ | Needs_a_person; _ } | None -> false
  in
  let rec before = function
    | [] -> []
    | id :: rest ->
      (match next with
       | Some next when String.equal next id -> []
       | None when ends_the_walk id -> [ id ]
       | Some _ | None -> id :: before rest)
  in
  { order
  ; next = Option.bind next place
  ; resumes_at
  ; skipped =
      List.filter_map
        (fun id ->
           match place id, standing_of readings id with
           | Some place, Some standing -> Some { place; standing }
           | None, (Some _ | None) | Some _, None -> None)
        (before declared)
  }
;;

let keeper_view ~now ~base_path ~snapshot ~spare ~readings ~positions name =
  let source, target = Runtime_dispatch_lanes.assignment_target snapshot name in
  { name
  ; follows_default =
      (match source with
       | Runtime_dispatch_lanes.Default -> true
       | Explicit -> false)
  ; start =
      (match target with
       | Some order when List.mem_assoc order positions ->
         Some (turn_start ~now ~snapshot ~spare ~readings ~positions ~keeper_name:name order)
       | Some _ | None -> None)
  ; last_answered = last_answer ~readings ~base_path ~keeper_name:name
  }
;;

(* A person's Keeper takes the runtimes its owner connected, which no order
   names. *)
let is_operators reading name =
  match Runtime_account_access.engine_keeper_admission_of reading name with
  | Active_person_keeper _ | Owner_disabled _ -> false
  | Registered_operator_keeper | Unregistered_keeper | Authz_uncertain -> true
;;

(* The Fusion seats of the text last read, with the route each names. To read
   them takes a parse of the whole file, and a screen reads this view again
   whenever an account's usage moves. *)
type seat_routes =
  { of_revision : Runtime.config_source_revision
  ; routes : ((string * Fusion_policy.seat_kind * string) list, string) result
  }

let last_seat_routes : seat_routes option Atomic.t = Atomic.make None

let seat_routes_of ({ source_text; source_revision; path = _ } : Runtime.config_observation) =
  match Atomic.get last_seat_routes with
  | Some { of_revision; routes } when of_revision = source_revision -> routes
  | Some _ | None ->
    let routes =
      let* toml = Runtime_config_text.lane_edit_toml source_text in
      Fusion_config.seat_routes_of_toml toml
      |> Result.map_error Fusion_config.config_error_message
    in
    Atomic.set last_seat_routes (Some { of_revision = source_revision; routes });
    routes
;;

(* The Fusion seats that name an order. Fusion reads its seats from the file at
   each call. A file or a section it cannot read names no seat here, and Fusion
   says so itself. *)
let fusion_seats settings (on_disk : (Runtime.config_observation, string) result) =
  match Result.bind on_disk seat_routes_of with
  | Error (_ : string) -> fun (_ : string) -> []
  | Ok routes ->
    fun order ->
      Runtime_config_text.lane_references settings routes ~lane_id:order
      |> Runtime_config_text.fusion_seats
;;

let source
      (snapshot : Runtime.dashboard_runtime_resolved_snapshot)
      (on_disk : (Runtime.config_observation, string) result)
  =
  match snapshot.rs_source, on_disk with
  | Some (revision, config), Ok { source_revision; _ } when source_revision <> revision ->
    Ok (revision, Some source_revision, config)
  | Some (revision, config), (Ok _ | Error _) -> Ok (revision, None, config)
  | None, Error detail -> Error detail
  | None, Ok { source_text; source_revision; path } ->
    Runtime_toml.parse_string source_text
    |> Result.map (fun config -> source_revision, None, config)
    |> Result.map_error (fun errors ->
      Printf.sprintf
        "%s: %s"
        path
        (String.concat
           "; "
           (List.map
              (fun (error : Runtime_toml.parse_error) -> error.path ^ ": " ^ error.message)
              errors)))
;;

let load ~now ~(config : Workspace.config) =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let on_disk = Runtime.load_config_observation () in
  let* revision, changed_revision, settings = source snapshot on_disk in
  let fusion_seats_of = fusion_seats settings on_disk in
  let readings = read_runtimes ~now snapshot.rs_runtimes in
  let is_on account =
    Option.fold
      (Runtime_schema.provider_of_id settings account)
      ~none:false
      ~some:(fun (provider : Runtime_schema.provider) -> provider.enabled)
  in
  let drawn =
    List.map
      (order_view ~now ~is_on ~fusion_seats_of ~refusals:snapshot.rs_steps_passed_over readings)
      settings.orders.declared
  in
  let positions = List.map (fun ((order : order), positions) -> order.name, positions) drawn in
  let named id = if List.mem_assoc id positions then Some id else None in
  let spare = Option.bind settings.spare_lane_id named in
  let with_spare (order : order) =
    match
      ( Option.bind spare (fun spare -> List.assoc_opt spare positions)
      , snapshot.rs_resolve_assignment order.name )
    with
    | Some places, `Lane lane ->
      let walk = Runtime.lane_walk ~spill:Operator_keeper_spill lane in
      { order with
        spare_unreached = unreached readings ~walked:(Runtime_lane.walk_ids walk) places
      }
    | Some _, (`Unavailable _ | `Missing) | None, (`Lane _ | `Unavailable _ | `Missing) -> order
  in
  let access = Runtime_account_access.read_once () in
  Ok
    { revision
    ; changed_revision
    ; context_cap = settings.orders.context_cap
    ; default_order = Option.bind settings.default_runtime_id named
    ; spare_order = spare
    ; orders = List.map (fun (order, _) -> with_spare order) drawn
    ; services = Models_account_view.load ~now settings
    ; keepers =
        Runtime_dispatch_lanes.all_keeper_names ~snapshot ~config
        |> List.filter (is_operators access)
        |> List.map
             (keeper_view ~now ~base_path:config.base_path ~snapshot ~spare ~readings ~positions)
    }
;;
