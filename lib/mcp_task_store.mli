(** Durable store for MCP protocol tasks (the [tasks/get] polling surface).

    An MCP task is the protocol's handle for a long request: the server
    answers a [tools/call] with a [taskId], and the client polls [tasks/get]
    until the task reaches a terminal status, which carries the result or
    the error. This module owns only that protocol record. It is not
    the MASC backlog Task ([Masc_domain.task]); the two share a word and
    nothing else, and no value of one type converts into the other.

    Durability: {!create} writes the record to
    [<base_path>/.masc/mcp-tasks/<taskId>.json] with a strict atomic replace
    (payload fsync, rename, parent fsync) before it returns, so a [taskId]
    the caller hands to a client is already on disk. A client that
    reconnects, or polls a restarted server sharing the same [base_path],
    reads the same record by the same id.

    Writers sharing a workspace serialize creation and read-modify-write
    under the same process lock, including during atomic file replacement.
    A reader opens either the previous or the committed record.

    No wall-clock death: nothing in this module moves a task to a terminal
    status because time passed. The wire [ttlMs] is [null] (unlimited) and
    there is no reaper. {!transition} records what the work did, and {!poll}
    ends a task that nobody is working on any more. Which is the case is read
    from a lock file next to the record, [<taskId>.lock], that the working
    process holds: the system frees it when that process dies, however long
    the work takes.

    Cancellation is a request. {!request_cancel} does not stop the work and
    does not change the status: it leaves a [statusMessage] that says so, and
    the work's {!transition} still records what really happened. *)

val dirname : string
(** The store's directory below [<base_path>/.masc]. *)

type failure = {
  code : int;  (** JSON-RPC error code reported in [error]. *)
  message : string;
}

type status =
  | Working
  | Completed of Yojson.Safe.t
      (** The finished request's result, returned verbatim as [result]. *)
  | Failed of failure
(** The statuses this server produces. The extension also names
    [input_required] and [cancelled]; nothing here waits for input after the
    task exists, and nothing stops running work, so neither can occur. The
    wire strings are produced by {!status_wire_name} and decoded only by this
    module's record codec. *)

val status_wire_name : status -> string
val is_terminal : status -> bool
(** [Completed] and [Failed] are terminal; [Working] is not. *)

type owner = {
  workspace : string;
  agent_name : string;
}
(** Who may read a task. A lookup by a different owner answers
    [Not_found], the same as an id that was never issued, so a task id
    does not reveal another caller's work. *)

type record = private {
  task_id : string;
  owner : owner;
  tool_name : string;
  status : status;
  status_message : string option;
  created_at : string;  (** ISO 8601 UTC. *)
  updated_at : string;  (** ISO 8601 UTC. *)
  poll_interval_ms : int;
}

type error =
  | Invalid_task_id of string
      (** Not of the form [mcptask-] followed by 32 lowercase hex digits.
          Checked before any path is built from the id. *)
  | Not_found of string
      (** Never issued, owned by someone else, or written in another record
          schema: the three answer alike. *)
  | Already_terminal of { task_id : string; status : status }
      (** A transition or a cancel request against a task that already
          finished. *)
  | Storage_failed of string
  | Corrupt_record of { task_id : string; reason : string }

val error_to_string : error -> string

val default_poll_interval_ms : int
(** Suggested client poll interval, [1000]. *)

val create :
  sw:Eio.Switch.t ->
  base_path:string ->
  owner:owner ->
  tool_name:string ->
  now:string ->
  (record, error) result
(** Mint a fresh id, take the task's work lock, and persist a [Working]
    record. [Ok] only after the strict atomic write returned; on [Error] no id
    was handed out.

    The lock is held until [sw] releases, or until the process dies. {!poll}
    reads it as "somebody is still working", so [sw] must cover the work and
    the {!transition} that records its result, and nothing longer. *)

val get : base_path:string -> owner:owner -> string -> (record, error) result
(** Read one task from disk. Every call reads the file, so a second server
    process or a restarted one sees the same record. *)

val poll :
  base_path:string -> owner:owner -> now:string -> string -> (record, error) result
(** {!get} that also ends an abandoned task. When the record says [Working]
    and no process holds the task's work lock, the record is read once more
    and, if it still says [Working], becomes {!interrupted}.

    A lock that could not be checked, or a [Failed] that could not be written,
    leaves the task as it is and answers [Storage_failed]. *)

val interrupted : status
(** What a task ends with when nobody is left to record its result. The work
    may have changed something, so the message does not say that it was
    undone. *)

val transition :
  base_path:string ->
  task_id:string ->
  ?status_message:string ->
  now:string ->
  status ->
  (record, error) result
(** Move a non-terminal task to [status] and persist it. Leaving a terminal
    status is refused with [Already_terminal], including when a different
    process already settled the task. A terminal [status] also removes the
    task's lock file, after the record was written. The
    executor that owns the work calls this; it takes no [owner] because the
    work, not the polling client, reports progress. *)

val request_cancel :
  base_path:string -> owner:owner -> task_id:string -> now:string ->
  (record, error) result
(** Leave a [statusMessage] on a [Working] task of [owner] saying that the
    cancellation was received and the work goes on. The next {!transition}
    replaces it. Refused with [Already_terminal] once the task finished, so
    it never overwrites an outcome. *)

val task_fields : record -> (string * Yojson.Safe.t) list
(** The fields of the extension's [DetailedTask]: [taskId], [status],
    [statusMessage] (when set; a failed task without one repeats its error
    message), [createdAt], [lastUpdatedAt], [ttlMs = null],
    [pollIntervalMs], and [result] or [error] once the task finished. *)

(**/**)

val record_to_json : record -> Yojson.Safe.t
val record_of_json : task_id:string -> Yojson.Safe.t -> (record, error) result
