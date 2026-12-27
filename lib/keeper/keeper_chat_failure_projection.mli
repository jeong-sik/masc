(** Idempotent projections of an immutable Failed operation. The operation
    store owns the verdict; journal and transcript are recoverable views of it.
    No model judgment, admission lookup, or operation mutation occurs here. *)
type error =
  | Invalid_identity of string
  | Transcript_unavailable of string
  | Journal_unavailable of string

type journaled = (Keeper_chat_event_log.terminal_error_receipt, error) result

type 'journal outcome =
  | Not_failed
  | Projected of
      { transcript : (unit, error) result
      ; journal : 'journal
      }

val error_to_string : error -> string

val journal_trail :
  base_path:string -> keeper_name:string -> operation_id:string ->
  (Keeper_chat_tool_trail.t, string) result
(** The tool calls that the journal of a request holds, over all its runs. A
    request without a journal has none. The error says why a journal that is
    there cannot be read. *)

val persist :
  base_path:string -> keeper_name:string -> Keeper_chat_operation.t ->
  (journaled outcome, error) result
(** The committed failure supplies the public notice. The transcript gets the
    failure row and, with it, a row for every call that the request's journal
    says ran and that has none ({!Keeper_chat_store.append_settled_failure_once}):
    a turn whose process died wrote no rows itself. A journal that cannot be
    read is logged and does not hold the failure row back. Recovery preserves
    an existing settlement and never infers a notice from an earlier turn.
    Both independent projections are attempted. A failed transcript cannot
    suppress a durable journal terminal. Only a successful journal receipt may
    authorize its live wire event. Each successful effect survives another
    projection's failure; retry the same immutable operation on recovery. *)
val persist_all :
  base_path:string -> keeper_name:string -> Keeper_chat_operation.t list ->
  (Keeper_chat_operation.t * (journaled option outcome, error) result) list
(** What a stop left half done, finished at a start of the server before the
    Keeper's owner is returned. The operations are the ones that ever failed.
    The end of an operation goes into its journal last, after the transcript
    and the wake were attempted, so a Failed operation without it was cut
    short. When there is one, the Keeper that asked for it is told, every
    Failed operation gets the rows it lacks with one read of the Keeper's
    transcript for all of them
    ({!Keeper_chat_store.append_settled_failures_once}), and the missing ends
    are written. When every journal has its end, nothing more is read or
    written, and a transcript or a wake that had answered with an error waits
    for {!retry_all}.

    Those that are not Failed or whose identity is invalid are answered first,
    then, unless every journal has its end, the Failed ones in order. A
    transcript that cannot be read or written fails every Failed operation's
    transcript projection; each missing end is still attempted.

    The journals of a batch name the same calls, and the first member in the
    list gets their rows. That has to be the execution, where the journal audit
    looks for them: {!Keeper_chat_operation_store.list_failed} and
    {!Keeper_chat_operation_store.batch_operations} give it first.

    The journal answer is [None] for a journal that needs nothing: it has its
    end, or the request failed before the retention window
    ([maintenance.jsonl_retention_days]) and has no journal. Retention
    removed that journal, and nothing is written in its place: a new file with
    one error line would read as a request whose tool rows are lost. *)

type retry =
  | Retried of (Keeper_chat_operation.t * error) list
      (** What is still missing, and why. *)
  | Keeper_gone
      (** The Keeper that had these failures is not there any more. None of
          its transcript rows or journal entries was written. *)
  | Shutdown_reserved of Keeper_shutdown_types.Operation_id.t
      (** The Keeper is being stopped or removed. Its transcript and journal
          were left alone. *)

val retry_all :
  base_path:string -> keeper_name:string -> still_installed:(unit -> bool) ->
  Keeper_chat_operation.t list -> retry
(** Every projection of the operations that ever failed, for a server that is
    already ready: the wakes again, then the transcript rows and the ends that
    are missing. Between two wakes another fiber can take the queue of the
    Keeper that asked, and a cancellation is raised there. Needs an Eio fiber.

    A wake is made again only while the ledger of the Keeper that asked reaches
    back to the request ({!Keeper_reaction_ledger.reaches_back_to_result}). The
    proof of an older one is gone with the days that retention removed, and
    that Keeper would be told of an old failure as if it were new.

    A wake is addressed to the asking Keeper by name before this check.
    The transcript and journal are written inside the handling Keeper's
    intake fence, and only while
    [still_installed ()] says that the Keeper is the one that had these
    failures. Removing a Keeper deletes its files and leaves its owner, with
    this list, in the registry. Without the question the retry would write the
    files again for a Keeper that is gone, or put old failures into the
    conversation of a new Keeper with the same name. *)
