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
(** {!persist} again, at a start of the server, for the operations that ever
    failed, with one read of the Keeper's transcript for all of them
    ({!Keeper_chat_store.append_settled_failures_once}) instead of one read per
    operation. Each operation gets one answer: those that are not Failed or
    whose identity is invalid first, then the Failed ones in order. A
    transcript that cannot be read or written fails every Failed operation's
    transcript projection; each journal is still attempted.

    The journals of a batch name the same calls, and the first member in the
    list gets their rows. That has to be the execution, where the journal audit
    looks for them: {!Keeper_chat_operation_store.list_failed} and
    {!Keeper_chat_operation_store.batch_operations} give it first.

    The journal answer is [None] for a request that failed before the retention
    window ([maintenance.jsonl_retention_days]) and has no journal. Retention
    removed that journal, and nothing is written in its place: a new file with
    one error line would read as a request whose tool rows are lost. *)
