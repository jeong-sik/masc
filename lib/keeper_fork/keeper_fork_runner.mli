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

type plan =
  | Wait_for_station
  | Proposal of Keeper_fork.draft
  | Authorized_effect of Keeper_fork.draft * (Store.row -> effect_result)
  | Failed of string

type io = { run : 'a. (unit -> 'a) -> 'a }

type hooks =
  { now : unit -> float
  ; io : io
  ; slots : keeper:string -> int
  ; active_trace : keeper:string -> string option
  ; capture : Store.row -> capture
  ; prepare : Store.row -> plan
  ; deliver : Store.row -> receipt:string -> (string, string) result
  ; observe : Store.row -> string option
  ; error : keeper:string option -> string -> unit
  }
(** [capture] reads the station outside intake and model capacity. Reads
    of the same Keeper are ordered so their conversation keys become
    known in ticket order. [Not_available] defers a read and
    [Wait_for_station] defers a model start until a readiness pulse.
    [prepare] can compute and read one branch's allowed input. It must not
    perform a write to a destination. [Authorized_effect] supplies a closure
    that revalidates the destination and issues exactly one scoped decision
    after the durable intent. [deliver] must return the identity the parent
    actually committed or previously accepted. [observe] returns evidence
    only when the destination no longer accepts the original effect.
    Observation is a server-owned read of the original request, including
    across lifetimes. It rechecks read authority and never delivers the
    previous owner's draft to a later lifetime. *)

type t

val start : sw:Eio.Switch.t -> Store.t -> hooks -> t
(** Invoke once for a workspace, after previous writers have exited. The
    server switch owns the supervisor. It must outlive tool invocations. *)
val signal : t -> unit
(** Request discovery after ordinary intake, cancellation or owner changes.
    These hints coalesce and do not retry a deferred station. *)
val pulse : t -> unit
(** Release deferred station reads on export readiness or maintenance. *)
val submit : t -> Keeper_fork.input -> (Store.admission, Store.error) result
val cancel : t -> Store.row -> (Store.row, Store.error) result
(** A committed request can be [Stopping] until its exact child exits. *)
val store : t -> Store.t
