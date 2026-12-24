type row = {
  record_id : string;
  ts : float;
  tool_name : string;
  disposition : string;
  duration_ms : float;
}

val database_path : masc_root:string -> string
val insert :
  masc_root:string ->
  result_bytes:int ->
  failure_class:Tool_result.tool_failure_class option ->
  ?caller:string ->
  row ->
  (unit, string) result
(** [insert ~masc_root ~result_bytes ~failure_class ?caller row] stores the
    call, the size of the result it returned, for a failed call its failure
    class and, for a call made by a Keeper, that Keeper's name in one
    transaction. A [record_id] already stored is left as it is, size, class
    and caller included. [caller] is absent for a call made outside any Keeper;
    nothing is stored for it, so it reads back as a caller that was not
    observed. [failure_class] is [None] for a call that did not fail and
    for a failure that carried no class. A class belongs to a failed call only;
    {!Tool_metrics_series.validate_sample} rejects malformed events before
    the transaction. A rejected event cannot write metadata. *)
val prune : masc_root:string -> retention_days:int -> (int, string) result
(** Delete rows older than [retention_days] (when [retention_days > 0]) and,
    after committing, run best-effort bounded [PRAGMA incremental_vacuum],
    [PRAGMA optimize], and [PRAGMA wal_checkpoint(TRUNCATE)]. *)

val iter_all :
  masc_root:string ->
  f:
    (tool_name:string ->
     disposition:string ->
     duration_ms:float ->
     (unit, string) result) ->
  (int, string) result
(** Every stored call, in no particular order. The first [Error] of [f] ends
    the read. *)

(** Recent and series readers treat a missing database as empty.
    A broken link, an invalid parent, or a file that cannot be read returns
    [Error]. A nonpositive recent limit needs no database access. *)

val read_recent :
  masc_root:string ->
  ?since_ts:float ->
  ?until_ts:float ->
  n:int ->
  unit ->
  (row list, string) result

val read_recent_with_caller :
  masc_root:string ->
  ?caller:string ->
  ?since_ts:float ->
  ?until_ts:float ->
  n:int ->
  unit ->
  ((row * string option) list, string) result

val read_series :
  masc_root:string ->
  window:Tool_metrics_series.window ->
  ?tool_name:string ->
  ?max_callers:int option ->
  unit ->
  (Tool_metrics_series.t, string) result
(** Groups stored calls in [window], optionally filtered by tool. A missing
    database gives an empty series. A call stored without a size, as every
    call was before sizes were kept, is counted as a call and adds nothing to
    the byte totals. A failure stored without a class is counted as a failure
    and adds to no class. The sizes and classes live in tables that opening the
    store through
    {!insert}, {!prune} or {!iter_all} creates, so a database file that this
    version has not opened yet cannot be read here. Uses a private read-only
    connection, without taking the writer lock. A read takes only the calls
    added since the one before it, except that the first, and one that starts
    earlier than those before it, reads its whole window: seconds for a month
    on a busy store. Run this off the Eio event loop. *)

type series_observation = {
  series : Tool_metrics_series.t;
  next_change_at : float;
}

val observe_series :
  masc_root:string -> window:Tool_metrics_series.window ->
  ?tool_name:string -> unit -> (series_observation, string) result
(** The series and its exact next row-admission/expiry or bucket-label
    deadline, read from one SQLite snapshot. A missing database yields an
    empty series with the next bucket deadline. The reader may pool a
    connection. A mounted streaming caller owns the deadline and timer.
    Like {!read_series}, run this off the Eio event loop. *)

val reset_for_testing : unit -> unit

val database_filename : string
(** The database {!database_path} names below [<base>/.masc]. *)
