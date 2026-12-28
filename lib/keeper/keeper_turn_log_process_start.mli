(** The turn log's step of a process start
    (RFC librarian-call-only-proposes §5.2, the table).

    It runs once in a process, after checkpoint tail recovery and before any
    Keeper turn, for every persisted Keeper:

    - a Keeper with no turn log gets its [Log_started];
    - a Keeper whose last [Opened] is open gets the [Closed] its turn did not
      write, with [Process_exited].

    The messages that turn saved on its way are open in the head, and a line
    names closed messages only. The step does with them what the turn's own
    end would have done ({!Keeper_turn_log_turn.note_resumable_operation}):

    - the turn of a chat operation leaves them open, so its [Closed] names
      none of them. The operation goes on from its checkpoint, and the request
      of the turn that resumes it starts after the last unit's end: it holds
      the operation's input and the results of its tools;
    - for any other turn the step first closes the head's open messages with
      one save, and the [Closed] names them as that turn's own.

    When the log shows no open turn the head is left as it is: its open
    messages belong to the turn admitted next (a Keeper's first save, a
    paused turn that is continued).

    Nothing here keeps the process from starting. Messages that a save failed
    to close, or that the step left open because it could not learn whose turn
    it was, stay open until the next turn's closing save. A line that is not
    written is written by the next admission ([Close_missing]). All three are
    logged and counted. *)

module Recorder := Keeper_turn_log_recorder

(** What was done about the head's open messages. *)
type closing =
  | No_open_turn (** The log's last [Opened] is closed, or the log has none. *)
  | Left_open
  (** The log's last [Opened] is open and a chat operation was running. *)
  | Operation_unread of string
  (** The log's last [Opened] is open. Whether a chat operation was running is
      not known, and a closed message does not open again: nothing was
      closed. *)
  | Closing of Keeper_turn_log_closing.t
  (** The log's last [Opened] is open and no chat operation was running: the
      closing save ({!Keeper_turn_log_closing.close_open}) ran. *)

type outcome =
  | No_metadata (** No durable metadata that this build reads. *)
  | Metadata_unread of string
  | Log_unread of Keeper_turn_log_store.read_error
  (** Whether a turn is open is not known. Nothing was closed or written. *)
  | Stepped of
      { closing : closing
      ; line : (Recorder.recorded, Recorder.not_recorded) result
      }
  | Raised of string (** A store raised. The next Keeper is still read. *)

type report =
  { examined : int
  ; closed_open : int (** Keepers whose open messages the step closed. *)
  ; failed : int
  (** Keepers with [Metadata_unread], [Log_unread], [Raised],
      [Operation_unread], a closing save that was [Not_closed], or a line that
      was not written. *)
  ; outcomes : (string * outcome) list (** In enumeration order. *)
  }

(** [operation_was_cut_off keeper_name] says whether the end of a process cut
    the run of a chat operation that has not run since
    ({!Keeper_owner_registry.operation_cut_off_at_start}). It is asked only for
    a Keeper whose last [Opened] is open. *)
val run
  :  operation_was_cut_off:(string -> (bool, string) result)
  -> Workspace.config
  -> report

(** Where a persisted Keeper's log and stores are, from its metadata: the
    session its trace names. *)
val place_of : Workspace.config -> Keeper_meta_contract.keeper_meta -> Recorder.place
