(** One Keeper turn in the turn log: its [Opened] when the turn is taken up
    and its [Closed] on every way out
    (RFC librarian-call-only-proposes §5.2).

    {!around} is the only place that writes the two lines, so a turn that was
    opened in the log is closed in it exactly once however it ends: by
    returning, by raising, or by being cancelled. A line that cannot be
    written is counted ([TurnLogAppendFailures]) and the turn runs all the
    same. So is an end that finds the log no longer showing the turn open
    (its file was replaced under the turn): nothing is written then.

    A turn that completes on Agent Core closes its messages with its closing
    save ({!note_closing_save}). A turn whose Agent Core run saved in its
    middle ({!note_open_save}) and reached no closing save has the head's
    open messages closed by {!around} before its [Closed], so the line names
    them as the turn's own and the next turn's baseline lies after them.

    Three ends leave open messages where they are: a turn whose closing save
    was stale or failed, the turn of an operation that can resume from its
    checkpoint ({!note_resumable_operation}), and a turn that said no save.
    The last includes an official-client turn that stored the tool calls it
    rejected ({!Keeper_official_client_host.persist_pre_tool_rejects}).
    A recorded, completed client reply to a runtime retry can supply one
    closing save for the input the retry itself added ({!note_answered_retry}). *)

(** A turn taken up. It carries whether its [Opened] is in the log. *)
type t

(** Give the Memory writer a chance to open its store during preparation of
    an admitted fleet turn. This never waits for the writer or keeps its view.
    A request still has to read and validate the current view against its
    own history. A turn without an [Opened] line does nothing here. *)
val prepare_memory_read : t -> unit

(** What the store answered to the save that closes the turn. *)
type closing_save =
  | Saved
  | Saved_leaving_last_round_open
      (** The turn rolled over: the save closed its messages up to its last
          round, which stays open for the turn that continues it (RFC
          turn-rolls-over-when-one-turn-overflows-the-window, D3). *)
  | Stale (** The history already held a later turn: nothing was written. *)
  | Failed

(** Said by the turn at its closing save. A turn that ends before that save,
    or has none, says nothing. *)
val note_closing_save : t -> closing_save -> unit

(** Record the label for the closing write and return the very same
    checkpoint result to the response finalizer. A failed write
    still fails the turn. *)
val checkpoint_result :
  t -> rollover:bool -> ('history option, 'error) result -> ('history option, 'error) result

(** Said by the turn when a save in the middle of its Agent Core run was
    installed: the head now holds open messages of this turn. If the turn
    ends without a closing save, and its operation is not one that can resume
    ({!note_resumable_operation}), its end closes the head's open messages
    with one save ({!Keeper_turn_log_closing.close_open}) before its [Closed]
    is written. That save closes every open message of the head, as a turn's
    closing save does: those of this turn and any an earlier turn left.
    When that save fails the turn's [Closed] is labelled as a failed closing
    save, the failure is logged and counted ([TurnLogOpenCloseFailures]), and
    the messages stay open for the next save that closes.

    A turn that never says this leaves the head as it found it: what is open
    there is not the turn's. *)
val note_open_save : t -> unit

(** Said by the turn of an operation that can resume from its checkpoint: a
    chat operation, which is handed on after a failure that passes with time
    and picked up by the process
    that starts next when this one stops (RFC
    restart-resumes-running-chat-operations 4.3). Whichever way such a turn
    ends, its end leaves what it saved open: the turn that resumes opens
    after its input and may add no message, so a request that starts at the
    turn boundary carries that input only while the input is open. When the
    process goes away in the middle of such a turn, the next process start
    leaves the messages open in its place ({!Keeper_turn_log_process_start}).
    A lane that restarts its cycle starts a new turn with a new input and
    says nothing here. *)
val note_resumable_operation : t -> unit

val note_settled_client : t -> unit
(** The turn's settled official-client session was recorded in the
    client-turn ledger, so its answer remains available to the bridge. *)

val note_answered_retry : t -> Keeper_checkpoint_ref.t -> unit
(** Pass the reference produced when this runtime retry appended its
    recovery instruction, only for its final visible reply. Without a
    recorded client session, a successful turn exit and exactly that
    single open input, the turn makes no extra save. *)

(** How the turn's body ended. *)
type exit =
  | Returned_ok
  | Returned_error
  | Raised
  | Cancelled (** The run was interrupted by the owner, operator or a fiber cancellation. *)

(** The label of the turn's [Closed]. A cancelled turn is [Cancelled] whatever
    its save did. Otherwise a closing save that failed or was stale names the
    turn, and only then the way the body ended. A body that returned ok after
    a save that left its last round open is [Rolled_over]; one that returned
    an error or raised after it is [Errored]. *)
val ending : exit -> closing_save option -> Keeper_turn_log_writer.ending

(** Capture the Task a turn ran for, as the turn log keeps it. A Goal is kept as
    the text of its phase and criterion, encoded by the Goal's own encoders. *)
val task_evidence
  :  config:Workspace.config
  -> (Keeper_id.Task_id.t option, string) result
  -> Keeper_turn_log.task_evidence

(** One entry of the Keeper's event queue as the turn log keeps it: its id
    and the names it carries. Every kind of entry has a line type of its
    own. *)
val stimulus : Keeper_event_queue.stimulus -> Keeper_turn_log.stimulus

(** [around ~place ~turn_ref ~runtime ~task ~stimuli ~succeeded body] writes
    the turn's [Opened], runs [body], and writes its [Closed] before the answer or the
    exception leaves. [succeeded] says whether a returned answer is a turn
    that completed. The one caller passes "the settlement's result is [Ok]",
    so [Completed] also labels a turn that settled without an error and has
    more to do (held at a gate, deferred to another runtime).

    The [Closed] is written even when the turn's fiber is cancelled, and so
    is the save that closes what the turn left open. Nothing the save or the
    write does replaces the body's answer or its exception. *)
val around
  :  place:Keeper_turn_log_recorder.place
  -> turn_ref:Ids.Turn_ref.t
  -> runtime:string
  -> task:Keeper_turn_log.task_evidence
  -> stimuli:Keeper_turn_log.stimulus list
  -> succeeded:('a -> bool)
  -> (t -> 'a)
  -> 'a
