(** What publishes to the patchbay: one constructor per kind of event
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.2).

    An observer names what happened with a constructor of {!t}, and
    {!envelope} builds the envelope the engine routes. {!produces} reads the
    same constructors, so a jack it reports is a jack some event rings.

    The engine's own signals are not producers here: the [Patch_stalled] a
    blocked cable sends, the [Barrier_released] a Join sends, and what a Gate
    or a Switch passes on. {!produces} is [false] for [out.stalled] and for a
    utility's ports. *)

(** Where a Task went. [Created] is a new Task in the backlog, and
    [Submitted] is the move into verification. *)
type task_move =
  | Created
  | Submitted
  | Transitioned of Patchbay_signal.task_transition

val task_move_of_action : Patchbay_task_input.Action.t -> task_move
val task_voice : task_move -> Patchbay_first_class.module_addr * Patchbay_signal.trigger_fact

(** How a tool call settled. A deferred call has not settled and publishes
    nothing. *)
type tool_outcome =
  | Succeeded
  | Failed

(** What a Goal ledger row says happened to its Goal: the Goal moved to a
    phase, or a review of its criterion ended. [Patchbay_goal_source] reads
    rows into this same type. *)
type goal_move =
  | Phase_moved of Patchbay_signal.goal_phase
      (** Rings [out.phase_changed] and the port of the phase moved to. *)
  | Criterion_reviewed  (** Rings [out.criterion_reviewed]. *)

(** Each constructor fixes the module an event comes from and the fact it
    carries. The backlog retains the original occurrence for a Task creation
    or move. A verdict uses the verification ID, a closed turn its turn
    reference when available, an add-on its commit or request digest, and
    a Goal the ledger row's ID. *)
type t =
  | Task_moved of {
      event_id : string;
      task_id : string;
      move : task_move;
      goal_ids : string list;
          (** The Goals the Task was linked to at the move. A
              creation names the Goal it was created under. *)
      revision_digest : string;
          (** Of the move: its action and its details without the fields
              that change on every write. *)
      actor : string option;
          (** The agent that created or moved the Task. With none, the
              event is heard only at [domain:tasks]. *)
    }
      (** From [domain:tasks], with one [task] pointer and one [goal] pointer
          per Goal in [goal_ids], all with the move's revision. *)
  | Verdict_given of {
      event_id : string;
      task_id : string;
      verification_id : string;
      verdict : Patchbay_signal.verdict;
      goal_ids : string list;
          (** The Goals the Task was linked to at the verdict. *)
      producer : string option;
          (** The Keeper whose work was judged, when known. Blank strings are
              normalized to [None]. *)
      actor : string option;  (** The verification run or the operator. *)
    }
      (** From [domain:verifier], with a [task] pointer at the verification,
          a [verification] pointer at the verdict, and one [goal] pointer per
          Goal in [goal_ids]. The [task] and [goal] pointers take the
          verification id as their revision. *)
  | Tool_settled of {
      event_id : string;
      tool_name : string;
      outcome : tool_outcome;
      actor : string option;  (** The Keeper whose turn called the tool. *)
    }
      (** From [tool:<tool_name>], with no pointer. *)
  | Keeper_turn_closed of {
      event_id : string;
      keeper_name : string;
    }
      (** From [keeper:<keeper_name>], with no pointer. The Keeper is the
          actor. *)
  | Schedule_due of {
      schedule_id : string;
      occurrence_id : string;
      keeper_name : string;
      message : string;
    }
      (** From [schedule:<schedule_id>.out.tick], with the exact schedule
          occurrence as subject and payload reference. *)
  | Addon_output_committed of {
      event_id : string;
      run_id : string;
      installation_id : string;
      output_id : string;
      parents : Patchbay_signal.causal_root list option;
      output_ref : Patchbay_first_class.payload_ref;
          (** The [addon_output] pointer at the commit. Its id is the
              subject. *)
    }
      (** From [addon:<run_id>/<installation_id>] on [out.<output_id>]. *)
  | Addon_action_completed of {
      event_id : string;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;  (** The subject of the act it completes. *)
      output_ref : Patchbay_first_class.payload_ref;
          (** The [addon_output] pointer at the action's result. *)
      subject_ref : Patchbay_first_class.payload_ref option;
          (** The act's input event's [Patchbay_engine.subject_pointer], when
              it had one. The envelope carries it after [output_ref], so a
              Join keys the completion under the same typed work. *)
      parents : Patchbay_signal.causal_root list;
          (** The inputs retained by the native Act receipt before dispatch. *)
    }
      (** From [addon:<run_id>/<installation_id>] on
          [out.action_completed:<action_id>]. *)
  | Fusion_finished of {
      event_id : string; preset : Patchbay_first_class.slug; subject_key : string;
      result : Patchbay_signal.fusion_result; subject_ref : Patchbay_first_class.payload_ref option;
      output_ref : Patchbay_first_class.payload_ref; causes : Patchbay_signal.causal_root list;
    }
  | Group_all_idle of {
      event_id : string;
      group_id : Patchbay_first_class.slug;
    }
      (** From [group:<group_id>] on [out.all_idle] when no work-stealing item
          is drained, the group inbox is empty, and every member is idle. *)
  | Goal_recorded of {
      event_id : string;  (** The ledger row's own id. *)
      goal_id : string;
      move : goal_move;
      revision_digest : string;
          (** The [Goal_ref.revision_digest] of the Goal after the row. *)
      actor : string option;
          (** The Keeper whose own act the row records. [None] for a person,
              a service, a verification run or a criterion review. *)
    }
      (** From [goal:<goal_id>], with one [goal] pointer, and heard at
          [domain:goals] too. One row of [goal_events.jsonl] is one event. *)

val envelope : t -> Patchbay_signal.trigger_envelope

val task_event :
  event_id:string -> task_id:string -> work:Patchbay_task_input.work ->
  goal_ids:string list -> revision_digest:string -> actor:string option -> Patchbay_signal.trigger_envelope
(** Reconstitute the committed Task fact without consulting a later Task revision. *)

val produces : Patchbay_first_class.out_jack -> bool
(** Whether some constructor rings [jack] through {!Patchbay_signal.heard_at}
    and {!Patchbay_signal.out_port_matches_fact}. That is the match
    {!Patchbay_engine.step_trigger} makes before a cable's filter and gate.
    The answer is the same for every name, except that an add-on's output or
    action port rings only for its own id. A jack the grammar refuses is not
    produced. *)

val has_runtime_source :
  ?utilities:(Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list ->
  Patchbay_first_class.out_jack ->
  bool
(** Whether [jack] can be rung at runtime by a producer ({!produces}), by the
    engine's stall notice ([out.stalled]), or by a declared utility
    ([out.fire], [out.branch:<name>]). A jack refused by
    {!Patchbay_first_class.validate_out_jack} returns [false]. *)
