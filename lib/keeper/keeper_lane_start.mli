(** The start of one registered lane, installed before any waiting chat
    request is woken. Both turn paths see the same Add-on wait. *)

type reason =
  | Individual_start  (** A creation, resume or supervised restart. *)
  | Server_start  (** The server is bringing up the Keepers and Add-ons together. *)

type ticks

type t =
  | At_launch
  | At_next_tick of ticks

val at_next_tick : now:float -> tick_after:(float -> float) -> t
(** Project the first and second ticks on the monotonic clock once, at
    registration. The second bounds the wait even if no heartbeat runs. *)

val until_first_tick : ticks -> float
(** Seconds remaining, zero once due. *)

val waiting_for_addons : t -> bool
(** Whether this start still needs a readiness check. *)

type readiness =
  | Open
  | Wait of float
  | Expired

val check : t -> still_starting:(unit -> bool) -> readiness
(** [Wait seconds] is the remaining budget. Only the first caller to give up
    the wait sees [Expired]. Once open, later changes to the workers do not
    hold up turns. [At_launch] never checks the workers. *)
