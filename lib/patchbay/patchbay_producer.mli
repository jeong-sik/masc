(** Each constructor names a kind of event published to the patchbay.

    An observer names what happened with a constructor of {!t}, and
    {!envelope} builds the envelope the engine routes. {!produces} reads the
    same constructors, so a jack it reports is a jack some event rings.

    What a Gate or a Switch passes on is the engine's own and is no producer
    here. {!produces} is [false] for a utility's ports. *)

(** Where a Task went. [Created] is a new Task in the backlog, and
    [Submitted] is the move into verification, with its ID when recorded. *)
type task_move =
  | Created
  | Submitted of string option
  | Transitioned of Patchbay_signal.task_transition

val task_voice : task_move -> Patchbay_first_class.module_addr * Patchbay_signal.trigger_fact

(** The Goals a Task is linked to, as the observer of its move or of its
    verdict read them. *)
type task_goals =
  | Goals_linked of string list
      (** Every Goal the Task is linked to; [[]] when it has none. A creation
          names the Goal it linked the Task to. A later move and a verdict
          name what the link registry holds when they are told. *)
  | Goals_unread
      (** The link registry was not read. The event carries no Goal pointer,
          and {!goal_links} says so. *)

(** How a tool call settled. A deferred call has not settled and publishes
    nothing. *)
type tool_outcome =
  | Succeeded
  | Failed

(** What a Goal ledger row says happened to its Goal: the Goal moved to a
    phase, its criterion was reviewed or its measurement changed. [Patchbay_goal_source] reads
    rows into this same type. *)
type goal_move =
  | Phase_moved of Patchbay_signal.goal_phase
      (** Rings [out.phase_changed] and the port of the phase moved to. *)
  | Criterion_reviewed  (** Rings [out.criterion_reviewed]. *)
  | Measured  (** Rings [out.measured] when the reading or its evidence changes. *)

(** What happened to one Board post: it was written, a comment was added
    under it, or it got an upvote. *)
type board_move =
  | Post_published
  | Comment_published of { comment_id : string }
  | Post_upvoted of { voter : string }  (** Who voted. *)

(** How a deliberation a cable started ended. *)
type panel_ending =
  | Settled
      (** The selected answer, comparison or collection reached [out.settled].
          The content of a decision does not determine this port. *)
  | Degraded
      (** The selected output was unavailable. Setup errors, blocked inputs
          and interrupted runs reach [out.degraded]. *)

(** A run of a group's check that ended with a verdict, without one, or past
    its time limit. *)
type check_finish = {
  run_id : string;
  group : Patchbay_first_class.slug;  (** The group that defines the check. *)
  check : Patchbay_first_class.slug;  (** The definition's name in it. *)
  keeper_name : string;  (** The Keeper that started the run. *)
  task_id : string;  (** The Task the run checked work for. *)
  ending : Keeper_check_ending.t;
  revision_digest : string;
      (** Of the run and how it ended ([Keeper_check_run_record.ending_digest]). *)
}

(** Each constructor fixes the module an event comes from and the fact it
    carries. [event_id] is the observer's: a process counter for a Task move,
    a verdict, a tool call, a closed turn or a Board move, and a digest of the
    commit or the request for an add-on or a panel run, so a signal sent
    again keeps its id, and the ledger row's id for a Goal. An approval's
    moment and a check run's end have no [event_id] field: {!envelope} makes
    it. *)
type t =
  | Task_moved of {
      event_id : string;
      task_id : string;
      move : task_move;
      goals : task_goals;
          (** The Goals the Task is linked to when the move is heard. A
              creation names the Goal it was created under. *)
      revision_digest : string;
          (** Of the move: its action and its details without the fields
              that change on every write. *)
      actor : string option;
          (** The agent that created or moved the Task. With none, the
              event is heard only at [domain:tasks]. *)
    }
      (** From [domain:tasks], with one [task] pointer and one [goal] pointer
          per Goal of [goals], all with the move's revision. *)
  | Verdict_given of {
      event_id : string;
      task_id : string;
      verification_id : string;
      verdict : Patchbay_signal.verdict;
      flaw_progress : Patchbay_signal.Flaw_progress.t option;
          (** [Some] only on a rejection that named flaws: the progress its
              commit computed. *)
      goals : task_goals;
          (** The Goals the Task is linked to when the verdict is heard. *)
      producer : string option;
          (** The Keeper whose work was judged, when known. Blank strings are
              normalized to [None]. *)
      actor : string option;  (** The verification run or the operator. *)
    }
      (** From [domain:verifier], with a [task] pointer at the verification,
          a [verification] pointer at the verdict, and one [goal] pointer per
          Goal of [goals]. The [task] and [goal] pointers take the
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
  | Approval_moved of {
      approval_id : string;  (** The request's id in the approval queue. *)
      keeper_name : string;  (** The Keeper whose call waits. *)
      tool_name : string;
          (** The name the approval request carries for the call
              ({!Patchbay_signal.trigger_fact}'s [Approval]). *)
      moment : Patchbay_signal.approval_moment;
      task : (string * task_goals) option;
          (** The Task the request names and the Goals it is linked to;
              [None] when the request names no Task. *)
    }
      (** From [keeper:<keeper_name>], heard at that Keeper's groups too. The
          Keeper is the actor and the request is the subject. The event's id
          is made of [approval_id] and [moment] alone, so it is the same
          before and after a restart. It carries a [task] pointer and one [goal]
          pointer at each Goal of the Task, all with the event's id as their
          revision; without a Task it carries no pointer. The tool's input is
          not carried. *)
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
      output_ref : Patchbay_first_class.payload_ref;
          (** The [addon_output] pointer at the commit. Its id is the
              subject. *)
    }
      (** From [addon:<run_id>/<installation_id>] on [out.<output_id>]. *)
  | Addon_exact_requested of {
      event_id : string;
      run_id : string;
      installation_id : string;
      output_id : string;
      request_id : string;  (** The subject. *)
      request_ref : Patchbay_first_class.payload_ref;
          (** The [exact_request] pointer at the retained request. *)
    }
      (** From [addon:<run_id>/<installation_id>] on
          [out.exact:<output_id>]. *)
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
      (** From [group:<group_id>] on [out.all_idle] when a member's turn ends
          with a member idle and none busy. *)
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
  | Board_moved of {
      event_id : string;
      board : Patchbay_first_class.slug option;
          (** The sub-board the post is in. [None] for a post in none, or in
              one whose name is no patchbay slug. *)
      post_id : string;
      move : board_move;
      actor : string option;
          (** Who wrote the post or the comment, or who voted. *)
    }
      (** From [board:<board>], heard at [domain:board] too; from
          [domain:board] alone when [board] is [None]. The post is the
          subject. The one [board_post] pointer names the post, the comment
          as [<post_id>#c:<comment_id>], or the upvote as
          [<post_id>#v:<voter>], with the event's id as its revision. Title
          and body are not carried: a receiver reads the post with its own
          access. *)
  | Panel_finished of {
      event_id : string;
      preset : Patchbay_first_class.slug;
      subject_key : string;
          (** The subject of the event that started the deliberation. *)
      ending : panel_ending;
      run_id : string;
      evidence_digest : string;
          (** The digest of the run's stored evidence file. *)
    }
      (** From [panel:<preset>], with one [panel_run] pointer: the run's
          id at the digest of its evidence. The host supplies the receipt's
          patch id to {!Patchbay_engine.step_panel_end}. *)
  | Walk_finished of {
      key : Patch_walk_key.t;
      subject_key : string;
          (** The subject of the event that started the walk. *)
      result : Patch_walk_receipt_record.walk_result;
          (** What the receipt of [key] settled with. The receipt store
              settles a receipt only with an answer of its own key
              ({!Patch_walk_receipt.settle}). *)
    }
      (** From [walk:<walk>] of [key], with the id
          {!Patch_walk_key.output_event_id}: the same id each time the
          receipt sends its result. An answer carries one [walk_result]
          pointer, the receipt's id at the digest of the stored answer; a
          block or a failure carries its code and no pointer. It names nobody
          who made it. Only {!Patchbay_engine.step_walk_end} routes it. *)
  | Check_finished of {
      finish : check_finish;
      goals : task_goals;
          (** The Goals the Task is linked to when the end is routed. *)
    }
      (** From [group:<group>], heard at the Keeper that started the run too,
          whichever group that Keeper is in now. The Task is the subject and
          the Keeper the actor. It carries a [task] pointer, a [check] pointer
          at the run and one [goal] pointer per Goal of [goals], all with the
          finish's digest. The event's id is made of the run's id, so it is the
          same each time the record sends it. *)

val envelope : t -> Patchbay_signal.trigger_envelope

(** A fresh example with no previous delivery. Tasks and checks can name
    a linked Goal. [For_work] identifies whose work the example concerns.
    [For_verdict] can name that producer on the workspace stream. Neither
    takes a Keeper as the authority that decided the verdict.
    [For_member] uses a group member's end of turn. Approval examples
    on a Keeper or a group can name a tool and a Goal linked to a
    fictitious Task. Omitting the Goal creates a request without a Task.
    A schedule needs its actual configured recipient. None runs a tool. *)
type example =
  | Fixed of t
  | For_task of (actor:string option -> goal:string option -> t)
  | For_verdict of (producer:string option -> goal:string option -> t)
  | For_work of (keeper_name:string -> goal:string option -> t)
  | For_goal of (goal_id:string -> t)
  | For_check of (keeper_name:string -> goal:string option -> t)
  | For_member of (keeper_name:string -> t)
  | For_approval of (tool_name:string option -> goal:string option -> t)
  | For_member_approval of
      (keeper_name:string -> tool_name:string option -> goal:string option -> t)
  | For_schedule of (keeper_name:string -> t)

val example : Patchbay_first_class.out_jack -> example option
(** Only a port with an unambiguous sample. Receipts, host-only jacks
    and utility outputs are never synthesized. *)

type example_input =
  | Fixed_input
  | Task_input
  | Verdict_input
  | Work_input
  | Goal_input
  | Check_input
  | Member_input
  | Approval_input
  | Member_approval_input

val all_of_example_input : example_input list
val example_input : example -> example_input
val example_input_name : example_input -> string
(** The input required by the same example used to rehearse a draft. *)

val of_task_work :
  event_id:string ->
  task_id:string ->
  work:Patchbay_task_input.work ->
  submission_verification_id:string option ->
  goals:task_goals ->
  revision_digest:string ->
  actor:string option ->
  t
(** A submission carries the verification ID committed with the move.
    A verdict uses [event_id] as its verification ID and names the producer
    from its outbox row. *)

val schedule_tick_event_id : occurrence_id:string -> string
(** The id of the {!Schedule_due} event of one occurrence. *)

val board_pointer_post_id : string -> string
(** The post a [board_post] pointer's id names: the id itself for a post,
    and the part before the comment or the voter for the other two
    ({!Board_moved}). *)

val goal_links : t -> Patchbay_signal.goal_links
(** [Goal_links_unread] for a Task move, a verdict or a check run's end whose
    [goals] is [Goals_unread], and for an approval's moment whose Task's are.
    Every other
    event read all it carries. The engine takes it beside the envelope
    ({!Patchbay_engine.step_trigger}). *)

type signal_filter =
  | Tool_name
  | Goal_id
  | Verdict_approved
  | Verdict_rejected

val all_of_signal_filter : signal_filter list

type signal_fields = {
  can_name_actor : bool;
      (** Whether a Keeper can be the event actor for [exclude_actor].
          A verdict can name the producer of the work separately. *)
  filters : signal_filter list;
  references : Patchbay_first_class.payload_ref_kind list;
}

val signal_cases : Patchbay_first_class.out_jack -> signal_fields list
(** Keep the fields of different events on one output separate. A filter can
    select which cases a utility forwards before their fields are combined.
    An empty list means no observer event, as on a host path. References
    are the valid [has_ref] choices, even when optional on a particular event.
    Availability of a specific installation is separate. Host paths use their
    own writer, channel and effect rules. Utility outputs forward their inputs. *)

val validate_graph : Patchbay_signal.graph_check
(** The graph check for reading and saving a patch. Group Goal filters
    require an actual event carrying a Goal on the selected source jack.
    Existing filters retain their stored port contracts. *)

type local_output =
  | Panel_all
  | Panel_settled
  | Panel_degraded
  | Walk_answered
  | Walk_blocked
  | Walk_failed

val all_of_local_output : local_output list

val local_signals : (local_output * signal_fields list) list
(** Outputs declared inside a patch, absent from the workspace's offered jacks.
    A draft can use these before a panel or a walk has an address on disk. *)

val produces :
  ?walks:Patchbay_first_class.slug list -> Patchbay_first_class.out_jack -> bool
(** Whether some constructor rings [jack] through {!Patchbay_signal.heard_at}
    and {!Patchbay_signal.out_port_matches_fact}. That is the match
    {!Patchbay_engine.step_trigger} makes before a cable's filter and gate.
    The answer is the same for every name, except that an add-on's output or
    action port rings only for its own id. A jack the grammar refuses is not
    produced, and so neither is the jack of a walk outside [walks], the walks
    the jack's patch declares (default none). *)

val has_runtime_source :
  ?utilities:(Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list ->
  ?walks:Patchbay_first_class.slug list ->
  Patchbay_first_class.out_jack ->
  bool
(** Whether [jack] can be rung at runtime by a producer ({!produces}) or by a
    declared utility ([out.fire], [out.branch:<name>]). A jack refused by
    {!Patchbay_first_class.validate_out_jack} returns [false]. *)
