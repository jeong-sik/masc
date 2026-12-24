open Keeper_msg_async_types

module Request_key = struct
  type t =
    { base_path : string
    ; request_id : string
    }

  let equal a b =
    String.equal a.base_path b.base_path && String.equal a.request_id b.request_id
  ;;

  let hash key = Hashtbl.hash (key.base_path, key.request_id)
end

module Request_table = Hashtbl.Make (Request_key)

module Keeper_lane_key = struct
  type t =
    { base_path : string
    ; keeper_name : Keeper_id.Keeper_name.t
    }

  let equal a b =
    String.equal a.base_path b.base_path
    && Keeper_id.Keeper_name.equal a.keeper_name b.keeper_name
  ;;

  let hash key =
    Hashtbl.hash
      (key.base_path, Keeper_id.Keeper_name.to_string key.keeper_name)
  ;;
end

module Keeper_lane_table = Hashtbl.Make (Keeper_lane_key)

type lane_waiter =
  { mutable granted : bool
  ; mutable cancelled : bool
  ; wake : unit Eio.Promise.u
  }

(** Per-Keeper lane gate.
    A single-token FIFO gate guarded by [gate_mu] so immediate try-acquire
    never races a check-then-block gap, contended admission stays bounded by a
    deadline without hanging when no clock or zero budget is available, and
    cancelled waiters hand any already-granted token onward (#25398). *)
type lane_gate =
  { gate_mu : Stdlib.Mutex.t
  ; mutable held : bool
  ; waiters : lane_waiter Queue.t
  ; mutable users : int
  }

let mu = Eio.Mutex.create ()

let keeper_submission_locks : lane_gate Keeper_lane_table.t =
  Keeper_lane_table.create 16
let keeper_persistence_locks : lane_gate Keeper_lane_table.t =
  Keeper_lane_table.create 16

type row =
  { opened : opened record
  ; worker : ended Background_run_laws.worker
  ; settling : bool
  }

let rows : row Request_table.t = Request_table.create 16

(* [use_rw ~protect] covers the section and not the wait for the lock. A
   cancelled worker must still get its change in. *)
let with_rows f = Eio.Cancel.protect (fun () -> Eio.Mutex.use_rw ~protect:true mu f)

let add_row key opened =
  with_rows (fun () ->
    if Request_table.mem rows key
    then false
    else (
      Request_table.replace
        rows
        key
        { opened; worker = Background_run_laws.Working; settling = false };
      true))
;;

let drop_row key = with_rows (fun () -> Request_table.remove rows key)

let change_row key change =
  with_rows (fun () ->
    match Request_table.find_opt rows key with
    | Some row -> Request_table.replace rows key (change row)
    | None -> ())
;;

let command_starts key opened = change_row key (fun row -> { row with opened })

let worker_ended key ended =
  change_row key (fun row -> { row with worker = Background_run_laws.Ended_here ended })
;;

type claim =
  | Taken
  | Held_here of opened record * ended Background_run_laws.worker
  | Not_held_here

let claim key =
  with_rows (fun () ->
    match Request_table.find_opt rows key with
    | None -> Not_held_here
    | Some { settling = true; _ } | Some { worker = Background_run_laws.Working; _ } ->
      Taken
    | Some ({ worker = Background_run_laws.(No_worker | Ended_here _); _ } as row) ->
      Request_table.replace rows key { row with settling = true };
      Held_here (row.opened, row.worker))
;;

let give_back key = change_row key (fun row -> { row with settling = false })

let opened_here key =
  with_rows (fun () ->
    Option.map (fun row -> row.opened) (Request_table.find_opt rows key))
;;

let held_here keys = with_rows (fun () -> List.filter (Request_table.mem rows) keys)
