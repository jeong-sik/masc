module State = Subsystem_health_state

type run = State.run
let state = Atomic.make State.empty

let register name =
  let at = Time_compat.now () in
  let rec publish () =
    let previous = Atomic.get state in
    let next, run = State.register previous name ~at in
    if Atomic.compare_and_set state previous next then run else publish ()
  in
  publish ()
;;

let update run event =
  let at = Time_compat.now () in
  Atomic_util.update state (fun current -> State.apply current run ~at event)
;;

let run handle ~enabled perform =
  let record = update handle in
  try
    if not (enabled ()) then record Disable
    else (
      record Start;
      let outcome = perform ~progress:(fun () -> record Progress) in
      record (Finish outcome))
  with exn ->
    let bt = Printexc.get_raw_backtrace () in
    record (match exn with Eio.Cancel.Cancelled _ -> Cancel | _ -> Crash);
    Printexc.raise_with_backtrace exn bt
;;

let observations () = State.entries (Atomic.get state)

let to_yojson rows =
  let entry (row : State.observation) =
    let role =
      match State.role row.name with
      | Required_loop -> "required_loop"
      | Optional_loop -> "optional_loop"
      | Boot_step -> "boot_step"
    in
    let stamp = Json_encode.float_opt in
    let status, extra =
      match row.status with
      | Registered -> "registered", []
      | Alive -> "alive", []
      | Disabled -> "disabled", []
      | Completed -> "completed", []
      | Completed_with_errors count -> "completed_with_errors", [ "failed_items", `Int count ]
      | Stopped -> "stopped", []
      | Cancelled -> "cancelled", []
      | Dead -> "dead", [ "crashed_at", stamp row.ended_at ]
    in
    State.name row.name,
    `Assoc
      ([ "status", `String status
       ; "role", `String role
       ; "registered_at", `Float row.registered_at
       ; "started_at", stamp row.started_at
       ; "last_progress_at", stamp row.last_progress_at
       ; "ended_at", stamp row.ended_at
       ] @ extra)
  in
  `Assoc (List.map entry rows)
;;
