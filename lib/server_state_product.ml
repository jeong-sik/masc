(** Orthogonal state machine composition — Server Lifecycle x LazyTaskQueue x
    Readiness.

    Pure transition rules, cross-dimension invariants, and derived startup
    phase are proved in [proofs/server_state_product/ServerStateProductLaws.v]
    and extracted to {!Server_state_product_laws}.

    @since 2.260.0 *)

module Laws = Server_state_product_laws

(* ── Dimension 1: Lifecycle ─────────────────────────────── *)

module Lifecycle = struct
  type phase =
    | Booting
    | Serving
    | Draining
    | Stopped

  let phase_to_string = function
    | Booting -> "booting"
    | Serving -> "serving"
    | Draining -> "draining"
    | Stopped -> "stopped"

  type event =
    | Boot_complete
    | Start_draining
    | Stop

  let event_to_string = function
    | Boot_complete -> "boot_complete"
    | Start_draining -> "start_draining"
    | Stop -> "stop"

  type transition = Applied of phase | Ignored of { phase: phase; event: event }

  let phase_to_laws = function
    | Booting -> Laws.Lp_booting
    | Serving -> Laws.Lp_serving
    | Draining -> Laws.Lp_draining
    | Stopped -> Laws.Lp_stopped

  let phase_of_laws = function
    | Laws.Lp_booting -> Booting
    | Laws.Lp_serving -> Serving
    | Laws.Lp_draining -> Draining
    | Laws.Lp_stopped -> Stopped

  let event_to_laws = function
    | Boot_complete -> Laws.Le_boot_complete
    | Start_draining -> Laws.Le_start_draining
    | Stop -> Laws.Le_stop

  let event_of_laws = function
    | Laws.Le_boot_complete -> Boot_complete
    | Laws.Le_start_draining -> Start_draining
    | Laws.Le_stop -> Stop

  let () =
    let local_phases = [ Booting; Serving; Draining; Stopped ] in
    List.iter
      (fun p -> assert (phase_of_laws (phase_to_laws p) = p))
      local_phases;
    List.iter
      (fun lp -> assert (phase_to_laws (phase_of_laws lp) = lp))
      Laws.all_lifecycle_phases;
    let local_events = [ Boot_complete; Start_draining; Stop ] in
    List.iter
      (fun e -> assert (event_of_laws (event_to_laws e) = e))
      local_events;
    List.iter
      (fun le -> assert (event_to_laws (event_of_laws le) = le))
      Laws.all_lifecycle_events

  let apply_event ~current event =
    match Laws.lifecycle_apply_event (phase_to_laws current) (event_to_laws event) with
    | Laws.Lt_applied next -> Applied (phase_of_laws next)
    | Laws.Lt_ignored (phase, ev) ->
      Ignored { phase = phase_of_laws phase; event = event_of_laws ev }

  let pp_phase fmt p = Format.fprintf fmt "%s" (phase_to_string p)
end

(* ── Dimension 2: Lazy Task Queue ───────────────────────── *)

module Lazy_task_queue = struct
  type t =
    | Complete
    | Pending of string list

  let to_string = function
    | Complete -> "complete"
    | Pending tasks ->
      Printf.sprintf "pending[%d]" (List.length tasks)

  type event =
    | Tasks_appear of string list
    | Task_finish of string
    | Task_fail of { task: string; error: string }

  let apply_event ~current event =
    match current, event with
    | Complete, Tasks_appear tasks -> Pending tasks
    | Pending tasks, Task_finish task ->
      let remaining = List.filter (fun t -> t <> task) tasks in
      if remaining = [] then Complete else Pending remaining
    | Pending tasks, Task_fail { task; _ } ->
      let remaining = List.filter (fun t -> t <> task) tasks in
      if remaining = [] then Complete else Pending remaining
    | Complete, (Task_finish _ | Task_fail _) | Pending _, Tasks_appear _ -> current

  let pp fmt = function
    | Complete -> Format.fprintf fmt "complete"
    | Pending tasks -> Format.fprintf fmt "pending[%d]" (List.length tasks)
end

(* ── Dimension 3: Readiness ─────────────────────────────── *)

module Readiness = struct
  type phase =
    | NotReady
    | Ready

  let phase_to_string = function
    | NotReady -> "not_ready"
    | Ready -> "ready"

  type event =
    | Set_ready
    | Set_not_ready

  type transition = Applied of phase | Ignored of { phase: phase; event: event }

  let phase_to_laws = function
    | NotReady -> Laws.Rp_not_ready
    | Ready -> Laws.Rp_ready

  let phase_of_laws = function
    | Laws.Rp_not_ready -> NotReady
    | Laws.Rp_ready -> Ready

  let event_to_laws = function
    | Set_ready -> Laws.Re_set_ready
    | Set_not_ready -> Laws.Re_set_not_ready

  let event_of_laws = function
    | Laws.Re_set_ready -> Set_ready
    | Laws.Re_set_not_ready -> Set_not_ready

  let () =
    let local_phases = [ NotReady; Ready ] in
    List.iter
      (fun p -> assert (phase_of_laws (phase_to_laws p) = p))
      local_phases;
    List.iter
      (fun rp -> assert (phase_to_laws (phase_of_laws rp) = rp))
      Laws.all_readiness_phases;
    let local_events = [ Set_ready; Set_not_ready ] in
    List.iter
      (fun e -> assert (event_of_laws (event_to_laws e) = e))
      local_events;
    List.iter
      (fun re -> assert (event_to_laws (event_of_laws re) = re))
      Laws.all_readiness_events

  let apply_event ~current event =
    match Laws.readiness_apply_event (phase_to_laws current) (event_to_laws event) with
    | Laws.Rt_applied next -> Applied (phase_of_laws next)
    | Laws.Rt_ignored (phase, ev) ->
      Ignored { phase = phase_of_laws phase; event = event_of_laws ev }

  let pp_phase fmt p = Format.fprintf fmt "%s" (phase_to_string p)
end

(* ── Product State ──────────────────────────────────────── *)

type product = {
  lifecycle : Lifecycle.phase;
  lazy_tasks : Lazy_task_queue.t;
  readiness : Readiness.phase;
  last_error : string option;
}

let initial = {
  lifecycle = Lifecycle.phase_of_laws Laws.initial_product_core.pc_lifecycle;
  lazy_tasks = Lazy_task_queue.Complete;
  readiness = Readiness.phase_of_laws Laws.initial_product_core.pc_readiness;
  last_error = None;
}

let lazy_is_pending = function
  | Lazy_task_queue.Complete -> false
  | Lazy_task_queue.Pending _ -> true

let product_to_laws (state : product) : Laws.product_core =
  { Laws.pc_lifecycle = Lifecycle.phase_to_laws state.lifecycle
  ; pc_has_pending = lazy_is_pending state.lazy_tasks
  ; pc_readiness = Readiness.phase_to_laws state.readiness
  ; pc_has_error = Option.is_some state.last_error
  }

(* ── Cross-Dimension Invariants ─────────────────────────── *)

let violation_to_string = function
  | Laws.Iv_ready_while_booting ->
    "readiness=Ready but lifecycle=Booting (cannot be ready while booting)"
  | Laws.Iv_stopped_while_ready ->
    "lifecycle=Stopped but readiness=Ready (stopped server is never ready)"
  | Laws.Iv_pending_while_stopped ->
    "lazy_tasks=Pending but lifecycle=Stopped (cannot stop with pending tasks)"

let format_violations violations =
  String.concat "; " (List.map violation_to_string violations)

let check_invariants (state : product) : (unit, string) result =
  match Laws.check_product_violations (product_to_laws state) with
  | [] -> Ok ()
  | vs -> Error (format_violations vs)

(* ── Per-Dimension Event Application ────────────────────── *)

let apply_lifecycle_event state event =
  match Laws.step_lifecycle_core (product_to_laws state) (Lifecycle.event_to_laws event) with
  | Laws.Csr_ok next ->
    Ok { state with lifecycle = Lifecycle.phase_of_laws next.pc_lifecycle }
  | Laws.Csr_err vs -> Error (format_violations vs)

let apply_lazy_event state event =
  let new_lazy = Lazy_task_queue.apply_event ~current:state.lazy_tasks event in
  match Laws.step_lazy_core (product_to_laws state) (lazy_is_pending new_lazy) with
  | Laws.Csr_ok _ -> Ok { state with lazy_tasks = new_lazy }
  | Laws.Csr_err vs -> Error (format_violations vs)

let apply_readiness_event state event =
  match Laws.step_readiness_core (product_to_laws state) (Readiness.event_to_laws event) with
  | Laws.Csr_ok next ->
    Ok { state with readiness = Readiness.phase_of_laws next.pc_readiness }
  | Laws.Csr_err vs -> Error (format_violations vs)

(* ── Phase ──────────────────────────────────────────────── *)

(* The server's one startup phase. [Server_startup_state.phase] is this type. *)
type phase =
  | Blocking
  | Lazy
  | Ready
  | Degraded

let startup_phase_to_laws = function
  | Blocking -> Laws.Sp_blocking
  | Lazy -> Laws.Sp_lazy
  | Ready -> Laws.Sp_ready
  | Degraded -> Laws.Sp_degraded

let startup_phase_of_laws = function
  | Laws.Sp_blocking -> Blocking
  | Laws.Sp_lazy -> Lazy
  | Laws.Sp_ready -> Ready
  | Laws.Sp_degraded -> Degraded

let () =
  let local_phases = [ Blocking; Lazy; Ready; Degraded ] in
  List.iter
    (fun p -> assert (startup_phase_of_laws (startup_phase_to_laws p) = p))
    local_phases;
  List.iter
    (fun sp -> assert (startup_phase_to_laws (startup_phase_of_laws sp) = sp))
    Laws.all_startup_phases

let derive_phase (state : product) : phase =
  startup_phase_of_laws (Laws.derive_startup_phase (product_to_laws state))

let phase_to_string = function
  | Blocking -> "blocking"
  | Lazy -> "lazy"
  | Ready -> "ready"
  | Degraded -> "degraded"

let pp_phase fmt p = Format.fprintf fmt "%s" (phase_to_string p)

(* ── Serialization ──────────────────────────────────────── *)

let product_to_json state =
  `Assoc [
    ("lifecycle", `String (Lifecycle.phase_to_string state.lifecycle));
    ("lazy_tasks",
     match state.lazy_tasks with
     | Lazy_task_queue.Complete -> `String "complete"
     | Lazy_task_queue.Pending tasks ->
       `Assoc [("pending", `List (List.map (fun t -> `String t) tasks))]);
    ("readiness", `String (Readiness.phase_to_string state.readiness));
    ("last_error", Json_util.string_opt_to_json state.last_error);
    ("flat_phase", `String (phase_to_string (derive_phase state)));
  ]
