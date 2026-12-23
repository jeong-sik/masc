(** What this server process holds: a row for each background run it has not
    settled, and the lane gates of each Keeper. One mutex guards all of it. *)
open Keeper_msg_async_types

module Request_key : sig
  type t =
    { base_path : string
    ; request_id : string
    }

  val equal : t -> t -> bool
  val hash : t -> int
end

module Request_table : Hashtbl.S with type key = Request_key.t

module Keeper_lane_key : sig
  type t =
    { base_path : string
    ; keeper_name : Keeper_id.Keeper_name.t
    }

  val equal : t -> t -> bool
  val hash : t -> int
end

module Keeper_lane_table : Hashtbl.S with type key = Keeper_lane_key.t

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
val keeper_submission_locks : lane_gate Keeper_lane_table.t
val keeper_persistence_locks : lane_gate Keeper_lane_table.t

(** {1 The rows}

    A run without a row has no worker in this process: that is [No_worker] of
    {!Background_run_laws.worker}. [settling] is true while one fiber settles
    the run. The changes below complete although the fiber was cancelled. *)

type row =
  { opened : opened record
  ; worker : ended Background_run_laws.worker
  ; settling : bool
  }

val rows : row Request_table.t

val with_rows : (unit -> 'a) -> 'a
(** Runs a function that reads or changes [rows], under [mu]. *)

val add_row : Request_key.t -> opened record -> bool
(** The row of a run whose worker is [Working]. [false] when the id has a
    row. *)

val drop_row : Request_key.t -> unit

val command_starts : Request_key.t -> opened record -> unit
(** The open record that was just saved. *)

val worker_ended : Request_key.t -> ended -> unit

type claim =
  | Taken  (** Its worker runs, or another fiber settles it. *)
  | Held_here of opened record * ended Background_run_laws.worker
      (** This fiber settles it, until {!give_back} or {!drop_row}. *)
  | Not_held_here

val claim : Request_key.t -> claim
val give_back : Request_key.t -> unit
val opened_here : Request_key.t -> opened record option
val held_here : Request_key.t list -> Request_key.t list
