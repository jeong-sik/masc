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
  ; goes_on_to_spare : bool
  ; spare_unreached : int list
  }

type job_lack =
  | Output_limit
  | Model
  | Able_account
  | Table
[@@deriving enumerate]

type job =
  { name : string
  ; description : string option
  ; required : bool
  ; enabled : bool
  ; max_output_tokens : int option
  ; follows_default : bool
  ; steps : step list
  ; lacks : job_lack option
  ; answers_now : position option
  ; resumes_at : float option
  }

type answerer =
  { service : Runtime_service.t
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  ; account : string
  }

type seat =
  { seat : Runtime_schema.media_seat
  ; step : step option
  ; answers_now : position option
  ; picked : answerer option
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
  ; at : float
  ; by : answerer option
  }

type turn_start =
  { order : string
  ; next : place option
  ; next_after : place list
  ; resumes_at : float option
  ; skipped : skip list
  }

type given =
  | Order of turn_start
  | Nothing

type keeper =
  { name : string
  ; follows_default : bool
  ; given : given
  ; last_answered : answer option
  }

type file =
  | Runs
  | Runs_another of Runtime_config_projection.config_source_revision
  | Would_run of Runtime_config_projection.config_source_revision
  | Refused of string

type t =
  { revision : Runtime_config_projection.config_source_revision
  ; file : file
  ; context_cap : int option
  ; default_order : string option
  ; spare_order : string option
  ; orders : order list
  ; services : Models_account_view.t list
  ; keepers : keeper list
  ; jobs : job list
  ; media : seat list
  }

(* What a walk that comes to a path does. It waits only for a time the provider
   stated. A rest MASC chose puts a path last and no more
   (RFC-provider-path-rest, K1 and K4). *)
type path =
  | Callable
  | Held_until of float
  | Needs_a_person
    (** It is called and refused, until someone installs its program, gives the
        account a key, logs it in or pays for it. The walk goes on to the next
        one. *)

let path_of ~now (runtime : Runtime_instance.t) (standing : Standing.standing) =
  match standing.st_state, standing.st_cause with
  | ( Laws.Blocked_account
    , Some
        ( Laws.Cause_program_missing
        | Cause_key_missing
        | Cause_credential
        | Cause_payment
        | Cause_request ) ) ->
    Needs_a_person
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
  let read = Standing.reader ~now ~rest_sec:Keeper_walk_order.rate_limit_rest_sec in
  let finds_program = Runtime_credential_state.look_for_programs () in
  let readings = Hashtbl.create (List.length runtimes) in
  List.iter
    (fun (runtime : Runtime_instance.t) ->
       let reading =
         read
           ~credential:
             Runtime_credential_state.(
               for_standing ~finds_program (of_runtime runtime) [ runtime ])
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
    | (Held_until _ | Callable | Needs_a_person) as path -> path
  in
  List.filter_map
    (fun id -> Option.map (fun { path; _ } -> id, by_now path) (Hashtbl.find_opt readings id))
    ids
;;

let quota_scope_of { runtime; _ } = Some (Runtime_instance.quota_scope_of_runtime runtime)
let candidate_backpressure_of { runtime; _ } = Some runtime.candidate_backpressure

let walk_from_the_first ~now readings ids =
  List.filter_map (Hashtbl.find_opt readings) ids
  |> Runtime_candidate_standing.order
       ~now
       ~policy:
         (Keeper_walk
            { start = Every_mark_demotes; rest_sec = Keeper_walk_order.rate_limit_rest_sec })
       ~quota_scope_of
       ~candidate_backpressure_of
  |> List.map (fun { runtime; _ } -> runtime.id)
;;

(* An internal job reads no failure and does not call an account before the time
   its provider stated. A completion review takes the accounts as its steps list
   them, and the other jobs leave the ones at rest for last. *)
let walk_of_a_job ~now readings (owner : Runtime_schema.exact_lane_owner) ids =
  let taken = List.filter_map (Hashtbl.find_opt readings) ids in
  let walk =
    match owner with
    | Builtin Verifier -> taken
    | Builtin
        ( Librarian | Hitl_auto_judge | Board_attention | Candle_appraiser | Librarian_memory
        | Workspace_memory_curator )
    | Addon (_ : Runtime_schema.addon_lane) ->
      let { Runtime_candidate_standing.walk; held = _ } =
        Runtime_candidate_standing.order_exact ~now ~quota_scope_of ~candidate_backpressure_of taken
      in
      walk
  in
  List.map (fun { runtime; _ } -> runtime.id) walk
;;

(* Whom a walk that takes [ids] in this order gets an answer from: the first of
   these, or when that one fails it the next, and so on. An account that fails or
   refuses the walk makes it put the rest in order with [again]. An account it
   waits for is not called, so it changes nothing. *)
let rec answerers ~now readings ~again ids =
  match paths ~now readings ids with
  | [] -> []
  | (id, Callable) :: rest ->
    id :: answerers ~now readings ~again (again ~now (List.map fst rest))
  | (_, Held_until _) :: rest -> answerers ~now readings ~again (List.map fst rest)
  | (_, Needs_a_person) :: rest ->
    answerers ~now readings ~again (again ~now (List.map fst rest))
;;

(* Those of [ids] for a walk that starts now, or when there are none, the first
   of the stated times at which there is one. [start] is the order a walk that
   starts then takes them in. *)
let answered ~now readings ~start ~again ids =
  let at now = answerers ~now readings ~again (start ~now ids) in
  match at now with
  | _ :: _ as ids -> ids, None
  | [] ->
    let stated =
      List.filter_map
        (function
          | _, Held_until until -> Some until
          | _, (Callable | Needs_a_person) -> None)
        (paths ~now readings ids)
      |> List.sort_uniq Float.compare
    in
    [], List.find_opt (fun until -> not (List.is_empty (at until))) stated
;;

(* The first of [positions] to answer, and otherwise when one does. *)
let answer_of ~now readings ~walk positions =
  let answerers, resumes_at =
    List.map (fun (position : position) -> position.runtime_id) positions
    |> answered ~now readings ~start:walk ~again:walk
  in
  ( Option.bind (List.nth_opt answerers 0) (fun id ->
      List.find_opt (fun (position : position) -> String.equal position.runtime_id id) positions)
  , resumes_at )
;;

(* A step that goes on without one of its accounts is not refused. *)
let refusal_in refusals ~place ~step =
  List.find_map
    (fun (refusal : Runtime_config_error.order_refusal) ->
       match refusal with
       | Step_refused { place = refused; index; step = _; fault = _ }
         when Runtime_schema.equal_step_place refused place && Int.equal index step ->
         Some (Runtime_config_error.error_of_order_refusal refusal).message
       | Step_refused _
       | Account_of_step_refused _
       | Job_unanswered _
       | Service_table_unknown _ -> None)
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

let step_view
      ~is_on
      ~refusals
      readings
      ~place
      index
      ({ step = asks; calls; start = _ } : Runtime_schema.answered_step)
  =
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
  { asks; window; calls; refusal = refusal_in refusals ~place ~step:index }
;;

let positions_of steps =
  List.concat
    (List.mapi
       (fun index ({ calls; _ } : step) ->
          List.map
            (fun ({ account; runtime_id; _ } : call) -> { step = index; account; runtime_id })
            calls)
       steps)
;;

let order_view ~now ~step_of ~fusion_seats_of readings (order : Runtime_schema.order) =
  let steps = List.mapi (step_of ~place:(Runtime_schema.Order order.id)) order.steps in
  let positions = positions_of steps in
  let answers_now, resumes_at =
    answer_of ~now readings ~walk:(walk_from_the_first readings) positions
  in
  ( { name = order.id
    ; context_limit = order.max_context
    ; window =
        (match List.filter_map (fun ({ window; _ } : step) -> window) steps with
         | [] -> None
         | first :: rest -> Some (List.fold_left Int.min first rest))
    ; steps
    ; answers_now
    ; resumes_at
    ; fusion_seats = fusion_seats_of order.id
    ; goes_on_to_spare = false
    ; spare_unreached = []
    }
  , positions )
;;

let is_required : Runtime_schema.exact_lane_owner -> bool = function
  | Builtin lane ->
    (match Standalone_lane.obligation lane with
     | Required -> true
     | Optional -> false)
  | Addon _ -> false
;;

let waits_for_a_limit (job : Runtime_schema.exact_output_lane_decl) =
  match job.owner with
  | Builtin lane -> Standalone_lane.states_output_limit lane && Option.is_none job.max_output_tokens
  | Addon (_ : Runtime_schema.addon_lane) -> false
;;

(* The order the jobs that name no model follow. *)
let default_order (settings : Runtime_schema.config) =
  Option.bind settings.default_runtime_id (fun id ->
    List.find_opt
      (fun (order : Runtime_schema.order) -> String.equal order.id id)
      settings.orders.declared)
;;

(* [called] is [None] while MASC cannot say whom the job calls. *)
let lack_of settings (job : Runtime_schema.exact_output_lane_decl) ~steps ~called =
  if not job.enabled
  then None
  else (
    match steps, called with
    | [], (Some (_ : string list) | None) ->
      (* With a limit it would follow the default order. *)
      Some
        (if waits_for_a_limit job && Option.is_some (default_order settings)
         then Output_limit
         else Model)
    | _ :: _, (Some _ | None) when waits_for_a_limit job -> Some Output_limit
    | _ :: _, Some [] -> Some Able_account
    | _ :: _, (Some (_ :: _) | None) -> None)
;;

let words_of ~described lane =
  List.find_map
    (fun (of_lane, words) ->
       if Runtime_schema.equal_addon_lane lane of_lane then Some words else None)
    described
;;

let job_view
      ~now
      ~step_of
      ~called
      ~described
      readings
      settings
      (job : Runtime_schema.exact_output_lane_decl)
      steps
  =
  let name = Runtime_schema.exact_lane_key job.owner in
  let place : Runtime_schema.step_place =
    match job.steps with
    | Own _ -> Job job.owner
    | Follows_default order -> Order order.id
  in
  let steps = List.mapi (step_of ~place) steps in
  let called = List.assoc_opt name called in
  let answers_now, resumes_at =
    positions_of steps
    |> List.filter (fun (position : position) ->
      Option.fold called ~none:false ~some:(List.mem position.runtime_id))
    |> answer_of ~now readings ~walk:(fun ~now -> walk_of_a_job ~now readings job.owner)
  in
  { name
  ; description =
      (match job.owner with
       | Builtin _ -> None
       | Addon lane -> words_of ~described lane)
  ; required = is_required job.owner
  ; enabled = job.enabled
  ; max_output_tokens = job.max_output_tokens
  ; follows_default = Runtime_schema.follows_default job
  ; steps
  ; lacks = lack_of settings job ~steps ~called
  ; answers_now
  ; resumes_at
  }
;;

(* The server refuses such a job until its table is there, and the default
   order does not do it either. *)
let job_without_a_table ~described lane =
  { name = Runtime_schema.exact_lane_key (Addon lane)
  ; description = words_of ~described lane
  ; required = false
  ; enabled = true
  ; max_output_tokens = None
  ; follows_default = false
  ; steps = []
  ; lacks = Some Table
  ; answers_now = None
  ; resumes_at = None
  }
;;

(* The jobs of MASC, those the file says nothing of too, and then the ones of
   the add-ons that have a table. *)
let jobs_of (settings : Runtime_schema.config) =
  let declared = settings.exact_output_lane_decls in
  let builtin lane =
    List.find_opt
      (fun (job : Runtime_schema.exact_output_lane_decl) ->
         Runtime_schema.equal_exact_lane_owner job.owner (Builtin lane))
      declared
    |> Option.value ~default:(Runtime_schema.unstated_job lane)
  in
  let is_of_an_addon (job : Runtime_schema.exact_output_lane_decl) =
    match job.owner with
    | Addon _ -> true
    | Builtin _ -> false
  in
  List.map builtin Standalone_lane.all @ List.filter is_of_an_addon declared
;;

let job_lacks settings ~called =
  List.map
    (fun (job : Runtime_schema.exact_output_lane_decl) ->
       let called = List.assoc_opt (Runtime_schema.exact_lane_key job.owner) called in
       job, lack_of settings job ~steps:(Runtime_schema.steps_of_job job) ~called)
    (jobs_of settings)
;;

let job_views ~now ~step_of ~described ~asked readings (settings : Runtime_schema.config) =
  (* The server leaves out of a job what cannot do it, so what the file lists
     can be more than what the job calls. While the registry cannot be read, no
     job can start either. *)
  let called =
    match Resolved_exact_lanes.runtime_ids () with
    | Ok called -> called
    | Error (_ : string) -> []
  in
  let has_a_table lane =
    List.exists
      (fun (job : Runtime_schema.exact_output_lane_decl) ->
         Runtime_schema.equal_exact_lane_owner job.owner (Addon lane))
      settings.exact_output_lane_decls
  in
  List.map
    (fun job ->
       job_view ~now ~step_of ~called ~described readings settings job (Runtime_schema.steps_of_job job))
    (jobs_of settings)
  @ (List.filter (Fun.negate has_a_table) asked |> List.map (job_without_a_table ~described))
;;

(* A seat calls the first account that is on, and no other after it. The ones
   that are off are shown, as in an order. *)
let without_uncalled runtime_id (step : step) =
  let is_shown (call : call) =
    (not call.enabled) || Option.equal String.equal runtime_id (Some call.runtime_id)
  in
  { step with calls = List.filter is_shown step.calls }
;;

let answerer (runtime : Runtime_instance.t) =
  { service = Runtime_schema.service_of_provider runtime.provider
  ; model = runtime.model.api_name
  ; effort = runtime.model.reasoning_effort
  ; account = runtime.provider.id
  }
;;

let answerer_of readings runtime_id =
  Option.map (fun { runtime; _ } -> answerer runtime) (Hashtbl.find_opt readings runtime_id)
;;

let image_maker (target : Runtime_agent.image_generator_target) =
  match target with
  | Runtime_in_turn { runtime; _ } | Runtime_images_endpoint { runtime; _ } -> answerer runtime
  | Derived_sibling_images_endpoint { source_runtime; model_id; _ }
  | Derived_sibling_in_turn { source_runtime; model_id; _ } ->
    { (answerer source_runtime) with model = model_id; effort = None }
;;

let seat_views ~now ~step_of readings (media : Runtime_schema.media_overrides) =
  List.map
    (fun seat ->
       let step =
         Runtime_schema.step_of_seat media seat
         |> Option.map (step_of ~place:(Runtime_schema.Seat seat) 0)
         |> Option.map (without_uncalled (Runtime_schema.runtime_of_seat media seat))
       in
       let answers_now, (_ : float option) =
         Option.to_list step
         |> List.filter (fun ({ refusal; _ } : step) -> Option.is_none refusal)
         |> positions_of
         |> answer_of ~now readings ~walk:(fun ~now:(_ : float) ids -> ids)
       in
       let picked =
         match seat, answers_now with
         | Runtime_schema.Reads_images, None when Option.is_none step ->
           Option.bind
             (List.nth_opt (Keeper_vision_tool.vision_runtime_ids ~now) 0)
             (answerer_of readings)
         | Makes_images, None ->
           Runtime_agent.image_generator_at
             ~now
             ?away:(Runtime_schema.runtime_of_seat media seat)
             ()
           |> Option.map image_maker
         | Reads_images, (None | Some _) | Makes_images, Some _ -> None
       in
       { seat; step; answers_now; picked })
    Runtime_schema.all_of_media_seat
;;

let last_answer ~readings ~base_path ~keeper_name =
  Option.bind (Keeper_turn_pulse.get ~base_path ~keeper_name) (fun pulse -> pulse.last_answer)
  |> Option.map (fun ({ at; runtime_id } : Keeper_turn_pulse.answer) ->
    { runtime_id; at; by = answerer_of readings runtime_id })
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
      Keeper_walk_order.assignment_walk_order
        ~now
        ~walk:(Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name))
        ~spill
        order
    with
    | Error Assignment_missing -> [], []
    | Ok walk ->
      ( walk.order
      , (match snapshot.Runtime.rs_resolve_assignment order with
         | `Lane lane -> Runtime_lane.walk_ids (Runtime.lane_walk ~keeper_name ~spill lane)
         | `Missing -> walk.declared) )
  in
  let _, declared = walk ~now in
  let answerers, resumes_at =
    answered
      ~now
      readings
      ~start:(fun ~now (_ : string list) -> fst (walk ~now))
      (* After a refusal every mark sends its account back, the Keeper's own too. *)
      ~again:(walk_from_the_first readings)
      declared
  in
  let next = List.nth_opt answerers 0 in
  let passed_over =
    List.take_while (fun id -> not (Option.equal String.equal next (Some id))) declared
  in
  { order
  ; next = Option.bind next place
  ; next_after = List.filter_map place (List.drop 1 answerers)
  ; resumes_at
  ; skipped =
      List.filter_map
        (fun id ->
           match place id, standing_of readings id with
           | Some place, Some standing -> Some { place; standing }
           | None, (Some _ | None) | Some _, None -> None)
        passed_over
  }
;;

let keeper_view ~now ~base_path ~snapshot ~target_of ~spare ~readings ~positions name =
  let source, target = target_of name in
  { name
  ; follows_default =
      (match source with
       | Runtime_dispatch_lanes.Default -> true
       | Runtime_dispatch_lanes.Explicit -> false)
  ; given =
      (match target with
       | Some order when List.mem_assoc order positions ->
         Order (turn_start ~now ~snapshot ~spare ~readings ~positions ~keeper_name:name order)
       | Some _ | None -> Nothing)
  ; last_answered = last_answer ~readings ~base_path ~keeper_name:name
  }
;;

(* The Fusion seats of the text last read, with the route each names. To read
   them takes a parse of the whole file, and a screen reads this view again
   whenever an account's usage moves. *)
type seat_routes =
  { of_revision : Runtime_config_projection.config_source_revision
  ; routes : ((string * Fusion_policy.seat_kind * string) list, string) result
  }

let last_seat_routes : seat_routes option Atomic.t = Atomic.make None

let seat_routes_of ({ source_text; source_revision; path = _ } : Runtime_config_projection.config_observation) =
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
let fusion_seats settings (on_disk : (Runtime_config_projection.config_observation, string) result) =
  match Result.bind on_disk seat_routes_of with
  | Error (_ : string) -> fun (_ : string) -> []
  | Ok routes ->
    fun order ->
      Runtime_config_text.lane_references settings routes ~lane_id:order
      |> Runtime_config_text.fusion_seats
;;

(* The settings a screen shows, and the text they were read from. *)
let source
      (snapshot : Runtime.dashboard_runtime_resolved_snapshot)
      (on_disk : (Runtime_config_projection.config_observation, string) result)
  =
  match snapshot.rs_source, on_disk with
  | Some source, (Ok _ | Error _) -> Ok source
  | None, Error detail -> Error detail
  | None, Ok { source_text; source_revision; path } ->
    Runtime_toml.parse_string source_text
    |> Result.map (fun config -> source_revision, config)
    |> Result.map_error (fun errors ->
      Printf.sprintf
        "%s: %s"
        (Filename.basename path)
        (String.concat
           "; "
           (List.map
              (fun (error : Runtime_toml.parse_error) -> error.path ^ ": " ^ error.message)
              errors)))
;;

let settings () =
  source (Runtime.dashboard_runtime_resolved_snapshot ()) (Runtime_config_file.load_config_observation ())
  |> Result.map snd
;;

(* Both screens let nobody change anything until a text the server would run is
   read in. One it refuses stays open to the change that corrects it. *)
let file_of
      (snapshot : Runtime.dashboard_runtime_resolved_snapshot)
      (on_disk : (Runtime_config_projection.config_observation, string) result)
  =
  match snapshot.rs_source, on_disk with
  | Some (revision, (_ : Runtime_schema.config)), Ok { source_revision; _ } ->
    if source_revision <> revision then Runs_another source_revision else Runs
  | Some _, Error (_ : string) -> Runs
  | None, Ok { source_text; source_revision; path } ->
    (match
       Runtime_config_commit.validate_config_text
         ~runtime_config_path:path
         ~called:(Filename.basename path)
         source_text
     with
     | Ok () -> Would_run source_revision
     | Error why -> Refused why)
  | None, Error why -> Refused why
;;

let load ~now ~(config : Workspace.config) ~described ~asked =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let on_disk = Runtime_config_file.load_config_observation () in
  let* revision, settings = source snapshot on_disk in
  let fusion_seats_of = fusion_seats settings on_disk in
  let readings = read_runtimes ~now snapshot.rs_runtimes in
  let is_on account =
    Option.fold
      (Runtime_schema.provider_of_id settings account)
      ~none:false
      ~some:(fun (provider : Runtime_schema.provider) -> provider.enabled)
  in
  let step_of ~place index step =
    step_view ~is_on ~refusals:snapshot.rs_order_refusals readings ~place index step
  in
  let drawn =
    List.map (order_view ~now ~step_of ~fusion_seats_of readings) settings.orders.declared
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
        goes_on_to_spare = not (List.is_empty walk.spare)
      ; spare_unreached = unreached readings ~walked:(Runtime_lane.walk_ids walk) places
      }
    | Some _, `Missing | None, (`Lane _ | `Missing) -> order
  in
  (* A server that waits for settings gives nobody a route. These have them. *)
  let assignments, target_of =
    match snapshot.rs_source with
    | Some _ -> snapshot.rs_assignments, Runtime_dispatch_lanes.assignment_target snapshot
    | None ->
      ( settings.keeper_assignments
      , Runtime_dispatch_lanes.target
          ~assignments:settings.keeper_assignments
          ~default:settings.default_runtime_id )
  in
  Ok
    { revision
    ; file = file_of snapshot on_disk
    ; context_cap = settings.orders.context_cap
    ; default_order = Option.bind settings.default_runtime_id named
    ; spare_order = spare
    ; orders = List.map (fun (order, _) -> with_spare order) drawn
    ; services = Models_account_view.load ~now settings
    ; keepers =
        Runtime_dispatch_lanes.operator_keeper_names ~assignments ~config
        |> List.map
             (keeper_view
                ~now
                ~base_path:config.base_path
                ~snapshot
                ~target_of
                ~spare
                ~readings
                ~positions)
    ; jobs = job_views ~now ~step_of ~described ~asked readings settings
    ; media = seat_views ~now ~step_of readings settings.media
    }
;;
