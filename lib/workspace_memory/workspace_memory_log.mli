(** Append-only shared workspace memory log with two-phase batch visibility
    (Prepared -> Change* -> Committed | Aborted) and deterministic crash
    recovery. *)

type batch_id = string
type seq = int

type batch_header = {
  batch_id : batch_id;
  author : string;
  started_at : string;
  expected_changes : int;
}

type change_entry = {
  seq : seq;
  batch_id : batch_id;
  fact_id : string;
  summary : string;
  payload : Yojson.Safe.t;
  recorded_at : string;
}

type log_record =
  | Prepared of batch_header
  | Change of change_entry
  | Committed of { batch_id : batch_id; committed_at : string; final_seq : seq }
  | Aborted of { batch_id : batch_id; aborted_at : string; reason : string }

type error =
  | Unknown_record_kind of string
  | Missing_field of string
  | Invalid_field of { field : string; detail : string }
  | Malformed_json of string
  | Io_error of string
  | Invalid_batch of string

val error_to_string : error -> string

type recovery_report = {
  committed_changes : change_entry list;
  incomplete_batches : batch_header list;
  aborted_batches : batch_id list;
  last_committed_seq : seq;
}

val record_to_yojson : log_record -> Yojson.Safe.t
val record_of_yojson : Yojson.Safe.t -> (log_record, error) result

val record_to_json_line : log_record -> (string, error) result
(** The JSONL line of a record, without its newline, or the error
    {!record_of_json_line} gives when it reads that line back. Every append writes its lines through
    this, so the log holds no line its reader refuses. [summary] and [reason]
    may hold line breaks; identifiers and timestamps may not. *)
val record_of_json_line : string -> (log_record, error) result

val recover : log_record list -> recovery_report
(** Fold log records deterministically. Only [Change] records belonging to a
    [Prepared] batch that has a subsequent matching [Committed] record (with
    matching [expected_changes] count and [final_seq]) are included in
    [committed_changes]. Batches that are [Prepared] without a matching
    [Committed] or [Aborted] record at EOF are reported in
    [incomplete_batches]. *)

val shrink_payload : Workspace_memory_ledger.provenance_change -> Yojson.Safe.t
(** Record the Keepers whose last support went away separately from
    those with remaining support. Both groups restrict readership. *)

val for_reader
  :  reads_keeper:(string -> bool)
  -> recovery_report
  -> (recovery_report, error) result
(** The report as one reader is shown it. A committed change goes when it names a
    Keeper the reader may not read, or when it is about a claim or a conflict
    that another change ties to such a Keeper. [last_committed_seq] is derived
    from the reader's visible committed changes ([0] when none). A payload the
    curator does not write is an error. *)

val log_path : base_path:string -> string
(** Default log path under [<base_path>/.masc/workspace-memory/log.jsonl]. *)

val append_record : path:string -> log_record -> (unit, error) result
(** Append a single JSONL record line to [path]. A record whose
    line {!record_of_json_line} refuses is refused before anything is written. *)

val load_log : path:string -> (log_record list, error) result
(** Load all complete (newline-terminated) JSONL records from [path]. Returns
    [Ok []] if [path] does not exist. A trailing fragment without a terminating
    newline at EOF is ignored as an incomplete mid-append write; any malformed
    complete line in the file returns [Error]. *)

val abort_incomplete_batches
  :  path:string
  -> aborted_at:string
  -> reason:string
  -> recovery_report
  -> (recovery_report, error) result
(** Append an [Aborted] record to [path] for every batch in
    [recovery_report.incomplete_batches] and return the updated recovery
    report with [incomplete_batches = []]. *)

type prepared = private {
  header : batch_header;
  after_seq : seq;
  log_end : int;
}
(** A batch whose [Prepared] record {!prepare_batch} wrote. Its changes are
    numbered after [after_seq], the last committed one. [log_end] is the length
    the log had with that record at its end. *)

val prepare_batch
  :  path:string
  -> author:string
  -> started_at:string
  -> expected_changes:int
  -> (prepared, error) result
(** Phase 1 of two-phase commit: under the exclusive log lock, append a
    [Prepared] record with a new batch id. The last committed [seq] comes from
    the last [Committed] record: only the lines from there to the end are read,
    and one of them that does not decode is an [Error]. {!recover_file} is what
    reads the lines before it. *)

val commit_prepared_batch
  :  path:string
  -> prepared
  -> changes:change_entry list
  -> committed_at:string
  -> (seq, error) result
(** Phase 2 (commit) of two-phase commit: under the exclusive log lock, check
    [changes] against the batch's [expected_changes], require strictly
    increasing [seq > after_seq], and append the [Change] records plus
    [Committed], returning [final_seq]. A log that is no longer [log_end] long
    was written to since: it is replayed whole, the batch has to be in flight
    there, and [changes] have to follow its last committed [seq] instead. *)

val abort_prepared_batch
  :  path:string
  -> prepared
  -> aborted_at:string
  -> reason:string
  -> (unit, error) result
(** Phase 2 (abort) of two-phase commit: under the exclusive log lock, append an
    [Aborted] record for the batch. A log that was written to since
    {!prepare_batch} is replayed whole first: a batch already aborted there is
    left as it is, and one that is no longer in flight is an [Error]. *)

val recover_file : path:string -> (recovery_report, error) result
(** Load [path] and compute [recover] over its JSONL records. *)
