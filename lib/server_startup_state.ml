type phase = Server_state_product.phase =
  | Blocking
  | Lazy
  | Ready
  | Degraded

type t = {
  phase : phase;
  state_ready : bool;
  pending_lazy_tasks : string list;
  last_error : string option;
  path_diagnostics : Yojson.Safe.t option;
  config_resolution : Yojson.Safe.t option;
  started_at : float;
}

(* ── Flat record <-> product state conversion ───────────── *)

let to_product (current : t) : Server_state_product.product =
  let open Server_state_product in
  let lifecycle =
    match current.phase with
    | Blocking -> Lifecycle.Booting
    | Ready | Lazy | Degraded -> Lifecycle.Serving
  in
  let lazy_tasks =
    match current.pending_lazy_tasks with
    | [] -> Lazy_task_queue.Complete
    | tasks -> Lazy_task_queue.Pending tasks
  in
  let readiness =
    if current.state_ready then Readiness.Ready else Readiness.NotReady
  in
  {
    lifecycle;
    lazy_tasks;
    readiness;
    last_error = current.last_error;
  }

let of_product (product : Server_state_product.product) (started_at : float)
    (path_diagnostics : Yojson.Safe.t option)
    (config_resolution : Yojson.Safe.t option) : t =
  let open Server_state_product in
  {
    phase = derive_phase product;
    state_ready = (product.readiness = Readiness.Ready);
    pending_lazy_tasks =
      (match product.lazy_tasks with
       | Lazy_task_queue.Complete -> []
       | Lazy_task_queue.Pending tasks -> tasks);
    last_error = product.last_error;
    path_diagnostics;
    config_resolution;
    started_at;
  }

(* ── State reference ────────────────────────────────────── *)

let initial_state () =
    {
      phase = Blocking;
      state_ready = false;
      pending_lazy_tasks = [];
      last_error = None;
      path_diagnostics = None;
      config_resolution = None;
      started_at = Unix.gettimeofday ();
    }

type lazy_batch = unit ref
type observed = { view : t; batch : lazy_batch }

let fresh view = {view; batch = ref ()}
let state = Atomic.make (fresh (initial_state ()))

let snapshot () = (Atomic.get state).view

let update f =
  Atomic_util.update state (fun current -> {current with view = f current.view})

let restart f =
  Atomic_util.update state (fun current -> fresh (f current.view))

(* NDT-OK: startup elapsed time is operational telemetry and timeout budgeting;
   wall-clock sampling is confined to this observation boundary. *)
let wall_clock_now = Unix.gettimeofday

let phase_to_string = Server_state_product.phase_to_string

(* ── Observation ────────────────────────────────────────── *)

let is_live () = true

let elapsed_since_start () =
  wall_clock_now () -. (snapshot ()).started_at

let stall_timeout_sec () = Env_config.Transport.startup_stall_sec ()

let pending_lazy_tasks () =
  (snapshot ()).pending_lazy_tasks

(* ── Transitions (with product-state invariant checking) ── *)

(* The workspace path exactly as the operator gave it, before normalization.
   Kept beside the snapshot, not in the environment: MASC_BASE_PATH carries the
   canonical owner, so a reader of the env can no longer recover the spelling. *)
let input_base_path_cell : string option Atomic.t = Atomic.make None

let note_input_base_path value = Atomic.set input_base_path_cell value

let input_base_path () = Atomic.get input_base_path_cell

let reset () =
  Atomic.set state (fresh (initial_state ()));
  Atomic.set input_base_path_cell None;
  Startup_progress.reset ()

let mark_blocking () =
  restart (fun current ->
      let open Server_state_product in
      let product = to_product current in
      (* Transition lifecycle toward Booting via Stopped if needed. *)
      let product =
        match product.lifecycle with
        | Lifecycle.Serving ->
            (match apply_lifecycle_event product Start_draining with
             | Ok p ->
                 (match apply_lifecycle_event p Stop with
                  | Ok p2 -> p2
                  | Error _ -> p)
             | Error _ -> product)
        | Lifecycle.Draining ->
            (match apply_lifecycle_event product Stop with
             | Ok p -> p
             | Error _ -> product)
        | Lifecycle.Stopped | Lifecycle.Booting -> product
      in
      (* Readiness to NotReady. *)
      let product =
        match product.readiness with
        | Readiness.Ready ->
            (match apply_readiness_event product Set_not_ready with
             | Ok p -> p
             | Error _ -> product)
        | Readiness.NotReady -> product
      in
      let product = { product with lazy_tasks = Lazy_task_queue.Complete } in
      let product = { product with last_error = None } in
      of_product product current.started_at current.path_diagnostics
        current.config_resolution)

type state_ready_transition_stage =
  | Boot_completion
  | Readiness_publication

type state_ready_error =
  | State_ready_transition_rejected of
      { stage : state_ready_transition_stage
      ; reason : string
      }

let state_ready_transition_stage_to_string = function
  | Boot_completion -> "boot_completion"
  | Readiness_publication -> "readiness_publication"

let state_ready_error_to_string = function
  | State_ready_transition_rejected { stage; reason } ->
    Printf.sprintf
      "server ready transition rejected at %s: %s"
      (state_ready_transition_stage_to_string stage)
      reason

let transition_error stage reason =
  Error (State_ready_transition_rejected { stage; reason })

let rec mark_state_ready () =
  let seen = Atomic.get state in
  let current = seen.view in
  let open Server_state_product in
  let product = to_product current in
  let after_boot =
    match product.lifecycle with
    | Lifecycle.Booting ->
      Result.map_error
        (fun reason -> State_ready_transition_rejected
            { stage = Boot_completion; reason })
        (apply_lifecycle_event product Lifecycle.Boot_complete)
    | Lifecycle.Serving -> Ok product
    | Lifecycle.Draining | Lifecycle.Stopped ->
      transition_error
        Boot_completion
        (Printf.sprintf
           "lifecycle=%s cannot publish startup readiness"
           (Lifecycle.phase_to_string product.lifecycle))
  in
  let ready =
    Result.bind after_boot (fun product ->
      match product.readiness with
      | Readiness.NotReady ->
        Result.map_error
          (fun reason -> State_ready_transition_rejected
              { stage = Readiness_publication; reason })
          (apply_readiness_event product Readiness.Set_ready)
      | Readiness.Ready ->
        Result.map (fun () -> product) (check_invariants product)
        |> Result.map_error (fun reason ->
          State_ready_transition_rejected
            { stage = Readiness_publication; reason }))
  in
  match ready with
  | Error _ as error -> error
  | Ok product ->
    let next =
      of_product
        product
        current.started_at
        current.path_diagnostics
        current.config_resolution
    in
    if Atomic.compare_and_set state seen {seen with view = next}
    then Ok ()
    else mark_state_ready ()

type lazy_prepare_error =
  | Lazy_state_transition_rejected of string

let lazy_prepare_error_to_string = function
  | Lazy_state_transition_rejected reason ->
    "lazy startup barrier transition rejected: " ^ reason

let prepare_lazy_tasks ~tasks =
  let open Server_state_product in
  let rec reserve seen =
    let current = seen.view in
    if not (Server_state_product_laws.Inventory.may_start
              String.equal current.pending_lazy_tasks tasks)
    then Error (Lazy_state_transition_rejected
                  "lazy startup requires distinct names and no outstanding inventory")
    else
      let product = to_product current in
      let transition = match tasks with
        | [] -> Result.map (fun () -> product) (check_invariants product)
        | _ :: _ -> apply_lazy_event product (Tasks_appear tasks) in
      match transition with
      | Error reason -> Error (Lazy_state_transition_rejected reason)
      | Ok prepared ->
        let next = fresh (of_product prepared current.started_at
                            current.path_diagnostics current.config_resolution) in
        if Atomic.compare_and_set state seen next then Ok next.batch
        else
          let latest = Atomic.get state in
          if latest.batch == seen.batch then reserve latest
          else Error (Lazy_state_transition_rejected "startup inventory was replaced")
  in
  reserve (Atomic.get state)

(* Both success and failure publish a completion. A reset, a new
   reservation or an earlier delivery invalidates this publication.
   Re-evaluate both checks on every compare-and-set retry. *)
let settle ~batch ~task failure =
  let open Server_state_product in
  let rec publish () =
    let seen = Atomic.get state in
    let current = seen.view in
    let active =
      seen.batch == batch &&
      Server_state_product_laws.Inventory.outstanding
        String.equal task current.pending_lazy_tasks in
    match Runtime_concurrency_laws.settle_slot active (Published failure) with
    | Preserve | Evict -> ()
    | Install error ->
      let event = match error with
        | None -> Lazy_task_queue.Task_finish task
        | Some error -> Task_fail {task; error} in
      match apply_lazy_event (to_product current) event with
      | Error _ -> ()
      | Ok product ->
        let product = match error with
          | None -> product
          | Some _ -> {product with last_error = error} in
        let view = of_product product current.started_at
            current.path_diagnostics current.config_resolution in
        if not (Atomic.compare_and_set state seen {seen with view}) then publish ()
  in
  publish ()

let finish_lazy_task ~batch ~task = settle ~batch ~task None
let fail_lazy_task ~batch ~task ~error = settle ~batch ~task (Some error)

let mark_degraded ~error =
  update (fun current ->
      let product = to_product current in
      let product = { product with last_error = Some error } in
      of_product product current.started_at current.path_diagnostics
        current.config_resolution)

let note_runtime_resolution ~path_diagnostics ~config_resolution =
  update (fun current ->
      {
        current with
        path_diagnostics = Some path_diagnostics;
        config_resolution = Some config_resolution;
      })

(* ── Serialization ──────────────────────────────────────── *)

let to_yojson () =
  let current = snapshot () in
  let product = to_product current in
  `Assoc
    [
      ("phase", `String (phase_to_string current.phase));
      ("state_ready", `Bool current.state_ready);
      ("model_runtime", Runtime_startup_state.to_json ());
      ( "pending_lazy_tasks",
        `List (List.map (fun task -> `String task) current.pending_lazy_tasks)
      );
      ( "last_error", Json_util.string_opt_to_json current.last_error );
      ( "path_diagnostics",
        match current.path_diagnostics with
        | Some value -> value
        | None -> `Null );
      ( "config_resolution",
        match current.config_resolution with
        | Some value -> value
        | None -> `Null );
      ( "elapsed_sec",
        `Float (wall_clock_now () -. current.started_at) );
      ( "step",
        `String (Startup_progress.step_to_string (Startup_progress.current_step ())) );
      ("idle_sec", `Float (Startup_progress.idle_seconds ()));
      ("stall_timeout_sec", `Float (stall_timeout_sec ()));
      ("product", Server_state_product.product_to_json product);
    ]

module For_testing = struct
  let restore snapshot = Atomic.set state (fresh snapshot)
end
