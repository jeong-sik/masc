(** Why a Keeper's status asks for an operator, decided by
    {!Keeper_status_bridge.attention_of_reading}. Each reason has one first
    action. *)

type t =
  | Approval_queue_unavailable
      (** The workspace approval queue could not be read. *)
  | Turn_read_failure
  | Invalid_turn_verdict
  | Approval_pending  (** An approval for this Keeper is waiting. *)
  | Paused_on_blocker  (** Paused while a runtime blocker is recorded. *)
  | Runtime_attempts_exhausted
  | Provider_runtime_error
  | Effect_review_required
  | Fiber_unresolved
  | Sandbox_lane_failed
      (** The Keeper's execution lane did not deliver its last probe or
          request, so every Execute fails while its turns keep completing. *)
  | Runtime_blocked
      (** Any other runtime blocker class. *)
  | Paused  (** Paused with no runtime blocker. *)
  | Keepalive_stopped
      (** Not paused, no blocker, and the keepalive is not running. *)

val to_wire : t -> string
(** The [attention_reason] field of the status JSON. [Paused_on_blocker] and
    [Paused] both write ["paused"]; {!next_human_action} tells them apart. *)

val inspect_runtime_trust : string
(** Inspect the evidence when no specific current action is available. *)

val next_human_action : t -> string
(** The [next_human_action] field of the status JSON. *)
