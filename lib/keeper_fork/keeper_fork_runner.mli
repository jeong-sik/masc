(** One supervisor under the server's exclusive workspace lease. All of its
    children finish before the supervisor releases ownership. Pulses are
    thread safe. They carry no execution authority. *)
module Store = Keeper_fork_store

type effect_result =
  | Confirmed of string
  | Not_applied of string
  | Unconfirmed of string

type capture =
  | Question of Keeper_fork.invitation * string
  | Not_available
  | Refusal of string

type failure =
  | Revalidate_before_model
  | Station_unavailable
  | Reservation_released
  | Reservation_unavailable of string
  | Rejected of string
(** Preserve the exact decision at admission. A changed owner or station
    requires a fresh check. A transient station outage releases the slot
    and waits for a station or maintenance signal. Recovery from a journal read failure can
    reopen a ticket once between maintenance pulses. A model refusal,
    missing consent or cleanup failure stays final. *)

val request_guard : (unit -> (unit, 'error) result) -> (unit -> (unit, 'error) result)
(** Create one guard for all attempts of a single isolated walk. The first
    refusal persists. An interrupted observation neither grants a send nor
    prevents the next attempt from checking. *)

type plan =
  | Proposal of Keeper_fork.draft
  | Authorized_effect of Keeper_fork.draft * (Store.row -> effect_result)
  | Failed of failure

type preflight = Wait_for_station | Prepared of (Store.row -> plan)

type io = { run : 'a. (unit -> 'a) -> 'a }

type owner = { trace : string; uid : string option; current : unit -> bool }
(** [current] is a non-yielding check of the captured, uninterrupted
    lifecycle generation, not merely equality of trace IDs. *)

type hooks =
  { now : unit -> float
  ; io : io
  ; slots : keeper:string -> int
  ; active_owner : keeper:string -> owner option
  ; capture : Store.row -> capture
  ; panel : owner:owner -> same_station:(unit -> bool) -> Store.row -> preflight
  ; prepare : owner:owner -> Store.row -> plan
  ; deliver : Store.row -> receipt:string -> (string, string) result
  ; observe : Store.row -> string option
  ; error : keeper:string option -> string -> unit
  }
(** [capture] reads the station outside intake and model capacity. Reads
    of the same installation resolve conversation keys in ticket order.
    [panel] verifies an already sealed question before any slot is claimed.
    [Not_available] and [Wait_for_station] wait for a readiness pulse.
    [Prepared] returns the computation bound to that exact waiting row.
    [prepare] computes a private thought or a channel reply. Neither computation may perform
    a write to a destination. [Authorized_effect] supplies a closure
    that revalidates the destination and issues exactly one scoped decision
    after the durable intent. [deliver] returns the identity that the parent
    queue or the original conversation transcript actually committed or
    previously accepted. The first outstanding settlement for each such
    destination must finish before another can be handed to it. [observe] returns evidence
    only when the destination no longer accepts the original effect.
    Observation is a server-owned read of the original request, including
    across lifetimes. It rechecks read authority and never delivers the
    previous owner's draft to a later lifetime. *)

type t

val start : ?changed:(keeper:string -> unit) -> ?released:(keeper:string -> unit) -> ?sleep:(float -> unit) -> ?monotonic_ns:(unit -> int64) -> sw:Eio.Switch.t -> Store.t -> hooks -> t
(** [changed] is a non-yielding invalidation after a committed write.
    [released] wakes ordinary work after a confirmed handoff or
    the exit of a prior owner’s writer. A held room remains blocked.
    A failed notification cannot change delivery or reservation ownership.
    Invoke once for a workspace, after previous writers have exited. The
    server switch owns the supervisor. It must outlive tool invocations.
    [sleep] and [monotonic_ns] must use the same elapsed time scale.
    They govern only a displaced question's priority, never the lifetime
    of the worker or its RPC. *)
val signal : t -> unit
(** Request discovery after ordinary intake, cancellation or owner changes.
    These hints coalesce and do not retry a deferred station. *)
val station_changed : t -> installation:string -> unit
(** Invalidate only reads bound to this installation's previous inventory. *)
val pulse : t -> unit
(** Retry deferred reads on maintenance without invalidating other reads. *)
val submit : t -> Keeper_fork.input -> (Store.admission, Store.error) result
val cancel : t -> Store.row -> (Store.row, Store.error) result
(** A committed request can be [Stopping] until its exact child exits. *)
val store : t -> Store.t
