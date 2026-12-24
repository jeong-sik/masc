open Keeper_msg_async_types

let same_entry_record = Keeper_msg_async_record.same_entry_record
let status_to_string = Keeper_msg_async_record.status_to_string
let access_rejection_to_json = Keeper_msg_async_record.access_rejection_to_json
let submit_error_to_json = Keeper_msg_async_record.submit_error_to_json
let submit_outcome_to_json = Keeper_msg_async_record.submit_outcome_to_json

module Request_key = struct
  type t =
    { base_path : string
    ; submitted_by : string
    ; request_id : string
    }

  let equal a b =
    String.equal a.base_path b.base_path
    && String.equal a.submitted_by b.submitted_by
    && String.equal a.request_id b.request_id
  ;;

  let hash key = Hashtbl.hash (key.base_path, key.submitted_by, key.request_id)
end

module Request_table = Hashtbl.Make (Request_key)

module Store_transition_key = struct
  type t =
    { base_path : string
    ; request_id : string
    }

  let equal a b =
    String.equal a.base_path b.base_path
    && String.equal a.request_id b.request_id
  ;;

  let hash key = Hashtbl.hash (key.base_path, key.request_id)
end

module Store_transition_table = Hashtbl.Make (Store_transition_key)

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

type store_transition_lock =
  { mutex : Eio.Mutex.t
  ; mutable users : int
  }

type lane_waiter =
  { mutable granted : bool
  ; mutable cancelled : bool
  ; wake : unit Eio.Promise.u
  }

(** Per-Keeper lane gate, deliberately distinct from [store_transition_lock].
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
let pending : entry Request_table.t = Request_table.create 16
let transition_locks : Eio.Mutex.t Request_table.t = Request_table.create 16
let store_transition_locks : store_transition_lock Store_transition_table.t =
  Store_transition_table.create 16
let reserved_request_ids : unit Store_transition_table.t =
  Store_transition_table.create 16
let keeper_submission_locks : lane_gate Keeper_lane_table.t =
  Keeper_lane_table.create 16
let keeper_persistence_locks : lane_gate Keeper_lane_table.t =
  Keeper_lane_table.create 16
