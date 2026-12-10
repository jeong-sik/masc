(** What publishes to the patchbay: one constructor per kind of event
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.2).

    An observer names what happened with a constructor of {!t}, and
    {!envelope} builds the envelope the engine routes. {!produces} reads the
    same constructors, so a jack it reports is a jack some event rings.

    The engine's own signals are not producers here: the [Patch_stalled] a
    blocked cable sends, the [Barrier_released] a Join sends, and what a Gate
    or a Switch passes on. {!produces} is [false] for [out.stalled] and for a
    utility's ports. *)

(** Where a Task went. [Created] is a new Task in the backlog, with the Goal
    it was linked to, and [Submitted] is the move into verification. *)
type task_move =
  | Created of { goal_id : string option }
  | Submitted
  | Transitioned of Patchbay_signal.task_transition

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
    carries. [event_id] is the observer's: a process counter for a Task move,
    a verdict, a tool call or a closed turn, and a digest of the commit or the
    request for an add-on, so an add-on signal sent again keeps its id, and
    the ledger row's id for a Goal. *)
type t =
  | Task_moved of {
      event_id : string;
      task_id : string;
      move : task_move;
      revision_digest : string;
          (** Of what the move says: its action and its details, without the
              fields that change on every write and without where the Task
              came from. The same submission made again, after a rejection or
              in place of one still waiting, has the same digest. A claim's
              details name the Keeper that claims. *)
      actor : string option;
          (** The agent that created or moved the Task. With none, the
              event is heard only at [domain:tasks]. *)
    }
      (** From [domain:tasks], with one [task] pointer whose revision is
          [revision_digest]. A Task created under a Goal also carries a
          [goal] pointer at that Goal, with the same revision. *)
  | Verdict_given of {
      event_id : string;
      task_id : string;
      verification_id : string;
      verdict : Patchbay_signal.verdict;
      producer : string option;
          (** The Keeper whose work was judged, when known. Blank strings are
              normalized to [None]. *)
      actor : string option;  (** The verification run or the operator. *)
    }
      (** From [domain:verifier], with a [task] pointer at the verification
          and a [verification] pointer at the verdict. *)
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
  | Addon_output_committed of {
      event_id : string;
      run_id : string;
      installation_id : string;
      output_id : string;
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
    }
      (** From [addon:<run_id>/<installation_id>] on
          [out.action_completed:<action_id>]. *)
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

val envelope : t -> (Patchbay_signal.trigger_envelope, string) result
(** The envelope the engine routes for an event. [Error] when the event names
    a blank actor, or a closed turn a blank Keeper: the engine compares and
    remembers per sender, and a blank name is no sender it could hold. The
    caller logs the refusal and routes nothing. No actor at all is [None],
    not blank. *)

val produces : Patchbay_first_class.out_jack -> bool
(** Whether some constructor rings [jack] through {!Patchbay_signal.heard_at}
    and {!Patchbay_signal.out_port_matches_fact}. That is the match
    {!Patchbay_engine.step_trigger} makes before a cable's filter and gate.
    The answer is the same for every name, except that an add-on's output or
    action port rings only for its own id. A jack the grammar refuses is not
    produced. *)
