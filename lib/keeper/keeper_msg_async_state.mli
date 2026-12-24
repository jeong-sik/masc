(** The process-local tables of [Keeper_msg_async].

    The functions taken over from [Keeper_msg_async_record] keep their names
    here. [Request_key], [Store_transition_key] and [Keeper_lane_key] are the
    keys of the tables that follow: the pending entries, the reserved request
    ids and the lock registries. [mu] is the one mutex that the code of
    [Keeper_msg_async] takes around changes to these tables.
    [Keeper_msg_async] includes this module. *)
open Keeper_msg_async_types

val same_entry_record : entry -> entry -> bool

val status_to_string : request_status -> string

val access_rejection_to_json : access_rejection -> Yojson.Safe.t

val submit_error_to_json : submit_error -> Yojson.Safe.t

val submit_outcome_to_json : submit_outcome -> Yojson.Safe.t

module Request_key :
  sig
    type t = {
      base_path : string;
      submitted_by : string;
      request_id : string;
    }
    val equal : t -> t -> bool
    val hash : t -> int
  end

module Request_table : Hashtbl.S with type key = Request_key.t

module Store_transition_key :
  sig
    type t = { base_path : string; request_id : string; }
    val equal : t -> t -> bool
    val hash : t -> int
  end

module Store_transition_table : Hashtbl.S with type key = Store_transition_key.t

module Keeper_lane_key :
  sig
    type t = { base_path : string; keeper_name : Keeper_id.Keeper_name.t; }
    val equal : t -> t -> bool
    val hash : t -> int
  end

module Keeper_lane_table : Hashtbl.S with type key = Keeper_lane_key.t

type store_transition_lock =
  { mutex : Eio.Mutex.t
  ; mutable users : int
  }

(** Per-Keeper lane gate, deliberately distinct from [store_transition_lock].
    The gate is an [Eio.Semaphore] with one token so admission can be bounded
    by a deadline: [Eio.Semaphore.acquire] is cancellation-safe (a cancelled
    waiter returns its token via the [Sem_state] handoff protocol) and resumes
    waiters FIFO. [Eio.Mutex.lock] offers no bounded wait at all, which is how
    a hung durable write used to leak the lane permanently and hang every
    later submit for that keeper (#25398). *)
type lane_waiter =
  { mutable granted : bool
  ; mutable cancelled : bool
  ; wake : unit Eio.Promise.u
  }

type lane_gate =
  { gate_mu : Stdlib.Mutex.t
  ; mutable held : bool
  ; waiters : lane_waiter Queue.t
  ; mutable users : int
  }

val mu : Eio.Mutex.t

val pending : entry Request_table.t

val transition_locks : Eio.Mutex.t Request_table.t

val store_transition_locks : store_transition_lock Store_transition_table.t

val reserved_request_ids : unit Store_transition_table.t

val keeper_submission_locks : lane_gate Keeper_lane_table.t

val keeper_persistence_locks : lane_gate Keeper_lane_table.t
