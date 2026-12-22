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
  }

type place =
  { order : string
  ; position : position
  }

type skip =
  { place : place
  ; standing : Standing.standing
  }

type answer =
  { runtime_id : string
  ; service : Runtime_service.t option
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  ; account : string
  ; at : float
  }

type keeper =
  { name : string
  ; order : string option
  ; follows_default : bool
  ; next : place option
  ; resumes_at : float option
  ; skipped : skip list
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

(* A walk makes no call to a path that rests: with nobody else to call, the turn
   waits for the first release. A path whose last call failed is called again,
   after its siblings. An account that is blocked is called and refused, so it
   answers nobody. *)
let callable (standing : Standing.standing) =
  match standing.st_state with
  | Laws.Verified | Unverified | Blocked -> true
  | Deferred | Blocked_account -> false
;;

let earliest left right =
  match left, right with
  | Some left, Some right -> Some (Float.min left right)
  | (Some _ as at), None | None, at -> at
;;

let release (standing : Standing.standing) = Option.map fst standing.st_until

(* What the runtimes answer now, by their ids, read once for the whole view. *)
type reading =
  { runtime : Runtime_instance.t
  ; now : Standing.runtime_reading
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
       Hashtbl.replace
         readings
         runtime.id
         { runtime
         ; now =
             read
               ~key_missing
               ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
               runtime.candidate_backpressure
         ; window = Option.map fst (Runtime_instance.resolve_max_context_of_runtime runtime)
         })
    runtimes;
  readings
;;

let standing_of readings id =
  Option.map (fun reading -> reading.now.Standing.standing) (Hashtbl.find_opt readings id)
;;

(* The first of [ids], as a walk takes them, that may be called. *)
let answering readings ids =
  List.find_opt (fun id -> Option.fold (standing_of readings id) ~none:false ~some:callable) ids
;;

let resumption readings ids =
  List.fold_left
    (fun soonest id -> earliest soonest (Option.bind (standing_of readings id) release))
    None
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
  let answers_now =
    Option.bind
      (answering readings (walk_from_the_first ~now readings ids))
      (fun id ->
         List.find_opt (fun (position : position) -> String.equal position.runtime_id id) positions)
  in
  ( { name = order.id
    ; context_limit = order.max_context
    ; window =
        (match List.filter_map (fun ({ window; _ } : step) -> window) steps with
         | [] -> None
         | first :: rest -> Some (List.fold_left Int.min first rest))
    ; steps
    ; answers_now
    ; resumes_at =
        (match answers_now with
         | Some _ -> None
         | None -> resumption readings ids)
    ; fusion_seats = fusion_seats_of order.id
    ; spare_unreached = []
    }
  , positions )
;;

let last_answer ~readings ~base_path ~keeper_name =
  Option.bind (Keeper_turn_pulse.get ~base_path ~keeper_name) (fun pulse -> pulse.last_answer)
  |> Option.map (fun ({ at; runtime_id } : Keeper_turn_pulse.answer) ->
    match Hashtbl.find_opt readings runtime_id with
    | Some { runtime; _ } ->
      { runtime_id
      ; service = Some (Runtime_schema.service_of_provider runtime.provider)
      ; model = runtime.model.api_name
      ; effort = runtime.model.reasoning_effort
      ; account = runtime.provider.id
      ; at
      }
    | None ->
      (* A runtime id is the account and the model it names, so an answer from
         one that is gone still says who gave it. *)
      let account, model =
        match String.index_opt runtime_id '.' with
        | Some dot ->
          ( String.sub runtime_id 0 dot
          , String.sub runtime_id (dot + 1) (String.length runtime_id - dot - 1) )
        | None -> runtime_id, runtime_id
      in
      { runtime_id; service = None; model; effort = None; account; at })
;;

(* The place a Keeper calls a runtime from: its own order's, or else the spare
   order's. *)
let place_in positions ~own ~spare id =
  List.find_map
    (fun order ->
       Option.bind order (fun order ->
         Option.bind (List.assoc_opt order positions) (fun places ->
           List.find_opt (fun (position : position) -> String.equal position.runtime_id id) places
           |> Option.map (fun position -> { order; position }))))
    [ own; spare ]
;;

let keeper_view ~now ~base_path ~snapshot ~spare ~readings ~positions name =
  let source, target = Runtime_dispatch_lanes.assignment_target snapshot name in
  let own = Option.bind target (fun id -> if List.mem_assoc id positions then Some id else None) in
  let spill = Runtime.spill_of_keeper ~keeper_name:name in
  let place = place_in positions ~own ~spare in
  let walked, declared =
    match
      Option.map
        (Keeper_turn_driver.assignment_walk_order
           ~now
           ~walk:(Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:name))
           ~spill)
        target
    with
    | None | Some (Error (Assignment_missing | Catalog_unavailable _)) -> [], []
    | Some (Ok walk) ->
      ( walk.order
      , (match Option.map snapshot.Runtime.rs_resolve_assignment target with
         | Some (`Lane lane) ->
           Runtime_lane.walk_ids (Runtime.lane_walk ~keeper_name:name ~spill lane)
         | Some (`Unavailable _ | `Missing) | None -> walk.declared) )
  in
  let next = answering readings walked in
  let rec before = function
    | [] -> []
    | id :: rest ->
      if Option.fold next ~none:false ~some:(String.equal id) then [] else id :: before rest
  in
  { name
  ; order = own
  ; follows_default =
      (match source with
       | Runtime_dispatch_lanes.Default -> true
       | Explicit -> false)
  ; next = Option.bind next place
  ; resumes_at =
      (match next with
       | Some _ -> None
       | None -> resumption readings walked)
  ; skipped =
      List.filter_map
        (fun id ->
           match place id, standing_of readings id with
           | Some place, Some standing -> Some { place; standing }
           | None, (Some _ | None) | Some _, None -> None)
        (before declared)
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

(* Fusion reads its seats from the file at each call. A file or a section it
   cannot read names no seat here, and Fusion says so itself. *)
let fusion_seats (on_disk : (Runtime.config_observation, string) result) =
  let toml =
    Result.bind on_disk (fun { source_text; _ } -> Runtime_config_text.lane_edit_toml source_text)
  in
  fun lane_id ->
    match Result.bind toml (Runtime_config_text.lane_fusion_seats ~lane_id) with
    | Ok seats -> List.map (fun (path, (_ : Fusion_policy.seat_kind), (_ : string)) -> path) seats
    | Error (_ : string) -> []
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
  let fusion_seats_of = fusion_seats on_disk in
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
