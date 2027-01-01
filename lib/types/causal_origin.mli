(** Closed causal origin of a Keeper turn or durable handoff.

    Every constructor names a concrete MASC runtime trigger rather than a
    free-form string tag. Optional [origin_turn_ref] fields carry the upstream
    {!Ids.Turn_ref.t} across delegation, Patchbay passage, and verification
    boundaries so durable ledgers preserve causal lineage without in-process
    state. *)

(** Closed classification of non-specialized Keeper event-queue wakes. *)
type event_wake_kind =
  | Board_signal
  | Board_attention
  | Bootstrap
  | Tool_result_ready
  | Connector_attention
  | Hitl_resolved
  | Ask_answered
  | Task_cancelled
  | Workspace_message
  | Fork_completed
  | Check_run_finished

val all_event_wake_kinds : event_wake_kind list
val equal_event_wake_kind : event_wake_kind -> event_wake_kind -> bool
val event_wake_kind_to_string : event_wake_kind -> string
val event_wake_kind_of_string : string -> (event_wake_kind, string) result

type t =
  | Direct_message of
      { channel : string
      ; operation_id : string option
      }
      (** Direct operator, connector, or agent-session chat request. *)
  | Delegated_turn of
      { parent_keeper : string
      ; origin_turn_ref : Ids.Turn_ref.t option
      ; operation_id : string option
      }
      (** Delegated or messaged from another Keeper's running turn. *)
  | Patchbay_passage of
      { event_id : string
      ; patch_id : string option
      ; cable_id : string option
      ; origin_turn_ref : Ids.Turn_ref.t option
      }
      (** Triggered by an event delivered through a Patchbay cable/passage. *)
  | Scheduled of
      { schedule_id : string
      ; occurrence_id : string option
      }
      (** Triggered by a due schedule occurrence. [occurrence_id] is [None]
          when the wake carries no nonblank occurrence identifier. *)
  | Verification_followup of
      { task_id : string
      ; verification_id : string
      ; origin_turn_ref : Ids.Turn_ref.t option
      }
      (** Triggered by a completion-authority approval or rejection verdict. *)
  | Delegate_completion of
      { child_keeper : string
      ; operation_id : string
      }
      (** Triggered when a delegated child Keeper turn finished and woke its asker. *)
  | Event_wake of
      { wake_kind : event_wake_kind
      ; event_id : string
      }
      (** Triggered by another typed Keeper event-queue stimulus. *)
  | Autonomous_cadence
      (** Opened by the Keeper's own proactive cadence with no external trigger row. *)

val equal : t -> t -> bool

val kind_to_string : t -> string
(** Stable closed wire tag for the top-level constructor. *)

val origin_turn_ref : t -> Ids.Turn_ref.t option
(** The upstream {!Ids.Turn_ref.t} carried by this causal origin, if any. *)

val to_yojson : t -> Yojson.Safe.t
(** Canonical JSON object omitting absent optional fields. *)

val of_yojson : Yojson.Safe.t -> (t, string) result
(** Strict decoder: rejects unknown or duplicate fields, blank required
    identifiers, unknown [kind] tags, and malformed [origin_turn_ref] values. *)
