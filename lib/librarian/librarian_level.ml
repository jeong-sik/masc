module Machine = Librarian_machine
module Store = Librarian_store
module Memory_lane = Librarian_memory_lane
module Digest = Agent_core.Checkpoint_objects

module Laws = Librarian_progress_laws

type alarm = Laws.alarm =
  | E1
  | E2
  | E3
  | E4
  | E5
  | W1
  | W2
  | W3

let all_alarms = Laws.order

type writer =
  | Booting
  | Running of
      { machine : Machine.t
      ; unread : bool
      ; request_behind : bool
      }
  | Retired

type level = Laws.severity =
  | Ok
  | Warn
  | Error

(* The snapshot the store's last line names: what a verdict is compared
   with. A stopped store has none, and no verdict holds for it. *)
let snapshot_now : Machine.state -> Digest.digest option = function
  | Idle { store; seen_turns = (_ : Machine.turn_version option) }
  | Asking { store; asking = (_ : Machine.asking) }
  | Resting store
  | Refused_at_bottom store -> Some (Librarian_log.snapshot_after (Store.tail store))
  | Stopped (_ : Store.stop) -> None
;;

let snapshot_held_now (t : Machine.t) (basis : Digest.digest) =
  match snapshot_now t.state with
  | Some (now : Digest.digest) -> String.equal (now :> string) (basis :> string)
  | None -> false
;;

(* A writer without a lane value holds none, and no verdict holds for it. *)
let lane_value_held_now (t : Machine.t) (value : Memory_lane.t) =
  match t.lane with
  | Some (declared : Machine.declared) -> Memory_lane.equal value declared.value
  | None -> false
;;

let observation (t : Machine.t) ~unread ~request_behind =
  let state : Laws.phase =
    match t.state with
    | Idle _ -> Idle
    | Asking _ -> Asking
    | Resting _ -> Resting
    | Refused_at_bottom _ -> Bottom
    | Stopped _ -> Stopped
  in
  let last : Laws.last_read =
    match t.last_read with
    | None -> Fresh
    | Some Committed -> Committed
    | Some (Input_fault _ | Ask_failed _) -> Fault
    | Some (Lane _) -> Lane
    | Some (Refused_not_all_sized { basis; lane; slots = _ }) ->
      Refused (snapshot_held_now t basis, lane_value_held_now t lane)
  in
  let room =
    match t.last_room with
    | Some (Fits_none { memory; lane }) ->
      Some (snapshot_held_now t memory, lane_value_held_now t lane)
    | Some (Made | Unchanged | Stale | Not_judged) | None -> None
  in
  Laws.Live
    { mode = state
    ; previous = last
    ; room_result = room
    ; has_lane = Option.is_some t.lane
    ; pending = unread
    ; gap = request_behind
    ; read_alone = t.read_alone
    }
;;

let alarms writer =
  Laws.alarms Librarian_bottom_laws.e4
    (match writer with
     | Booting -> Laws.Booting
     | Running { machine; unread; request_behind } -> observation machine ~unread ~request_behind
     | Retired -> Laws.Retired)
;;

let level = Laws.level
