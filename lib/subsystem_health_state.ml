type name = Session_cleanup | Keeper_shutdown_recovery | Keeper_autoboot | Discord_presence

type role = Required_loop | Optional_loop | Boot_step
type status =
  | Registered
  | Alive
  | Disabled
  | Completed
  | Completed_with_errors of int
  | Stopped
  | Cancelled
  | Dead

type observation =
  { name : name
  ; status : status
  ; registered_at : float
  ; started_at : float option
  ; last_progress_at : float option
  ; ended_at : float option
  }

type outcome = Returned | Failed_items of int
type event = Start | Progress | Disable | Finish of outcome | Cancel | Crash

let name = function
  | Session_cleanup -> "session_cleanup"
  | Keeper_shutdown_recovery -> "keeper_shutdown_recovery"
  | Keeper_autoboot -> "keeper_autoboot"
  | Discord_presence -> "discord_presence"
;;

let role = function
  | Session_cleanup -> Required_loop
  | Discord_presence -> Optional_loop
  | Keeper_shutdown_recovery | Keeper_autoboot -> Boot_step
;;

module By_name = Map.Make (String)

type run = { key : string; generation : int }
type t = { generation : int; entries : (run * observation) By_name.t }

let empty = { generation = 0; entries = By_name.empty }

let register state subsystem ~at =
  let generation = state.generation + 1 in
  let run = { key = name subsystem; generation } in
  let observed =
    { name = subsystem; status = Registered; registered_at = at
    ; started_at = None; last_progress_at = None; ended_at = None }
  in
  { generation; entries = By_name.add run.key (run, observed) state.entries }, run
;;

let next (row : observation) ~at event =
  let finish status = { row with status; ended_at = Some at } in
  match row.status, event with
  | Registered, Start -> { row with status = Alive; started_at = Some at }
  | Registered, Disable -> finish Disabled
  | Alive, Progress -> { row with last_progress_at = Some at }
  | Alive, Finish result ->
    (match role row.name, result with
     | Boot_step, Returned -> finish Completed
     | Boot_step, Failed_items n -> finish (Completed_with_errors n)
     | (Required_loop | Optional_loop), (Returned | Failed_items _) -> finish Stopped)
  | (Registered | Alive), Cancel -> finish Cancelled
  | (Registered | Alive), Crash -> finish Dead
  | Registered, (Progress | Finish _)
  | Alive, (Start | Disable)
  | (Disabled | Completed | Completed_with_errors _ | Stopped | Cancelled | Dead), _ -> row
;;

let apply state (run : run) ~at event =
  let update = function
    | Some ((current : run), row) when current.generation = run.generation ->
      Some (current, next row ~at event)
    | (Some _ | None) as held -> held
  in
  { state with entries = By_name.update run.key update state.entries }
;;

let entries state = By_name.bindings state.entries |> List.map (fun (_, (_, row)) -> row)
;;
