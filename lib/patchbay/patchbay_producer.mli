(** What publishes to the patchbay: one constructor per kind of event
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.2).

    An observer names what happened with a constructor of {!t}, and
    {!envelope} builds the envelope the engine routes. {!produces} reads the
    same constructors, so a jack it reports is a jack some event rings.

    The engine's own signals are not producers here: the [Patch_stalled] a
    blocked cable sends, the [Barrier_released] a Join sends, and what a Gate
    or a Switch passes on. {!produces} is [false] for [out.stalled] and for a
    utility's ports. *)

(** Where a Task went. [Submitted] is the move into verification. *)
type task_move =
  | Submitted
  | Transitioned of Patchbay_signal.task_transition

(** How a tool call settled. A deferred call has not settled and publishes
    nothing. *)
type tool_outcome =
  | Succeeded
  | Failed

(** Each constructor fixes the module an event comes from and the fact it
    carries. [event_id] is the observer's: a process counter for a Task move,
    a verdict, a tool call or a closed turn, and a digest of the commit or the
    request for an add-on, so an add-on signal sent again keeps its id. *)
type t =
  | Task_moved of {
      event_id : string;
      task_id : string;
      move : task_move;
      actor : string option;  (** The agent that moved the Task. *)
    }
      (** From [domain:tasks], with one [task] pointer whose revision is
          [event_id]. Each move is a new revision, so only the same event
          read again repeats a held value; whether a loop of moves made
          progress is the loop guard's to judge, as for a Goal. *)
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

val envelope : t -> Patchbay_signal.trigger_envelope

val produces : Patchbay_first_class.out_jack -> bool
(** Whether some constructor rings [jack] through {!Patchbay_signal.heard_at}
    and {!Patchbay_signal.out_port_matches_fact}. That is the match
    {!Patchbay_engine.step_trigger} makes before a cable's filter and gate.
    The answer is the same for every name, except that an add-on's output or
    action port rings only for its own id. A jack the grammar refuses is not
    produced. *)
