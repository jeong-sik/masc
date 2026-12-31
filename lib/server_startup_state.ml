type t = {
  state_ready : bool;
  last_error : string option;
  path_diagnostics : Yojson.Safe.t option;
  config_resolution : Yojson.Safe.t option;
  started_at : float;
}

type phase =
  | Blocking
  | Ready
  | Degraded

let phase current =
  match current.state_ready, current.last_error with
  | false, (None | Some _) -> Blocking
  | true, None -> Ready
  | true, Some _ -> Degraded

let phase_to_string = function
  | Blocking -> "blocking"
  | Ready -> "ready"
  | Degraded -> "degraded"

(* NDT-OK: startup elapsed time is operational telemetry and timeout budgeting;
   wall-clock sampling is confined to this observation boundary. *)
let wall_clock_now = Unix.gettimeofday

let initial_state () =
  { state_ready = false
  ; last_error = None
  ; path_diagnostics = None
  ; config_resolution = None
  ; started_at = wall_clock_now ()
  }

let state = Atomic.make (initial_state ())
let snapshot () = Atomic.get state
let update f = Atomic_util.update state f

(* The workspace path exactly as the operator gave it, before normalization.
   Kept beside the snapshot: the adopted workspace carries the canonical owner,
   so a reader of it can no longer recover the spelling. *)
let input_base_path_cell : string option Atomic.t = Atomic.make None
let note_input_base_path value = Atomic.set input_base_path_cell value
let input_base_path () = Atomic.get input_base_path_cell

let reset () =
  Atomic.set state (initial_state ());
  Atomic.set input_base_path_cell None;
  Startup_progress.reset ()

let ready = Eio.Condition.create ()

let mark_state_ready () =
  update (fun current -> { current with state_ready = true });
  Eio.Condition.broadcast ready

let await_state_ready () =
  Eio.Condition.loop_no_mutex ready (fun () ->
    if (snapshot ()).state_ready then Some () else None)

let mark_degraded ~error = update (fun current -> { current with last_error = Some error })

let note_runtime_resolution ~path_diagnostics ~config_resolution =
  update (fun current ->
    { current with
      path_diagnostics = Some path_diagnostics
    ; config_resolution = Some config_resolution
    })

let elapsed_since_start () = wall_clock_now () -. (snapshot ()).started_at
let stall_timeout_sec () = Env_config.Transport.startup_stall_sec ()

let to_yojson () =
  let current = snapshot () in
  `Assoc
    [ "phase", `String (phase_to_string (phase current))
    ; "state_ready", `Bool current.state_ready
    ; "model_runtime", Runtime_startup_state.to_json ()
    ; "last_error", Json_encode.string_opt current.last_error
    ; "path_diagnostics", Option.value current.path_diagnostics ~default:`Null
    ; "config_resolution", Option.value current.config_resolution ~default:`Null
    ; "elapsed_sec", `Float (wall_clock_now () -. current.started_at)
    ; "step", `String (Startup_progress.step_to_string (Startup_progress.current_step ()))
    ; "idle_sec", `Float (Startup_progress.idle_seconds ())
    ; "stall_timeout_sec", `Float (stall_timeout_sec ())
    ]

module For_testing = struct
  let restore snapshot = Atomic.set state snapshot
end
