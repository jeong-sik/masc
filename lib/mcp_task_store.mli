(** Durable store for MCP protocol tasks (the [tasks/get] polling surface).

    An MCP task is the protocol's handle for a long request: the server
    answers a [tools/call] with a [taskId] at once, and the client polls
    [tasks/get] until the task reaches a terminal status, then reads
    [tasks/result]. This module owns only that protocol record. It is not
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
    status because time passed. The wire [ttl] is [null] (unlimited) and
    there is no reaper. Only {!transition} and {!cancel} change a status.

    Cancellation is advisory. {!cancel} records [Cancelled] for a task that
    has not finished; it does not stop the work that produced the task. A
    later {!transition} from that work is refused with [Already_terminal],
    so its result is dropped rather than overwriting the cancellation. *)

type failure = {
  code : int;  (** JSON-RPC error code reported by [tasks/result]. *)
  message : string;
}

type status =
  | Working
  | Input_required
  | Completed of Yojson.Safe.t
      (** The finished request's result, returned verbatim by [tasks/result]. *)
  | Failed of failure
  | Cancelled
(** The closed set of MCP task statuses. The wire strings
    [working | input_required | completed | failed | cancelled] are produced
    by {!status_wire_name} and decoded only by this module's record codec. *)

val status_wire_name : status -> string
val is_terminal : status -> bool
(** [Completed], [Failed] and [Cancelled] are terminal; [Working] and
    [Input_required] are not. *)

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
  | Already_terminal of { task_id : string; status : status }
      (** A transition or cancel against a task that already finished. *)
  | Storage_failed of string
  | Corrupt_record of { task_id : string; reason : string }

val error_to_string : error -> string

val default_poll_interval_ms : int
(** Suggested client poll interval, [1000]. *)

val create :
  base_path:string ->
  owner:owner ->
  tool_name:string ->
  now:string ->
  (record, error) result
(** Mint a fresh id and persist a [Working] record. [Ok] only after the
    strict atomic write returned; on [Error] no id was handed out. *)

val get : base_path:string -> owner:owner -> string -> (record, error) result
(** Read one task from disk. Every call reads the file, so a second server
    process or a restarted one sees the same record. *)

val list : base_path:string -> owner:owner -> (record list, error) result
(** Tasks of [owner], newest [created_at] first. A file that fails to
    decode is an [Error], not skipped. *)

val transition :
  base_path:string ->
  task_id:string ->
  ?status_message:string ->
  now:string ->
  status ->
  (record, error) result
(** Move a non-terminal task to [status] and persist it. Leaving a terminal
    status is refused with [Already_terminal], including when a different
    process already settled the task. The
    executor that owns the work calls this; it takes no [owner] because the
    work, not the polling client, reports progress. *)

val cancel :
  base_path:string -> owner:owner -> task_id:string -> now:string ->
  (record, error) result
(** Record [Cancelled] for a non-terminal task of [owner]. Refused with
    [Already_terminal] once the task finished. See the module comment for
    why this is advisory. *)

type result_view =
  | Result_ready of Yojson.Safe.t
  | Result_error of failure
  | Result_cancelled
  | Result_pending of status
      (** The task is [Working] or [Input_required]. *)

val result_view : record -> result_view
(** What [tasks/result] has to say about [record] right now. *)

val to_task_json : record -> Yojson.Safe.t
(** The MCP [Task] object: [taskId], [status], [statusMessage] (when set),
    [createdAt], [lastUpdatedAt], [ttl = null] and [pollInterval]. *)

(**/**)

val record_to_json : record -> Yojson.Safe.t
val record_of_json : task_id:string -> Yojson.Safe.t -> (record, error) result
