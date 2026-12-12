(** Keeper_types — health, continuity, and context types.

    This module owns only the types that cannot live closer to their
    consumer without creating circular dependencies. *)

(** Fiber-level health for keeper supervisor monitoring.
    Defined here (not in Keeper_supervisor) to avoid circular
    dependencies between keeper_status_runtime and the keeper supervisor. *)
type fiber_health =
  | Fiber_alive (** Fiber running, promise unresolved *)
  | Fiber_zombie (** Registry entry exists but fiber terminated *)
  | Fiber_unknown (** Not in supervised registry *)

(** Keeper-level health, a projection of the registry phase and the turn
    history. Serialized to string at JSON boundaries only. Defined here (not
    in Keeper_status_runtime) so operator_control_snapshot can parse JSON
    into the same type. *)
type keeper_health =
  | KH_healthy (** Phase Running and at least one turn recorded *)
  | KH_idle (** Phase Running, no turn recorded yet *)
  | KH_failing (** Phase Running with a turn or heartbeat failure observation *)
  | KH_offline (** Keepalive not running: the phase admits no turn *)
  | KH_unknown (** Diagnostic health word absent or not in the closed set *)

(** Per-tool usage entry for keeper tool tracking.
    Defined here so Keeper_registry can embed it without depending
    on Keeper_tools_agent_core (avoids module init order issues). *)
type tool_call_entry =
  { count : int
  ; successes : int
  ; deferred : int
  ; failures : int
  ; last_used_at : float
  }

(* ================================================================ *)
(* Working Context Types                                             *)
(* ================================================================ *)

type working_context =
  { checkpoint : Agent_core.Checkpoint.t
  ; first_message : int
  }

type session_context =
  { session_id : string
  ; session_dir : string
  }
