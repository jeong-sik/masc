(** Size-refusal classification shared by Keeper lanes, and the same-lane
    history retry used by official clients. Capacities are bytes. *)

val default_shrink_capacity : capacity:int -> int
(** The shared provider-oracle target for one ordinary shrink step. The
    runtime-specific caller may clamp this target further to structural
    message boundaries. *)

module Observation : sig
  type t = private
    { next_capacity_bytes : int option
    ; floor_capacity_bytes : int option
    }
  (** The next structural target and floor from the same provider attempt. *)

  val empty : t
  (** A minimal-anchor start has no smaller view. *)

  val resume : capacity:int -> t
  (** The remote session was resumed without transmitting local history. A
      halved target admits a fresh start even when local history is empty. *)

  val measure_transmitted_history :
    capacity:int ->
    unbounded_capacity:int ->
    measure_message_bytes:(Agent_core.Types.message -> int) ->
    Agent_core.Types.message list ->
    t
  (** Measure a start's transmitted history once. When the initial capacity
      is unbounded, the measured size supplies the starting point. *)

  val retry_capacity : capacity:int -> t -> int
  (** Choose the next target with its structural floor. If the observation
      offers no decrease, returning the current capacity ends the retry. *)
end

val retry :
  ?shrink_capacity:
    (capacity:int -> default_capacity:int -> int) ->
  ?final_shrink_capacity:(capacity:int -> int option) ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?on_memory_retry:(unit -> unit) ->
  starting_capacity:int ->
  same_run_retry_authorized:(unit -> bool) ->
  shrink_admits_history:(capacity:int -> bool) ->
  on_shrink_retry:
    (shrink_attempt:int ->
     previous_capacity:int ->
     capacity:int ->
     unit) ->
  attempt:(capacity:int -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** Provider-oracle retry policy of the official-client runtimes, whose seed history is limited by a
    prompt byte capacity. The Agent Core lane answers the same refusal by moving its
    carried front in its turn driver.
    After a typed window or request-body refusal and same-run effect
    authorization, memory reprojection is offered first. [Reprojected] retries at the same history
    capacity after [on_memory_retry] resets caller recovery state. [Unchanged]
    uses history shrinking. A callback error preserves the original refusal
    without retry. The default callback returns [Unchanged].
    [default_capacity] is the policy's ordinary halved value.
    A custom [shrink_capacity] can replace only exceptional starting values
    without copying the shared divisor. The attempt number is reported to
    [on_shrink_retry]. Retries end when no strictly smaller view exists. [final_shrink_capacity]
    names a measured structural floor. Once the ordinary target would reach
    or pass it, the floor itself is attempted, and its refusal ends the
    sequence. A custom value that does not strictly decrease
    [capacity] terminates the sequence without another provider attempt.

    [shrink_admits_history] answers whether a proposed capacity leaves room
    for any conversation history once the caller's non-history reserve is
    charged. A [false] verdict terminates the sequence with the failure in
    hand. A smaller capacity cannot make room for the same reserve. *)

(** Which typed refusal said the request outgrew what carries it. *)
type size_refusal =
  | Context_overflow  (** [ContextOverflow]. *)
  | Body_refused  (** [Request_body_refused_by_provider]. *)

val size_refusal : Agent_core.Error.t -> size_refusal option

val is_size_refusal : Agent_core.Error.t -> bool
(** Whether [error] is a typed provider size refusal ([ContextOverflow] or
    [Request_body_refused_by_provider]). *)
