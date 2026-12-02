
type phase =
| Offline
| Running
| Failing
| Draining
| Paused
| Stopped
| Crashed
| Restarting

(** val all_phases : phase list **)

let all_phases =
  Offline :: (Running :: (Failing :: (Draining :: (Paused :: (Stopped :: (Crashed :: (Restarting :: [])))))))

(** val phase_eqb : phase -> phase -> bool **)

let phase_eqb a b =
  match a with
  | Offline ->
    (match b with
     | Offline -> true
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> false
     | Crashed -> false
     | Restarting -> false)
  | Running ->
    (match b with
     | Offline -> false
     | Running -> true
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> false
     | Crashed -> false
     | Restarting -> false)
  | Failing ->
    (match b with
     | Offline -> false
     | Running -> false
     | Failing -> true
     | Draining -> false
     | Paused -> false
     | Stopped -> false
     | Crashed -> false
     | Restarting -> false)
  | Draining ->
    (match b with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> true
     | Paused -> false
     | Stopped -> false
     | Crashed -> false
     | Restarting -> false)
  | Paused ->
    (match b with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> true
     | Stopped -> false
     | Crashed -> false
     | Restarting -> false)
  | Stopped ->
    (match b with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> true
     | Crashed -> false
     | Restarting -> false)
  | Crashed ->
    (match b with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> false
     | Crashed -> true
     | Restarting -> false)
  | Restarting ->
    (match b with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> false
     | Crashed -> false
     | Restarting -> true)

(** val is_terminal : phase -> bool **)

let is_terminal = function
| Offline -> false
| Running -> false
| Failing -> false
| Draining -> false
| Paused -> false
| Stopped -> true
| Crashed -> false
| Restarting -> false

(** val can_execute_turn : phase -> bool **)

let can_execute_turn = function
| Offline -> false
| Running -> true
| Failing -> true
| Draining -> false
| Paused -> false
| Stopped -> false
| Crashed -> false
| Restarting -> false

(** val can_transition : phase -> phase -> bool **)

let can_transition from_phase to_phase =
  match from_phase with
  | Offline ->
    (match to_phase with
     | Offline -> false
     | Running -> true
     | Failing -> false
     | Draining -> true
     | Paused -> false
     | Stopped -> true
     | Crashed -> false
     | Restarting -> false)
  | Running ->
    (match to_phase with
     | Offline -> false
     | Running -> false
     | Failing -> true
     | Draining -> true
     | Paused -> true
     | Stopped -> true
     | Crashed -> true
     | Restarting -> false)
  | Failing ->
    (match to_phase with
     | Offline -> false
     | Running -> true
     | Failing -> false
     | Draining -> true
     | Paused -> true
     | Stopped -> false
     | Crashed -> true
     | Restarting -> false)
  | Draining ->
    (match to_phase with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> true
     | Crashed -> true
     | Restarting -> false)
  | Paused ->
    (match to_phase with
     | Offline -> true
     | Running -> true
     | Failing -> true
     | Draining -> true
     | Paused -> false
     | Stopped -> true
     | Crashed -> true
     | Restarting -> true)
  | Stopped -> false
  | Crashed ->
    (match to_phase with
     | Offline -> false
     | Running -> false
     | Failing -> false
     | Draining -> false
     | Paused -> false
     | Stopped -> false
     | Crashed -> false
     | Restarting -> true)
  | Restarting ->
    (match to_phase with
     | Offline -> false
     | Running -> true
     | Failing -> false
     | Draining -> true
     | Paused -> true
     | Stopped -> false
     | Crashed -> true
     | Restarting -> false)

type conditions = { launch_pending : bool; fiber_alive : bool;
                    heartbeat_healthy : bool; turn_healthy : bool;
                    context_handoff_needed : bool; operator_paused : 
                    bool; stop_requested : bool; restart_requested : 
                    bool; drain_complete : bool }

(** val default_conditions : conditions **)

let default_conditions =
  { launch_pending = false; fiber_alive = false; heartbeat_healthy = true;
    turn_healthy = true; context_handoff_needed = false; operator_paused =
    false; stop_requested = false; restart_requested = false;
    drain_complete = false }

(** val derive_phase : conditions -> phase **)

let derive_phase c =
  if if c.stop_requested then c.drain_complete else false
  then Stopped
  else if if c.launch_pending
          then if c.fiber_alive then false else true
          else false
       then Offline
       else if if c.fiber_alive then false else c.restart_requested
            then Restarting
            else if if c.fiber_alive then false else true
                 then Crashed
                 else if c.stop_requested
                      then Draining
                      else if c.operator_paused
                           then Paused
                           else if if c.heartbeat_healthy
                                   then if c.turn_healthy then false else true
                                   else true
                                then Failing
                                else Running

type event =
| Heartbeat_ok
| Heartbeat_failed
| Turn_succeeded
| Turn_failed
| Context_measured of bool
| Operator_pause
| Operator_resume
| Stop_requested
| Drain_complete
| Fiber_started
| Fiber_terminated
| Supervisor_restart_attempt
| Operator_clear_requested

(** val update_conditions : conditions -> event -> conditions **)

let update_conditions c = function
| Heartbeat_ok ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = true; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Heartbeat_failed ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = false; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Turn_succeeded ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = true;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Turn_failed ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = false;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Context_measured handoff ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = handoff; operator_paused = c.operator_paused;
    stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Operator_pause ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    true; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Operator_resume ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    false; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Stop_requested ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = true; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Drain_complete ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = true }
| Fiber_started ->
  { launch_pending = false; fiber_alive = true; heartbeat_healthy = true;
    turn_healthy = true; context_handoff_needed = c.context_handoff_needed;
    operator_paused = c.operator_paused; stop_requested = false;
    restart_requested = false; drain_complete = false }
| Fiber_terminated ->
  { launch_pending = c.launch_pending; fiber_alive = false;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    c.restart_requested; drain_complete = c.drain_complete }
| Supervisor_restart_attempt ->
  { launch_pending = c.launch_pending; fiber_alive = c.fiber_alive;
    heartbeat_healthy = c.heartbeat_healthy; turn_healthy = c.turn_healthy;
    context_handoff_needed = c.context_handoff_needed; operator_paused =
    c.operator_paused; stop_requested = c.stop_requested; restart_requested =
    true; drain_complete = c.drain_complete }
| Operator_clear_requested -> c

type entry_event_kind =
| Lifecycle_draining
| Lifecycle_stopped
| Lifecycle_failing
| Lifecycle_paused
| Lifecycle_restarting
| Lifecycle_restarted
| Lifecycle_recovered
| Lifecycle_resumed

type entry_detail_kind =
| Detail_empty
| Detail_drain_complete
| Detail_operator_request
| Detail_supervisor_restart_requested
| Detail_fiber_launched
| Detail_failure_counters_reset
| Detail_fiber_recovered
| Detail_event_name

(** val entry_actions_for :
    phase -> phase -> event -> (entry_event_kind * entry_detail_kind) list **)

let entry_actions_for prev_p new_p ev =
  match new_p with
  | Offline -> []
  | Running ->
    (match prev_p with
     | Offline -> []
     | Running -> []
     | Failing -> (Lifecycle_recovered, Detail_failure_counters_reset) :: []
     | Draining -> []
     | Paused ->
       let detail =
         match ev with
         | Heartbeat_ok -> Detail_event_name
         | Heartbeat_failed -> Detail_event_name
         | Turn_succeeded -> Detail_event_name
         | Turn_failed -> Detail_event_name
         | Context_measured _ -> Detail_event_name
         | Operator_pause -> Detail_event_name
         | Operator_resume -> Detail_operator_request
         | Stop_requested -> Detail_event_name
         | Drain_complete -> Detail_event_name
         | Fiber_started -> Detail_event_name
         | Fiber_terminated -> Detail_fiber_recovered
         | Supervisor_restart_attempt -> Detail_event_name
         | Operator_clear_requested -> Detail_event_name
       in
       (Lifecycle_resumed, detail) :: []
     | Stopped -> []
     | Crashed -> []
     | Restarting -> (Lifecycle_restarted, Detail_fiber_launched) :: [])
  | Failing -> (Lifecycle_failing, Detail_event_name) :: []
  | Draining -> (Lifecycle_draining, Detail_empty) :: []
  | Paused ->
    let detail =
      match ev with
      | Heartbeat_ok -> Detail_event_name
      | Heartbeat_failed -> Detail_event_name
      | Turn_succeeded -> Detail_event_name
      | Turn_failed -> Detail_event_name
      | Context_measured _ -> Detail_event_name
      | Operator_pause -> Detail_operator_request
      | Operator_resume -> Detail_event_name
      | Stop_requested -> Detail_event_name
      | Drain_complete -> Detail_event_name
      | Fiber_started -> Detail_event_name
      | Fiber_terminated -> Detail_event_name
      | Supervisor_restart_attempt -> Detail_event_name
      | Operator_clear_requested -> Detail_event_name
    in
    (Lifecycle_paused, detail) :: []
  | Stopped ->
    let detail =
      match ev with
      | Heartbeat_ok -> Detail_event_name
      | Heartbeat_failed -> Detail_event_name
      | Turn_succeeded -> Detail_event_name
      | Turn_failed -> Detail_event_name
      | Context_measured _ -> Detail_event_name
      | Operator_pause -> Detail_event_name
      | Operator_resume -> Detail_event_name
      | Stop_requested -> Detail_event_name
      | Drain_complete -> Detail_drain_complete
      | Fiber_started -> Detail_event_name
      | Fiber_terminated -> Detail_event_name
      | Supervisor_restart_attempt -> Detail_event_name
      | Operator_clear_requested -> Detail_event_name
    in
    (Lifecycle_stopped, detail) :: []
  | Crashed -> []
  | Restarting ->
    (match prev_p with
     | Offline -> []
     | Running -> []
     | Failing -> []
     | Draining -> []
     | Paused -> []
     | Stopped -> []
     | Crashed ->
       (Lifecycle_restarting, Detail_supervisor_restart_requested) :: []
     | Restarting -> [])

type transition_step = { prev_phase : phase; new_phase : phase;
                         updated_conditions : conditions;
                         entry_actions : (entry_event_kind * entry_detail_kind)
                                         list }

type transition_error =
| Terminal_state_err of phase
| Invalid_transition_err of phase * phase

type transition_outcome =
| Ok_tr of transition_step
| Err_tr of transition_error

(** val apply_event : phase -> conditions -> event -> transition_outcome **)

let apply_event current_p c ev =
  match current_p with
  | Offline ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Offline
    then Ok_tr { prev_phase = Offline; new_phase = new_p;
           updated_conditions = c'; entry_actions = [] }
    else if can_transition Offline new_p
         then Ok_tr { prev_phase = Offline; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Offline new_p ev) }
         else Err_tr (Invalid_transition_err (Offline, new_p))
  | Running ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Running
    then Ok_tr { prev_phase = Running; new_phase = new_p;
           updated_conditions = c'; entry_actions = [] }
    else if can_transition Running new_p
         then Ok_tr { prev_phase = Running; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Running new_p ev) }
         else Err_tr (Invalid_transition_err (Running, new_p))
  | Failing ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Failing
    then Ok_tr { prev_phase = Failing; new_phase = new_p;
           updated_conditions = c'; entry_actions = [] }
    else if can_transition Failing new_p
         then Ok_tr { prev_phase = Failing; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Failing new_p ev) }
         else Err_tr (Invalid_transition_err (Failing, new_p))
  | Draining ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Draining
    then Ok_tr { prev_phase = Draining; new_phase = new_p;
           updated_conditions = c'; entry_actions = [] }
    else if can_transition Draining new_p
         then Ok_tr { prev_phase = Draining; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Draining new_p ev) }
         else Err_tr (Invalid_transition_err (Draining, new_p))
  | Paused ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Paused
    then Ok_tr { prev_phase = Paused; new_phase = new_p; updated_conditions =
           c'; entry_actions = [] }
    else if can_transition Paused new_p
         then Ok_tr { prev_phase = Paused; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Paused new_p ev) }
         else Err_tr (Invalid_transition_err (Paused, new_p))
  | Stopped -> Err_tr (Terminal_state_err Stopped)
  | Crashed ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Crashed
    then Ok_tr { prev_phase = Crashed; new_phase = new_p;
           updated_conditions = c'; entry_actions = [] }
    else if can_transition Crashed new_p
         then Ok_tr { prev_phase = Crashed; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Crashed new_p ev) }
         else Err_tr (Invalid_transition_err (Crashed, new_p))
  | Restarting ->
    let c' = update_conditions c ev in
    let new_p = derive_phase c' in
    if phase_eqb new_p Restarting
    then Ok_tr { prev_phase = Restarting; new_phase = new_p;
           updated_conditions = c'; entry_actions = [] }
    else if can_transition Restarting new_p
         then Ok_tr { prev_phase = Restarting; new_phase = new_p;
                updated_conditions = c'; entry_actions =
                (entry_actions_for Restarting new_p ev) }
         else Err_tr (Invalid_transition_err (Restarting, new_p))
